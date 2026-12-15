# K10 EXAMPLE: CROSS-CLUSTER MIGRATION (oidc-test1 → apps-dev)

Move a namespace **with PVC data** from one cluster to another: the source cluster backs up and
exports to a shared bucket, the target cluster imports the restore points and restores them, with
the **StorageClass rewritten** by a TransformSet. Different distribution, different GitOps tool:

| | Source | Target |
|---|---|---|
| Cluster | oidc-test1 (RKE2, single node, Flux) | apps-dev (k3s, 3 nodes, Argo CD from platform-sthings) |
| StorageClass of the PVC | `nfs4-csi` | `nfs-csi` (TransformSet) |
| Location Profile | `migration` → MinIO bucket `k10-migration` | `migration` → same bucket |

Tested 2026-12-14 (Issue #97 scenario 3):

| Step | Result |
|---|---|
| Export (oidc-test1, `run-k10-migration-test-export-…`) | `Complete` in ~1 min — CSI snapshot, export mode `Filesystem` to Profile `migration` |
| Import (apps-dev, `run-k10-migration-test-import-…`) | `Complete` — restore point imported with the source policy's `receiveString` |
| Restore (apps-dev, triggered by the import policy) | `Complete` in ~35 s — PVC `data` on **`nfs-csi`**, sha256 identical, original `created-at` timestamp |

| File | Cluster | What |
|---|---|---|
| `01-namespace.yaml` | source | Namespace `k10-migration-test` |
| `02-workload.yaml` | source | PVC `data` (1Gi, `nfs4-csi`) + Deployment `writer`: 10 MiB random data + sha256 **once**, plus `.kopiaignore` (see below); `readinessProbe: sha256sum -c` for the nightly restore test ([../restore-test-nightly](../restore-test-nightly)) |
| `03-policy.yaml` | source | Policy `k10-migration-test-export`: daily backup, keep 3, export **with data** to Profile `migration` |
| `04-runaction-export.yaml` | source | Run the export policy now |
| `05-transformset.yaml` | target | TransformSet `storageclass-nfs4-to-nfs-csi`: `/spec/storageClassName` of every PVC → `nfs-csi` |
| `06-importpolicy.yaml` | target | Policy `k10-migration-test-import`: import from Profile `migration` + restore with the TransformSet (`envsubst`, needs `RECEIVE_STRING`); daily at **03:00**, after the source's export |
| `07-runaction-import.yaml` | target | Run the import policy now |
| `kustomization.yaml` | source | 01–03 |

## PREREQUISITES

| | Source oidc-test1 | Target apps-dev |
|---|---|---|
| K10 | Flux, [../deployment](../deployment) | Argo CD Applications `k10-apps-dev*` on platform-sthings (`stuttgart-things` `clusters/labul/vsphere/platform-sthings/argocd/k10-apps-dev.yaml`) |
| Profile `migration` | Flux Kustomization `k10-location-profile-migration` (catalog `infra/k10/location-profile`) + SOPS secret `k10-migration-secret` | in the K10 Application (Helm values) + ESO secret `k10-migration-s3` |
| VolumeSnapshotClass | `csi-nfs-snapclass` (flux `infra/nfs-csi/snapshot-class`) | `csi-nfs-snapclass` (`clusters/labul/vsphere/apps-dev/k10`) |

Both profiles point to the **same bucket with the same keys**: the export writes there, the import
reads from there.

```bash
kubectl --context oidc-test1 -n kasten-io get profiles.config.kio.kasten.io migration -o jsonpath='{.status.validation}'   # Success
kubectl --context apps-dev   -n kasten-io get profiles.config.kio.kasten.io migration -o jsonpath='{.status.validation}'   # Success
```

### NFS on the target -- three things that had to be fixed first

apps-dev's `nfs-csi` class had never provisioned a volume. The restore found three problems in a row,
all with the LabUL NFS server `10.31.101.26:/data/col1/sthings`:

| Symptom (restore PVC / Kopia) | Cause | Fix |
|---|---|---|
| `mount.nfs: Protocol not supported` | the server speaks **NFSv3 only**, the Argo CD AppSet mounts with `nfsvers=4.1` by default | cluster annotation `storage-platform.stuttgart-things.com/nfs-version: '3'` (ClusterStack XR + Backstage LabUL profile), StorageClass recreated (mountOptions are immutable) |
| `rpc.statd is not running but is required for remote locking` | NFSv3 locking needs `rpc-statd`; the k3s nodes had no `nfs-common` (oidc-test1 has it) | `nfs-common` installed, `rpc-statd` enabled on all apps-dev nodes (playbook `sthings.baseos.nfs_client`) |
| `chtimes /mnt/vol_data/kanister-pvc/.snapshot: read-only file system` | the server shows a read-only `.snapshot` directory in **every** directory; Kopia exports it and cannot set its mtime on restore -- all files are back, the restore is still `Failed` | `.kopiaignore` with `.snapshot` in the volume root (the writer creates it), so the export leaves it out |

**Found later (scenario 4, 2026-12-15):** apps-dev's `nfs-csi` class had a fixed `subDir: apps-dev`, so
**every** `nfs-csi` PVC of the cluster shared one directory -- the restored PVC here included. A
new PVC in another namespace showed this test's data. Fixed in the catalog (stuttgart-things/argocd#971:
`subDir: <cluster>/${pv.metadata.name}`, one directory per PV); the checksum result above is
unaffected, the volume just did not have a directory of its own.

