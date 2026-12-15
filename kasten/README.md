# KASTEN K10

Veeam Kasten K10 (Kubernetes backup & restore), deployed with GitOps through the
stuttgart-things flux catalog, with Gateway API access, ZITADEL single sign-on and an
S3 (MinIO) backup target. First rollout: cluster **oidc-test1** (LabUL, RKE2 + Cilium),
2026-12-01.

| | |
|---|---|
| Chart | `k10` 9.0.12 from `https://charts.kasten.io` |
| Catalog | [stuttgart-things/flux `infra/k10`](https://github.com/stuttgart-things/flux/tree/main/infra/k10) (v1.265.0) · Argo CD variant: [stuttgart-things/argocd `infra/k10`](https://github.com/stuttgart-things/argocd/tree/main/infra/k10) |
| Dashboard | `https://k10.oidc-test1.sthings-vsphere.labul.sva.de/k10/` |
| Login | ZITADEL (OIDC); token login as alternative |
| Backup target | MinIO bucket `k10-oidc-test1` via Location Profile `s3` |

| Folder | Content |
|---|---|
| [`deployment/`](./deployment) | The manifests that deploy K10 on oidc-test1 (flux source + Kustomizations, MinIO bucket XR, ZITADEL client XR, S3 secret shape, ZITADEL action, NFS CSI + VolumeSnapshotClass) |
| [`kubernetes-resources-only/`](./kubernetes-resources-only) | **Example:** backup → S3 export → restore of a namespace with Kubernetes resources only (no PVC data) — tested |
| [`kubernetes-resources-with-pvc-data/`](./kubernetes-resources-with-pvc-data) | **Example:** same with a PVC — CSI snapshot, volume data exported to S3, restored with identical checksum — tested |
| [`ransomware-immutable-backups/`](./ransomware-immutable-backups) | **Example:** export to an object-locked (WORM) bucket, "attacker" encrypts data + config and deletes the namespace, in-place restore incl. PVC data — tested |
| [`k10-disaster-recovery/`](./k10-disaster-recovery) | **Example:** K10 itself is lost — `kasten-io` deleted, Flux re-installs K10, K10 DR restores policies + restore points from the immutable bucket, app restored with identical checksum — tested |
| [`granular-restore/`](./granular-restore) | **Example:** restore only a ConfigMap, only a PVC (with data), and the whole namespace after `kubectl delete ns` — tested |
| [`postgres-blueprint/`](./postgres-blueprint) | **Example:** application-consistent PostgreSQL backup with a Kanister Blueprint (`pg_dumpall` → S3, `psql` on restore) — `DROP TABLE` and `kubectl delete ns` restored; K10 version of the Velero example in `stuttgart-things/docs` — tested |
| [`vault-raft-blueprint/`](./vault-raft-blueprint) | **Example:** HashiCorp Vault (Raft) with a Kanister Blueprint -- `raft snapshot save` → S3 instead of a volume snapshot; deleted secret + policy restored in place; after `kubectl delete ns` the Blueprint initializes an empty Vault, restores the snapshot and unseals with the original key -- tested |
| [`monitoring-alerting/`](./monitoring-alerting) | **Example:** K10 metrics federated into kube-prometheus-stack, PrometheusRule (failed backup/export/restore, non-compliant apps, failed Location Profile, K10 volumes, missing metrics), Grafana dashboard — failed backup → `K10BackupFailed` in Alertmanager — tested |
| [`grafana-dashboard-official/`](./grafana-dashboard-official) | **Example:** the official Veeam Kasten Grafana dashboard (grafana.com 21065) in the cluster's Grafana on the federated metrics -- federation widened, `process_*` panels filtered to K10 -- tested |
| [`self-service/`](./self-service) | **Example:** self-service for teams -- `k10-basic` per team namespace, application-scoped Policy from the team's git folder (Flux with the team's ServiceAccount) using an admin PolicyPreset; team backs up and restores its own namespace, cannot see or select another team's -- tested (impersonation; ZITADEL team roles still to do) |
| [`cross-cluster-migration/`](./cross-cluster-migration) | **Example:** migrate a namespace with PVC data from oidc-test1 (RKE2, Flux) to apps-dev (k3s, Argo CD) -- export to a shared bucket, import with the receiveString, StorageClass rewritten by a TransformSet, identical checksum; incl. the NFS fixes the target needed (NFSv3, rpc-statd, `.snapshot`) -- tested |
| [`gitops-data-restore/`](./gitops-data-restore) | **Example:** GitOps restores config, Kasten restores data -- the same app from git via Flux (oidc-test1) and Argo CD (apps-dev), K10 import + `dataOnly` restore with GitOps paused, identical checksum; findings: GitOps vs. restore ping-pong, PVC re-created from the backup's spec, K10 copies StorageClasses, shared NFS directory -- tested |
| [`restore-test-nightly/`](./restore-test-nightly) | **Example:** nightly restore test on apps-dev (import + restore of oidc-test1's export at 03:00), the restored app checks its data (`sha256sum -c` readinessProbe), alerts for failed, missing (26h) and invalid restores; found the 00:00 import silently Skipped -- tested |
| [`operator-state/`](./operator-state) | **Example:** CRs of an operator (machinery-order-service `Order` / `Message`) after `kubectl delete ns` + K10 restore -- status, ownerReferences and read marks are lost, the finalizer comes back; the controller re-finds its merged PR (no second order) but sends its notifications again -- tested |

## ARCHITECTURE

```mermaid
flowchart LR
  user([User]) -->|https k10.domain/k10/| gw[Cilium Gateway]
  gw -->|HTTPRoute k10| k10gw[K10 gateway svc]
  k10gw --> k10[K10 services]
  k10 -->|OIDC login| zitadel[ZITADEL]
  k10 -->|impersonate zitadel:email + groups| api[kube-apiserver / RBAC]
  k10 -->|export via Location Profile s3| minio[(MinIO bucket k10-oidc-test1)]

  subgraph git [Git]
    catalog[flux catalog infra/k10]
    cluster[cluster repo oidc-test1/k10.yaml]
  end
  cluster -->|Flux Kustomizations| k10

  subgraph mgmt [Management clusters / Crossplane]
    bucketxr[MinioBucket XR] --> minio
    clientxr[ZitadelOidcClient XR] --> zitadel
    clientxr -->|client_id/secret| vault[(Vault)]
  end
  vault -->|ESO| k10
```

## WHAT WE DEFINED

### 1. Deployment via Flux

The flux catalog entry `infra/k10` is a **base** (Namespace, HelmRepository, HelmRelease)
plus opt-in **components** and a separate path for the backup target. A cluster consumes it
with three Kustomizations, chained by `dependsOn`
([`deployment/01-flux-kustomizations.yaml`](./deployment/01-flux-kustomizations.yaml)):

| Order | Kustomization | Path | What it creates |
|---|---|---|---|
| 1 | `k10` | `infra/k10` + `components/httproute` + `components/oidc` | K10 HelmRelease, HTTPRoute, OIDC client secret (ESO) |
| 2 | `oidc-test1-k10` | cluster repo, SOPS | `kasten-io/k10-s3-secret` (S3 keys) |
| 3 | `k10-location-profile` | `infra/k10/location-profile` | Location Profile `s3` |

Everything cluster-specific is a `postBuild.substitute` variable (hostname, domain, gateway,
issuer, bucket, endpoint, …); the catalog carries the defaults. The chart version is pinned
in the catalog with a Renovate annotation.

```yaml
# excerpt
spec:
  sourceRef: {kind: GitRepository, name: flux-k10}   # flux catalog @ v1.265.0
  path: ./infra/k10
  components:
    - components/httproute
    - components/oidc
  postBuild:
    substitute:
      K10_CLUSTER_NAME: oidc-test1
      GATEWAY_NAME: cilium-gateway
      DOMAIN: oidc-test1.sthings-vsphere.labul.sva.de
      K10_OIDC_ISSUER_URL: https://zitadel.infra.sthings-vsphere.labul.sva.de
      K10_CA_CERT_CONFIGMAP: cluster-trust-bundle   # trust-manager bundle (lab CA)
```

### 2. HTTPRoute (Gateway API)

The K10 chart only knows Ingress / OpenShift Route — no Gateway API. `components/httproute`
adds an `HTTPRoute` on the cluster's Cilium Gateway:

- `/` → **302** to `/k10/` (K10 serves everything under `/<release name>/`, there is nothing at `/`)
- `/k10` → Service `gateway:80` (K10's own API gateway)
- host `${K10_HOSTNAME:-k10}.${DOMAIN}`, TLS terminates at the Gateway (wildcard cert)

The route is rendered by a small HelmRelease with `dependsOn: k10`, so it is only created
**after** K10's `gateway` Service exists (see pitfalls).

### 3. Authentication: token **or** ZITADEL OIDC

K10 allows exactly **one** auth mode per cluster. The catalog supports both:

| Mode | How | Use |
|---|---|---|
| Token (base default) | no component; log in with a ServiceAccount token | quick start, no IdP needed |
| ZITADEL OIDC | `components/oidc` | SSO, group-based RBAC |

`components/oidc` switches token auth off and configures `auth.oidcAuth`:

- **Client**: ZITADEL app `k10-oidc-test1` in project `kubernetes`, created by the Crossplane
  XR `ZitadelOidcClient` ([`deployment/03-zitadel-oidc-client-xr.yaml`](./deployment/03-zitadel-oidc-client-xr.yaml)),
  which writes `client_id`/`client_secret` to Vault; an ExternalSecret maps them to the
  keys K10 expects (`client-id`, `client-secret`).
- **Callback**: `https://k10.<domain>/k10/auth-svc/v0/oidc/redirect`
- **Identity**: username = `email`, groups = claim `kubernetes_groups`, both prefixed
  `zitadel:` — the same prefix the kube-apiserver's OIDC config uses. K10 impersonates the
  user, so the **existing cluster RBAC** (`zitadel:k8s-admin|edit|view`) decides what someone
  sees in the dashboard. No K10-specific role mapping.
- **Groups claim**: ZITADEL emits project roles as a *map*; K10 needs a *list*. A small
  ZITADEL action ([`deployment/05-zitadel-kubernetes-groups-action.tf`](./deployment/05-zitadel-kubernetes-groups-action.tf))
  adds the list claim `kubernetes_groups`.

### 4. S3 backup target (Location Profile)

- **Bucket** `k10-oidc-test1` on the lab MinIO, created declaratively by the Crossplane XR
  `MinioBucket` ([`deployment/02-minio-bucket-xr.yaml`](./deployment/02-minio-bucket-xr.yaml)),
  including a bucket-scoped writer user. Orphan on delete — backups outlive the XR.
- **Credentials**: Secret `k10-s3-secret`, type `secrets.kanister.io/aws`, SOPS-encrypted in git
  ([shape](./deployment/04-s3-secret.example.yaml)).
- **Profile** `s3`: `type: Location`, S3-compatible object store, endpoint + region, TLS
  verified against the cluster trust bundle.
- **StorageRepository** is *not* declared: K10 creates it on the first export
  (here `kopia-metadata-repository-…`, Kopia format).

## DEMO FLOW (≈ 10 min)

1. **GitOps**: show `deployment/01-flux-kustomizations.yaml` → `flux get kustomizations k10 oidc-test1-k10 k10-location-profile`
2. **SSO**: open the dashboard → redirect to ZITADEL → logged in with own identity; RBAC from the cluster
3. **Target**: Profiles → `s3` shows *Valid*; `kubectl get profiles.config.kio.kasten.io -n kasten-io`
4. **Backup**: apply an example, e.g. [`kubernetes-resources-only/`](./kubernetes-resources-only), *Run Once* → backup + export *Complete*
5. **Proof in S3**: objects appear in bucket `k10-oidc-test1` (MinIO console)
6. **Restore**: restore point → new namespace `k10-test-restore`, ConfigMap value is back

Steps and commands: [`kubernetes-resources-only/README.md`](./kubernetes-resources-only/README.md).

## EXAMPLES

One folder per backup scenario, each self-contained (app, policy, run/restore actions, README).

| Example | Scenario | Status |
|---|---|---|
| [`kubernetes-resources-only/`](./kubernetes-resources-only) | Namespace with Deployment + ConfigMap, backup + export to S3, side-by-side restore | tested on oidc-test1 (2026-12-01) |
| [`kubernetes-resources-with-pvc-data/`](./kubernetes-resources-with-pvc-data) | Namespace with PVC (NFS CSI) — CSI snapshot, export **with volume data** to S3, restore from S3, sha256 check | tested on oidc-test1 (2026-12-01) |
| [`ransomware-immutable-backups/`](./ransomware-immutable-backups) | Immutable Profile `s3-immutable` (object-locked bucket, `protectionPeriod`), data + config "encrypted", namespace deleted, recovery incl. volume data (sha256 checked) from the RestorePointContent | tested on oidc-test1 (2026-12-03) |
| [`k10-disaster-recovery/`](./k10-disaster-recovery) | K10 DR policy (Quick DR, no catalog snapshot) to `s3-immutable`, `kasten-io` deleted, GitOps re-install, `KastenDRRestore`, app restored from a pre-disaster restore point (sha256 checked) | tested on oidc-test1 (2026-12-05) |
| [`granular-restore/`](./granular-restore) | Restore filters (`includeResources` + `overwriteExisting`): only ConfigMap `app-config`, only PVC `data` (sha256 checked), in-place restore after `kubectl delete ns` | tested on oidc-test1 (2026-12-05) |

## VERIFY

```bash
flux get kustomizations -n flux-system | grep k10
flux get hr -n kasten-io                                  # k10, k10-httproute, k10-location-profile
kubectl get profiles.config.kio.kasten.io -n kasten-io    # STATUS Success
kubectl get storagerepositories -n kasten-io              # after the first export
kubectl get httproute -n kasten-io k10 -o jsonpath='{.status.parents[0].conditions[*].reason}'
curl -sI https://k10.oidc-test1.sthings-vsphere.labul.sva.de/k10/ | grep -i location   # → ZITADEL
```

## LESSONS LEARNED / PITFALLS

| Symptom | Cause | Fix (in the catalog) |
|---|---|---|
| Dashboard 500 although everything is Ready | HTTPRoute applied before K10's `gateway` Service → Cilium keeps `BackendNotFound`, does not re-resolve | Route rendered by a HelmRelease with `dependsOn: k10` |
| Profile stays `Failed` | K10 validates a Profile **once**; created before its Secret → never re-checked | Profile is its own path, ordered after the Secret; repair: delete Profile + `flux reconcile hr k10-location-profile -n kasten-io --force` |
| Profile apply fails on fresh cluster | Profile CRD is created by K10 at runtime, not by the chart | Profile via HelmRelease with `dependsOn: k10` |
| S3 `400 MissingFields` | SOPS not decrypted — the FluxInstance's sops patch only covers `flux-system` | `spec.decryption` on every Kustomization with SOPS files |
| Login works, but no groups / no permissions | ZITADEL roles claim is a map | ZITADEL action → list claim `kubernetes_groups` |
| TLS errors to MinIO / ZITADEL | lab CA not trusted | `cacertconfigmap` = trust-manager bundle |
| VolumeSnapshotClass rejected (`.spec: field not declared in schema`) | sthings-cluster helper renders only `.spec`; chart CRDs live in `templates/` | Plain manifest in its own path `infra/nfs-csi/snapshot-class`, Kustomization `dependsOn: nfs-csi` |

## LIMITATIONS (be upfront in the demo)

- PVC data needs a CSI driver with **snapshot support** and a VolumeSnapshotClass annotated
  `k10.kasten.io/is-snapshot-class: "true"`. oidc-test1's default `openebs-hostpath` has none;
  volumes for backup therefore use **NFS CSI** (`nfs4-csi`, class `csi-nfs-snapclass`,
  [`deployment/06-nfs-csi-snapshots.yaml`](./deployment/06-nfs-csi-snapshots.yaml)).
  An NFS snapshot is a `.tar.gz` on the same share — fine for a demo; in production prefer a
  block CSI with native snapshots (Longhorn, Ceph RBD, vSphere CSI, cloud disks).
- PVCs on `openebs-hostpath` are still backed up as Kubernetes resources only (no data).
- Do **not** use `nfs3-csi` for backup demos: its fixed `subDir` puts all PVCs of a cluster into one
  directory (flux catalog issue).
- The lab NFS share exposes a read-only `.snapshot` directory in every volume. K10 backs it up;
  restores of volume data from the immutable export fail on it (`chtimes .snapshot: read-only
  file system`). The ransomware example therefore puts its PVC on `nfs4-local-csi`: a plain
  NFS export on the oidc-test1 VM (ansible `sthings.baseos.nfs_server`), no `.snapshot`.
- Policies and actions in the example folders are applied by hand for the demo; for production
  they belong in the cluster repo (Policy is declarative, Run/Restore actions are not).
- Argo CD catalog (`stuttgart-things/argocd infra/k10`) exists but does not yet have the
  ordering fixes and OIDC parity of the flux variant.
