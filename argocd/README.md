# ARGOCD

Argo CD as the GitOps engine of the showcase.

> **Status: legacy.** [`argocd.yaml.gotmpl`](./argocd.yaml.gotmpl) installs a standalone Argo CD with a local
> admin password set at deploy time (NodePort). In the labs, Argo CD and everything it deploys come from
> catalogs instead -- use those for new work.

## HOW THE LABS DO IT TODAY

| What | Where |
|---|---|
| What Argo CD deploys (apps, infra, platform ApplicationSets) | catalog [stuttgart-things/argocd](https://github.com/stuttgart-things/argocd): versioned Kustomize bases producing `Application`s, consumed by cluster repos as remote bases (`apps/`, `cicd/`, `infra/`, `config/`, `platforms/`) |
| Argo CD itself | Flux catalog [stuttgart-things/flux](https://github.com/stuttgart-things/flux) `cicd/platform` components `argo-cd` + `argo-cd-oidc` |
| Login | OIDC via the lab's ZITADEL -- see [`../zitadel/`](../zitadel/README.md) |

Example of a catalog entry used in this repo: Kasten K10 has an Argo CD variant at
[`infra/k10`](https://github.com/stuttgart-things/argocd/tree/main/infra/k10) (see
[`../kasten/`](../kasten/README.md)).

## OIDC LOGIN (ZITADEL)

The `argo-cd-oidc` component patches Argo CD with an `oidc.config` against the lab's ZITADEL;
the local admin stays as emergency access.

1. **Client**: one ZITADEL app per Argo CD in project `argocd`, ordered as a
   `ZitadelOidcClient` XR; `client_id` / `client_secret` land in Vault.
2. **Secret**: an ExternalSecret writes `argocd-oidc-zitadel` (key `clientSecret`) into the
   `argocd` namespace, labelled `app.kubernetes.io/part-of: argocd` -- Argo CD resolves
   `$argocd-oidc-zitadel:clientSecret` only in Secrets with that label.
3. **Groups**: Argo CD cannot read ZITADEL's roles *map*; the ZITADEL action `argocdRoles`
   writes the list claim `argocd_roles`. `argocd-rbac-cm` maps `argocd-admin` -> `role:admin`,
   `argocd-reader` -> `role:readonly`, no default role.
4. **Login**: the UI shows *Log in via Zitadel*. UI only: `argocd login --sso` would need an
   extra `http://localhost:8085` redirect at the IdP.

```yaml
# Flux cluster config (excerpt) -- client ID is public, the secret comes from ESO
components:
  - ../components/argo-cd
  - ../components/argo-cd-oidc
postBuild:
  substitute:
    ARGO_CD_OIDC_ISSUER: https://zitadel.infra.sthings-vsphere.labul.sva.de
    ARGO_CD_OIDC_CLIENT_ID: "<client id>"   # quoted: digits only
```

Kargo ([`../kargo/`](../kargo/README.md)) reuses the same `argocd` project roles and claim
(`kargo-oidc`, public client with PKCE).

## STANDALONE DEMO (LEGACY)

### DEPLOY

The admin password is entered (or generated) at deploy time and only its bcrypt
hash is handed to helmfile through environment variables. Nothing secret is
stored in this repo; `argocd.yaml.gotmpl` refuses to render without the
variables.

```bash
## ENTER (OR GENERATE) THE ADMIN PASSWORD
sudo apt -y install apache2-utils   # provides htpasswd

ARGOCD_ADMIN_PASSWORD=$(gum input --password --placeholder "Argo CD admin password")
# or: ARGOCD_ADMIN_PASSWORD=$(openssl rand -base64 18)

export ARGOCD_ADMIN_PASSWORD_HASH=$(htpasswd -nbBC 10 "" "${ARGOCD_ADMIN_PASSWORD}" | tr -d ':\n')
export ARGOCD_ADMIN_PASSWORD_MTIME=$(date +%FT%T%Z)
unset ARGOCD_ADMIN_PASSWORD

## DEPLOY
helmfile template -f argocd.yaml.gotmpl   # RENDER ONLY
helmfile apply -f argocd.yaml.gotmpl
```

Log in as `admin` with the password you entered. To change it later, repeat
the steps above with a new password and run `helmfile apply` again.

Notes:

- argo-cd chart 10.x creates NetworkPolicies by default
  (`global.networkPolicy.create: true`). The server policy allows all ingress,
  so the NodePort keeps working.
- The values are passed to
  [`stuttgart-things/helm` `cicd/argocd.yaml.gotmpl`](https://github.com/stuttgart-things/helm/blob/main/cicd/argocd.yaml.gotmpl)
  as `adminPassword` / `adminPasswordMTime`.

### POSTGRESDB CONFIG

Argo CD `Application`s for the [Crossplane Postgres DB example](../crossplane/postgres-db/README.md).

```bash
kubectl apply -f postgresdb/app.yaml
```
