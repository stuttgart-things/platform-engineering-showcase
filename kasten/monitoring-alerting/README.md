# K10 EXAMPLE: MONITORING AND ALERTING

K10 backups in the cluster's **own** monitoring: kube-prometheus-stack federates the metrics of
K10's built-in Prometheus, a PrometheusRule raises alerts for failed backups/exports/restores,
non-compliant apps, failed Location Profiles and K10's own volumes, and a Grafana dashboard shows
successes and failures per policy and app (Issue #97, scenario 7).

Tested on oidc-test1 on 2026-12-10 (K10 9.0.12, kube-prometheus-stack 93.11.1):

| Step | Result |
|---|---|
| Federation | target `scrapeConfig/monitoring/k10-federate` **up**, 836 K10 series |
| Rules | all 6 loaded, `health: ok` |
| Failed backup (Postgres from [`../postgres-blueprint`](../postgres-blueprint) scaled to 0, policy run) | RunAction `Failed` → `K10BackupFailed` (critical) **active in Alertmanager** with `policy=k10-pg-test-backup`, `app=k10-pg-test` |
| Real finding | `K10AppsNotCompliant` pending (fires after 30 min): K10 reports 2 apps not compliant -- most likely daily backups missed while the cluster was down earlier that day |
| Grafana | dashboard *Kasten K10 -- backups* imported, panels show the failed backup and the non-compliant apps |

| File | What |
|---|---|
| `01-networkpolicy.yaml` | NetworkPolicy in `kasten-io` (K10 ships a default-deny): `monitoring` → K10's `prometheus-server` on 9090 |
| `02-scrapeconfig.yaml` | ScrapeConfig `k10-federate`: `/k10/prometheus/federate` with a `match[]` for the K10 metrics used below |
| `03-prometheusrule.yaml` | PrometheusRule `k10`: `K10BackupFailed`, `K10RestoreFailed`, `K10AppsNotCompliant`, `K10LocationProfileFailed`, `K10VolumeFillingUp`, `K10MetricsMissing` |
| `04-grafana-dashboard.yaml` | ConfigMap with dashboard `k10-backups`, picked up by the Grafana sidecar (`grafana_dashboard: "1"`) |
| `kustomization.yaml` | 01–04 |

## ARCHITECTURE

```mermaid
flowchart LR
  subgraph kasten-io
    svc[K10 services] -->|scrape| k10prom[K10 Prometheus<br/>prometheus-server]
  end
  subgraph monitoring [monitoring -- kube-prometheus-stack]
    prom[Prometheus] -->|rules 03| am[Alertmanager]
    graf[Grafana<br/>dashboard 04] --> prom
  end
  prom -->|federate 02<br/>NetworkPolicy 01| k10prom
  am -.->|platform clusters: homerun2 → Teams| teams([Teams])
```

**Why federation** and not scraping the K10 services directly: K10 keeps its own scrape config
(service discovery via `metering-svc`, executor pods) and its own Prometheus, which the K10
dashboard needs anyway. The cluster Prometheus only takes the result -- one target, one
NetworkPolicy, no K10 internals in the cluster's monitoring config.

## PREREQUISITES

**kube-prometheus-stack** from the flux catalog
[`infra/kube-prometheus-stack`](https://github.com/stuttgart-things/flux/tree/main/infra/kube-prometheus-stack).
On oidc-test1: Flux Kustomization `kube-prometheus-stack` in the cluster repo
(`stuttgart-things/stuttgart-things`, `clusters/labul/proxmox/oidc-test1/kube-prometheus-stack.yaml`),
Grafana at `https://grafana.oidc-test1.sthings-vsphere.labul.sva.de` (admin / catalog default
password -- lab cluster).

**Prometheus TSDB not on the Data Domain NFS:** `nfs4-csi` mounts as NFSv3 with
`local_lock=none`; Prometheus then hangs at `Starting TSDB` forever (lock file), and the hung NFS
I/O shows up as I/O pressure on the node -- on single-node oidc-test1 enough to slow etcd to 25 s
requests. oidc-test1 uses `openebs-hostpath` for the TSDB.

**Alert delivery:** oidc-test1 has no homerun2, so alerts are visible in Alertmanager and Grafana
only. On the platform clusters the same catalog routes `warning|critical` to Teams
(Alertmanager → homerun2 omni-pitcher → notification-catcher).

## 1. APPLY

```bash
kubectl apply -k .

# federation target up?
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090 &
curl -s localhost:9090/api/v1/targets | jq '.data.activeTargets[] | select(.labels.job|test("k10")) | {health, lastError}'
curl -s localhost:9090/api/v1/rules | jq -c '.data.groups[] | select(.name=="k10") | .rules[] | {name, health, state}'
```

## 2. DEMO -- A BACKUP FAILS

Uses the Postgres app from [`../postgres-blueprint`](../postgres-blueprint): without a running
database the Blueprint's `pg_dumpall` fails, so the backup fails -- a realistic failure, not a
broken K10.

```bash
kubectl -n k10-pg-test scale sts pg-demo --replicas=0
kubectl create -f ../postgres-blueprint/05-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Failed (~10 s)

# within ~2 min (K10 scrape + federation 60s + rule evaluation 60s):
kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093 &
curl -s localhost:9093/api/v2/alerts | jq -c '.[] | select(.labels.alertname|startswith("K10")) | {alert: .labels.alertname, policy: .labels.policy, app: .labels.app, state: .status.state}'
# {"alert":"K10BackupFailed","policy":"k10-pg-test-backup","app":"k10-pg-test","state":"active"}

kubectl -n k10-pg-test scale sts pg-demo --replicas=1                # repair
```

`K10BackupFailed` resolves by itself one hour after the failure (`increase(...[1h])`) -- or
earlier in the demo by running the policy again once the database is back.

In Grafana: *Dashboards → Kasten K10 -- backups* -- "Backups failed (24h)" turns red, the table
shows the failed run for policy `k10-pg-test-backup`.

## THE ALERTS

| Alert | Fires when | Severity |
|---|---|---|
| `K10BackupFailed` | a backup or export of a policy failed in the last hour (per policy/app/action) | critical |
| `K10RestoreFailed` | a restore failed in the last hour | critical |
| `K10AppsNotCompliant` | ≥ 1 app's last backup is older than its policy frequency allows, for 30 min (missed runs, paused policy, cluster outage) | warning |
| `K10LocationProfileFailed` | a Location Profile fails validation, for 10 min (credentials, bucket, certificate) | critical |
| `K10VolumeFillingUp` | K10's catalog/jobs/logging volume < 20 % free, for 30 min | warning |
| `K10MetricsMissing` | the federation target is down or gone, for 15 min -- no data must not look like "no failures" | warning |

`action_*` metrics are counters -- always `increase()`/`rate()`, never the raw value (the K10
docs say the same).

## DEMO TALKING POINTS

- **Backups in the existing monitoring**, not in yet another console: same Prometheus, same
  Alertmanager routes, same on-call path as every other platform alert.
- **"No failure" vs. "no data"**: `K10MetricsMissing` and `K10AppsNotCompliant` catch the silent
  cases -- a backup that never ran raises no "failed" event. On oidc-test1 compliance flagged 2
  apps right after a cluster outage in which daily backups could not run.
- **Per policy and app** labels on the alert -- the alert says *which* backup, not just *that*
  something failed.
- Complements `backup-freshness` from the flux catalog, which checks from **outside** whether new
  objects arrive in the destination bucket (catches a dead cluster that cannot alert by itself).

## CLEANUP

```bash
kubectl delete -k .
```
