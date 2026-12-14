# K10 EXAMPLE: OPERATOR STATE -- APPS THAT WRITE CRs

What happens when K10 restores the custom resources of an operator, using
[machinery-order-service](https://github.com/stuttgart-things/machinery-order-service) as the example.
The service turns an `Order` into a pull request in the fleet repo and follows it until the VM is Ready.
If a restored `Order` were ordered again, that would mean a second pull request and a second VM.

Tested 2026-12-14 (Issue #97 scenario 11) in two parts:

| Part | Where | What |
|---|---|---|
| A. What K10 restores | oidc-test1, CRDs only, **no controller** (no pull request, no VM) | `Order` in phase `Ready` + `Message`, backup + export, `kubectl delete ns`, restore from the exported RestorePointContent |
| B. What the controller does with it | envtest + fake GitHub in machinery-order-service ([`restore_test.go`](https://github.com/stuttgart-things/machinery-order-service/blob/main/internal/controller/restore_test.go)) | Order to `Ready`, delete it, create it again as K10 restores it, wait for `Ready` |

## RESULT

### A. What K10 restores

| Object | After the restore |
|---|---|
| `Order` spec, labels | back |
| `Order` finalizer `order.machinery.stuttgart-things.com/finalizer` | **back** |
| `Order` `.status` (phase, delivery, history) | **gone** -- status is a subresource, the API server drops it on create |
| `Order` UID | new |
| `Message` (owned by the Order) | back, **without ownerReferences**, i.e. an orphan. It is no longer deleted with its Order |
| `Message` `.status.readBy` | **gone** -- unread again |
| `ManagementCluster` | **not in the backup**: cluster-scoped; a namespace policy does not include it |
| `kubectl delete ns` with the controller down | stuck in `Terminating` on the Order's finalizer |

### B. What the controller does with a restored Order

| Question | Result |
|---|---|
| A second pull request / a second VM? | **No.** The empty status makes it a new order (`Ordered → Placed → deliver`), but delivery finds the order's own **merged** pull request by its `Order-Id:` commit trailer and reuses it. It is `Ready` again without touching git. |
| History | rewritten: `Ordered Placed PROpen Merged Applied Ready`, all with the restore's timestamps. The original dates are lost |
| Notifications | **sent again**: `pull request open` ("please review and merge", for a PR merged long ago) and `is Ready`. Each one goes to homerun2 and also becomes a new `Message` CR next to the restored ones |

So the service already does what matters most for a restore: it is idempotent **towards the outside world**, because it uses the git history as its record (the `Order-Id` trailer), not its own status. What a restore still breaks is
what the service tells people: notifications are sent twice and the timeline is lost. The follow-up is in machinery-order-service
(see [Issue #97](https://github.com/stuttgart-things/platform-engineering-showcase/issues/97)).

## FILES

| File | What |
|---|---|
| `01-namespace.yaml` | Namespace `k10-order-test` |
| `02-order.yaml` | `Order` `ord-k10test000001` with the controller's finalizer |
| `03-order-status.sh` | Sets the Order's status (phase `Ready`, merged delivery, history) and creates a `Message` owned by it, marked read |
| `04-policy.yaml` | Policy `k10-order-test-backup`: backup + export to Profile `s3` |
| `05-runaction.yaml` | Run it now |
| `06-restorepoint-from-content.yaml` | After `delete ns`: RestorePoint from the exported RestorePointContent |
| `07-restore-namespace.yaml` | Restore the namespace in place |
| `kustomization.yaml` | 01, 02, 04 |

## PREREQUISITES

- K10 with Profile `s3` `Success` (see [`../deployment/`](../deployment)).
- The CRDs of machinery-order-service, **without** the service:
  ```bash
  kubectl apply --server-side -f https://raw.githubusercontent.com/stuttgart-things/machinery-order-service/v0.33.0/config/crd/order.machinery.stuttgart-things.com_orders.yaml
  kubectl apply --server-side -f https://raw.githubusercontent.com/stuttgart-things/machinery-order-service/v0.33.0/config/crd/order.machinery.stuttgart-things.com_messages.yaml
  kubectl apply --server-side -f https://raw.githubusercontent.com/stuttgart-things/machinery-order-service/v0.33.0/config/crd/order.machinery.stuttgart-things.com_managementclusters.yaml
  ```
- Use the **full resource name** (`orders.order.machinery.stuttgart-things.com`): `kubectl get order`
  means cert-manager's `orders.acme.cert-manager.io` on a cluster that has cert-manager.

## 1. ORDER + BACKUP

```bash
O=orders.order.machinery.stuttgart-things.com
M=messages.order.machinery.stuttgart-things.com
kubectl apply -k .
./03-order-status.sh
kubectl -n k10-order-test get $O,$M                      # PHASE Ready, one Message
kubectl -n k10-order-test get $O ord-k10test000001 -o jsonpath='{.metadata.uid}'   # remember

kubectl create -f 05-runaction.yaml
kubectl get runactions.actions.kio.kasten.io -n kasten-io -w        # → Complete
```

## 2. LOSE THE NAMESPACE

```bash
kubectl delete ns k10-order-test --wait=false
kubectl get ns k10-order-test -o jsonpath='{.status.conditions[?(@.type=="NamespaceFinalizersRemaining")].message}'
# ... order.machinery.stuttgart-things.com/finalizer in 1 resource instances
```

Without a running controller, nothing removes the finalizer. For a merged order, the controller's
finalizer touches nothing and only removes itself (before the merge it closes the pull request), so
do what it would do:

```bash
kubectl -n k10-order-test patch $O ord-k10test000001 --type=json \
  -p '[{"op":"remove","path":"/metadata/finalizers"}]'
kubectl wait --for=delete ns/k10-order-test
```

## 3. RESTORE

```bash
kubectl create namespace k10-order-test
export RESTORE_POINT_CONTENT=$(kubectl get restorepointcontents \
  -l k10.kasten.io/appName=k10-order-test,k10.kasten.io/exportProfile=s3 \
  --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}')
envsubst < 06-restorepoint-from-content.yaml | kubectl create -f -
kubectl create -f 07-restore-namespace.yaml
kubectl get restoreactions.actions.kio.kasten.io -n k10-order-test -w      # → Complete

kubectl -n k10-order-test get $O,$M                     # PHASE empty
kubectl -n k10-order-test get $O ord-k10test000001 -o jsonpath='{.metadata.uid} {.metadata.finalizers} {.status}'
kubectl -n k10-order-test get $M ord-k10test000001-ready -o jsonpath='{.metadata.ownerReferences} {.status}'
# new UID, finalizer back, no status; Message without owner and without readBy
```

## CHECKLIST FOR OUR OPERATORS

Derived from this test. The full list with all candidates (clusterbook, homerun2, Crossplane XRs,
own providers) is in [Issue #97](https://github.com/stuttgart-things/platform-engineering-showcase/issues/97).

| Rule | machinery-order-service |
|---|---|
| Status must be derivable from spec + the outside world, not "empty status = new" | partly: delivery is derived from git (`Order-Id` trailer); phases and history are not |
| Side effects must be idempotent, keyed on a stable ID from spec/name, not on the UID | **yes**: branch, PR and file are found again by order ID |
| No one-shot work keyed on status (notifications, "send once") | **no**: phase messages are sent again |
| Finalizers on restored objects must not clean up live resources | yes: a merged order's finalizer touches nothing |
| ownerReferences: K10 drops them, dependents become orphans | Messages are orphaned; the controller writes new ones next to them |
| Cluster-scoped CRs are not in a namespace backup | `ManagementCluster` must come from git (it does: Flux) |

## DEMO TALKING POINTS

- **Backup restores objects, not history.** `.status` is lost on every restore with K10, Velero
  or `kubectl apply`. An operator has to treat "status empty" as "I don't know yet", not as "new".
- **Git as the record pays off.** The service is idempotent for the expensive part (PR, VM)
  because it looks itself up in git by order ID. Its own status is only a cache of that.
- **The cheap parts are where it breaks.** Notifications, read marks and timelines are one-shot
  side effects; they are where duplicates show up.
- The service also has a better way back than a K10 restore: `POST /api/v1/recover` rebuilds
  Orders from git ([ADR 0004](https://github.com/stuttgart-things/machinery-order-service/blob/main/docs/adr/0004-recover-adopt.md)),
  with phase `Recovered` instead of replaying `Ordered … PROpen` (so no "please review and merge").

## CLEANUP

```bash
kubectl -n k10-order-test patch $O ord-k10test000001 --type=json \
  -p '[{"op":"remove","path":"/metadata/finalizers"}]'
kubectl delete -k .
kubectl delete crd orders.order.machinery.stuttgart-things.com \
  messages.order.machinery.stuttgart-things.com managementclusters.order.machinery.stuttgart-things.com
```
