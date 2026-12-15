# K10 EXAMPLE: GITOPS RESTORES CONFIG, KASTEN RESTORES DATA

A cluster is rebuilt. **Git** brings back everything that is configuration: the namespace, the
Deployment, the PVC (empty) -- by Flux on one cluster, by Argo CD on the other, from the **same
repo**. **K10** brings back only what git cannot: the **volume content** (`dataOnly` restore).
No full-namespace restore that fights the GitOps tool, no drift between backup and git.

| | Source | "Rebuilt" target |
|---|---|---|
| Cluster | oidc-test1 (RKE2) | apps-dev (k3s) |
| GitOps | Flux `Kustomization` → `app/overlays/oidc-test1` | Argo CD `Application` → `app/overlays/apps-dev` |
| StorageClass (overlay) | `nfs4-csi` | `nfs-csi` |
| K10 | backup + export to Profile `migration` | import + **dataOnly** restore |

Tested 2026-12-15 (Issue #97 scenario 4):

| Step | Result |
|---|---|
| App from git on both clusters | Flux and Argo CD `Synced/Healthy`; the target's writer finds an empty volume and writes **its own** data (other checksum) |
| Export (oidc-test1) | `Complete` ~1 min, export mode `Filesystem` |
| Import (apps-dev) | `Complete` -- a cluster-scoped `RestorePointContent` |
| dataOnly restore, Argo CD auto-sync **paused** | `Complete` -- PVC on `nfs-csi`, source sha256 + `created-at` |
| Auto-sync resumed | `Synced/Healthy`, data and PVC unchanged |

| File | Cluster | What |
|---|---|---|
| `app/base/` | both | Namespace `k10-gitops-test`, PVC `data`, Deployment `writer` (10 MiB + sha256 once, `.kopiaignore`) |
| `app/overlays/oidc-test1` · `app/overlays/apps-dev` | | StorageClass per cluster -- the only difference, kept in git |
| `gitops/flux-oidc-test1.yaml` | source | Flux `GitRepository` + `Kustomization` |
| `gitops/argocd-apps-dev.yaml` | platform-sthings | Argo CD `Application` for apps-dev (`CreateNamespace=true`, retry) |
| `01-policy-export.yaml` · `02-runaction-export.yaml` | source | backup + export with data to Profile `migration` |
| `03-policy-import.yaml` · `04-runaction-import.yaml` | target | **import only** (`envsubst`, `RECEIVE_STRING`) |
| `05-restoreaction-dataonly.yaml` | target | `RestorePoint` for the imported content + `RestoreAction` `dataOnly`, StorageClass transform |

## PREREQUISITES

Everything from [../cross-cluster-migration](../cross-cluster-migration): Profile `migration` on both
clusters (same bucket), VolumeSnapshotClass on the source, TransformSet
`storageclass-nfs4-to-nfs-csi` on the target, the LabUL NFS fixes. On top of that,
stuttgart-things/argocd#971 -- see FINDINGS.

## 1. APP FROM GIT ON BOTH CLUSTERS

```bash
kubectl --context oidc-test1 apply -f gitops/flux-oidc-test1.yaml
kubectl --context platform-sthings apply -f gitops/argocd-apps-dev.yaml

kubectl --context oidc-test1 -n k10-gitops-test exec deploy/writer -- sha256sum /data/random.bin
# 1ab1377d…52b9f9                    <- the data that matters
kubectl --context apps-dev   -n k10-gitops-test exec deploy/writer -- sha256sum /data/random.bin
# 08be8e90…  (fresh, empty volume)   <- the "rebuilt cluster": config is back, data is not
```

## 2. SOURCE: EXPORT

```bash
kubectl --context oidc-test1 apply -f 01-policy-export.yaml
kubectl --context oidc-test1 create -f 02-runaction-export.yaml
export RECEIVE_STRING=$(kubectl --context oidc-test1 -n kasten-io get policies.config.kio.kasten.io \
  k10-gitops-test-export -o jsonpath='{.spec.actions[1].exportParameters.receiveString}')
```

## 3. TARGET: IMPORT

```bash
envsubst < 03-policy-import.yaml | kubectl --context apps-dev apply -f -
kubectl --context apps-dev create -f 04-runaction-import.yaml        # → Complete
kubectl --context apps-dev get restorepointcontents.apps.kio.kasten.io \
  -l k10.kasten.io/appNamespace=k10-gitops-test
```

## 4. TARGET: PAUSE GITOPS, RESTORE DATA, RESUME

```bash
# pause (Flux: flux suspend kustomization <name>)
kubectl --context platform-sthings -n argocd patch application k10-gitops-test-apps-dev \
  --type json -p '[{"op":"remove","path":"/spec/syncPolicy/automated"}]'

export RPC=$(kubectl --context apps-dev get restorepointcontents.apps.kio.kasten.io \
  -l k10.kasten.io/appNamespace=k10-gitops-test \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 05-restoreaction-dataonly.yaml | kubectl --context apps-dev create --validate=false -f -
kubectl --context apps-dev -n k10-gitops-test get restoreactions.actions.kio.kasten.io -w   # → Complete

kubectl --context apps-dev -n k10-gitops-test exec deploy/writer -- sh -c \
  'cat /data/created-at.txt; sha256sum /data/random.bin'
# 2026-12-15T05:54:20Z / 1ab1377d…52b9f9   <- the source's data

# resume (Flux: flux resume kustomization <name>)
kubectl --context platform-sthings -n argocd patch application k10-gitops-test-apps-dev \
  --type merge -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}'
```

## FINDINGS

**GitOps and a K10 restore fight each other -- pause reconciliation.** First try with Argo CD
self-heal on: K10 scaled `writer` to 0 and deleted the PVC to re-create it from the backup; Argo CD
scaled it back up **within a second** and re-created the PVC **empty** from git; K10 tried again.
A ping-pong until the restore was cancelled. Leaving `replicas` out of git is not enough, because
K10 replaces the PVC too. Pausing the GitOps tool for the restore is the clean way (Argo CD:
auto-sync off; Flux: `flux suspend`).

**dataOnly still re-creates the PVC from the backup's spec.** Without the transform the restored PVC
had `storageClassName: nfs4-csi` (the source's), git says `nfs-csi`: immutable field, every Argo CD
sync after resume failed. Fix: the same StorageClass TransformSet as in scenario 3, on the
RestoreAction. kubectl needs `--validate=false` for it -- the published schema of
`RestoreAction.spec.transforms` marks `json` as required even next to `transformSetRef`.

**K10 also restores the StorageClass.** apps-dev had a `nfs4-csi` StorageClass -- created by K10 in
scenario 3's first restore (labels of oidc-test1's Flux HelmRelease still on it). That is why the
untransformed PVC above bound at all. Exclude `storageclasses` from restores into another cluster,
or delete the copy afterwards.

**One NFS directory for all PVCs of a cluster.** apps-dev's `nfs-csi` had `subDir: apps-dev` (the Argo
CD catalog defaulted to the cluster name): the "fresh" PVC of this test showed scenario 3's data,
and deleting any PVC would have removed everyone's data. Fixed in stuttgart-things/argocd#971
(`subDir: <cluster>/${pv.metadata.name}`); the two shared PVs on apps-dev were set to `Retain`.

