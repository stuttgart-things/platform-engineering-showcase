# K10 EXAMPLE: HASHICORP VAULT (RAFT) WITH A KANISTER BLUEPRINT

An **application-consistent** Vault backup. K10 takes a **Raft snapshot** (`vault operator raft
snapshot save`) through the Vault API, not a crash-consistent snapshot of the bolt DB on the PVC,
and streams it to S3. A restore plays it back with `vault operator raft snapshot restore -force`,
even into an **empty** Vault after `kubectl delete ns` (Issue #97, scenario 10).

Tested on oidc-test1 on 2026-12-14 (K10 9.0.12, Vault 2.2.2):

| Step | Result |
|---|---|
| Backup | `Complete` — Kanister artifact `vaultSnapshot` (`KandoKopiaSnapshot`, `vault.snap` in Profile `s3`); **no** VolumeSnapshot |
| Export | `Complete` to Profile `s3` |
| Demo 1: `kv metadata delete secret/demo/app` + `policy delete demo-read` + a new secret written after the backup → in-place restore | `Complete` — secret and policy back, the secret written after the backup gone, Vault unsealed |
| Demo 2: `kubectl delete ns k10-vault-test` → restore from the **exported** restore point | `Complete` in ~2 min — StatefulSet, Service, ConfigMap, Secret back; **new, empty** PVC; the Blueprint initializes Vault with throw-away keys, restores the snapshot, unseals with the **original** key; the original root token works, all secrets and policies back |

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-vault-test` |
| `02-vault.yaml` | ConfigMap (Raft, no TLS), Service, StatefulSet `vault` (`hashicorp/vault:2.2.2`, PVC on `openebs-hostpath`), annotated `kanister.kasten.io/blueprint: vault-raft-bp` |
| `03-blueprint.yaml` | Blueprint `vault-raft-bp` (in `kasten-io`): `backup` = `raft snapshot save` → `kando location push`; `restore` = `kando location pull` → (init + unseal if empty) → `raft snapshot restore -force` → unseal with the original key; `delete` = `kando location delete` |
| `04-policy.yaml` | Policy `k10-vault-test-backup`: daily, keep 3, `backupParameters.profile: s3` (where the Blueprint writes), export to `s3` |
| `05-runaction.yaml` | Run the policy now |
| `06-restoreaction.yaml` | In-place restore of a restore point |
| `07-restorepoint-from-content.yaml` | After `kubectl delete ns`: re-create a RestorePoint from the exported RestorePointContent |
| `kustomization.yaml` | 01–04 |

## WHY A RAFT SNAPSHOT?

| | Volume snapshot of `/vault/data` | Raft snapshot (this example) |
|---|---|---|
| Consistency | crash-consistent copy of a running bolt DB | consistent, produced by Vault itself |
| HA cluster (3–5 nodes) | one PVC per node, snapshots taken at different moments | one snapshot from the leader covers the cluster |
| Restore target | the same StorageClass/CSI | any Vault: other StorageClass, other cluster, new node count |
| Encrypted? | yes (barrier), useless without the unseal keys | yes, same: the snapshot only opens with the **original** unseal keys / KMS |

**Vault on a VM** (like `vault-vsphere`) is outside K10's reach. There, the same command runs
as a cron job or systemd timer (`vault operator raft snapshot save` → S3/MinIO).

## WHAT THE BLUEPRINT DOES ON RESTORE

```
kando location pull ──FIFO──▶ /tmp/vault.snap
vault status
  ├─ not initialized (new, empty PVC after `delete ns`):
  │    vault operator init -key-shares=1 -key-threshold=1   # throw-away keys
  │    vault operator unseal <throw-away key>
  │    token = throw-away root token
  └─ initialized (in-place): unseal with the original key if sealed, token = original root token
wait for a Raft leader
vault operator raft snapshot restore -force /tmp/vault.snap   # replaces EVERYTHING, incl. the keyring
vault operator unseal <original key>                           # throw-away keys are void now
vault token lookup with the original root token                # check
```

The original key and token come from Secret `vault-keys`. K10 restores it together with the
namespace **before** the Blueprint runs.

## STORAGE

`openebs-hostpath` (local disk), **not** `nfs4-csi`: Raft's bolt DB takes a file lock, and on the
lab NFS share Vault hung there forever (`vault.db` 0 bytes, no log line, port 8200 never open).
The Blueprint replaces the volume backup, so the StorageClass does not matter for K10.

The readiness probe is `/v1/sys/health?uninitcode=200&sealedcode=200`, so it reports ready also
while Vault is uninitialized or sealed. After a restore onto an empty PVC, Vault stays uninitialized
until the Blueprint runs, and K10 waits for the workload to be ready before it runs the Blueprint.

## DEMO ONLY -- NOT FOR PRODUCTION

- The unseal key and root token are in a Secret next to Vault, and the Blueprint uses the root
  token. In production:
  - **auto-unseal** (cloud KMS, transit of another Vault, HSM), so no key is in the cluster;
  - a **snapshot token** with a policy for `sys/storage/raft/snapshot` (read) and
    `sys/storage/raft/snapshot-force` (update) only, from a Kubernetes auth role for the
    Kanister pod or from a Secret that only K10 can read.
- With auto-unseal, the restore onto an empty Vault becomes simpler: the restored keyring is
  unsealed by the KMS. The throw-away init stays, the unseal steps go.
- No TLS (`tls_disable = 1`).
- Single node. For HA (3 nodes), the Blueprint talks to the leader (`vault-active` service in the
  Helm chart). On restore, the snapshot is restored into a one-node cluster first and the others
  rejoin.

## PREREQUISITES

The K10 setup ([../README.md](../README.md)) with Location Profile `s3`. No extra K10
configuration: the Blueprint uses the `kanister-tools` image K10 passes in
(`.Options.kanisterImage`) and the official `hashicorp/vault` image (sh, no jq).

## 1. VAULT + BLUEPRINT + POLICY

```bash
kubectl apply -k .
kubectl -n k10-vault-test rollout status sts/vault

# init + unseal; keys into Secret vault-keys (not printed, not in git)
out=$(kubectl -n k10-vault-test exec vault-0 -- vault operator init -key-shares=1 -key-threshold=1)
KEY=$(echo "$out" | awk '/^Unseal Key 1:/ {print $4}')
TOKEN=$(echo "$out" | awk '/^Initial Root Token:/ {print $4}')
kubectl -n k10-vault-test create secret generic vault-keys \
  --from-literal=unseal-key="$KEY" --from-literal=root-token="$TOKEN"
kubectl -n k10-vault-test exec vault-0 -- vault operator unseal "$KEY"
unset out KEY
```

Test data:

```bash
v() { kubectl -n k10-vault-test exec -i vault-0 -- env VAULT_TOKEN="$TOKEN" vault "$@"; }
v secrets enable -path=secret kv-v2
v kv put secret/demo/app db-password=k10-vault-demo-1 api-key=abc123
v kv put secret/demo/team owner=platform-team
echo 'path "secret/data/demo/*" { capabilities = ["read"] }' | v policy write demo-read -
```

## 2. RUN ONCE

```bash
kubectl create -f 05-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w          # → Complete

kubectl get restorepoints -n k10-vault-test
kubectl get volumesnapshots -n k10-vault-test                          # nothing -- the Blueprint replaces it
RP=$(kubectl get restorepoints -n k10-vault-test -l '!k10.kasten.io/exportProfile' -o jsonpath='{.items[0].metadata.name}')
kubectl get --raw "/apis/apps.kio.kasten.io/v1alpha1/namespaces/k10-vault-test/restorepoints/$RP/details" \
  | jq '.status.restorePointDetails.artifacts[] | select(.meta.kanister) | .meta.kanister | {name, type: .meta.type}'
# { "name": "vaultSnapshot", "type": "KandoKopiaSnapshot" }
```

## 3. DEMO 1 — SECRET + POLICY DELETED → IN-PLACE RESTORE

```bash
v kv metadata delete secret/demo/app
v policy delete demo-read
v kv put secret/demo/after-backup note=written-after-backup

export RESTORE_POINT=$(kubectl get restorepoints -n k10-vault-test -l '!k10.kasten.io/exportProfile' \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 06-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-vault-test -w  # → Complete

v kv list secret/demo                       # app, team -- after-backup is gone
v kv get -field=db-password secret/demo/app # k10-vault-demo-1
v policy list                               # demo-read is back
```

A Raft snapshot restore replaces the **whole** Vault: everything written after the backup is gone
(the `after-backup` secret). It is the restore of a database, not of a single key.

## 4. DEMO 2 — `kubectl delete ns` → RESTORE FROM S3 INTO AN EMPTY VAULT

```bash
kubectl delete ns k10-vault-test
kubectl create namespace k10-vault-test
export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-vault-test,k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 07-restorepoint-from-content.yaml | kubectl create -f -
export RESTORE_POINT=before-delete
envsubst < 06-restoreaction.yaml | kubectl create -f -
kubectl get restoreactions.actions.kio.kasten.io -n k10-vault-test -w  # → Complete (~2 min)

kubectl -n k10-vault-test logs vault-0 | grep -E "not initialized|barrier initialized|applying snapshot|vault is unsealed"
# seal configuration missing, not initialized   <- new, empty PVC
# security barrier initialized: ...             <- throw-away init by the Blueprint
# applying snapshot                             <- raft snapshot restore -force
# vault is unsealed                             <- with the ORIGINAL key
v token lookup | grep display_name           # root -- the original root token works again
v kv get -field=db-password secret/demo/app  # k10-vault-demo-1
```

## DEMO TALKING POINTS

- **Vault is a database.** Back it up with its own snapshot API, not with a disk copy. The
  Blueprint turns the documented `raft snapshot save/restore` into a K10 policy with retention,
  export and dashboard.
- **The backup is only half of it: keep the unseal keys / KMS separately.** A snapshot without
  them is worthless, and one that sits next to them is a risk. Here they live in a Secret for the
  demo; in production they are in a KMS (auto-unseal) or with people (Shamir).
- **Disaster recovery into an empty cluster works**, because the Blueprint can initialize a
  throw-away Vault first. The snapshot brings back the original keyring, tokens, policies, auth
  methods and secrets.
- Same pattern as the PostgreSQL example ([../postgres-blueprint](../postgres-blueprint)): one
  annotation on the workload, the Blueprint in `kasten-io`, the dump streamed to S3 without
  touching a disk.

## CLEANUP

```bash
kubectl delete ns k10-vault-test
kubectl delete -f 04-policy.yaml -f 03-blueprint.yaml
```
