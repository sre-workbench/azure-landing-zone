#!/usr/bin/env bash
# Safety rules of the landing zone. Everything here is free and stays between sessions.
#   scripts/platform.sh up     show the plan, ask, create or update
#   scripts/platform.sh test   prove that the rules block and allow the right things
#   scripts/platform.sh plan   only show what would change
#   scripts/platform.sh down   remove everything this part made
set -uo pipefail
STACK=platform
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

ID=/subscriptions/
REGION=$(sed -n '/^variable "location"/,/^}/s/.*default *= *"\(.*\)"/\1/p' variables.tf)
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
  for _ in $(seq 1 "${TRIES:-60}"); do r=$(nsg nsg-test-notag "$REGION"); [ "$r" = ALLOWED ] || break; sleep "${PAUSE:-30}"; done
  [ "$r" = BLOCKED ] && pass "blocked: a resource without tags" || fail "not blocked: a resource without tags ($r)"
  # Azure itself refuses new customers in some regions, before our rule is asked. So try a few.
  # After a change of region the old rule can stay active for a while, so "allowed" is asked again.
  for l in swedencentral norwayeast northeurope; do
    [ "$l" != "$REGION" ] || continue
    for _ in $(seq 1 "${TRIES:-60}"); do r=$(nsg nsg-test-region "$l" env=lab owner=platform); [ "$r" = ALLOWED ] || break; sleep "${PAUSE:-30}"; done
    echo "    region test in $l: $r"
    case "$r" in BLOCKED|ALLOWED) break;; esac
  done
  [ "$r" = BLOCKED ] && pass "blocked: another region" || fail "not proven: another region is blocked ($r)"
  if az network public-ip create -g rg-lz-app -n pip-test -l "$REGION" --sku Standard --tags env=lab owner=platform -o none >"$L" 2>&1 </dev/null; then
    az network public-ip delete -g rg-lz-app -n pip-test >/dev/null 2>&1 </dev/null; fail "not blocked: a public address (it was removed again)"
  elif grep -q RequestDisallowedByPolicy "$L"; then pass "blocked: a public address"; else fail "the public address test gave another error"; mask < "$L" | tail -n 3; fi
  for _ in $(seq 1 "${TRIES:-60}"); do r=$(nsg nsg-test-good "$REGION" env=lab owner=platform); [ "$r" = BLOCKED ] || break; sleep "${PAUSE:-30}"; done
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

case "${1:-}" in
plan) prepare; show_plan;;
up)
  prepare; show_plan
  if [ "$N" = 0 ]; then pass "everything is already in place"; else apply "This creates free rules and empty resource groups."; pass "created"; fi
  tests; finish "nothing here costs money";;
test) tests; finish "nothing here costs money";;
down) prepare; show_plan -destroy; [ "$N" = 0 ] || apply "This removes all of the above. The subscription goes back to the top group."; pass "nothing from this part is left";;
*) echo "use: up, test, plan or down"; exit 1;;
esac
