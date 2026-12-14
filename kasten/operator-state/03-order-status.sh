#!/usr/bin/env bash
# Sets the Order's status as the controller would after a merge, and adds a
# Message owned by the Order (controller reference, as notify.go writes it).
set -euo pipefail
NS=k10-order-test
NAME=ord-k10test000001
NOW=$(date -u +%FT%TZ)

kubectl -n "$NS" patch orders.order.machinery.stuttgart-things.com "$NAME" --subresource=status --type=merge -p "{
  \"status\": {
    \"orderID\": \"$NAME\",
    \"phase\": \"Ready\",
    \"message\": \"Ready (k10 test, no controller)\",
    \"delivery\": {
      \"repository\": \"stuttgart-things/stuttgart-things\",
      \"baseBranch\": \"main\",
      \"branch\": \"vm-k10-order-test\",
      \"commitSHA\": \"0000000000000000000000000000000000000000\",
      \"mergeSHA\": \"1111111111111111111111111111111111111111\",
      \"pullRequest\": {\"number\": 1, \"url\": \"https://example.invalid/pr/1\", \"state\": \"merged\"}
    },
    \"history\": [
      {\"phase\": \"Ordered\", \"time\": \"$NOW\", \"message\": \"accepted\"},
      {\"phase\": \"PROpen\",  \"time\": \"$NOW\", \"message\": \"pull request https://example.invalid/pr/1\"},
      {\"phase\": \"Ready\",   \"time\": \"$NOW\", \"message\": \"Ready\"}
    ]
  }
}"

UID_=$(kubectl -n "$NS" get orders.order.machinery.stuttgart-things.com "$NAME" -o jsonpath='{.metadata.uid}')
kubectl -n "$NS" apply -f - <<YAML
apiVersion: order.machinery.stuttgart-things.com/v1alpha1
kind: Message
metadata:
  name: ${NAME}-ready
  namespace: $NS
  labels:
    stuttgart-things.com/order-id: $NAME
  ownerReferences:
    - apiVersion: order.machinery.stuttgart-things.com/v1alpha1
      kind: Order
      name: $NAME
      uid: $UID_
      controller: true
      blockOwnerDeletion: true
spec:
  orderId: $NAME
  recipient: group:default/platform-team
  requestedBy: user:default/sthings
  phase: Ready
  title: "Order $NAME is ready"
  text: "k10 test message"
  severity: success
  time: "$NOW"
YAML
kubectl -n "$NS" patch messages.order.machinery.stuttgart-things.com "${NAME}-ready" --subresource=status --type=merge \
  -p '{"status":{"readBy":["user:default/sthings"]}}'
