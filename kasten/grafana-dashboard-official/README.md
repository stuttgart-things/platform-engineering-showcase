# K10 EXAMPLE: OFFICIAL VEEAM KASTEN GRAFANA DASHBOARD

The dashboard Kasten publishes on grafana.com --
[**21065 "Veeam Kasten"**](https://grafana.com/grafana/dashboards/21065-k10-dashboard/) (org
`kastenio`, revision 2) -- in the cluster's own Grafana, next to our alert-focused dashboard from
[../monitoring-alerting](../monitoring-alerting). Ours answers "did anything fail?"; this one shows
how K10 itself is doing: actions per type, K10's CPU/memory, its volumes, executor and rate limiter
load, snapshot/export sizes, data transfer per PVC, repository pruning.

Tested on oidc-test1 2026-12-15:

| Check | Result |
|---|---|
| Grafana | dashboard *Veeam Kasten (official, grafana.com 21065)* imported by the sidecar (uid `k10-official-21065`) |
| Metrics | every metric the dashboard uses exists in K10's Prometheus; after widening the federation they arrive in the cluster Prometheus |
| Panel queries | 71 of 90 queries return data right away; the empty ones are transfer/pruning/recovery panels that only fill during an export or repository maintenance, and a `pushAggregator` job we do not have |

| File | What |
|---|---|
| `k10-official-21065.json` | The dashboard JSON from grafana.com, with the two changes below |
| `kustomization.yaml` | `configMapGenerator` → ConfigMap `monitoring/k10-dashboard-official`, label `grafana_dashboard: "1"` |

## CHANGES TO THE GRAFANA.COM JSON

1. `uid` `k10-official-21065`, `title` with the source, `id` cleared -- stable links, no clash with
   another import.
2. `process_cpu_seconds_total` / `process_resident_memory_bytes` filtered on `k10_cluster!=""` (10
   queries). The dashboard expects a Prometheus with K10's metrics only; ours is the cluster
   Prometheus, which has `process_*` of every target. The federated K10 series carry the
   `k10_cluster` label (added in `02-scrapeconfig.yaml`), the cluster's own do not -- without the
   filter "K10 CPU" would sum the whole cluster.

To update: download the new revision, apply the same two changes
(`https://grafana.com/api/dashboards/21065/revisions/latest/download`).

## PREREQUISITES

[../monitoring-alerting](../monitoring-alerting) deployed: kube-prometheus-stack, the NetworkPolicy and
the federation ScrapeConfig. The federation's `match[]` was widened for this dashboard
(`*_persistent_volume_*`, `data_operation_*`, `data_upload_session_*`, `exec_*`, `limiter_*`,
`export_/snapshot_storage_size_bytes`, `repository_data_*`, `process_*`).

## DEPLOY

```bash
kubectl apply -f ../monitoring-alerting/02-scrapeconfig.yaml
kubectl apply --server-side -k .        # 129 KB JSON: server-side, no last-applied annotation
```

```bash
# federated K10 process series (19 on oidc-test1) vs. all (29)
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090 &
curl -s localhost:9090/api/v1/query --data-urlencode 'query=count(process_cpu_seconds_total{k10_cluster!=""})'
```

In Grafana: *Dashboards → Veeam Kasten (official, grafana.com 21065)*.

## DEMO TALKING POINTS

- **Vendor dashboard + own alerts**: Kasten's view of K10 internals, our dashboard and PrometheusRules
  for what operations must act on. Both on the same federated metrics.
- **Federation keeps it small**: one ScrapeConfig, an explicit `match[]` list -- adding a dashboard
  means widening that list, not scraping K10's services.

## CLEANUP

```bash
kubectl delete -k .
```
