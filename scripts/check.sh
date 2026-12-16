#!/usr/bin/env bash
# The repository's one verification command; CI (.github/workflows/terraform.yml) runs the
# same checks. Needs no GCP credentials and touches no Terraform state.
#
# Usage:  scripts/check.sh   Terraform fmt, validate (no backend), tflint
#
# Needs terraform (version in .terraform-version); tflint is run when installed and skipped
# with a notice otherwise.
set -euo pipefail
cd "$(dirname "$0")/.."

STACKS=(bootstrap envs/prod/platform envs/prod/app)

command -v terraform >/dev/null || { echo "terraform not found (want $(cat .terraform-version))" >&2; exit 1; }
echo "== terraform fmt"
terraform fmt -check -recursive -diff
for stack in "${STACKS[@]}"; do
  echo "== terraform validate: $stack"
  (cd "$stack" && terraform init -backend=false -input=false >/dev/null && terraform validate)
done
if command -v tflint >/dev/null; then
  echo "== tflint"
  tflint --init >/dev/null
  tflint --recursive --config "$PWD/.tflint.hcl"
else
  echo "== tflint not installed; skipped (CI runs it)"
fi
echo "== all checks passed"
