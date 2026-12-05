# K10 EXAMPLE: DISASTER RECOVERY OF K10 ITSELF

The third standard question: *what if Kasten itself is gone?* K10 keeps its catalog — policies,
profiles, restore points, actions — in the `kasten-io` namespace. Here that namespace is deleted.
GitOps re-installs K10, and **K10 Disaster Recovery (KDR)** brings back its own configuration and
the knowledge of every backup from an encrypted DR backup in the **immutable** S3 bucket.

Tested on oidc-test1 on 2026-12-04/05 (K10 9.0.12):

| Step | Result |
|---|---|
| App backup + export with volume data to Profile `s3` | `Complete`, `customers.db` sha256 `e5881665…`, created-at `2026-12-04T16:54:00Z` |
| KDR policy (Quick DR, *no catalog snapshot*) to Profile `s3-immutable` | `Complete`, KDR restore point `kasten-io-scheduled-cbtmd` |
| Disaster: Flux suspended, K10 Helm releases uninstalled, `kubectl delete ns kasten-io` | namespace, catalog, policies, restore points gone; app keeps running |
| Flux re-installs K10 | 17 pods `Running`, Profiles `s3` + `s3-immutable` `Success`, ZITADEL login, **empty catalog** |
| `KastenDRReview` | 1 KDR restore point found (`2026-12-04T16:57:20Z`) |
| `KastenDRRestore` | `success` in ~45 s — both policies and the pre-disaster RestorePointContent back |
| Side-by-side restore from the pre-disaster restore point | `Complete` — original config, same created-at, **identical sha256** |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-dr-test` |
| `02-workload.yaml` | ConfigMap `app-config` (marker), PVC `data` (`nfs4-local-csi`), Deployment `writer` (10 MiB `customers.db` + sha256, written once) |
| `03-policy.yaml` | App policy `k10-dr-test-backup`: daily, export with volume data to Profile `s3` |
| `04-dr-secret.example.yaml` | Shape of the KDR passphrase secret `kasten-io/k10-dr-secret` |
| `05-dr-policy.yaml` | KDR policy `k10-disaster-recovery-policy`: hourly, Quick DR without catalog snapshot, to `s3-immutable` |
| `06-runaction-app.yaml` | Run the app policy now |
| `07-runaction-dr.yaml` | Run the KDR policy now |
| `08-kdrreview.yaml` | Optional: list the KDR restore points in the profile |
| `09-kdrrestore.yaml` | Recover K10 from the latest KDR restore point |
| `10-restorepoint-from-content.yaml` | Bind the recovered (Unbound) RestorePointContent to a RestorePoint `before-disaster` again |
| `11-restoreaction.yaml` | Proof: restore the app from `before-disaster` into `k10-dr-test-restore` |
| `kustomization.yaml` | 01–03 + 05 |

## PREREQUISITES

- K10 deployed by Flux as in [`../deployment/`](../deployment) — that is what re-creates K10 after the
  disaster (HelmRelease, HTTPRoute, OIDC, S3 secrets, Location Profiles).
- Profiles `s3` and `s3-immutable` `Success` (immutable target: see
  [`../ransomware-immutable-backups/`](../ransomware-immutable-backups/README.md#the-immutable-target)).
- StorageClass `nfs4-local-csi` + VolumeSnapshotClass `csi-nfs-snapclass` (for the app's volume data).
- Two things that must live **outside** the cluster — without them the DR backup is useless:

| What | How to get it | Where to keep it |
|---|---|---|
| KDR passphrase | you choose it (`openssl rand -base64 32`) | password manager / Vault / SOPS in the cluster repo |
| Source cluster ID | `kubectl get ns default -o jsonpath='{.metadata.uid}'` | same place; also shown on *Setup Kasten DR* in the dashboard |

## WHY THESE CHOICES

| Choice | Why |
|---|---|
| **Quick DR, "No Catalog Snapshot"** (`kdrSnapshotConfiguration: {}`) | The UI default *Local Catalog Snapshot* snapshots K10's catalog PVC. On oidc-test1 it is on `openebs-hostpath` (no CSI snapshots), and a local snapshot dies with the namespace anyway. Policies, profiles, blueprints, transform sets and the exported restore points are protected in every Quick DR mode. |
| **Target `s3-immutable`** | Kasten strongly recommends an immutable profile for KDR: whoever owns the cluster must not be able to delete the DR backup. |
| **App export to `s3`** | Restore points that only exist as local snapshots cannot be used once K10 is gone — exports can. |
| **Uninstall before `delete ns`** | K10 registers aggregated APIs (`actions/apps/dr…kio.kasten.io`) served from `kasten-io`. Deleting the namespace with K10 still installed leaves them dangling and the namespace hangs in `Terminating`. |

## 1. APP + POLICIES + BACKUPS

```bash
export SOURCE_CLUSTER_ID=$(kubectl get ns default -o jsonpath='{.metadata.uid}')
echo "$SOURCE_CLUSTER_ID"                                 # note it -- outside the cluster
export KDR_PASSPHRASE=$(openssl rand -base64 32)          # note it -- outside the cluster
kubectl create secret generic k10-dr-secret -n kasten-io --from-literal key="$KDR_PASSPHRASE"

