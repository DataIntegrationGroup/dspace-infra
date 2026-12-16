# CI and deploys

Same pipeline as invenio-infra, without the coding-agent workflows.

| Workflow | When | What |
|---|---|---|
| `terraform.yml` | every PR and push to `main` | `fmt`, `validate` (no backend), `tflint`. No GCP access. |
| `terraform-plan.yml` | PRs touching `envs/` or `modules/` | `terraform plan` against real state, in the job summary: platform, then app if the platform is unchanged. Waits for a reviewer (`terraform-plan-pr` environment): plan reads state, and state holds the DB password. |
| `ui.yml` | PRs and pushes touching `ui/` | Builds the UI image with Docker (not pushed). No GCP access. |
| `deploy.yml` | push to `main` touching `ui/`, `envs/` or `modules/`, or by hand | Plans both stacks, then waits for a reviewer (`production`) and applies. When the platform changes, the app is planned and applied after the platform apply instead, so the reviewed summary shows only the platform plan. When `ui/` changed (or `build_ui` is ticked on a manual run) it builds the UI image in Cloud Build before the app apply, applies with the new `ui_image_tag`, and writes the tag into the `dspace-tfvars-app` secret. |

GitHub reaches GCP through Workload Identity Federation (`bootstrap/github_ci.tf`), no keys.
The gitignored `terraform.tfvars` files live in Secret Manager as `dspace-tfvars-platform` and
`dspace-tfvars-app`; `scripts/ci_tfvars.sh` moves them.

## One-time setup

### 1. GCP (a project owner, locally)

```bash
cd bootstrap
# terraform.tfvars: add  github_repository = "DataIntegrationGroup/dspace-infra"
terraform apply
terraform output github_actions_variables
```

Turn on the GKE control plane's DNS endpoint so GitHub-hosted runners (no fixed IP) can reach
the cluster:

```bash
# envs/prod/platform/terraform.tfvars:  gke_dns_endpoint = true
cd envs/prod/platform && terraform apply
```

Upload the tfvars CI should use:

```bash
scripts/ci_tfvars.sh push platform
scripts/ci_tfvars.sh push app
```

### 2. GitHub (a repository admin)

- **Variables** (Settings → Secrets and variables → Actions → Variables): the five values from
  `github_actions_variables`. Until they are set, the plan and deploy workflows skip.
- **Environments**: `terraform-plan-pr` (required reviewers), `terraform-plan` (branch `main`
  only), `production` (required reviewers, branch `main` only).
- **Branch protection on `main`**: require a PR, one review, and the `validate` and `tflint`
  checks.

## Known limits

- The apply job re-plans rather than applying the reviewed plan file (a saved plan would carry
  secrets into a workflow artifact).
- `bootstrap/` is never planned or applied by CI.
- `ci-plan` reads only secrets named `dspace-*`. Keep that prefix for any new secret CI must read.
