# CROSSPLANE

Crossplane turns infrastructure and platform pieces into Kubernetes APIs: a team applies a
claim/XR, a Composition renders the real resources. In this showcase it provisions VMs
(vSphere/Proxmox, via `task profile-machinery`), databases, and per-cluster ZITADEL clients.

> **Status: current.** The cluster bootstrap (`task deploy-crossplane`,
> `task deploy-configurations`, `task deploy-capabilities` in the root
> [Taskfile](../Taskfile.yaml)) installs Crossplane through the platform bundle. The helmfile
> below is the minimal standalone variant.

| Path | Content |
|---|---|
| [`crossplane.yaml`](./crossplane.yaml) | Helmfile: Crossplane core + `provider-helm` + `provider-kubernetes` |
| [`provider-in-cluster/`](./provider-in-cluster) | `ProviderConfig`s `in-cluster` for both providers (`InjectedIdentity`) + `function-go-templating` |
| [`k3s-claim-api.md`](./k3s-claim-api.md) | Walkthrough: k3s + Flux + Crossplane cluster, register a cluster with the crossplane-configuration blueprint (SOPS-encrypted), run the claim-machinery API locally with a template profile |
| [`postgres-db/`](./postgres-db/README.md) | Example Configuration: `XRD` + `Composition` for a Postgres database, claim examples, Backstage template and Argo CD wiring |

## WHAT THE IN-CLUSTER PROVIDERS ARE FOR

Most compositions in this repo do not talk to a cloud API -- they create Kubernetes objects
and Helm releases **on the same cluster** Crossplane runs on:

- **provider-kubernetes** (`ProviderConfig in-cluster`) -- creates arbitrary manifests
  (`Object`): Secrets, ConfigMaps, CRs of other operators
- **provider-helm** (`ProviderConfig in-cluster`) -- installs Helm `Release`s, e.g. the
  Postgres chart of [`postgres-db/`](./postgres-db/README.md)
- **function-go-templating** -- the composition function that renders those resources from
  the XR's spec

`InjectedIdentity` means the providers use their own ServiceAccount; that is why the steps
below bind both ServiceAccounts to `cluster-admin` (demo setting -- scope it down for real
clusters). For other clusters, register them with a kubeconfig instead (see
[`k3s-claim-api.md`](./k3s-claim-api.md), *ADD CLUSTER TO CROSSPLANE*).

Other Crossplane uses around the showcase:
[`ZitadelOidcClient`](../zitadel/README.md#2-oidc-clients-as-crossplane-xr) (OIDC clients)
and the `MinioBucket` XR of [`../kasten/`](../kasten/README.md) (backup bucket).

## DEPLOY CROSSPLANE

```bash
KUBECONFIG_PATH=~/.kube/kind-platform
export HELMFILE_CACHE_HOME=/tmp/helm-cache-xplane
export KUBECONFIG=${KUBECONFIG_PATH}

helmfile apply -f crossplane.yaml
```

## CONFIGURE CROSSPLANE (IN-CLUSTER)

```bash
KUBECONFIG_PATH=~/.kube/kind-platform

# HELM
SA=$(kubectl -n crossplane-system get sa -o name | grep provider-helm | sed -e 's|serviceaccount\/|crossplane-system:|g')
kubectl create clusterrolebinding provider-helm-admin-binding --clusterrole cluster-admin --serviceaccount="${SA}"

# KUBERNETES
SA=$(kubectl -n crossplane-system get sa -o name | grep provider-kubernetes | sed -e 's|serviceaccount\/|crossplane-system:|g')
kubectl create clusterrolebinding provider-kubernetes-admin-binding --clusterrole cluster-admin --serviceaccount="${SA}"

kubectl apply -f provider-in-cluster
```

`provider-in-cluster/` creates the `in-cluster` config for both API flavours the
v1.x providers serve: the cluster-scoped `ProviderConfig`
(`helm.crossplane.io` / `kubernetes.crossplane.io`, the API the KCL modules in
`kind/README.md` render) and the Crossplane v2 namespaced `ClusterProviderConfig`
(`helm.m.crossplane.io` / `kubernetes.m.crossplane.io`). Apply it once the
providers are `Healthy`, otherwise the CRDs are not there yet:

```bash
kubectl wait provider.pkg.crossplane.io --all --for=condition=Healthy --timeout=300s
```
