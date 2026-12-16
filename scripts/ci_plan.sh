#!/usr/bin/env bash
# terraform plan for the plan/deploy workflows: run in envs/prod/<stack> after init. Writes
# the plan to the job summary and changed=true|false to $GITHUB_OUTPUT. Extra arguments go to
# terraform plan (e.g. -var name=value). Never takes the state lock: ci-plan can't.
#
# Usage (from envs/prod/<stack>):  ../../../scripts/ci_plan.sh <stack> [terraform plan args]
set -euo pipefail

stack=${1:?stack}; shift
out=$(mktemp)

code=0
terraform plan -input=false -lock=false -no-color -detailed-exitcode "$@" >"$out" 2>&1 || code=$?
cat "$out"

case $code in
  0) changed=false; headline="No changes." ;;
  2) changed=true
     # An outputs-only plan has no "Plan:" line.
     headline=$(grep -E '^Plan: ' "$out" | tail -1 || true)
     headline=${headline:-Changes to outputs only.} ;;
  *) changed=error; headline="**terraform plan failed** (exit $code)" ;;
esac

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "changed=$changed" >>"$GITHUB_OUTPUT"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  # GitHub caps a step summary at 1 MiB; keep the tail, where the changes and errors are.
  {
    echo "### terraform plan: \`$stack\`"
    echo
    echo "$headline"
    echo
    echo "<details><summary>Plan output</summary>"
    echo
    echo '```'
    sed -n '/Terraform will perform\|Terraform used the selected\|Changes to Outputs\|No changes\|Error:/,$p' "$out" | tail -c 900000
    echo '```'
    echo "</details>"
  } >>"$GITHUB_STEP_SUMMARY"
fi

rm -f "$out"
[ "$code" -eq 0 ] || [ "$code" -eq 2 ]
