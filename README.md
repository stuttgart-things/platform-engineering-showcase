# stuttgart-things/platform-engineering-showcase

Composable infrastructure for fast-moving teams

The folders below are ordered along the demo story: build a cluster, provision
infrastructure, build and deliver software, log in, enforce policy, back up, and finally
offer it all through a portal.

| # | Folder | Story step | What it shows | Status | Last changed |
|---|--------|------------|---------------|--------|--------------|
| 1 | 🧑‍🔬 [KIND](./kind/README.md) | Bootstrap | Local Kubernetes clusters (Docker nodes) rendered with KCL | current | 2025-11-03 |
| 2 | 🧰 [Taskfile](./Taskfile.yaml) · [taskfiles/](./taskfiles/README.md) | Bootstrap | Interactive cluster bootstrap (see below) and helper tasks (flux, k3s, dagger shell, tekton runs) | current | 2026-12-02 · 2026-11-29 |
| 3 | 📚 [bundles/](./bundles/platform.yaml.gotmpl) | Bootstrap | Central platform helmfile (cilium, openebs, tekton, crossplane), used by `task deploy-platform` | current | 2026-07-03 |
| 4 | 🛳️ [CROSSPLANE](./crossplane/README.md) | Infrastructure | Crossplane core, in-cluster providers, k3s claim API, Postgres DB composition | current | 2026-11-29 |
| 5 | 🐄 [harvester/](./harvester/demo_00_harvester.md) | Infrastructure | Harvester VM definition and Packer-built Ubuntu image | experimental | 2026-07-01 |
| 6 | 🥾 [tinkerbell/](./tinkerbell/testing/README.md) | Infrastructure | Bare-metal provisioning with Tinkerbell (PXE stack on VMware Workstation) | experimental | 2025-10-13 |
| 7 | 📦 [DAGGER](./dagger/README.md) | Build | Programmable CI/CD in containers (Python lint/build example) | experimental | 2025-10-27 |
| 8 | 🔧 [tekton/](./tekton/base/README.md) | Build | Tekton base install, Gitea push triggers, commit status dashboard, air-gap image mirrors | experimental | 2026-02-03 |
| 9 | 🚦 [ARGOCD](./argocd/README.md) | GitOps | Argo CD; today deployed from the [stuttgart-things/argocd](https://github.com/stuttgart-things/argocd) catalog | legacy | 2025-08-06 |
| 10 | 🚚 [KARGO](./kargo/README.md) | GitOps | Progressive delivery / promotion on top of Argo CD | legacy | 2025-08-06 |
| 11 | 🪪 [ZITADEL](./zitadel/README.md) | Identity | One IdP per lab: OIDC clients as Crossplane XR, Vault -> ESO, apiserver OIDC + `zitadel:` RBAC | current | 2026-12-02 |
| 12 | 🛡️ [kyverno/](./kyverno/policies/README.md) | Policy | Kyverno install and example policies (secret use case, Postgres DB) | experimental | 2025-09-17 |
| 13 | 💾 [KASTEN](./kasten/README.md) | Backup | Veeam Kasten K10 via Flux, HTTPRoute, ZITADEL SSO, S3 target; backup/restore examples | current, tested 2026-12-01 (oidc-test1) | 2026-12-01 |
| 14 | 🛠️ [BACKSTAGE](./backstage/README.md) | Portal | Scaffolder template (Python app) and GitHub sign-in for a local Backstage | legacy | 2026-07-01 |
| 15 | 🎞️ [slides/](./slides/README.md) | Presenting | Slide decks served by nginx from OCI image volumes (IDP, Dagger) | legacy | 2025-08-05 |
| 16 | 🧪 [tests/](./tests/compose-stack/README.md) | Misc | Docker Compose test stack (Traefik, whoami) and a VolumeClaim sample | experimental | 2026-02-04 |
| 17 | 📎 `prs/` | Misc | `prs/stuttgart-things` is a bare gitlink (no `.gitmodules`), not usable content | legacy | 2025-10-27 |

**Status:** *current* -- maintained and matching how the labs run today; *experimental* -- a
working demo that is not kept in sync with the labs; *legacy* -- kept for reference, superseded
or outdated. **Last changed** is the date of the folder's last commit (`git log -1 -- <folder>`,
Renovate bumps included). Only `kasten/` has a recorded test run.

