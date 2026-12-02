# Source: stuttgart-things/stuttgart-things
#   clusters/labul/vsphere/infra-sthings/zitadel-portal-config/main.tf (LabUL)
#
# ZITADEL puts project roles into a MAP claim:
#   "urn:zitadel:iam:org:project:roles": {"k8s-admin": {"<org id>": "<org domain>"}}
# The kube-apiserver can turn that into groups with CEL
# (05-apiserver-authentication-config.yaml). Apps that only accept a string or
# LIST claim cannot -- Kasten K10's groupClaim is one of them. This action
# copies the user's roles on the `kubernetes` project into the list claim
#   "kubernetes_groups": ["k8s-admin"]
# so the app can prefix them with zitadel: and get exactly the groups the
# apiserver builds.
resource "zitadel_action" "kubernetes_groups" {
  org_id          = module.users.org_id
  name            = "kubernetesGroups" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true # a broken script must not block every login of the org
  script          = <<-EOT
    function kubernetesGroups(ctx, api) {
      var grants = ctx.v1.user.grants;
      if (grants == undefined || grants.count == 0) {
        return;
      }
      var groups = [];
      grants.grants.forEach(function (grant) {
        if (grant.projectId !== '${module.kubernetes.project_id}') {
          return;
        }
        grant.roles.forEach(function (role) {
          groups.push(role);
        });
      });
      if (groups.length > 0) {
        api.v1.claims.setClaim('${local.kubernetes_groups_claim}', groups);
      }
    }
  EOT
}

# ONE resource per org, flow and trigger: it owns the complete action list of
# "pre userinfo creation". Further actions (argocdRoles, harborGroups,
# minioPolicy, ... in the real root) go into action_ids here -- a second
# zitadel_trigger_actions for the same trigger would overwrite this one.
resource "zitadel_trigger_actions" "pre_userinfo" {
  org_id       = module.users.org_id
  flow_type    = "FLOW_TYPE_CUSTOMISE_TOKEN"
  trigger_type = "TRIGGER_TYPE_PRE_USERINFO_CREATION"
  action_ids   = [zitadel_action.kubernetes_groups.id]
}