**Also found in scenario 4:** this restore created a `nfs4-csi` StorageClass on apps-dev -- K10 restores
the StorageClass of a PVC along with it (labels of oidc-test1's Flux HelmRelease still on it). Exclude
`storageclasses` from restores into another cluster, or delete the copy afterwards.

The `.snapshot` one hits **every** K10 export of an NFS volume on this server, not only migrations:
put a `.kopiaignore` into the volume (or have the app do it) before the first export.

## 1. SOURCE: APP + EXPORT POLICY (oidc-test1)

```bash
kubectl config use-context oidc-test1
kubectl apply -k .
kubectl -n k10-migration-test rollout status deploy/writer
kubectl -n k10-migration-test logs deploy/writer
# 2026-12-13T20:11:51Z
# k10 cross-cluster migration test
# 48fc8d64…a6cb9e  /data/random.bin      <- remember this checksum
```

On creation K10 adds a migration token to the policy. The **receiveString** is what the target needs
to import -- it decrypts the exported data, so it never goes into git:

```bash
export RECEIVE_STRING=$(kubectl -n kasten-io get policies.config.kio.kasten.io \
  k10-migration-test-export -o jsonpath='{.spec.actions[1].exportParameters.receiveString}')
```

## 2. SOURCE: RUN THE EXPORT

```bash
kubectl create -f 04-runaction-export.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w                 # → Complete
kubectl get exportactions.actions.kio.kasten.io -n k10-migration-test        # EXPORT MODE Filesystem
```

## 3. TARGET: TRANSFORMSET + IMPORT POLICY (apps-dev)

```bash
kubectl config use-context apps-dev
kubectl apply -f 05-transformset.yaml
envsubst < 06-importpolicy.yaml | kubectl apply -f -
kubectl -n kasten-io get policies.config.kio.kasten.io k10-migration-test-import \
  -o jsonpath='{.status.validation}'                                         # Success
```

## 4. TARGET: IMPORT + RESTORE

```bash
kubectl create -f 07-runaction-import.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w                 # → Complete
kubectl get restoreactions.actions.kio.kasten.io -n k10-migration-test -w    # → Complete

kubectl -n k10-migration-test get pvc data                                   # STORAGECLASS nfs-csi
kubectl -n k10-migration-test rollout status deploy/writer
kubectl -n k10-migration-test exec deploy/writer -- sh -c \
  'cat /data/created-at.txt; sha256sum /data/random.bin; cat /data/random.sha256'
```

Same checksum **and** the source's `created-at` timestamp: the writer only creates data on an
empty volume, so the content came from oidc-test1 through the bucket.

An import only imports restore points it has not seen yet. Running it again without a new export
completes **without** a restore -- run the export first.

## DEMO TALKING POINTS

- **Portable**: RKE2 → k3s, Flux → Argo CD, `nfs4-csi` → `nfs-csi`. The only coupling is the
  bucket and the receiveString.
- **TransformSet** = the place for everything that differs between clusters (StorageClass,
  ingress hosts, image registry, replicas). It is a reusable object, referenced by policies and
  selectable in the dashboard.
- **Same flow for DR**: the import policy can run on a schedule, so the target always holds a
  current copy that is restored on demand (or right after each import, as here).
- **Storage is the real work**: K10 did its part on the first try; the target's StorageClass
  had never been used. Test restores on the target, not only backups on the source.

## CLEANUP

```bash
# target
kubectl --context apps-dev delete ns k10-migration-test
kubectl --context apps-dev -n kasten-io delete policies.config.kio.kasten.io k10-migration-test-import
kubectl --context apps-dev -n kasten-io delete transformsets.config.kio.kasten.io storageclass-nfs4-to-nfs-csi
# source
kubectl --context oidc-test1 delete -k .
```
