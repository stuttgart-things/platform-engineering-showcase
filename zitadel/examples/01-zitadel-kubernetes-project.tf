# Source: stuttgart-things/stuttgart-things
#   clusters/labul/vsphere/infra-sthings/zitadel-portal-config/main.tf (LabUL)
#   (identical main.tf in clusters/labda/vsphere/sthings-infra/zitadel-config, LabDA)
#
# Trimmed: only the org/users lookup and the `kubernetes` project. The real
# root also declares the projects sthings-portal, sthings-backstage, vault,
# argocd, grafana, harbor, rancher and minio with the same generic module.
# Lab-specific values (domain, users, role grants, app URLs) live in
# lab.auto.tfvars / users.auto.tfvars -- not shown here.

provider "zitadel" {
  domain = var.zitadel_domain
  # No `port` (443 makes the issuer check fail) and no `insecure` (means
  # plain http, not "skip TLS verify"). The lab CA comes in via SSL_CERT_FILE.
  # Key of the machine user `terraform` (IAM_OWNER), created by the setup job
  # of the ZITADEL deployment -- a file path, never committed.
  jwt_profile_file = var.zitadel_jwt_profile_file
}

locals {
  # ONE native, public app per lab for kubelogin (kubectl oidc-login):
  # code flow + PKCE on a loopback port, device flow, refresh tokens.
  # Every kube-apiserver of the lab trusts its client ID as audience.
  kubernetes_app = {
    (var.kubernetes_app_name) = {
      redirect_uris    = ["http://localhost:8000", "http://localhost:18000"]
      app_type         = "OIDC_APP_TYPE_NATIVE"
      auth_method_type = "OIDC_AUTH_METHOD_TYPE_NONE"
      grant_types      = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_DEVICE_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
    }
  }

  # ONE confidential web app for every Headlamp of the lab, one redirect per
  # cluster. Same project, so its ID token carries the same k8s-* roles.
  kubernetes_headlamps = { for name, url in var.kubernetes_headlamps : name => trimsuffix(url, "/") }
  kubernetes_headlamp_app = length(local.kubernetes_headlamps) == 0 ? {} : {
    (var.kubernetes_headlamp_app_name) = {
      redirect_uris             = [for name in sort(keys(local.kubernetes_headlamps)) : "${local.kubernetes_headlamps[name]}/oidc-callback"]
      post_logout_redirect_uris = [for name in sort(keys(local.kubernetes_headlamps)) : "${local.kubernetes_headlamps[name]}/"]
    }
  }

  # Name of the list claim written by zitadel_action.kubernetes_groups
  # (02-zitadel-kubernetes-groups-action.tf).
  kubernetes_groups_claim = "kubernetes_groups"
}

# Org lookup (default org `ZITADEL`) and the human users of users.auto.tfvars.
module "users" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/org-users?ref=v0.2.0"

  org_id                 = var.org_id
  users                  = var.users
  user_initial_passwords = var.user_initial_passwords # write-only, never in state
}

# Project `kubernetes`: roles k8s-admin / k8s-edit / k8s-view (lab-wide),
# the kubelogin and Headlamp apps, user grants from var.kubernetes_roles.
# The apiserver maps the roles to groups zitadel:<role>; ClusterRoleBindings
# in git decide what a role may do (06-oidc-rbac-clusterrolebindings.yaml).
module "kubernetes" {
  source = "git::https://github.com/stuttgart-things/zitadel-base-setup//modules/oidc-project?ref=v0.2.0"

  org_id       = module.users.org_id
  project_name = "kubernetes"
  roles        = var.kubernetes_project_roles # {"k8s-admin" = "Kubernetes Admin", ...}
  apps         = merge(local.kubernetes_app, local.kubernetes_headlamp_app)
  user_ids     = module.users.user_ids
  user_roles   = var.kubernetes_roles
}
