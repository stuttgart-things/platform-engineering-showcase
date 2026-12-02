# ZITADEL

Identity for the labs: one [ZITADEL](https://zitadel.com) per lab is the OIDC provider for
people (kubectl, dashboards, portals) and the source of their Kubernetes groups. It replaces
the former Keycloak setup of this showcase.

| | |
|---|---|
| Instances | LabUL `https://zitadel.infra.sthings-vsphere.labul.sva.de` (on infra-sthings) · LabDA (on sthings-infra) |
| Lab config (Terraform/OpenTofu) | stuttgart-things repo, `clusters/labul/vsphere/infra-sthings/zitadel-portal-config` (LabUL), `clusters/labda/vsphere/sthings-infra/zitadel-config` (LabDA) -- identical `main.tf`, lab differences only in tfvars |
| Modules | [stuttgart-things/zitadel-base-setup](https://github.com/stuttgart-things/zitadel-base-setup) (`org-users`, `oidc-project`) |
| Per-cluster clients | Crossplane XR `ZitadelOidcClient` (Configuration from [stuttgart-things/crossplane-configurations](https://github.com/stuttgart-things/crossplane-configurations)) |
| Worked consumer | [`../kasten/`](../kasten/README.md) -- K10 dashboard login, end to end |

The files in [`examples/`](./examples) are **trimmed copies** of the live configuration; each
starts with a `# Source:` line naming the original. They show the shape, they are not meant
to be applied as they are (no credentials, no tfvars, placeholders where IDs would go).

## ARCHITECTURE

```mermaid
flowchart LR
  subgraph lab [One lab]
    z[ZITADEL<br/>project kubernetes<br/>roles k8s-admin/edit/view]
    tf[Terraform root<br/>org, users, projects,<br/>lab-wide apps, actions] --> z
    subgraph mgmt [Management cluster]
      xr[ZitadelOidcClient XR] -->|OpenTofu| z
    end
    xr -->|client_id / client_secret| v[(Vault)]
    subgraph cluster [Workload cluster]
      eso[ExternalSecret] --> app[K10 / Argo CD / Headlamp]
      api[kube-apiserver<br/>AuthenticationConfiguration]
      rbac[ClusterRoleBindings<br/>zitadel:k8s-*]
    end
    v -->|ESO| eso
  end
  user([User]) -->|kubelogin| z
  user -->|ID token| api
  app -->|OIDC login| z
  app -->|impersonate zitadel:email + groups| api
  api --> rbac
```

## 1. ONE ZITADEL PER LAB, CONFIGURED BY TERRAFORM

Each lab runs its own ZITADEL (Flux component on the lab's infra cluster). The setup job of
that deployment creates a machine user `terraform` (IAM_OWNER); from there everything is
declarative:

- `module.users` -- the default org and the human users
- one `oidc-project` module call per app family: `sthings-portal`, `sthings-backstage`,
  `vault`, `argocd`, `grafana`, `harbor`, `minio`, `rancher` and **`kubernetes`**
- per project: roles, user grants, and the *lab-wide* clients (e.g. one Argo CD client per
  Argo CD listed in tfvars)
- token actions (below) and the instance-wide token lifetimes (ID/access token 8 h)

A new app is a tfvars entry, not new code. Both labs share the same `main.tf`; only
`lab.auto.tfvars` (domain, app URLs) and `users.auto.tfvars` (users, role grants) differ.

The project that matters for clusters is `kubernetes`
([`examples/01-zitadel-kubernetes-project.tf`](./examples/01-zitadel-kubernetes-project.tf)):

| Role | Group on the cluster | Bound to |
|---|---|---|
| `k8s-admin` | `zitadel:k8s-admin` | `cluster-admin` |
| `k8s-edit` | `zitadel:k8s-edit` | `edit` (+ read-only on cluster-scoped objects) |
| `k8s-view` | `zitadel:k8s-view` | `view` (+ read-only on cluster-scoped objects) |

Roles are **lab-wide**: a grant in ZITADEL applies on every cluster of the lab that carries
the bindings. The project holds two lab-wide apps: `kubernetes` (native, public -- kubelogin)
and `kubernetes-headlamp` (confidential web app, one redirect per cluster).

## 2. OIDC CLIENTS AS CROSSPLANE XR

Clients that belong to one app on one cluster (K10 on oidc-test1, Argo CD on oidc-test1,
flux-web, ...) are not in the lab root. They are ordered as a `ZitadelOidcClient` XR on a
management cluster ([`examples/03-zitadel-oidc-client-xr.yaml`](./examples/03-zitadel-oidc-client-xr.yaml)):

- `spec.project` -- an existing project of the lab root. The client's project decides which
  roles are in the token, so K10 uses `kubernetes`, Argo CD uses `argocd`.
- `spec.app` -- name, redirect and post-logout URIs
- `spec.vault` -- where `client_id` / `client_secret` are written
- OpenTofu state in S3 (MinIO), one key per XR: a rebuilt management cluster finds the app
  instead of creating a second one
- `releaseOnDelete` (default `true`): deleting the XR keeps app and Vault entry, so a
  re-applied XR does not hand out new credentials

Who may log in is still decided in the lab root (roles + grants); the XR only adds a door.

## 3. SECRET FLOW: VAULT -> ESO

```text
ZitadelOidcClient XR --(OpenTofu)--> ZITADEL app
        |
        +--> Vault <mount>/<path>  {client_id, client_secret}
                     |
                     +--(ESO ClusterSecretStore)--> ExternalSecret --> Secret in the app's keys
```

The client secret never touches git. On the consuming cluster an `ExternalSecret` renders
the Secret in the key names the app expects
([`examples/04-external-secret.yaml`](./examples/04-external-secret.yaml): K10 wants
`client-id` / `client-secret`; Argo CD wants a `clientSecret` key in a Secret labelled
`app.kubernetes.io/part-of: argocd`).

## 4. APISERVER OIDC + `zitadel:`-PREFIXED RBAC

Every RKE2 cluster of a lab gets the same `--authentication-config`
([`examples/05-apiserver-authentication-config.yaml`](./examples/05-apiserver-authentication-config.yaml)):

- issuer = the lab's ZITADEL, audiences = the `kubernetes` and `kubernetes-headlamp` client IDs
  (`audienceMatchPolicy: MatchAny`)
- username = claim `email`, prefixed `zitadel:`
- groups = the **keys of the roles map** via CEL, prefixed `zitadel:`

The prefix keeps OIDC identities apart from local users and ServiceAccounts. RBAC is plain
`ClusterRoleBinding`s to `zitadel:k8s-*` groups
([`examples/06-oidc-rbac-clusterrolebindings.yaml`](./examples/06-oidc-rbac-clusterrolebindings.yaml)),
shipped as the flux component `oidc-rbac`. Nothing else grants an OIDC user anything; the
admin-cert kubeconfig stays the break-glass login.

## 5. THE `kubernetesGroups` ACTION: ROLES MAP VS. LIST CLAIM

ZITADEL puts project roles into a **map** claim:

```json
"urn:zitadel:iam:org:project:roles": { "k8s-admin": { "<org id>": "<org domain>" } }
```

The kube-apiserver turns the map's keys into groups with CEL. Many apps cannot -- they want
a string or a **list** claim. A ZITADEL action on the token flow's *pre userinfo creation*
trigger fills the gap
([`examples/02-zitadel-kubernetes-groups-action.tf`](./examples/02-zitadel-kubernetes-groups-action.tf)):

```json
"kubernetes_groups": ["k8s-admin"]
```

The app prefixes the entries with `zitadel:` and ends up with exactly the groups the apiserver
builds, so the same ClusterRoleBindings apply. Same pattern elsewhere: `argocdRoles` (Argo CD),
`harborGroups`, `minioPolicy`. Notes:

- one `zitadel_trigger_actions` resource per trigger owns the **whole** action list -- add new
  actions to its `action_ids`, never a second trigger resource
- `allowed_to_fail = true`: a broken script must not block every login of the org
- the action function name must equal the action's `name`

## 6. CONSUMERS

| Consumer | Client | Groups from | Notes |
|---|---|---|---|
| **kubelogin** (`kubectl oidc-login`) | lab-wide `kubernetes` (native, public, PKCE) | roles map, CEL in the apiserver | client ID is public and lives in git |
| **Headlamp** | lab-wide `kubernetes-headlamp` (confidential) | roles map, apiserver | second audience in the authentication config; secret via ESO |
| **Kasten K10** | per cluster, XR in project `kubernetes` | list claim `kubernetes_groups` | K10 impersonates `zitadel:<email>` + groups; see [`../kasten/`](../kasten/README.md) |
| **Argo CD** | per cluster, XR in project `argocd` | list claim `argocd_roles` (action `argocdRoles`) | roles `argocd-admin` / `argocd-reader`; catalog [stuttgart-things/argocd](https://github.com/stuttgart-things/argocd), see [`../argocd/`](../argocd/README.md) |

kubelogin, as a kubeconfig user (client ID of the lab's `kubernetes` app; full per-lab kubeconfigs are in the stuttgart-things repo under `docs/kubernetes-oidc/`):

```yaml
users:
  - name: zitadel
    user:
      exec:
        apiVersion: client.authentication.k8s.io/v1
        command: kubectl
        args:
          - oidc-login
          - get-token
          - --oidc-issuer-url=https://zitadel.infra.sthings-vsphere.labul.sva.de
          - --oidc-client-id=<client id of app kubernetes>
          - --oidc-extra-scope=email
          - --oidc-extra-scope=profile
          - --oidc-extra-scope=offline_access
          - --oidc-extra-scope=urn:zitadel:iam:org:projects:roles
```

## VERIFY

```bash
# who am I, which groups did the apiserver build?
kubectl auth whoami                         # zitadel:<email>, groups zitadel:k8s-*

# bindings present on the cluster
kubectl get clusterrolebinding oidc-k8s-admin oidc-k8s-edit oidc-k8s-view

# per-cluster client: XR ready on the management cluster, secret synced on the cluster
kubectl get zitadeloidcclients -n zitadel-clients            # management cluster
kubectl get externalsecret -A | grep -i oidc                 # workload cluster
```

## PITFALLS

| Symptom | Cause | Fix |
|---|---|---|
| Login works, no groups / no permissions in an app | the app reads a list claim, ZITADEL sends a map | action writing a list claim (`kubernetesGroups`, `argocdRoles`, ...) |
| Every OIDC login fails at the apiserver | CEL `"<claim>" in claims` or `has()` with a claim name containing colons | `dyn(claims[?"..."].orValue({}))` as in the example |
| Login stops after the password with a project/grant error | user has no role on the client's project (role check) | grant a role in `users.auto.tfvars` |
| A new action silently replaces another | second `zitadel_trigger_actions` for the same trigger | one resource per trigger, extend `action_ids` |
| Terraform `issuer does not match` | `port = 443` or `insecure = true` on the provider | set neither |
| `x509: certificate signed by unknown authority` | lab CA not trusted | `SSL_CERT_FILE` / CA bundle of the lab's Vault PKI |
