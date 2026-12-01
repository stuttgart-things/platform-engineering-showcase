# Source: stuttgart-things/stuttgart-things
#   clusters/labul/vsphere/infra-sthings/zitadel-portal-config/main.tf (LabUL)
#   clusters/labda/vsphere/sthings-infra/zitadel-config/main.tf       (LabDA)
#
# ZITADEL puts project roles into a MAP claim
# (urn:zitadel:iam:org:project:roles); K10's groupClaim needs a LIST. This
# action copies the roles of the `kubernetes` project into the list claim
# kubernetes_groups. It runs in the pre_userinfo trigger (complement token
# flow), next to the existing actions.
resource "zitadel_action" "kubernetes_groups" {
  org_id          = module.users.org_id
  name            = "kubernetesGroups" # must equal the function name
  timeout         = "10s"
  allowed_to_fail = true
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
