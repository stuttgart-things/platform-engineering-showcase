# K10 EXAMPLE: RANSOMWARE PROTECTION WITH IMMUTABLE BACKUPS

An "attacker" encrypts the app configuration and deletes the whole namespace — including every
RestorePoint in it. The app comes back from an export that sits in an **object-locked (WORM)
S3 bucket**: nobody can delete or overwrite it before its retention expires — not K10, not a
MinIO admin, not someone holding the bucket keys.

Tested on oidc-test1 on 2026-12-03:

| Step | Result |
|---|---|
| Backup + export to Profile `s3-immutable` | `Complete` |
| Attack: ConfigMap overwritten (`ENCRYPTED -- pay 10 BTC`), `kubectl delete ns` | namespace and RestorePoints gone |
| RestorePoint re-created from the surviving RestorePointContent | ok |
| In-place restore | `Complete` — Deployment, Service, ConfigMap (original value), Secret back |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-ransomware-test` |
| `02-workload.yaml` | ConfigMap `app-config` (marker), Secret `app-credentials`, Deployment + Service `web` |
| `03-policy.yaml` | Policy `k10-ransomware-test-backup`: daily, export to the **immutable** Profile `s3-immutable` |
| `04-runaction.yaml` | Run the policy now |
| `05-restorepoint-from-content.yaml` | Re-create a RestorePoint from the exported RestorePointContent after the namespace is gone |
| `06-restoreaction.yaml` | In-place restore from that RestorePoint |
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

kubectl create -f 04-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w                    # → Complete
kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-ransomware-test,k10.kasten.io/exportProfile=s3-immutable
```

## 2. THE ATTACK

```bash
kubectl -n k10-ransomware-test patch cm app-config --type merge \
  -p '{"data":{"marker":"ENCRYPTED -- pay 10 BTC"}}'
kubectl delete ns k10-ransomware-test
kubectl get restorepoints -n k10-ransomware-test       # nothing left
```

**Show the lock** (demo step, run with the bucket's own keys — the "stolen credentials"): deleting
the backup objects in S3 fails.

```bash
mc alias set lab https://artifacts.platform.sthings-vsphere.labul.sva.de <access-key> <secret-key>
mc retention info --recursive lab/k10-oidc-test1-immutable/ | head    # COMPLIANCE/GOVERNANCE + retain-until
mc rm --recursive --force --versions lab/k10-oidc-test1-immutable/    # → fails: object versions are WORM protected
```

(The keys: `kubectl get secret -n kasten-io k10-s3-immutable-secret`. This step was not run in the
automated test — run it once before the demo.)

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

kubectl -n k10-ransomware-test get deploy,svc,cm,secret
kubectl -n k10-ransomware-test get cm app-config -o jsonpath='{.data.marker}'   # original config again
```

Dashboard alternative: *Applications → Removed → k10-ransomware-test → Restore*.

## WHY NO PVC IN THIS EXAMPLE

The lab NFS share (Data Domain) exposes a read-only `.snapshot` directory inside every volume.
K10 backs it up, and a restore of volume data from the immutable export fails on it
(`chtimes .snapshot: read-only file system`). Volume data in general works — see
[`../kubernetes-resources-with-pvc-data/`](../kubernetes-resources-with-pvc-data) — and immutability
works the same way for volume data; only this share is in the way. With a storage that has no
`.snapshot` (separate NFS export, block CSI), add the PVC from the PVC example and
`exportData: true` already exports it.

## DEMO TALKING POINTS

- **Backups are the attacker's first target.** Here they are WORM at the storage layer, enforced by
  S3 object lock — K10's own credentials cannot delete them early.
- **Deleting the namespace deletes the RestorePoints, not the backup.** The export lives on in S3
  and in the cluster-scoped RestorePointContent.
- **GitOps all the way:** bucket (Crossplane XR), keys (SOPS), Profile (Flux component) are all in
  git — a second immutable target for another cluster is a copy of three files.

## CLEANUP

```bash
kubectl delete -k .        # app + policy
```

The exported objects stay in the bucket until their retain-until (~21 days) — by design.
