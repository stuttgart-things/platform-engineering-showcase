# K10 EXAMPLE: APPLICATION-CONSISTENT POSTGRESQL BACKUP (KANISTER BLUEPRINT)

A **logical** PostgreSQL backup with a Kanister Blueprint instead of a crash-consistent volume
snapshot: K10 runs `pg_dumpall` against the running database and streams the dump to S3; a
restore streams it back into `psql`. This is the K10 version of the Velero example in
[stuttgart-things/docs `velero.md`](https://github.com/stuttgart-things/docs/blob/main/velero.md)
(Issue #97, scenario 2).

Tested on oidc-test1 on 2026-12-10 (K10 9.0.12, PostgreSQL 17.12):

| Step | Result |
|---|---|
| Backup | `Complete` (~25 s) — Kanister artifact `pgBackup`, type `KandoKopiaSnapshot`, 5.8 kB dump in Profile `s3`; **no** VolumeSnapshot of the PVC |
| Export | `Complete` — export type `appConfigOnly` (the dump is already in S3) |
| Demo 1: `DROP TABLE phonebook` → in-place restore | `Complete` — table back with all 3 rows |
| Demo 2: `kubectl delete ns k10-pg-test` → restore from the **exported** restore point | `Complete` — StatefulSet, Service, Secret back; **new, empty** PVC (`initdb` ran), data back through the Blueprint's `psql` |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-pg-test` |
| `02-postgres.yaml` | Service + StatefulSet `pg-demo` (`postgres:17-bookworm`, PVC on `nfs4-csi`), annotated `kanister.kasten.io/blueprint: postgres-logical-bp` |
| `03-blueprint.yaml` | Blueprint `postgres-logical-bp` (in `kasten-io`): `backup` = `pg_dumpall` → `kando location push`, `restore` = `kando location pull` → `psql`, `delete` = `kando location delete` |
| `04-policy.yaml` | Policy `k10-pg-test-backup`: daily, keep 3, **`backupParameters.profile: s3`** (where the Blueprint writes), export to Profile `s3` |
| `05-runaction.yaml` | Run the policy now |
| `06-restoreaction.yaml` | In-place restore of a restore point into `k10-pg-test` |
| `07-restorepoint-from-content.yaml` | After `kubectl delete ns`: re-create a RestorePoint from the exported RestorePointContent |
| `kustomization.yaml` | 01–04 |

## VELERO → KASTEN

| Velero (`velero.md`) | K10 (this example) |
|---|---|
| Pod annotation `pre.hook.backup.velero.io/command`: `pg_dump` into an emptyDir `/scratch` | Blueprint action `backup`: `pg_dumpall` in a Kanister pod (`MultiContainerRun`) |
| Restic/file-system backup of the emptyDir | none — the dump is streamed through a FIFO straight into `kando location push` → Location Profile (Kopia, deduplicated + encrypted) |
| `post.hook.restore.velero.io/command`: `sleep 1m && pg_restore` | Blueprint action `restore`: waits for `pg_isready`, then `kando location pull` → `psql` |
| — (expired backups stack up, see `velero.md`) | Blueprint action `delete`: the dump is removed when K10 retires the restore point |
| Hook commands in the app's Helm values | Blueprint is a separate, reusable resource in `kasten-io`; the app only carries one annotation |
| Bitnami chart | official `postgres:17-bookworm` image (Bitnami stopped publishing its free images in 2025) |

## WHY LOGICAL?

A CSI snapshot of a running database is **crash-consistent**: like pulling the plug. PostgreSQL
usually recovers from that (WAL replay), but it is not guaranteed for every database, and the
snapshot is tied to the storage. A **logical dump** is consistent by definition (one transaction),
storage-independent (restore onto any StorageClass, any cluster, a newer PostgreSQL major) and
small. Trade-off: restore time grows with the database size, and point-in-time recovery needs
WAL archiving (CNPG/barman), not a dump.

Note: with the Blueprint in place, K10 did **not** snapshot the StatefulSet's PVC — the Blueprint
*replaces* the volume backup for this workload. After a restore the PVC is new and empty, and the
data comes back only through `psql`.

## PREREQUISITES

The K10 setup ([../README.md](../README.md)) with Location Profile `s3`, and the StorageClass
`nfs4-csi` (see [../kubernetes-resources-with-pvc-data](../kubernetes-resources-with-pvc-data)).
No extra K10 configuration: the Kanister controller ships with K10, and the Blueprint uses the
`kanister-tools` image K10 passes in (`.Options.kanisterImage`) plus the official `postgres` image.

**oidc-test1 specific — AppArmor:** the node's default containerd AppArmor profile denies signals
between the postgres processes (`dmesg`: `apparmor="DENIED" operation="signal"
profile="cri-containerd.apparmor.d"`); PostgreSQL then hangs "in recovery mode" after its first
restart. `02-postgres.yaml` therefore sets `appArmorProfile: Unconfined`. Drop it on nodes without
this issue.

## 1. APP + BLUEPRINT + POLICY

```bash
kubectl apply -f 01-namespace.yaml
kubectl -n k10-pg-test create secret generic pg-demo \
  --from-literal=postgres-password="$(openssl rand -hex 16)"
kubectl apply -k .
kubectl -n k10-pg-test rollout status sts/pg-demo
```

Test data (as in `velero.md`):

```bash
kubectl -n k10-pg-test exec pg-demo-0 -- psql -U postgres \
  -c "CREATE TABLE phonebook(phone VARCHAR(32), firstname VARCHAR(32), lastname VARCHAR(32), address VARCHAR(64));" \
  -c "INSERT INTO phonebook VALUES ('+1 123 456 7890','John','Doe','North America'), ('+49 711 123456','Erika','Mustermann','Stuttgart'), ('+33 1 2345 6789','Jean','Dupont','Paris');" \
  -c "SELECT * FROM phonebook ORDER BY lastname;"
```

## 2. RUN ONCE

```bash
kubectl create -f 05-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w          # → Complete

kubectl get restorepoints -n k10-pg-test
kubectl get volumesnapshots -n k10-pg-test                             # nothing -- the Blueprint replaces the snapshot

# the Kanister artifact of the restore point (kopia snapshot of backup.sql in Profile s3)
RP=$(kubectl get restorepoints -n k10-pg-test -l '!k10.kasten.io/exportProfile' -o jsonpath='{.items[0].metadata.name}')
kubectl get --raw "/apis/apps.kio.kasten.io/v1alpha1/namespaces/k10-pg-test/restorepoints/$RP/details" \
  | jq '.status.restorePointDetails.artifacts[] | select(.meta.kanister) | .meta.kanister | {name, type: .meta.type, values}'
```

## 3. DEMO 1 — `DROP TABLE` → IN-PLACE RESTORE

```bash
kubectl -n k10-pg-test exec pg-demo-0 -- psql -U postgres -c "DROP TABLE phonebook;"

export RESTORE_POINT=$(kubectl get restorepoints -n k10-pg-test -l '!k10.kasten.io/exportProfile' \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 06-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-pg-test -w     # → Complete

kubectl -n k10-pg-test exec pg-demo-0 -- psql -U postgres -c "SELECT * FROM phonebook ORDER BY lastname;"
```

The dump is `pg_dumpall --clean --if-exists`: it drops and re-creates the objects, so the restore
also works when the table still exists (rows changed instead of dropped).

## 4. DEMO 2 — `kubectl delete ns` → RESTORE FROM S3

```bash
kubectl delete ns k10-pg-test
kubectl create namespace k10-pg-test
export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-pg-test,k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 07-restorepoint-from-content.yaml | kubectl create -f -
export RESTORE_POINT=before-delete
envsubst < 06-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-pg-test -w     # → Complete

kubectl -n k10-pg-test logs pg-demo-0 | head -2                         # initdb ran: the PVC was empty
kubectl -n k10-pg-test exec pg-demo-0 -- psql -U postgres -c "SELECT * FROM phonebook ORDER BY lastname;"
```

## DEMO TALKING POINTS

- **Application-consistent** instead of crash-consistent: the database itself produces the backup.
- **Same tool, same policy, same dashboard** as for every other app — the Blueprint is an add-on
  per workload type, not a separate backup product.
- **Storage-independent**: no CSI snapshot needed; the dump restores onto any StorageClass or cluster.
- **Lifecycle included**: K10 deletes the dump from S3 when the restore point expires (Blueprint
  `delete` action) — no stacking expired backups as with the Velero schedule in `velero.md`.

## OPTIONAL / NOT YET TESTED

- **Blueprint hooks + CSI snapshot:** instead of replacing the volume backup, use Blueprint hooks
  around K10's own snapshot (e.g. `CHECKPOINT` before the snapshot), so the volume is snapshotted
  application-consistently and restores are fast for big databases.
- **CNPG** (flux catalog): operator-managed PostgreSQL with its own WAL archiving — K10 then
  backs up the manifests, CNPG the data (or a CNPG-aware Blueprint).

## CLEANUP

```bash
kubectl delete ns k10-pg-test
kubectl delete -f 04-policy.yaml -f 03-blueprint.yaml
```
