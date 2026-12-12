# K10 EXAMPLE: SELF-SERVICE FOR TEAMS

Teams back up and restore **their own** namespace in the K10 dashboard, with no admin involved and
no access to other teams. Admins set the standard (schedule, retention, export target) once as a
PolicyPreset and see everything. A team's backup policy lives in **the team's git folder** and is
applied by Flux **with the team's rights** (Issue #97, scenario 5).

Tested on oidc-test1 on 2026-12-12 (K10 9.0.12). The team user was impersonated with
`kubectl --as=zitadel:alice@example.com --as-group=zitadel:k8s-team-a`, which is how K10 itself
calls the API for a logged-in user (see [ZITADEL](#zitadel--not-done-yet)):

| Step | Result |
|---|---|
| Team policy from git | Flux Kustomization `team-a/team-a-k10` (ServiceAccount `flux-team-a`) applied Policy `team-a/team-a-backup`, K10 validation `Success` |
| Team runs a backup | RunAction created **by the team user** in `team-a` → backup + export to `s3` `Complete` |
| Team restores | data "encrypted" + marker deleted, RestoreAction from the **exported** restore point created by the team user → `Complete`, identical sha256 |
| Team sees team-b? | `restorepoints` in `team-b`: **Forbidden** |
| Team sees admin config? | policies in `kasten-io`: **Forbidden**; Profile `s3`: readable; Profile `s3-immutable`: **Forbidden**; applications cluster-wide: **Forbidden** |
| Team runs an admin policy / creates a PolicyPreset? | `can-i`: **no** / **no** |
| Policy in `team-a` that selects `team-b` (`08-policy-other-namespace.yaml`) | created, but K10 marks it `Failed`: *bad policy selectors, app namespace must match the policy namespace*; a RunAction for it is refused; `team-b` untouched |
| Flux SA of team-a creates a policy in `team-b`? | `can-i`: **no** |
| Admin | `kubectl get policies -A` lists the admin policies in `kasten-io` **and** `team-a/team-a-backup` |

| File | What |
|---|---|
| `01-namespaces.yaml` | `team-a`, `team-b` |
| `02-workload.yaml` | per team: PVC (`nfs4-csi`) + writer with 1 MiB random data and its sha256 |
| `03-rbac.yaml` | per team: `edit` + `k10-basic` in the team namespace, Role `k10-team-config` in `kasten-io` (read Profile `s3` and PolicyPreset `team-daily` only) |
| `04-policypreset.yaml` | PolicyPreset `team-daily` (admins): daily, keep 3, export with data to `s3` |
| `05-flux-team-a.yaml` | team a's Flux tenant: ServiceAccount `flux-team-a`, GitRepository (this repo, only `teams/team-a/`), Kustomization with `serviceAccountName` + `targetNamespace` |
| `teams/team-a/` | **what the team maintains**: its Policy `team-a-backup` (`presetRef: team-daily`) |
| `06-runaction.yaml` | the team runs its policy now |
| `07-restoreaction.yaml` | the team restores in place from the exported restore point |
| `08-policy-other-namespace.yaml` | negative test: a team policy selecting another namespace |
| `kustomization.yaml` | 01–05 (the admin side) |

## ARCHITECTURE

```mermaid
flowchart LR
  subgraph git [Git -- this repo]
    adm[kasten/self-service/<br/>01-05 admin side]
    team[teams/team-a/<br/>Policy team-a-backup]
  end
  subgraph kasten-io
    preset[PolicyPreset team-daily]
    prof[Profile s3]
  end
  subgraph team-a
    flux[Flux Kustomization<br/>SA flux-team-a] --> pol[Policy team-a-backup<br/>presetRef team-daily]
    rp[(restore points)]
  end
  team --> flux
  adm -->|admins / platform Flux| kasten-io
  pol -.-> preset --> prof
  user([team user<br/>ZITADEL role k8s-team-a]) -->|K10 dashboard| k10[K10]
  k10 -->|impersonate zitadel:email<br/>+ zitadel:k8s-team-a| api[kube-apiserver RBAC]
  api -->|edit + k10-basic| team-a
  api -.->|Forbidden| teamb[team-b]
```

**Why this is plain Kubernetes RBAC:** K10 has no user database of its own. It logs the user in via
ZITADEL and then calls the Kubernetes API **as that user** (impersonation, username
`zitadel:<email>`, groups `zitadel:<role>` -- see [`../deployment`](../deployment)). Whatever the
user may do with `kubectl` in a namespace, they may do in the dashboard, and nothing more.

| Who | Binding | Can |
|---|---|---|
| Team | `edit` (RoleBinding in the team namespace) | run its app as usual |
| Team | `k10-basic` (RoleBinding in the team namespace) | backup, export, restore, restore points, **application-scoped Policies** -- in this namespace only |
| Team | `k10-team-config` (Role in `kasten-io`) | read the Profile and the PolicyPreset it needs, by name |
| Admin | `zitadel:k8s-admin` → `cluster-admin`, chart's `k10:admins` → `k10-admin` / `k10-ns-admin` | everything, all namespaces |

**Application-scoped policies:** a Policy in the team namespace (not `kasten-io`) may select only
its own namespace -- K10 enforces that in its validation, not only RBAC does. Its restore points stay
in the team namespace. The team cannot create Profiles or PolicyPresets; it depends on the admins
for those.

**Why a PolicyPreset:** teams pick *what* to protect, admins decide *how* (frequency, retention,
target). Changing the preset changes every team policy that references it.

**Why Flux with the team's ServiceAccount:** the team's git folder is applied with
`serviceAccountName: flux-team-a` and `targetNamespace: team-a`. Flux can then do exactly what the
team can -- a manifest for `team-b` or `kasten-io` in the team's folder fails instead of being
applied with Flux's cluster-admin rights.

## PREREQUISITES

- K10 with OIDC login, deployed as in [`../deployment`](../deployment).
- `nfs4-csi` + VolumeSnapshotClass `csi-nfs-snapclass` (as in
  [`../kubernetes-resources-with-pvc-data`](../kubernetes-resources-with-pvc-data)).
- Location Profile `s3` in `kasten-io`.
- Flux (kustomize-controller and source-controller) watching all namespaces (the default).

### ZITADEL -- not done yet

The groups `zitadel:k8s-team-a` / `zitadel:k8s-team-b` come from **roles `k8s-team-a` /
`k8s-team-b` in the ZITADEL project `kubernetes`** (LabUL:
`stuttgart-things/stuttgart-things`, `clusters/labul/vsphere/infra-sthings/zitadel-portal-config`,
`kubernetes_project_roles` + `kubernetes_roles` per user). They do not exist yet, so the
dashboard login as a team user is **not tested**; everything above was tested with impersonation.
To finish it: add the roles, grant one to a demo user, log in to
`https://k10.oidc-test1.sthings-vsphere.labul.sva.de/k10/` as that user.

## 1. APPLY (ADMIN)

```bash
export KUBECONFIG=~/.kube/oidc-test1
kubectl apply -k kasten/self-service

kubectl -n kasten-io get policypreset team-daily      # STATUS Success
kubectl -n team-a get kustomization team-a-k10        # READY True
kubectl -n team-a get policy team-a-backup            # validation Success:
kubectl -n team-a get policy team-a-backup -o jsonpath='{.status.validation}'
```

Everything below runs **as the team user**:

```bash
TEAM="--as=zitadel:alice@example.com --as-group=zitadel:k8s-team-a"
```

(`--validate=false` on `kubectl create`: client-side validation lists CRDs, which a team user may
not. The dashboard does not need it.)

## 2. DEMO 1 -- THE TEAM BACKS UP ITS NAMESPACE

```bash
kubectl $TEAM create --validate=false -f kasten/self-service/06-runaction.yaml
kubectl $TEAM -n team-a get runactions,backupactions,exportactions   # Complete
kubectl $TEAM -n team-a get restorepoints
kubectl $TEAM -n team-a exec deploy/writer -- cat /data/random.sha256
```

## 3. DEMO 2 -- THE TEAM RESTORES ITS NAMESPACE

```bash
# "Ransomware"
kubectl $TEAM -n team-a exec deploy/writer -- sh -c 'echo ENCRYPTED > /data/random.bin; rm /data/marker.txt'

# the exported restore point (label k10.kasten.io/exportType=portableAppData)
export RESTORE_POINT=$(kubectl $TEAM -n team-a get restorepoints \
  -l k10.kasten.io/exportType=portableAppData -o jsonpath='{.items[0].metadata.name}')
envsubst < kasten/self-service/07-restoreaction.yaml | kubectl $TEAM create --validate=false -f -
kubectl $TEAM -n team-a get restoreactions                            # Complete

kubectl $TEAM -n team-a exec deploy/writer -- sh -c 'cat /data/marker.txt; sha256sum /data/random.bin'
# team-a data + the sha256 from demo 1
```

## 4. DEMO 3 -- THE LIMITS

```bash
kubectl $TEAM -n team-b get restorepoints                  # Forbidden
kubectl $TEAM -n kasten-io get policies                    # Forbidden
kubectl $TEAM -n kasten-io get profile s3-immutable        # Forbidden
kubectl $TEAM auth can-i create runactions.actions.kio.kasten.io -n kasten-io   # no

# a team policy that selects team-b: accepted by the apiserver, rejected by K10
kubectl $TEAM create --validate=false -f kasten/self-service/08-policy-other-namespace.yaml
kubectl -n team-a get policy steal-team-b -o jsonpath='{.status.validation}'   # Failed
kubectl $TEAM -n team-a delete policy steal-team-b

# admin view: all policies, admin and team
kubectl get policies.config.kio.kasten.io -A
```

## PITFALLS

- A team policy runs once right after it is created (a `scheduled-*` BackupAction), not only on
  its schedule.
- `kubectl create` as a team user needs `--validate=false` (see above).
- The Role in `kasten-io` uses `resourceNames`: `list` with `resourceNames` is not filtered, so
  `kubectl get profiles` (list) is forbidden; `get profile s3` works. Enough for the team policy
  above; whether the dashboard's profile picker needs `list` is not tested.
- Not tested: whether a team policy with `presetRef` validates **without** read access to the
  preset (`k10-team-config`). It is granted here, so the team also sees the standard it gets.
- `nfs4-csi` is the Data Domain share on oidc-test1; keep test data small (see
  [`../monitoring-alerting`](../monitoring-alerting) on NFS I/O pressure).

## DEMO TALKING POINTS

- "Who may restore?" is answered by Kubernetes RBAC and the IdP role -- no second permission
  system in K10.
- Teams are fast (no ticket for a restore), admins keep control of *where* and *how long*
  (Profile, PolicyPreset).
- GitOps for teams without new risk: Flux applies the team's folder with the team's rights.
- K10 itself also refuses a team policy for a foreign namespace -- two layers, RBAC and K10
  validation.

## CLEANUP

```bash
kubectl delete -k kasten/self-service
# the team's RestorePoints go with the namespace; the cluster-scoped RestorePointContents and the
# exported data in S3 stay until K10 retires them -- check with
#   kubectl get restorepointcontents -l k10.kasten.io/appNamespace=team-a
```
