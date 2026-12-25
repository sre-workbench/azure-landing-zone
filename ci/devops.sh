#!/usr/bin/env bash
# The part of azure-pipelines.yml that reaches Azure:  ci/devops.sh plan | apply <plan file>
# The task AzureCLI@2 gives idToken, servicePrincipalId and tenantId: a short-lived proof, not a password.
set -euo pipefail
export RUNNER_TEMP=$AGENT_TEMPDIRECTORY PATH="$AGENT_TEMPDIRECTORY/bin:$PATH"
export ARM_USE_OIDC=true ARM_USE_AZUREAD=true ARM_USE_CLI=false TF_VAR_in_pipeline=true
export ARM_OIDC_TOKEN=${idToken:?} ARM_CLIENT_ID=${servicePrincipalId:?} ARM_TENANT_ID=${tenantId:?}
unset ARM_SUBSCRIPTION_ID # only the provider needs it, through TF_VAR_subscription_id
file="$RUNNER_TEMP/network.tfplan"
say() { echo "##vso[task.setvariable variable=$1;isOutput=true]$2"; }

case "${1:-}" in
plan)
  if { STATE=platform ci/tofu.sh network init && ci/tofu.sh network state pull; } > /dev/null; then
    echo "The pipeline can read the state of another part."; exit 1
  fi
  grep -qE 'AuthorizationPermissionMismatch|403' "$RUNNER_TEMP/tofu.log" || { echo "Refused, but not for the expected reason."; exit 1; }
  echo "The state of another part is refused, as it should be."
  ci/tofu.sh network init
  ci/tofu.sh network plan -lock=false -out="$file"
  tofu -chdir=network show -json "$file" | python3 ci/plan_names.py "$RUNNER_TEMP/changes" | tee "$RUNNER_TEMP/plan.md"
  python3 -c 'import json, sys; p = json.load(open(sys.argv[1], encoding="utf-8")); sys.exit(0 if p.get("encrypted_data") and "azurerm" not in json.dumps(p) else "The plan is not encrypted.")' "$file"
  echo "##vso[task.uploadsummary]$RUNNER_TEMP/plan.md"
  say changes "$(cat "$RUNNER_TEMP/changes")"
  say sha256 "$(sha256sum "$file" | cut -d' ' -f1)"
  ;;
apply)
  echo "${EXPECTED:?}  $2" | sha256sum -c --quiet || { echo "This is not the approved plan, nothing was changed."; exit 1; }
  echo "It is the approved plan."
  ci/tofu.sh network init
  ci/tofu.sh network apply "$2"
  grep -E '^Apply complete' "$RUNNER_TEMP/tofu.log"
  ci/tofu.sh network plan -detailed-exitcode
  echo "Azure is now the same as the code."
  ;;
*) echo "use: plan or apply"; exit 1 ;;
esac
