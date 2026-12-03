# K10 EXAMPLE: RANSOMWARE PROTECTION WITH IMMUTABLE BACKUPS

An "attacker" encrypts the app's data and configuration and deletes the whole namespace —
including every RestorePoint and the volume. The app comes back from an export that sits in an **object-locked (WORM)
S3 bucket**: nobody can delete or overwrite it before its retention expires — not K10, not a
MinIO admin, not someone holding the bucket keys.

Tested on oidc-test1 on 2026-12-03 (with volume data on `nfs4-local-csi`):

| Step | Result |
|---|---|
| Backup + export **with volume data** to Profile `s3-immutable` | `Complete`, export mode `Filesystem` |
| Attack: `customers.db` replaced by `customers.db.locked` + `README-RANSOM.txt`, ConfigMap overwritten (`ENCRYPTED -- pay 10 BTC`), `kubectl delete ns` | namespace, RestorePoints, PVC and its NFS directory gone |
| RestorePoint re-created from the surviving RestorePointContent | ok |
| In-place restore | `Complete` — Deployments, Service, ConfigMap (original value), Secret, PVC back; `customers.db` with the original sha256 and `created-at`, no ransom files |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-ransomware-test` |
| `02-workload.yaml` | ConfigMap `app-config` (marker), Secret `app-credentials`, Deployment + Service `web`, PVC `data` (`nfs4-local-csi`) + Deployment `writer` (10 MiB `customers.db` + sha256, written once) |
| `03-policy.yaml` | Policy `k10-ransomware-test-backup`: daily, export to the **immutable** Profile `s3-immutable` |
| `04-runaction.yaml` | Run the policy now |
| `05-restorepoint-from-content.yaml` | Re-create a RestorePoint from the exported RestorePointContent after the namespace is gone |
| `06-restoreaction.yaml` | In-place restore from that RestorePoint |
| `07-lock-demo-pod.yaml` | "Attacker" pod: deletes all object versions with the bucket keys -> WORM error |
| `kustomization.yaml` | 01–03 |

## THE IMMUTABLE TARGET

| Layer | What | Where |
|---|---|---|
| Bucket | `k10-oidc-test1-immutable`, created **with S3 object lock** (only possible at creation; versioning comes with it) | `MinioBucket` XR, `spec.objectLock.enabled: true` (crossplane-configurations `minio` ≥ v0.2.1) on machinery-labul |
| Credentials | `kasten-io/k10-s3-immutable-secret` (SOPS) | cluster repo `oidc-test1-k10/` |
| Profile | `s3-immutable` with `protectionPeriod: 24h` | flux `infra/k10/location-profile` + `components/immutable` (v1.268.0), own Kustomization `k10-location-profile-immutable` |

K10 validates object lock and versioning when the Profile is created — `Success` means the bucket
really is locked:

```bash
kubectl get profiles.config.kio.kasten.io -n kasten-io s3-immutable    # STATUS Success
```

K10 sets an S3 *retain-until* on every object it writes: `protectionPeriod` plus a safety buffer of
up to 20 days — so on this lab bucket objects stay locked for **~21 days**. Keep the period short
on lab buckets; nothing can free the space earlier.

## 1. APP + POLICY + BACKUP

```bash
kubectl apply -k .
kubectl -n k10-ransomware-test get cm app-config -o jsonpath='{.data.marker}'   # original config
kubectl -n k10-ransomware-test logs deploy/writer                               # created-at + sha256 -- remember it

kubectl create -f 04-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w                    # → Complete
kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-ransomware-test,k10.kasten.io/exportProfile=s3-immutable
```

## 2. THE ATTACK

```bash
kubectl -n k10-ransomware-test exec deploy/writer -- sh -c \
  'head -c 10485760 /dev/urandom > /data/customers.db.locked && rm /data/customers.db &&
   echo "pay 10 BTC" > /data/README-RANSOM.txt && ls /data'
kubectl -n k10-ransomware-test patch cm app-config --type merge \
  -p '{"data":{"marker":"ENCRYPTED -- pay 10 BTC"}}'
