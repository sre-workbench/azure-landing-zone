#!/usr/bin/env bash
# Safety rules of the landing zone. Everything here is free and stays between sessions.
#   scripts/platform.sh up     show the plan, ask, create or update
#   scripts/platform.sh test   prove that the rules block and allow the right things
#   scripts/platform.sh plan   only show what would change
#   scripts/platform.sh down   remove everything this part made
# No IDs, addresses or secrets are printed.
set -uo pipefail
G=$'\e[1;32m'; R=$'\e[1;31m'; Y=$'\e[1;33m'; C=$'\e[1;36m'; X=$'\e[0m'; bad=0
pass() { printf '  %sPASS%s %s\n' "$G" "$X" "$1"; }
fail() { printf '  %sFAIL%s %s\n' "$R" "$X" "$1"; bad=1; }
stop() { fail "$1"; exit 1; }
hdr() { printf '\n%s== %s ==%s\n' "$C" "$1" "$X"; }
mask() { sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<id>/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/x.x.x.x/g; s#https://[a-z0-9-]+\.(vault\.azure\.net|blob\.core\.windows\.net)#https://<name>.\1#g'; }
cd "$(dirname "$0")/../platform" || exit 1
L=$(mktemp); PLAN=$(mktemp); trap 'rm -f "$L" "$PLAN"' EXIT
run() { "$@" >"$L" 2>&1 </dev/null || { mask < "$L" | grep -vE '^[[:space:]]*$|Still creating|Creation complete' | tail -n 25; return 1; }; }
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
  run tofu init -reconfigure -input=false -lockfile=readonly -no-color -backend-config="$BACKEND" -backend-config="key=azure-landing-zone/platform.tfstate" || stop "tofu init failed, nothing was changed"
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

apply() {
  printf '\n%s%s%s Type yes to continue: ' "$Y" "$1" "$X"; read -r a
  [ "$a" = yes ] || { echo "  Cancelled, nothing was changed."; exit 0; }
  echo "  Working, this can take some minutes."
  run tofu apply -input=false -no-color "$PLAN" || stop "Azure refused a step (shown above). Running the same command again is safe"
}

ID=/subscriptions/
nsg() {  # nsg <name> <region> <tags...>: ALLOWED, BLOCKED or ERROR; leaves nothing behind
  local n=$1 l=$2; shift 2
  if az network nsg create -g rg-lz-app -n "$n" -l "$l" ${1:+--tags "$@"} -o none >"$L" 2>&1 </dev/null; then
    az network nsg delete -g rg-lz-app -n "$n" >/dev/null 2>&1 </dev/null; echo ALLOWED
  elif grep -q RequestDisallowedByPolicy "$L"; then echo BLOCKED; else echo "error $(code)"; fi
}

code() { grep -oE '\([A-Z][A-Za-z]+\)|"code": ?"[A-Za-z]+' "$L" | head -1 | sed -E 's/.*[("]//; s/\)//'; }   # only the error name, no IDs

leftovers() {  # removes test resources that are still there, prints what stays
  local names n
  for _ in $(seq 1 12); do
    names=$(az resource list -g rg-lz-app --query '[].name' -o tsv 2>/dev/null) || { echo "could not be read"; return; }
    [ -n "$names" ] || return 0
    for n in $names; do
      case "$n" in
      nsg-test-*) az network nsg delete -g rg-lz-app -n "$n" >/dev/null 2>&1 </dev/null;;
      pip-test) az network public-ip delete -g rg-lz-app -n "$n" >/dev/null 2>&1 </dev/null;;
      esac
    done
    sleep "${PAUSE:-10}"
  done
  printf '%s\n' "$names" | paste -sd' '
}

