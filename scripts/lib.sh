# shellcheck shell=bash
# Shared by the scripts in this folder. Set STACK (the folder with the code) before sourcing.
# No IDs, addresses or secrets are printed.
: "${STACK:?set STACK first}"
G=$'\e[1;32m'; R=$'\e[1;31m'; Y=$'\e[1;33m'; C=$'\e[1;36m'; X=$'\e[0m'; bad=0
pass() { printf '  %sPASS%s %s\n' "$G" "$X" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$R" "$X" "$1"; bad=1; }
stop() { fail "$1"; exit 1; }
hdr() { printf '\n%s== %s ==%s\n' "$C" "$1" "$X"; }
mask() { sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<id>/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/x.x.x.x/g; s#https://[a-z0-9-]+\.(vault\.azure\.net|blob\.core\.windows\.net)#https://<name>.\1#g'; }
cd "$(dirname "${BASH_SOURCE[0]}")/../$STACK" || exit 1
L=$(mktemp); PLAN=$(mktemp); trap 'rm -f "$L" "$PLAN"' EXIT
why() { mask < "$L" | grep -vE '^[[:space:]]*$|(Creating|Destroying|Modifying|Reading)\.\.\.|Still |(Creation|Destruction|Read) complete' | tail -n 25; }   # the last command's error
run() { "$@" >"$L" 2>&1 </dev/null || { why; return 1; }; }
BACKEND=${LZ_BACKEND:-$HOME/repos/aks-lab/backend.hcl}   # same state storage as aks-lab, own file in it

prepare() {
  hdr "Preparing"
  az account show >/dev/null 2>&1 || stop "not logged in to Azure, run: az login --use-device-code"
  # Not through ARM_SUBSCRIPTION_ID: the Key Vault key provider would hand it to the Azure CLI, which refuses it.
  unset ARM_SUBSCRIPTION_ID
  TF_VAR_subscription_id=$(az account show --query id -o tsv); export TF_VAR_subscription_id
  TF_VAR_state_vault_uri=$(az keyvault list -g rg-aks-lab-state --query '[0].properties.vaultUri' -o tsv 2>/dev/null); export TF_VAR_state_vault_uri
  [ -n "$TF_VAR_subscription_id" ] && [ -n "$TF_VAR_state_vault_uri" ] || stop "the state key vault was not found"
  [ -f "$BACKEND" ] || stop "backend.hcl of aks-lab was not found"
  run tofu init -reconfigure -input=false -lockfile=readonly -no-color -backend-config="$BACKEND" -backend-config="key=azure-landing-zone/$STACK.tfstate" || stop "tofu init failed, nothing was changed"
  pass "state storage and key are reachable"
}

show_plan() {  # show_plan [-destroy]; prints the number of changes in N
  run tofu plan "$@" -input=false -no-color -out="$PLAN" || stop "tofu plan failed, nothing was changed"
  hdr "Plan (names only)"
  tofu show -json "$PLAN" 2>/dev/null | python3 -c '
import json, sys
c = [(",".join(r["change"]["actions"]), r["address"]) for r in json.load(sys.stdin).get("resource_changes", []) if r["change"]["actions"] not in (["no-op"], ["read"])]
for a, n in c: print("  %-14s %s" % (a, n))
print("  %d change(s)" % len(c))' | tee "$L"
  N=$(sed -n 's/^  \([0-9]*\) change(s)$/\1/p' "$L"); [ -n "$N" ] || stop "the plan could not be read, nothing was changed"
}

confirm() {  # keys pressed before the question do not count
  local a
  if [ -t 0 ]; then while read -r -s -t 0.1 -n 1; do :; done; fi
  printf '\n%s%s%s Type yes to continue: ' "$Y" "$1" "$X"; read -r a
  [ "$a" = yes ] || { echo "  Cancelled, nothing was changed."; exit 0; }
}

apply() {
  confirm "$1"
  echo "  Working, this can take some minutes."
  run tofu apply -input=false -no-color "$PLAN" || stop "Azure refused a step (shown above). Running the same command again is safe"
}

finish() { if [ "$bad" = 0 ]; then printf '\n%sALL PASS%s  %s\n' "$G" "$X" "$1"; else printf '\n%sNOT ALL PASS%s send this output\n' "$R" "$X"; exit 1; fi; }

BICEP=v0.50.24
# Bicep needs no language library this way, which a small Linux often does not have. The result is the same.
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
need_bicep() {  # need_bicep <file>
  az bicep version 2>/dev/null | grep -qF "${BICEP#v}" || run az bicep install --version $BICEP || stop "Bicep $BICEP could not be installed"
  run az bicep lint --file "$1" || stop "the Bicep code has a problem"
  pass "Bicep ${BICEP#v} is ready, the code is clean"
}

ask_email() {  # sets EMAIL without showing it
  local AGAIN
  while :; do
    printf '\n  Email address for the alerts. You do not see what you type. It only goes to Azure: '; read -rs EMAIL || stop "no address was given"
    printf '\n  The same address again: '; read -rs AGAIN || stop "no address was given"; echo
    [ "$EMAIL" = "$AGAIN" ] || { echo "  The two are not the same."; continue; }
    [[ $EMAIL =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] && break; echo "  That is not a complete email address."
  done
}

# The values that the stack "pipeline" needs, for pipeline.sh and devops.sh.
hcl() { sed -n "s/^ *$1 *= *\"\(.*\)\" *\$/\1/p" "$BACKEND" | head -n 1; }

inputs() {
  local full
  prepare
  TF_VAR_state_account=$(hcl storage_account_name); TF_VAR_state_container=$(hcl container_name); TF_VAR_state_group=rg-aks-lab-state
  export TF_VAR_state_account TF_VAR_state_container TF_VAR_state_group
  [ -n "$TF_VAR_state_account" ] && [ -n "$TF_VAR_state_container" ] || stop "the names of the state storage were not found in backend.hcl"
  full=$(git config remote.origin.url | sed -E 's#^.*github\.com[:/]##; s#\.git$##')
  TF_VAR_repository=$(curl -fsS -m 20 "https://api.github.com/repos/$full" 2>/dev/null | python3 -c '
import json, sys
r = json.load(sys.stdin)
print(json.dumps({"owner": r["owner"]["login"], "owner_id": r["owner"]["id"], "name": r["name"], "id": r["id"]}))' 2>/dev/null)
  [ -n "$TF_VAR_repository" ] || stop "GitHub did not give the numbers of this repository"
  export TF_VAR_repository; pass "the permanent numbers of $full are known"
}