**Argo CD and a deleted namespace.** After `kubectl delete ns`, self-heal ran while the namespace was
still terminating and gave up after 5 fast retries; later syncs failed with
`namespaces "k10-gitops-test" not found`. `CreateNamespace=true` + a retry backoff in the
Application fixed both.

**The import yields a RestorePointContent, not a RestorePoint.** An import-only policy leaves a
cluster-scoped `RestorePointContent`; a `RestorePoint` in the namespace that references it
(`05-…`, first document) makes it restorable by a RestoreAction.

## DEMO TALKING POINTS

- **Separation of concerns**: git is the source of truth for state, the backup for data. The restore
  is small (only volumes) and cannot overwrite a newer config from git.
- **The same app on two clusters and two GitOps tools**: differences (StorageClass) live in
  kustomize overlays, not in backup transforms.
- **Runbook, not magic**: pause GitOps → restore data → resume. Forget the pause and the two
  controllers fight -- shown live, that is the strongest slide.

## CLEANUP

```bash
kubectl --context platform-sthings -n argocd delete application k10-gitops-test-apps-dev
kubectl --context apps-dev delete ns k10-gitops-test
kubectl --context apps-dev -n kasten-io delete policies.config.kio.kasten.io k10-gitops-test-import
kubectl --context oidc-test1 delete -f gitops/flux-oidc-test1.yaml     # prune removes the app
kubectl --context oidc-test1 -n kasten-io delete policies.config.kio.kasten.io k10-gitops-test-export
```
