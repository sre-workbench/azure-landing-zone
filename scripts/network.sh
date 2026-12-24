#!/usr/bin/env bash
# Network of the landing zone: hub, app and data networks with their traffic rules.
#   scripts/network.sh up      show the plan, ask, create or update
#   scripts/network.sh test    check the network as it is in Azure
#   scripts/network.sh plan    only show what would change
#   scripts/network.sh down    remove the network
set -uo pipefail
STACK=network
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
RG=rg-lz-network
exec 3>&2

az() {  # every use here only reads, so an unanswered question is asked again
  local i
  for i in 1 2 3; do command az "$@" 2>"$L" && return 0; [ "$i" = 3 ] || sleep 5; done
  printf '  Azure did not answer: %s\n' "$(mask < "$L" | grep . | head -n 1 | cut -c1-200)" >&3; return 1
}

is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected $2, found ${3:-nothing})"; }

tests() {
  hdr "Tests, read-only"
  local n v x
  is "three networks exist" 3 "$(az network vnet list -g $RG --query "length([?starts_with(name, 'vnet-lz-')])" -o tsv 2>/dev/null)"
  n=0
  for v in hub app data; do
    x=$(az network vnet peering list -g $RG --vnet-name "vnet-lz-$v" --query "length([?peeringState=='Connected'])" -o tsv 2>/dev/null); n=$((n + ${x:-0}))
    x=$(az network vnet subnet list -g $RG --vnet-name "vnet-lz-$v" --query "[length(@), length([?networkSecurityGroup!=null])]" -o tsv 2>/dev/null | paste -sd' ')
    is "every subnet of $v has traffic rules" "1 1" "$x"
  done
  is "all six links between the networks are connected" 6 "$n"
  for x in shared apps postgresql; do
    is "$x refuses everything else, in and out" 2 "$(az network nsg rule list -g $RG --nsg-name "nsg-lz-$x" --query "length([?access=='Deny' && protocol=='*' && sourceAddressPrefix=='*' && destinationAddressPrefix=='*' && destinationPortRange=='*' && priority==\`4000\`])" -o tsv 2>/dev/null)"
  done
  x=$(az network nsg rule list -g $RG --nsg-name nsg-lz-postgresql --query "[?access=='Allow' && direction=='Inbound'].name" -o tsv 2>/dev/null | sort | paste -sd' ')
  is "only the app network and the database itself may reach the database" "in-apps in-self" "$x"
  x=$(az network nsg rule show -g $RG --nsg-name nsg-lz-postgresql -n in-apps --query "[destinationPortRange, join(' ', destinationPortRanges || \`[]\`)]" -o tsv 2>/dev/null | grep -vx None | paste -sd' ' | sed 's/^ *//; s/ *$//')
  is "the app network may only use the database port" 5432 "$x"
  is "there are no public addresses" 0 "$(az network public-ip list -g $RG --query 'length(@)' -o tsv 2>/dev/null)"
  prepare; hdr "Is Azure the same as the code?"
  tofu plan -input=false -no-color -detailed-exitcode >"$L" 2>&1 </dev/null; x=$?
  case $x in 0) pass "no differences";; 2) fail "Azure differs from the code:"; grep -E '^  # .* (will|must)|^ +[-+] name +=' "$L" | mask | head -20;; *) fail "the plan could not be made"; mask < "$L" | tail -n 10;; esac
}

COST="only links count data, cents at most"
case "${1:-}" in
plan) prepare; show_plan;;
up)
  prepare; show_plan
  if [ "$N" = 0 ]; then pass "everything is already in place"; else apply "This creates empty networks and rules. They are free without traffic."; pass "created"; fi
  tests; finish "$COST";;
test) tests; finish "$COST";;
down) prepare; show_plan -destroy; [ "$N" = 0 ] || apply "This removes the whole network."; pass "nothing from this part is left";;
*) echo "use: up, test, plan or down"; exit 1;;
esac
