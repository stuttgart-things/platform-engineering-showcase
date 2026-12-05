# K10 EXAMPLE: GRANULAR RESTORE

Not every incident needs the whole application back. This example restores **single resources**
from a restore point — only a ConfigMap, only a PVC — and the whole namespace after an
accidental `kubectl delete ns`. Everything that is not selected stays as it is.

Tested on oidc-test1 on 2026-12-05 (K10 9.0.12):

| Demo | Incident | Restore | Result |
|---|---|---|---|
| Backup | — | backup + export with volume data to Profile `s3` | `Complete`, `customers.db` sha256 `313899e3…` |
| 1. Only the ConfigMap | config overwritten (`BROKEN -- typo in prod config`); a new file written to the volume **after** the backup | `includeResources` ConfigMap `app-config`, `overwriteExisting` | `Complete` — original config back; pods **not** restarted; the new file in the volume is still there |
| 2. Only the PVC | `customers.db` deleted; an intended config change (`v2`) made after the backup | `includeResources` PVC `data`, `overwriteExisting` | `Complete` — PVC re-created, `writer` scaled down/up by K10, sha256 identical; config `v2` and `web` untouched |
| 3. Namespace deleted | `kubectl delete ns k10-granular-test` (RestorePoints gone too) | RestorePoint from the exported RestorePointContent, full in-place restore | `Complete` — Deployments, Service, ConfigMap, Secret, PVC back; same created-at and sha256 |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-granular-test` |
| `02-workload.yaml` | ConfigMap `app-config` (marker), Secret `app-credentials`, Deployment + Service `web`, PVC `data` (`nfs4-local-csi`) + Deployment `writer` (10 MiB `customers.db` + sha256, written once) |
| `03-policy.yaml` | Policy `k10-granular-test-backup`: daily, export with volume data to Profile `s3` |
| `04-runaction.yaml` | Run the policy now |
| `05-restore-configmap-only.yaml` | Demo 1: restore only ConfigMap `app-config`, in place |
| `06-restore-pvc-only.yaml` | Demo 2: restore only PVC `data` (with its data), in place |
| `07-restorepoint-from-content.yaml` | Demo 3: re-create a RestorePoint from the exported RestorePointContent |
| `08-restore-namespace.yaml` | Demo 3: full in-place restore from that RestorePoint |
| `kustomization.yaml` | 01–03 |

## PREREQUISITES

- K10 with Profile `s3` `Success` (see [`../deployment/`](../deployment)).
- StorageClass `nfs4-local-csi` + VolumeSnapshotClass `csi-nfs-snapclass` (for the PVC data; why not
  `nfs4-csi`: see [`../ransomware-immutable-backups/`](../ransomware-immutable-backups/README.md#storage-why-nfs4-local-csi)).

## HOW THE FILTER WORKS

A RestoreAction takes the same resource matchers as a Policy:

```yaml
spec:
  overwriteExisting: true          # replace the live object with its state in the restore point
  filters:
    includeResources:              # only these -- everything else in the restore point is skipped
      - version: v1
        resource: configmaps       # group omitted = core API
        name: app-config           # omit name = all resources of the type
```

- Matchers: `group` / `version` / `resource` / `name`, or `matchLabels`. Empty fields match anything.
  `excludeResources` is the opposite.
- Without `overwriteExisting: true` an existing object is **not** replaced.
- A PVC in `includeResources` brings back its **volume data**; K10 scales the workloads that mount it
  down and up again. Deployments are not restored by a PVC filter (and vice versa: a Deployment
  filter does not restore its PVC).
- The RestoreAction lives in the namespace it restores into.

## 1. APP + BACKUP

```bash
kubectl apply -k .
kubectl -n k10-granular-test logs deploy/writer          # created-at + sha256 -- remember it

kubectl create -f 04-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete
kubectl get restorepoints -n k10-granular-test           # local + exported restore point
export RESTORE_POINT=$(kubectl get restorepoints -n k10-granular-test \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[0].metadata.name}')
```

## 2. DEMO 1 — ONLY THE CONFIGMAP

```bash
kubectl -n k10-granular-test patch cm app-config --type merge \
  -p '{"data":{"marker":"BROKEN -- typo in prod config"}}'
kubectl -n k10-granular-test exec deploy/writer -- sh -c 'echo "order 4711" > /data/orders-after-backup.txt'

envsubst < 05-restore-configmap-only.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-granular-test -w   # → Complete

kubectl -n k10-granular-test get cm app-config -o jsonpath='{.data.marker}'   # original again
kubectl -n k10-granular-test exec deploy/writer -- ls /data                  # orders-after-backup.txt still there
kubectl -n k10-granular-test get pods                                         # no restarts
```

Pods are not restarted: `web` reads the marker as an env variable, so it picks the restored value up
only with `kubectl -n k10-granular-test rollout restart deploy/web`.

## 3. DEMO 2 — ONLY THE PVC

```bash
kubectl -n k10-granular-test exec deploy/writer -- rm /data/customers.db
kubectl -n k10-granular-test patch cm app-config --type merge \
  -p '{"data":{"marker":"v2 -- intended change after the backup"}}'

envsubst < 06-restore-pvc-only.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-granular-test -w   # → Complete

kubectl -n k10-granular-test rollout status deploy/writer
kubectl -n k10-granular-test exec deploy/writer -- sh -c \
  'ls /data; cat /data/created-at.txt; sha256sum /data/customers.db'          # same sha256
kubectl -n k10-granular-test get cm app-config -o jsonpath='{.data.marker}'   # still v2
```

The whole **volume** goes back to the restore point: files written after the backup
(`orders-after-backup.txt`) are gone. Granular means *per resource*, not per file.

## 4. DEMO 3 — `kubectl delete ns` BY ACCIDENT

```bash
kubectl delete ns k10-granular-test
kubectl get restorepoints -n k10-granular-test          # nothing -- they died with the namespace

kubectl create namespace k10-granular-test
export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-granular-test,k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 07-restorepoint-from-content.yaml | kubectl create -f -
kubectl create -f 08-restore-namespace.yaml
kubectl get restoreactions.actions.kio.kasten.io -n k10-granular-test -w   # → Complete

kubectl -n k10-granular-test get deploy,svc,pvc,cm,secret
kubectl -n k10-granular-test exec deploy/writer -- sh -c \
  'cat /data/created-at.txt; sha256sum /data/customers.db'                    # same as in step 1
```

Dashboard alternative: *Applications → Removed → k10-granular-test → Restore*.

## PITFALLS

| Symptom | Cause | Fix |
|---|---|---|
| `unknown field "restorePointContentName" in …RestoreActionSpec` | The docs list `spec.restorePointContentName` to restore straight from a RestorePointContent; K10 9.0.12 does not accept it | Re-create a RestorePoint from the content first (`07`) |
| Restored config not active in the app | Restore does not restart pods; env variables are read at start | `kubectl rollout restart` (or mount the ConfigMap as a file) |
| Files written after the backup are lost on a PVC restore | The PVC is restored as a whole | For single files: restore side by side into another namespace and copy (see [`../kubernetes-resources-with-pvc-data/`](../kubernetes-resources-with-pvc-data)) |

## DEMO TALKING POINTS

- **Smallest possible blast radius:** bring back exactly what broke — a ConfigMap without touching the
  data, the data without touching an intended config change.
- **Undo `kubectl delete ns`:** the export lives outside the namespace and comes back in place, data
  included.
- **Same API as the policies:** the matchers that select what is backed up also select what is
  restored — usable from GitOps, scripts or the dashboard.

## CLEANUP

```bash
kubectl delete -k .        # app, PVC, policy
```