tests() {
  hdr "Tests, only with free resources"
  az account show >/dev/null 2>&1 || stop "not logged in to Azure, run: az login --use-device-code"
  local s r t n l
  s=$(az account show --query id -o tsv); ID=$ID$s
  [ "$(az account management-group show -n mg-lz-workloads --expand --query "length(children[?name=='$s'])" -o tsv 2>/dev/null)" = 1 ] && pass "the subscription is under Workloads" || fail "the subscription is not under Workloads"
  [ "$(az group list --query "length([?starts_with(name, 'rg-lz-')])" -o tsv 2>/dev/null)" = 4 ] && pass "the four resource groups exist" || fail "not all four resource groups exist"
  echo "  waiting until the rules are active, up to 30 minutes (often 5 to 15)"
  r=ALLOWED
  for _ in $(seq 1 "${TRIES:-60}"); do r=$(nsg nsg-test-notag swedencentral); [ "$r" = ALLOWED ] || break; sleep "${PAUSE:-30}"; done
  [ "$r" = BLOCKED ] && pass "blocked: a resource without tags" || fail "not blocked: a resource without tags ($r)"
  # Azure itself refuses new customers in some regions, before our rule is asked. So try a few.
  for l in germanywestcentral francecentral norwayeast northeurope; do
    r=$(nsg nsg-test-region "$l" env=lab owner=platform); echo "    region test in $l: $r"
    case "$r" in BLOCKED|ALLOWED) break;; esac
  done
  [ "$r" = BLOCKED ] && pass "blocked: another region" || fail "not proven: another region is blocked ($r)"
  if az network public-ip create -g rg-lz-app -n pip-test -l swedencentral --sku Standard --tags env=lab owner=platform -o none >"$L" 2>&1 </dev/null; then
    az network public-ip delete -g rg-lz-app -n pip-test >/dev/null 2>&1 </dev/null; fail "not blocked: a public address (it was removed again)"
  elif grep -q RequestDisallowedByPolicy "$L"; then pass "blocked: a public address"; else fail "the public address test gave another error"; mask < "$L" | tail -n 3; fi
  r=$(nsg nsg-test-good swedencentral env=lab owner=platform)
  [ "$r" = ALLOWED ] && pass "allowed: a resource that follows the rules" || { fail "a correct resource was not allowed ($r)"; mask < "$L" | tail -n 3; }
  r=$(leftovers); [ -z "$r" ] && pass "the tests left nothing behind" || fail "still in rg-lz-app: $r"
  t=$(az rest --method get --url "https://management.azure.com$ID/resourceGroups/rg-aks-lab-state/providers/Microsoft.Authorization/policyAssignments?api-version=2023-04-01&\$filter=atScope()" --query "value[?starts_with(name, 'lz-')].[name, properties.enforcementMode]" -o tsv 2>"$L") && r="read" || r="unread"
  t=$(printf '%s' "$t" | tr '\t\n' ' ;')
  if [ "$r" = unread ]; then fail "the rules on aks-lab could not be read ($(code))"
  else
    case "$t" in *Default*) fail "a blocking rule applies to aks-lab: $t";; *) pass "nothing blocks aks-lab";; esac
    case "$t" in *DoNotEnforce*) pass "aks-lab is measured by the report-only rule";; *) fail "the report-only rule is not visible on aks-lab yet (${t:-no landing zone rule seen})";; esac
  fi
  n=$(az consumption budget list --query "length([?name=='budget-lz-monthly'])" -o tsv 2>/dev/null)
  [ "$n" = 1 ] && pass "the budget exists" || fail "the budget was not found"
}

finish() { if [ "$bad" = 0 ]; then printf '\n%sALL PASS%s  nothing here costs money\n' "$G" "$X"; else printf '\n%sNOT ALL PASS%s send this output\n' "$R" "$X"; exit 1; fi; }

case "${1:-}" in
plan) prepare; show_plan;;
up)
  prepare; show_plan
  if [ "$N" = 0 ]; then pass "everything is already in place"; else apply "This creates free rules and empty resource groups."; pass "created"; fi
  tests; finish;;
test) tests; finish;;
down) prepare; show_plan -destroy; [ "$N" = 0 ] || apply "This removes all of the above. The subscription goes back to the top group."; pass "nothing from this part is left";;
*) echo "use: up, test, plan or down"; exit 1;;
esac
