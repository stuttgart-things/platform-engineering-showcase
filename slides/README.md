# SLIDES

Slide decks for the showcase, served in-cluster by nginx. The slide content is not in this
repo: each deck is an OCI image that Kubernetes mounts as an **image volume**
(`volumes[].image`) into an nginx pod at `/usr/share/nginx/html`.

> **Status: legacy.** Unchanged since 2025-08. The decks cover the IDP and Dagger topics only;
> newer topics ([Kasten](../kasten/README.md), [ZITADEL](../zitadel/README.md)) have no slides.

| Path | Content |
|---|---|
| [`base/`](./base/kustomization.yaml) | Namespace, nginx Deployment with an image volume, NodePort Service -- names and image are `PLACEHOLDER` |
| [`overlays/idp/`](./overlays/idp/kustomization.yaml) | Deck `ghcr.io/stuttgart-things/idp:20250612-093912`, prefix `idp-`, namespace `slides`, NodePort `31445` |
| [`overlays/dagger/`](./overlays/dagger/kustomization.yaml) | Deck `ghcr.io/stuttgart-things/dagger:20250613-095510`, prefix `dagger-`, namespace `default`, NodePort `31444` |
| [`dagger.yaml`](./dagger.yaml) | The Dagger deck as a single plain manifest (no kustomize) |

## PREREQUISITES

A cluster with image volumes enabled (feature gate `ImageVolume`, beta since Kubernetes 1.33)
and a container runtime that supports them.

## DEPLOY

```bash
kubectl apply -k overlays/idp
kubectl apply -k overlays/dagger
```

## VERIFY

```bash
kubectl get pods,svc -n slides      # idp
kubectl get pods,svc -n default     # dagger
# browse http://<node-ip>:31445 (idp) and http://<node-ip>:31444 (dagger)
```

## CLEANUP

```bash
kubectl delete -k overlays/idp      # also removes namespace slides

# the dagger overlay renders its Namespace as `default` -- delete only the workload
kubectl delete -n default deployment/dagger-dagger-deployment service/dagger-dagger-service
```