kubectl apply -k .
kubectl get policies.config.kio.kasten.io -n kasten-io    # k10-dr-test-backup + k10-disaster-recovery-policy: Success
kubectl -n k10-dr-test logs deploy/writer                 # created-at + sha256 -- remember it

kubectl create -f 06-runaction-app.yaml                   # app backup + export first ...
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete
kubectl create -f 07-runaction-dr.yaml                    # ... then the KDR backup, so it knows the restore point
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete

kubectl get restorepointcontents -l k10.kasten.io/appName=k10-dr-test   # the export -- survives as metadata in KDR
kubectl get restorepoints -n kasten-io                    # kasten-io-scheduled-…  (the KDR restore point)
```

Dashboard alternative for the KDR policy: *Settings → Setup Kasten DR*.

## 2. THE DISASTER

K10 is deleted completely; the app in `k10-dr-test` keeps running. Flux is suspended first so it does
not re-install K10 while it is being removed.

```bash
for k in k10 oidc-test1-k10 k10-location-profile k10-location-profile-immutable; do
  flux suspend ks "$k" -n flux-system
done
for r in k10-location-profile-immutable k10-location-profile k10-httproute k10; do
  flux suspend hr "$r" -n kasten-io
  helm uninstall "$r" -n kasten-io --wait --timeout 10m
done
kubectl delete ns kasten-io --timeout=10m

kubectl get ns kasten-io                                  # NotFound
kubectl get policies.config.kio.kasten.io -A              # error / nothing: K10 is gone
kubectl -n k10-dr-test get pods                           # app still running
```

## 3. RECOVERY

**a) GitOps re-installs K10** — fresh, empty catalog:

```bash
for k in k10 oidc-test1-k10 k10-location-profile k10-location-profile-immutable; do
  flux resume ks "$k" -n flux-system
done
flux get hr -n kasten-io                                  # k10, k10-httproute, k10-location-profile(-immutable): Ready
kubectl get profiles.config.kio.kasten.io -n kasten-io    # s3, s3-immutable: Success
kubectl get policies.config.kio.kasten.io -n kasten-io    # empty -- the catalog is new
```

If the dashboard answers 500: the HTTPRoute came before K10's `gateway` Service — see the pitfalls in
[`../README.md`](../README.md#lessons-learned--pitfalls).

**b) KDR restores K10's own state** — same passphrase, same source cluster ID:

```bash
kubectl create secret generic k10-dr-secret -n kasten-io --from-literal key="$KDR_PASSPHRASE"

envsubst < 08-kdrreview.yaml | kubectl create -f -        # optional: which KDR restore points exist?
kubectl get kastendrreviews.dr.kio.kasten.io -n kasten-io k10-dr-review -o jsonpath='{.status}'
kubectl delete kastendrreviews.dr.kio.kasten.io -n kasten-io --all   # BEFORE the restore, see pitfalls

envsubst < 09-kdrrestore.yaml | kubectl create -f -
kubectl get kastendrrestores.dr.kio.kasten.io -n kasten-io k10-dr-restore -w   # STATE → success

