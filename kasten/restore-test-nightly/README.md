# K10 EXAMPLE: NIGHTLY RESTORE TESTS WITH ALERTS

A backup is only as good as its last **successful restore**. Every night apps-dev imports
oidc-test1's export of `k10-migration-test` and **restores** it -- the import policy from
[../cross-cluster-migration](../cross-cluster-migration). This example turns that into a restore
test that pages someone: the restored app **checks its own data**, and three alerts cover the three
ways the test can fail.

```mermaid
flowchart LR
  src[oidc-test1<br/>export 00:00] -->|bucket k10-migration| imp[apps-dev<br/>import + restore 03:00]
  imp --> app[restored writer<br/>readinessProbe sha256sum -c]
  imp -->|action_restore_ended_count| prom[cluster Prometheus<br/>federation 02]
  app -->|kube_deployment_status_replicas_available| prom
  prom --> rules[PrometheusRule 03<br/>failed / missing / invalid]
```

Tested on apps-dev 2026-12-15:

| Check | Result |
|---|---|
| Restore test passes | import + restore `Complete`; restored writer `Ready` (`sha256sum -c` → `OK`), source's `created-at` |
| `K10RestoreTestMissing` | `pending` while no successful restore was in the 26h window (fresh federation), **inactive** right after the restore |
| `K10RestoredDataInvalid` | one byte appended to the restored `random.bin` → `FAILED`, pod NotReady after 3 probe failures, alert pending → **firing** after 15 min |
| `K10RestoreTestFailed` | backtested on K10's own Prometheus: fires for the failed restore of 2026-12-14 04:49, not before or after |
| Real finding | the import ran `@daily` at 00:00 like the export -- the export took until 00:06, the import found no new restore point and was **Skipped**: the nightly restore silently did not happen. Now 03:00 |

| File | Cluster | What |
|---|---|---|
| `01-networkpolicy.yaml` | apps-dev | lets the cluster Prometheus reach K10's Prometheus (K10 default-denies `kasten-io`) |
| `02-scrapeconfig.yaml` | apps-dev | federation of K10's metrics, label `k10_cluster: apps-dev` |
| `03-prometheusrule.yaml` | apps-dev | `K10RestoreTestFailed`, `K10RestoreTestMissing`, `K10RestoredDataInvalid` |
| `../cross-cluster-migration/02-workload.yaml` | oidc-test1 | writer with `readinessProbe: sha256sum -c` -- travels with the backup |
| `../cross-cluster-migration/06-importpolicy.yaml` | apps-dev | import + restore `@daily` at **03:00** (`subFrequency`) |

## THE THREE ALERTS

| Alert | Fires when | Catches |
|---|---|---|
| `K10RestoreTestFailed` | a restore of the import policy ended `failed`/`cancelled` in the last 2h | broken restore: storage class, NFS, quota, timeouts (all seen in scenario 3) |
| `K10RestoreTestMissing` | no **successful** restore for 26h, for 30 min | the quiet failures: import Skipped (no new restore point), export broken on the source, policy paused, K10 down |
| `K10RestoredDataInvalid` | the restored writer has no available replica for 15 min | K10 says `Complete` but the data is wrong -- the readinessProbe compares it with the checksum written next to it |

The third one is the point of a restore **test**: K10 can only report that it copied bytes. Whether
they are the right bytes, only the app knows -- here a checksum; for a database a query in a
readinessProbe or a Job (row count, `pg_dump` that succeeds, ...).

**Metrics**: `action_restore_ended_count{policy, state}` and `action_run_ended_count{policy, state}`
from K10's Prometheus carry the **policy** label; the `*_overall` counters do not.

## DEPLOY

Prerequisites: scenario 3 running (export on oidc-test1, import on apps-dev), kube-prometheus-stack on
apps-dev.

```bash
kubectl --context oidc-test1 apply -f ../cross-cluster-migration/02-workload.yaml   # probe
# import at 03:00 (or re-apply 06-importpolicy.yaml with RECEIVE_STRING)
kubectl --context apps-dev -n kasten-io patch policies.config.kio.kasten.io k10-migration-test-import \
  --type merge -p '{"spec":{"subFrequency":{"minutes":[0],"hours":[3]}}}'
kubectl --context apps-dev apply -k .
```

## RUN A TEST NOW

```bash
kubectl --context oidc-test1 create -f ../cross-cluster-migration/04-runaction-export.yaml   # → Complete
kubectl --context apps-dev   create -f ../cross-cluster-migration/07-runaction-import.yaml   # → Complete
kubectl --context apps-dev -n k10-migration-test get restoreactions.actions.kio.kasten.io      # newest Complete
kubectl --context apps-dev -n k10-migration-test get deploy writer                           # 1/1 = data OK
```

Break it on purpose (demo):

```bash
kubectl --context apps-dev -n k10-migration-test exec deploy/writer -- sh -c 'printf x >> /data/random.bin'
# ~3 min: pod NotReady; +15 min: K10RestoredDataInvalid firing
# the next nightly restore (or 07-runaction-import.yaml) puts the right data back
```

## DEMO TALKING POINTS

- **"Backup succeeded" is not the KPI, "restore succeeded and the data is right" is.** The test runs
  every night on another cluster, automatically.
- **Silence is a failure too**: the Skipped import was found only because a missing restore is an
  alert of its own.
- **The app proves its data**: a readinessProbe that travels with the backup -- no extra test tooling.

## CLEANUP

```bash
kubectl --context apps-dev delete -k .
```
