#!/usr/bin/env bash
# The two identities with which GitHub may plan and change the network. Free.
#   scripts/pipeline.sh up      show the plan, ask, create or update
#   scripts/pipeline.sh test    check rights and trust as they are in Azure
#   scripts/pipeline.sh off     remove the trust: the pipeline can no longer sign in. "up" switches it on again
#   scripts/pipeline.sh plan    only show what would change
# shellcheck disable=SC2119 # show_plan without -destroy is meant
set -uo pipefail
STACK=pipeline
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
RG=rg-lz-pipeline

is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected: $2, found: ${3:-nothing})"; }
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

tests() {
  hdr "Tests, read-only"
  local o w id me x want sub
  sub=/subscriptions/$TF_VAR_subscription_id
  o=$(python3 -c 'import json,os; r=json.loads(os.environ["TF_VAR_repository"]); print("%s@%d/%s@%d" % (r["owner"], r["owner_id"], r["name"], r["id"]))')
  for w in plan apply; do
    id=id-lz-pipeline-$w
    [ "$w" = plan ] && want="repo:$o:ref:refs/heads/main" || want="repo:$o:environment:azure-network"
    x=$(az identity federated-credential list -g $RG --identity-name $id --query '[].subject' -o tsv 2>/dev/null)
    [ "$x" = "$want" ] && pass "$w: only GitHub can sign in, only from ${want##*"$o":}" || fail "$w: the trust in GitHub is not as expected"
    me=$(az identity show -g $RG -n $id --query principalId -o tsv 2>/dev/null)
    [ -n "$me" ] || { fail "$w: the identity was not found"; continue; }
    for _ in 1 2 3 4 5 6; do
      x=$(az role assignment list --assignee-object-id "$me" --all --query "[].[roleDefinitionName, scope, condition || '-']" -o tsv 2>/dev/null | python3 -c '
import sys
sub = sys.argv[1].lower(); out = []
for line in sys.stdin:
    role, scope, cond = line.rstrip("\n").split("\t"); s = scope.lower()
    place = "network group" if s == sub + "/resourcegroups/rg-lz-network" else "state container" if "/containers/" in s else "key" if "/keys/" in s else "ELSEWHERE"
    one = " (one file)" if "azure-landing-zone/network.tfstate" in cond else ""
    out.append("%s on %s%s" % (role, place, one))
print("; ".join(sorted(out)))' "$sub")
      [ -n "$x" ] && break; sleep "${PAUSE:-10}"
    done
    [ "$w" = plan ] && want="Key Vault Crypto User on key; Reader on network group; Storage Blob Data Reader on state container (one file)" || want="Key Vault Crypto User on key; Network Contributor on network group; Storage Blob Data Contributor on state container (one file)"
    is "$w has exactly these rights: $want" "$want" "$x"
  done
  hdr "Is Azure the same as the code?"
  tofu plan -input=false -no-color -detailed-exitcode >"$L" 2>&1 </dev/null; x=$?
  case $x in 0) pass "no differences";; 2) fail "Azure differs from the code:"; grep -E '^  # ' "$L" | mask | head -20;; *) fail "the plan could not be made"; why;; esac
}

case "${1:-}" in
plan) inputs; show_plan;;
up)
  inputs; show_plan
  if [ "$N" = 0 ]; then pass "everything is already in place"; else apply "This makes two identities and gives them the rights above. Free."; pass "created"; fi
  tests; finish "the pipeline can sign in without a password";;
test) inputs; tests; finish "the pipeline can sign in without a password";;
off)
  export TF_VAR_enabled=false; inputs; show_plan
  [ "$N" = 0 ] || apply "This removes the trust in GitHub."
  for w in plan apply; do is "$w: nobody can sign in" 0 "$(az identity federated-credential list -g $RG --identity-name id-lz-pipeline-$w --query 'length(@)' -o tsv 2>/dev/null)"; done
  finish "the pipeline is switched off, scripts/pipeline.sh up switches it on";;
*) echo "use: up, test, off or plan"; exit 1;;
esac