# afterwards: take over maintenance ownership, remove the helper objects
kubectl delete configmap -n kasten-io k10-dr-remove-to-get-ownership
kubectl delete kastendrrestores.dr.kio.kasten.io,kastendrreviews.dr.kio.kasten.io -n kasten-io --all
```

`09-kdrrestore.yaml` takes the latest KDR restore point. For an older one, set `pointInTime`
(immutable profiles only) or reference an ID from the review (`kastenDRReviewDetails`). Profiles that
Flux already re-created can be skipped with `skipResources: "profiles"`.

Dashboard alternative: on the fresh K10, *Settings → Kasten Disaster Recovery → Restore*.

## 4. VERIFY

```bash
kubectl get policies.config.kio.kasten.io -n kasten-io    # k10-dr-test-backup + k10-disaster-recovery-policy are back
kubectl get restorepointcontents -l k10.kasten.io/appName=k10-dr-test   # the pre-disaster export, state Unbound
kubectl get restorepoints -n k10-dr-test                  # empty -- bind it again:

export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-dr-test \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 10-restorepoint-from-content.yaml | kubectl create -f -

kubectl create namespace k10-dr-test-restore
kubectl create -f 11-restoreaction.yaml
kubectl get restoreactions.actions.kio.kasten.io -n k10-dr-test-restore -w   # → Complete

kubectl -n k10-dr-test-restore get cm app-config -o jsonpath='{.data.marker}'
kubectl -n k10-dr-test-restore rollout status deploy/writer
kubectl -n k10-dr-test-restore exec deploy/writer -- sh -c \
  'cat /data/created-at.txt; sha256sum /data/customers.db'          # same created-at + sha256 as in step 1
```

## PITFALLS (found in the test)

| Symptom | Cause | Fix |
|---|---|---|
| `KastenDRRestore` stays without status; aggregatedapis log: `kastendrreviews… "kasten-dr-review-bff" already exists` | The restore creates its own internal review. Opening the dashboard of the fresh K10 (or an earlier review) already created one | Delete all `kastendrreviews` before creating the restore; re-create the restore |
| No RestorePoints in the app namespace after the KDR restore | KDR brings back the cluster-scoped RestorePointContent (`Unbound`), not the namespaced RestorePoint | `10-restorepoint-from-content.yaml` binds it again |
| RestoreAction rejected: `Target namespace and Action namespace should be the same` | Side-by-side restore | Create the RestoreAction in the **target** namespace (`11-restoreaction.yaml`) |
| `kasten-io` hangs in `Terminating` | Namespace deleted with K10 still installed → its aggregated APIs dangle | `helm uninstall` first (step 2) |
| Single-node etcd fell over during the test (fsync 18–30 s, rke2 crash loop) | Not K10: rolling Proxmox maintenance (migrations, node reboots, hourly vzdump) on the shared SAN of the VM; K10 exports on the same disk were the last straw | Do the demo on a quiet lab; recovery of a hung etcd: `rke2-killall.sh` + `systemctl restart rke2-server` |

## DEMO TALKING POINTS

- **Two layers, two tools:** Flux rebuilds *K10 the software* from git; KDR restores *K10's knowledge*
  — which backups exist, where, with which policies.
- **The DR backup is encrypted and immutable:** only the passphrase opens it, and object lock keeps an
  attacker with cluster-admin from deleting it.
- **Keep two values outside the cluster:** passphrase and cluster ID. Without them nobody — not even
  Veeam support — can read the DR backup.
- **Same story for a new cluster:** exported restore points can be recovered on *another* cluster
  (source cluster ID ≠ own ID) — the step towards cross-cluster DR (scenario 3 of issue #97).

## CLEANUP

```bash
kubectl delete ns k10-dr-test-restore
kubectl delete -k .                                       # app, PVC, app policy, KDR policy
kubectl delete secret -n kasten-io k10-dr-secret
```

KDR objects in `k10-oidc-test1-immutable` stay until their retain-until (~21 days) — by design.
The KDR policy runs **hourly**: every run adds locked objects. Delete it (or set `@daily`) when the
demo is over.