Keycloak was removed in favour of ZITADEL; its old setup is in the git history.

## Conventions for new folders

New showcase folders follow the layout of [`kasten/`](./kasten/README.md):

- **One `README.md` per folder** with these sections:
  - *what* -- what it shows and where it fits in the story above
  - *prerequisites* -- clusters, CLIs, secrets that must exist (never the secret values)
  - *deploy* -- copy-paste commands
  - *verify* -- commands that prove it works, with the expected result
  - *cleanup* -- how to remove everything again
- **Examples as numbered manifests** (`01-namespace.yaml`, `02-workload.yaml`, ...) in the
  order they are applied, plus a `kustomization.yaml` so `kubectl apply -k <folder>` works.
- **Copies from other repos** start with a `# Source:` line naming the origin path.
- **No credentials** in examples: show the shape of a Secret (`*.example.yaml`) or where it
  comes from (Vault/ESO, SOPS).
- Add the folder to the table above with status and story step.

## Cluster Bootstrap

Build a cluster from scratch with the interactive [`Taskfile`](./Taskfile.yaml) (gum-driven,
step-by-step confirmations). Two tiers: a **substrate** (any cluster type) and a **profile**
(the cluster TYPE). `task bootstrap` runs substrate → chosen profile(s); each profile installs
exactly the platform pieces it needs.

```bash
task bootstrap              # substrate → gum-choose profile(s) [machinery, …]
```

### Machinery cluster (VM builder)

`task profile-machinery` runs steps 2–6 below in order (or run any task standalone):

| # | Task | What it installs |
|---|------|------------------|
| 1 | `create-kind-cluster` | **substrate** — kind cluster + cilium CNI (free-port defaults, collision guard) |
| 2 | `deploy-sops-operator` | cert-manager (only if missing) + sops-secrets-operator + age-key Secret (`crossplane-system`, `tekton-ci`) |
| 3 | `deploy-tekton` | OpenEBS local-pv storage (gum-confirmed) + Tekton operator/pipeline |
| 4 | `deploy-crossplane` | Crossplane core → providers → functions/config → provider-configs (waited, no CRD race) |
| 5 | `deploy-configurations` | vspherevm/proxmoxvm Configuration package(s) + wait for their provider CRDs |
| 6 | `deploy-capabilities` | per-env EnvironmentConfig + ClusterProviderConfig + creds (env-map `labul`/`labda`; backend `none`\|`eso`\|`sops`) |

Once built, apply a `NativeVsphereVM` XR with `spec.environmentConfig: labul` and Crossplane
provisions a VM in vSphere; add `spec.ansible.enabled: true` to run an Ansible base-OS playbook
via Tekton. `deploy-capabilities` can enable **multiple environments at once** (labul **and**
labda on one cluster). Add a new cluster type as a `profile-<name>` task and list it in `bootstrap`.

> The `sops` credentials backend needs the project age private key in your environment —
> `export SOPS_AGE_KEY=…` before `deploy-sops-operator` / `deploy-capabilities`.

Tear down with `task destroy-kind-cluster` — it warns on orphaned Crossplane-managed VMs and
prunes the leftover kubeconfig.

## AUTHORS

```yaml
---
project:
  name: platform-engineering-showcase
  description: composable infrastructure for fast-moving teams
  license: Apache
  created: 2025-08-01
  tags: [devops, dagger, backstage, crossplane, kubernetes]
  maintainers:
    - name: Patrick Hermann
      handle: stuttgart-things
      location: DE
      roles: [lead, design, integrator]
```
