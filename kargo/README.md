# KARGO

https://docs.kargo.io/quickstart/

https://raw.githubusercontent.com/akuity/kargo/main/hack/quickstart/kind.sh

Prerequisites: cert-manager and Argo CD (see [../argocd](../argocd/README.md)).

```bash
# renovate: datasource=helm depName=argo-rollouts registryUrl=https://argoproj.github.io/argo-helm
argo_rollouts_chart_version=2.43.12
helm install argo-rollouts argo-rollouts \
--repo https://argoproj.github.io/argo-helm \
--version $argo_rollouts_chart_version \
--create-namespace \
--namespace argo-rollouts \
--wait
```

The admin password and the token signing key are created at deploy time and
never stored in this repo.

```bash
## ENTER (OR GENERATE) THE ADMIN PASSWORD
sudo apt -y install apache2-utils   # provides htpasswd

KARGO_ADMIN_PASSWORD=$(gum input --password --placeholder "Kargo admin password")
# or: KARGO_ADMIN_PASSWORD=$(openssl rand -base64 18)

# Kargo accepts bcrypt hashes (or the output of `kargo hash-password`)
export KARGO_ADMIN_PASSWORD_HASH=$(htpasswd -nbBC 10 "" "${KARGO_ADMIN_PASSWORD}" | tr -d ':\n')
export KARGO_TOKEN_SIGNING_KEY=$(openssl rand -base64 29 | tr -d "=+/" | cut -c1-32)
unset KARGO_ADMIN_PASSWORD
```

```bash
# renovate: datasource=docker depName=ghcr.io/akuity/kargo-charts/kargo
kargo_chart_version=1.12.10
helm upgrade --install kargo \
oci://ghcr.io/akuity/kargo-charts/kargo \
--version $kargo_chart_version \
--namespace kargo \
--create-namespace \
--set api.service.type=NodePort \
--set api.service.nodePort=30081 \
--set-string api.adminAccount.passwordHash="${KARGO_ADMIN_PASSWORD_HASH}" \
--set-string api.adminAccount.tokenSigningKey="${KARGO_TOKEN_SIGNING_KEY}" \
--set externalWebhooksServer.service.type=NodePort \
--set externalWebhooksServer.service.nodePort=30082 \
--wait
```


export GITOPS_REPO_URL=https://github.com/patrick-hermann-sva/kargo-demo


cat <<EOF | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: kargo-demo
  namespace: argocd
spec:
  generators:
  - list:
      elements:
      - stage: test
      - stage: uat
      - stage: prod
  template:
    metadata:
      name: kargo-demo-{{stage}}
      annotations:
        kargo.akuity.io/authorized-stage: kargo-demo:{{stage}}
    spec:
      project: default
      source:
        repoURL: ${GITOPS_REPO_URL}
        targetRevision: stage/{{stage}}
        path: .
      destination:
        server: https://kubernetes.default.svc
        namespace: kargo-demo-{{stage}}
      syncPolicy:
        syncOptions:
        - CreateNamespace=true
EOF



```bash
export GITOPS_REPO_URL=https://github.com/patrick-hermann-sva/kargo-demo

export GITHUB_USERNAME=$GITHUB_USER
export GITHUB_PAT=$GITHUB_TOKEN

cat <<EOF | kubectl apply -f -
apiVersion: kargo.akuity.io/v1alpha1
kind: Project
metadata:
  name: kargo-demo
---
apiVersion: v1
kind: Secret
type: Opaque
metadata:
  name: kargo-demo-repo
  namespace: kargo-demo
  labels:
    kargo.akuity.io/cred-type: git
stringData:
  repoURL: ${GITOPS_REPO_URL}
  username: ${GITHUB_USERNAME}
  password: ${GITHUB_PAT}
---
apiVersion: kargo.akuity.io/v1alpha1
kind: Warehouse
metadata:
  name: kargo-demo
  namespace: kargo-demo
spec:
  subscriptions:
  - image:
      repoURL: public.ecr.aws/nginx/nginx
      semverConstraint: ^1.26.0
      discoveryLimit: 5
---
apiVersion: kargo.akuity.io/v1alpha1
kind: PromotionTask
metadata:
  name: demo-promo-process
  namespace: kargo-demo
spec:
  vars:
  - name: gitopsRepo
    value: ${GITOPS_REPO_URL}
  - name: imageRepo
    value: public.ecr.aws/nginx/nginx
  steps:
  - uses: git-clone
    config:
      repoURL: \${{ vars.gitopsRepo }}
      checkout:
      - branch: main
        path: ./src
      - branch: stage/\${{ ctx.stage }}
        create: true
        path: ./out
  - uses: git-clear
    config:
      path: ./out
  - uses: kustomize-set-image
    as: update
    config:
      path: ./src/base
      images:
      - image: \${{ vars.imageRepo }}
        tag: \${{ imageFrom(vars.imageRepo).Tag }}
  - uses: kustomize-build
    config:
      path: ./src/stages/\${{ ctx.stage }}
      outPath: ./out
  - uses: git-commit
    as: commit
    config:
      path: ./out
      message: \${{ task.outputs.update.commitMessage }}
  - uses: git-push
    config:
      path: ./out
  - uses: argocd-update
    config:
      apps:
      - name: kargo-demo-\${{ ctx.stage }}
        sources:
        - repoURL: \${{ vars.gitopsRepo }}
          desiredRevision: \${{ task.outputs.commit.commit }}
---
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: test
  namespace: kargo-demo
spec:
  requestedFreight:
  - origin:
      kind: Warehouse
      name: kargo-demo
    sources:
      direct: true
  promotionTemplate:
    spec:
      steps:
      - task:
          name: demo-promo-process
        as: promo-process
---
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: uat
  namespace: kargo-demo
spec:
  requestedFreight:
  - origin:
      kind: Warehouse
      name: kargo-demo
    sources:
      stages:
      - test
  promotionTemplate:
    spec:
      steps:
      - task:
          name: demo-promo-process
        as: promo-process
---
apiVersion: kargo.akuity.io/v1alpha1
kind: Stage
metadata:
  name: prod
  namespace: kargo-demo
spec:
  requestedFreight:
  - origin:
      kind: Warehouse
      name: kargo-demo
    sources:
      stages:
      - uat
  promotionTemplate:
    spec:
      steps:
      - task:
          name: demo-promo-process
        as: promo-process
EOF
```
