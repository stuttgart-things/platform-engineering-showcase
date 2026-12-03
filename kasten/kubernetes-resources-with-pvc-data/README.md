# K10 EXAMPLE: KUBERNETES RESOURCES WITH PVC DATA

Backup → export to S3 → restore of a namespace with a **PersistentVolumeClaim holding real
data**. K10 takes a CSI snapshot of the volume, exports the snapshot content to S3 (Kopia,
deduplicated + encrypted) and restores it into a new PVC. Tested on oidc-test1 (first run 2026-12-01 on `nfs3-csi` was invalid -- shared directory, see below; re-tested on `nfs4-csi` 2026-12-03):

| Step | Result |
|---|---|
| Backup | `Complete` — VolumeSnapshot via class `csi-nfs-snapclass` |
| Export | `Complete` — export mode `Filesystem`, export type `portableAppData`, new `kopia-volumedata-repository-…` in the bucket |
| Restore (from the **exported** restore point) | `Complete` — new PVC on its **own** PV in `k10-pvc-test-restore`, sha256 identical, original timestamp |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-pvc-test` |
| `02-workload.yaml` | PVC `data` (1Gi, `nfs4-csi`) + Deployment `writer` that writes 10 MiB random data + sha256 **once** |
| `03-policy.yaml` | Policy `k10-pvc-test-backup`: daily backup (CSI snapshot), keep 3, export **with data** to Profile `s3` |
| `04-runaction.yaml` | Run the policy now |
| `05-restoreaction.yaml` | Restore the exported restore point into `k10-pvc-test-restore` |
| `kustomization.yaml` | 01–03 |

## PREREQUISITES

On top of the K10 setup ([../README.md](../README.md)), the cluster needs a CSI driver with
snapshot support. On oidc-test1 that is **NFS CSI** from the flux catalog:

| Kustomization | Path | Creates |
|---|---|---|
| `nfs-csi` | `infra/nfs-csi` (`NFS_CSI_ENABLE_CRDS: "true"`) | CSI driver, StorageClasses `nfs3-csi`/`nfs4-csi`, snapshot CRDs + snapshot-controller |
| `nfs-csi-snapshot-class` | `infra/nfs-csi/snapshot-class` (`dependsOn: nfs-csi`) | VolumeSnapshotClass `csi-nfs-snapclass` with `k10.kasten.io/is-snapshot-class: "true"` |

```bash
kubectl get sc nfs4-csi
kubectl get volumesnapshotclass csi-nfs-snapclass -o jsonpath='{.metadata.annotations}'
```

Use **`nfs4-csi`**, not `nfs3-csi`: the catalog gives `nfs3-csi` a fixed `subDir` (the cluster
name), so every `nfs3-csi` PVC of a cluster shares **one** directory -- a restore would land in the
source's own directory. `nfs4-csi` creates one directory per PV.

Any snapshot-capable CSI works the same way (Longhorn, Ceph RBD, vSphere CSI, cloud disks):
StorageClass for the PVC + VolumeSnapshotClass for the same driver, annotated for K10.

## 1. APP + POLICY

```bash
kubectl apply -k .
kubectl -n k10-pvc-test rollout status deploy/writer
kubectl -n k10-pvc-test logs deploy/writer
# 2026-12-03T08:20:34Z
# k10 pvc backup test
# c00cb9d4…d116ff6  /data/random.bin      <- remember this checksum
```

## 2. RUN ONCE

```bash
kubectl create -f 04-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete (~1 min)

kubectl get volumesnapshots -n k10-pvc-test                         # CSI snapshot, READYTOUSE true
kubectl get exportactions.actions.kio.kasten.io -n k10-pvc-test     # EXPORT MODE Filesystem
kubectl get restorepoints -n k10-pvc-test -l k10.kasten.io/exportType=portableAppData
kubectl get storagerepositories -n kasten-io                        # kopia-volumedata-repository-…
```

## 3. RESTORE FROM S3 (side by side)

```bash
kubectl create namespace k10-pvc-test-restore
export RESTORE_POINT=$(kubectl get restorepoints -n k10-pvc-test \
  -l k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 05-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-pvc-test-restore -w   # → Complete

kubectl -n k10-pvc-test-restore rollout status deploy/writer
kubectl -n k10-pvc-test-restore exec deploy/writer -- sh -c \
  'cat /data/created-at.txt; sha256sum /data/random.bin; cat /data/random.sha256'
```

Same checksum **and** the original `created-at` timestamp: the writer only creates data on an
empty volume, so this proves the content came back from the backup.

## DEMO TALKING POINTS

- **Crash-consistent snapshot** via the standard CSI API — no agent in the app, no K10-specific
  storage plugin.
- **Export = 3-2-1**: the local snapshot lives on the same storage as the app; the export copies
  it to a different system (S3), deduplicated and encrypted by Kopia.
- **Restore anywhere**: the exported restore point does not need the original snapshot — the
  same flow restores into another cluster that imports the policy's migration token.

## CLEANUP

```bash
kubectl delete ns k10-pvc-test-restore
kubectl delete -k .        # app, PVC, policy
```
