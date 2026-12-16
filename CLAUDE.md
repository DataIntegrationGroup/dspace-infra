# CLAUDE.md

## What this repository is

Terraform that runs DSpace 10 on Google Cloud for the New Mexico Bureau of Geology and Mineral
Resources, as the replacement for the GeoInfo publications pages. It follows
[invenio-infra](https://github.com/DataIntegrationGroup/invenio-infra)'s layout and
conventions; when in doubt, do what that repository does. `README.md` is the reference.

| Path | What | How it reaches production |
|---|---|---|
| `bootstrap/` | APIs, state bucket, CI identities. Local state. | A person applies it. Never CI. |
| `modules/`, `envs/prod/platform/` | GCP: network, GKE Autopilot, Cloud SQL, IP and certificate | `deploy.yml` on merge |
| `envs/prod/app/` | Kubernetes: DSpace backend, Angular UI, Solr, Gateway | `deploy.yml` on merge |
| `ui/` | UI image: dspace-angular + the NMBGMR theme (`ui/README.md`) | Cloud Build, then the app apply (`deploy.yml`) |

## Verify

```bash
scripts/check.sh   # fmt, validate (no backend), tflint
```

## Rules

- **No GCP access.** Don't run `terraform plan/apply/import/state`, `gcloud` or `kubectl`. The
  plan comes from CI.
- **Never commit** `*.tfvars` (only `*.tfvars.example`), state, `backend.hcl`, keys or tokens.
  New settings go in `variables.tf` with a safe default and an example line.
- **Protect stateful resources**: the Cloud SQL instance, the GKE cluster, the assetstore and
  Solr volumes, the static IP and the certificate map. Don't lower `deletion_protection` or
  change the `dspace-retain` storage class's reclaim policy.
- Keep the backend and Solr images on the same DSpace release, and the UI (`ui/Dockerfile`
  `DSPACE_ANGULAR_VERSION`) on the same major version.
- The UI theme is checked by building it: `docker build ui/` (the `ui` workflow does this on
  PRs). Text a person reads must meet WCAG 2.2 AA (contrast, focus, 24 px targets, labels).
- IAM: narrowest role on the narrowest resource, with a comment saying why.
- Short comments that say *why*; `set -euo pipefail` in shell scripts; `terraform fmt`.