kubectl delete ns k10-ransomware-test
kubectl get restorepoints -n k10-ransomware-test       # nothing left
```

**Show the lock** (demo step): a pod with the bucket's own keys — the "stolen credentials" — tries
to delete every object version. The keys stay in the cluster (`secretKeyRef`).

```bash
kubectl apply -f 07-lock-demo-pod.yaml
kubectl -n kasten-io wait pod/lock-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s
kubectl -n kasten-io logs lock-demo
kubectl -n kasten-io delete pod lock-demo
```

What happens (tested 2026-12-03):

```text
== objects + lock
[    NO RETENTION    ]  lab/k10-oidc-test1-immutable/k10/<cluster>/migration/k10-ransomware-test-backup/kopia/_log_…
== attacker: delete all versions
Removed `lab/…/migration/repo/<uuid>/s37d7bbce…` (versionId=…).
mc: <ERROR> Failed to remove `lab` recursively. Object, '…/kopia/kopia.blobcfg (Version ID=…)' is WORM protected and cannot be overwritten
== still there:
117
```

- Kopia's **logs (`_log_*`) and session markers (`s…`) carry no retention** — Kopia removes them
  itself — so the attacker can delete those. They are not needed for a restore.
- Everything that holds data (packs, indexes, `kopia.repository`, `kopia.blobcfg`) is **WORM
  protected**; the delete fails on it.
- After this attack the restore below still came back `Complete` with the original sha256.

(`mc` locally works the same way: `mc alias set lab <endpoint> <access-key> <secret-key>`, then the
three commands from the pod.)

## 3. RECOVERY

The RestorePoints died with the namespace; the cluster-scoped **RestorePointContent** of the export
did not — and its data is locked in S3.

```bash
kubectl create namespace k10-ransomware-test
export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-ransomware-test,k10.kasten.io/exportProfile=s3-immutable \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 05-restorepoint-from-content.yaml | kubectl create -f -
kubectl create -f 06-restoreaction.yaml
kubectl get restoreactions.actions.kio.kasten.io -n k10-ransomware-test -w   # → Complete

kubectl -n k10-ransomware-test get deploy,svc,pvc,cm,secret
kubectl -n k10-ransomware-test get cm app-config -o jsonpath='{.data.marker}'   # original config again
kubectl -n k10-ransomware-test rollout status deploy/writer
kubectl -n k10-ransomware-test exec deploy/writer -- sh -c \
  'ls -A /data; cat /data/created-at.txt; sha256sum /data/customers.db'          # same sha256, no ransom files
```

Dashboard alternative: *Applications → Removed → k10-ransomware-test → Restore*.

## STORAGE: WHY `nfs4-local-csi`

The PVC uses `nfs4-local-csi`, a StorageClass on a plain Linux NFS export on the oidc-test1 VM
itself (ansible `sthings.baseos.nfs_server`, collection `sthings-baseos` ≥ 26.1203.1599; cluster
file `nfs-local-storageclass.yaml`). Same CSI driver as `nfs4-csi`, so the VolumeSnapshotClass
`csi-nfs-snapclass` covers it.

Not `nfs4-csi`: the lab Data Domain share behind it exposes a read-only `.snapshot` directory in
every volume. K10 backs it up, and restoring volume data then fails
(`chtimes .snapshot: read-only file system`). Any snapshot-capable storage without such a
directory works (block CSI, Longhorn, Ceph, a separate NFS export).

## DEMO TALKING POINTS

- **Backups are the attacker's first target.** Here they are WORM at the storage layer, enforced by
  S3 object lock — K10's own credentials cannot delete them early.
- **Data and config, not just YAML:** the volume comes back bit-identical (sha256) from the locked
  export, after the namespace and the PV were deleted.
- **Deleting the namespace deletes the RestorePoints, not the backup.** The export lives on in S3
  and in the cluster-scoped RestorePointContent.
- **GitOps all the way:** bucket (Crossplane XR), keys (SOPS), Profile (Flux component) are all in
  git — a second immutable target for another cluster is a copy of three files.

## CLEANUP

```bash
kubectl delete -k .        # app, PVC, policy
```

The exported objects stay in the bucket until their retain-until (~21 days) — by design.
