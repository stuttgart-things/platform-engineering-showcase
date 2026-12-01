# K10 EXAMPLE: KUBERNETES RESOURCES ONLY

Backup → export to S3 → restore of a small demo namespace that holds **only Kubernetes
resources** (Deployment, ConfigMap) — no PersistentVolumeClaims, so K10 exports the
application configuration (export type `appConfigOnly`), no volume data. Tested on oidc-test1 on
2026-12-01 (backup + export *Complete*, restore into a new namespace *Complete*).

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-test` (the "application") |
| `02-workload.yaml` | ConfigMap `hello` (marker value) + Deployment `web` (nginx) |
| `03-policy.yaml` | Policy `k10-test-backup`: daily backup, keep 3, export to Profile `s3` |
| `04-runaction.yaml` | Run the policy now (`kubectl create`, generateName) |
| `05-restoreaction.yaml` | Restore a restore point into `k10-test-restore` |
| `kustomization.yaml` | 01–03 (the declarative part) |

Prerequisite: K10 running with Location Profile `s3` in `Success`
(see [../README.md](../README.md)).

## 1. APP + POLICY

```bash
kubectl apply -k .
kubectl get policies.config.kio.kasten.io -n kasten-io k10-test-backup
```

## 2. RUN ONCE

```bash
kubectl create -f 04-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete (~1-2 min)
```

Dashboard: *Policies → k10-test-backup → Run Once* does the same.

Check what landed where:

```bash
kubectl get restorepoints -n k10-test --show-labels               # one local, one exported (exportProfile=s3)
kubectl get storagerepositories -n kasten-io                      # created by K10 on the first export
mc ls --recursive <alias>/k10-oidc-test1/k10/ | head              # objects in MinIO
```

## 3. RESTORE (side by side)

```bash
kubectl create namespace k10-test-restore     # RestoreAction must live in the target namespace
export RESTORE_POINT=$(kubectl get restorepoints -n k10-test \
  -l k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 05-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-test-restore -w   # → Complete

kubectl get deploy,cm -n k10-test-restore
kubectl get cm hello -n k10-test-restore -o jsonpath='{.data.message}'     # k10 backup test 2026-12-01
```

To show a "disaster" instead: `kubectl delete ns k10-test`, then restore with
`targetNamespace: k10-test` (and the action in a re-created `k10-test`).

## CLEANUP

```bash
kubectl delete ns k10-test-restore
kubectl delete -k .                                  # app + policy
# restore points / exported data expire with the policy retention;
# delete them early in the dashboard (Restore Points → Delete) if needed
```
