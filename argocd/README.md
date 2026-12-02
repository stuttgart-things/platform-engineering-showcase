# ARGOCD

## DEPLOY

The admin password is entered (or generated) at deploy time and only its bcrypt
hash is handed to helmfile through environment variables. Nothing secret is
stored in this repo; `argocd.yaml.gotmpl` refuses to render without the
variables.

```bash
## ENTER (OR GENERATE) THE ADMIN PASSWORD
sudo apt -y install apache2-utils   # provides htpasswd

ARGOCD_ADMIN_PASSWORD=$(gum input --password --placeholder "Argo CD admin password")
# or: ARGOCD_ADMIN_PASSWORD=$(openssl rand -base64 18)

export ARGOCD_ADMIN_PASSWORD_HASH=$(htpasswd -nbBC 10 "" "${ARGOCD_ADMIN_PASSWORD}" | tr -d ':\n')
export ARGOCD_ADMIN_PASSWORD_MTIME=$(date +%FT%T%Z)
unset ARGOCD_ADMIN_PASSWORD

## DEPLOY
helmfile template -f argocd.yaml.gotmpl   # RENDER ONLY
helmfile apply -f argocd.yaml.gotmpl
```

Log in as `admin` with the password you entered. To change it later, repeat
the steps above with a new password and run `helmfile apply` again.

Notes:

- argo-cd chart 10.x creates NetworkPolicies by default
  (`global.networkPolicy.create: true`). The server policy allows all ingress,
  so the NodePort keeps working.
- The values are passed to
  [`stuttgart-things/helm` `cicd/argocd.yaml.gotmpl`](https://github.com/stuttgart-things/helm/blob/main/cicd/argocd.yaml.gotmpl)
  as `adminPassword` / `adminPasswordMTime`.

## POSTGRESDB CONFIG

```bash
kubectl apply -f postgresdb/app.yaml
```
