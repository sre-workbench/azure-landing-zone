#!/usr/bin/env bash
# The same deployment from Azure DevOps (azure-pipelines.yml), next to the one in GitHub. Free. No password is stored.
#   scripts/devops.sh up      show what is made, ask, create or update
#   scripts/devops.sh test    check rights, trust and approval as they are, read-only
#   scripts/devops.sh try     prove it: a harmless rule by hand, the pipeline plans, you approve, the rule is gone
#   scripts/devops.sh off     remove the trust, the connections and the variables. Code and old runs stay
# shellcheck disable=SC2119 # show_plan without -destroy is meant
set -uo pipefail
STACK=pipeline
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
RG=rg-lz-pipeline; NET=rg-lz-network; NSG=nsg-lz-shared; RULE=watch-test; MINE=0
ORG=${LZ_DEVOPS_ORG:-sre-workbench}; PROJECT=azure-landing-zone; NAME=azure-network
API=${LZ_DEVOPS_API:-https://dev.azure.com}/$ORG; V=api-version=7.1; VP=api-version=7.1-preview.1
H=$(mktemp) # the sign-in for Azure DevOps, only readable by you and gone at the end

is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected: $2, found: ${3:-nothing})"; }
rule() { az network nsg rule list -g $NET --nsg-name $NSG --query "length([?name=='$RULE'])" -o tsv 2>/dev/null; }
del() { local i; for i in 1 2 3; do run az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE; [ "$(rule)" = 0 ] && return 0; sleep "${PAUSE:-10}"; done; return 1; }
# shellcheck disable=SC2329 # called by the trap
bye() {
  rm -f "$L" "$PLAN" "$H"
  [ "$MINE" = 1 ] || return
  MINE=0; [ "$(rule)" = 0 ] && return
  if del; then echo "  The test rule is removed."; else printf '\n%sThe test rule could not be removed.%s Run: az network nsg rule delete -g %s --nsg-name %s -n %s\n' "$R" "$X" $NET $NSG $RULE; fi
}
trap bye EXIT; trap 'exit 130' INT TERM

token() { az account get-access-token --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv 2>/dev/null </dev/null; }
api() {  # api <method> <path> [body]: prints the answer, or shows the error and returns 1
  local code
  [ -n "$(find "$H" -mmin -20 -size +0 2>/dev/null)" ] || printf 'Authorization: Bearer %s\n' "$(token)" > "$H"
  code=$(printf '%s' "${3:-}" | curl -sS -m 60 -X "$1" -H @"$H" -H 'Content-Type: application/json' -H 'X-TFS-FedAuthRedirect: Suppress' ${3:+--data-binary @-} -o "$L" -w '%{http_code}' "$API/$2" 2>/dev/null)
  case "$code" in 200 | 201 | 204) cat "$L";; *) { echo "  Azure DevOps answered $code"; why | cut -c1-400; } >&2; return 1;; esac
}
get() {  # get a.0.b: one value from the JSON on the input, nothing when it is not there
  python3 -c '
import json, sys
d = json.load(sys.stdin)
for k in sys.argv[1].split("."): d = d[int(k)] if isinstance(d, list) else d[k]
print(d)' "$1" 2>/dev/null
}
json() { python3 -c 'import json, os, sys; e = os.environ; a = sys.argv; print(json.dumps('"$1"'))' "${@:2}"; }
endpoint() { api GET "$PROJECT/_apis/serviceendpoint/endpoints?endpointNames=$NAME-$1&$V"; }
group() { api GET "$PROJECT/_apis/distributedtask/variablegroups?groupName=$NAME&$V" | get value.0.id; }
environment() { api GET "$PROJECT/_apis/distributedtask/environments?name=$NAME&$V" | get value.0.id; }
pipeline() {
  api GET "$PROJECT/_apis/pipelines?$V" | python3 -c '
import json, sys
print(*[p["id"] for p in json.load(sys.stdin)["value"] if p["name"] == sys.argv[1]][:1])' $NAME 2>/dev/null
}
checks() { api GET "$PROJECT/_apis/pipelines/checks/configurations?resourceType=endpoint&resourceId=$1&\$expand=settings&$VP"; }
client() { az identity show -g $RG -n "id-lz-pipeline-$1" --query clientId -o tsv 2>/dev/null; }

connect() {
  hdr "Azure DevOps"
  local p
  [ -n "$(token)" ] || stop "the Azure login gives no access to Azure DevOps, run: az login --use-device-code"
  p=$(api GET "_apis/projects/$PROJECT?$V") || stop "project $PROJECT in $ORG could not be opened, nothing was changed"
  PID=$(get id <<<"$p"); [ -n "$PID" ] || stop "the project could not be read"
  is "project $ORG/$PROJECT is private" private "$(get visibility <<<"$p")"; [ "$bad" = 0 ] || exit 1
  ME=$(api GET "_apis/connectionData?$VP" | get authenticatedUser.id); [ -n "$ME" ] || stop "Azure DevOps did not say who you are"
  REPO=$(api GET "$PROJECT/_apis/git/repositories/$PROJECT?$V" | get id); [ -n "$REPO" ] || stop "the empty repository of the project was not found"
  export PID ME REPO PROJECT NAME
}

trust() {  # the trust as Azure DevOps gives it for each connection, for OpenTofu
  local w e
  for w in plan apply; do e=$(endpoint $w) || return 1; printf '%s\n%s\n%s\n' $w "$(get value.0.authorization.parameters.workloadIdentityFederationIssuer <<<"$e")" "$(get value.0.authorization.parameters.workloadIdentityFederationSubject <<<"$e")"; done | python3 -c '
import json, sys
x = sys.stdin.read().split("\n")
r = {x[i]: {"issuer": x[i + 1], "subject": x[i + 2]} for i in (0, 3)}
assert all(v["issuer"].startswith("https://") and v["subject"] for v in r.values())
print(json.dumps(r))' 2>/dev/null
}

allow() {  # allow <type> <id>: this resource may be used by this one pipeline and no other
  api PATCH "$PROJECT/_apis/pipelines/pipelinePermissions/$1/$2?$VP" "$(json '{"resource": {"type": a[1], "id": a[2]}, "pipelines": [{"id": int(a[3]), "authorized": True}]}' "$1" "$2" "$PIPE")" >/dev/null || stop "the pipeline could not get access to: $1"
}

tests() {
  hdr "Tests, read-only"
  local w e id x c
  PIPE=$(pipeline); [ -n "$PIPE" ] && pass "the pipeline exists" || fail "the pipeline was not found"
  is "Azure Repos has exactly the code of GitHub" "$(git rev-parse origin/main)" "$(api GET "$PROJECT/_apis/git/repositories/$REPO/refs?filter=heads/main&$V" | get value.0.objectId)"
  for w in plan apply; do
    e=$(endpoint $w); id=$(get value.0.id <<<"$e"); [ -n "$id" ] || { fail "$w: the connection was not found"; continue; }
    is "$w: signs in without a password" WorkloadIdentityFederation "$(get value.0.authorization.scheme <<<"$e")"
    c=$(client $w); [ -n "$c" ] && [ "$c" = "$(get value.0.authorization.parameters.serviceprincipalid <<<"$e")" ] && pass "$w: uses its own identity" || fail "$w: another identity than expected"
    x=$(az identity federated-credential list -g $RG --identity-name id-lz-pipeline-$w --query "[?starts_with(name, 'devops-')].subject" -o tsv 2>/dev/null)
    [ -n "$x" ] && [ "$x" = "$(get value.0.authorization.parameters.workloadIdentityFederationSubject <<<"$e")" ] && pass "$w: Azure trusts exactly this connection" || fail "$w: the trust in Azure is not as expected"
    x=$(api GET "$PROJECT/_apis/pipelines/pipelinePermissions/endpoint/$id?$VP" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print("everybody" if (d.get("allPipelines") or {}).get("authorized") else " ".join(str(p["id"]) for p in d["pipelines"] if p["authorized"]))' 2>/dev/null)
    [ -n "$PIPE" ] && [ "$x" = "$PIPE" ] && pass "$w: only this pipeline may use it" || fail "$w: not only this pipeline may use it"
    x=$(checks "$id" | python3 -c '
import json, sys
print(sum(1 for c in json.load(sys.stdin)["value"] if c["type"]["name"] == "Approval" and [p["id"] for p in c["settings"]["approvers"]] == [sys.argv[1]]))' "$ME" 2>/dev/null)
    [ $w = plan ] || is "apply: waits for your approval" 1 "$x"
  done
  is "the names of the state storage are stored as secrets" "4 of 4" "$(api GET "$PROJECT/_apis/distributedtask/variablegroups?groupName=$NAME&$V" | python3 -c '
import json, sys
v = json.load(sys.stdin)["value"][0]["variables"].values()
print(sum(1 for x in v if x.get("isSecret")), "of", len(v))' 2>/dev/null)"
}

follow() {  # follow <build>: prints one word about the run
  { api GET "$PROJECT/_apis/build/builds/$1?$V"; echo; api GET "$PROJECT/_apis/build/builds/$1/timeline?$V"; } 2>/dev/null | python3 -c '
import json, sys
d = json.JSONDecoder(); s = sys.stdin.read().strip()
b, end = d.raw_decode(s); rest = s[end:].strip()
r = (d.raw_decode(rest)[0].get("records") or []) if rest else []
open_ = [x["type"] for x in r if x["state"] == "inProgress"]
if b["status"] == "completed": print(b["result"])
elif "Checkpoint.Authorization" in open_: print("permit")
elif "Checkpoint.Approval" in open_: print("approve")
else: print("busy")' 2>/dev/null
}
problems() {  # problems <build>: why it stopped, without IDs
  api GET "$PROJECT/_apis/build/builds/$1/timeline?$V" 2>/dev/null | python3 -c '
import json, sys
for r in json.load(sys.stdin).get("records") or []:
    if r.get("result") == "failed": print("  %s: %s" % (r["name"], " | ".join(i["message"] for i in (r.get("issues") or [])[:3])))' 2>/dev/null | mask | cut -c1-300
}

case "${1:-}" in
up)
  [ -z "$(git status --porcelain)" ] && [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || stop "first send this version to GitHub, only published code goes to Azure DevOps"
  inputs; connect
  hdr "What this makes in Azure DevOps"
  echo "  - a copy of the public code in Azure Repos"
  echo "  - two connections without a password: one that can only look, one that can change the network"
  echo "  - your approval before the second one can be used"
  echo "  - four secret variables, an environment and the pipeline. It does not start by itself"
  confirm "Free. The trust in Azure comes after this, with its own plan."
  GIT_TERMINAL_PROMPT=0 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: Bearer $(token)" \
    git push -q "${LZ_DEVOPS_GIT:-$API/$PROJECT/_git/$PROJECT}" origin/main:refs/heads/main >"$L" 2>&1 </dev/null || { why; stop "the code could not be sent to Azure Repos"; }
  pass "the code is in Azure Repos"

  TENANT=$(az account show --query tenantId -o tsv); SUBNAME=$(az account show --query name -o tsv); export TENANT SUBNAME
  for w in plan apply; do
    id=$(endpoint $w | get value.0.id)
    if [ -z "$id" ]; then
      c=$(client $w); [ -n "$c" ] || stop "the identity for $w was not found, run scripts/pipeline.sh up first"
      id=$(api POST "_apis/serviceendpoint/endpoints?$V" "$(json '{"name": a[1], "type": "AzureRM", "url": "https://management.azure.com/", "description": "No password, see scripts/devops.sh", "isShared": False, "isReady": True,
        "data": {"subscriptionId": e["TF_VAR_subscription_id"], "subscriptionName": e["SUBNAME"], "environment": "AzureCloud", "scopeLevel": "Subscription", "creationMode": "Manual"},
        "authorization": {"scheme": "WorkloadIdentityFederation", "parameters": {"tenantid": e["TENANT"], "serviceprincipalid": a[2]}},
        "serviceEndpointProjectReferences": [{"name": a[1], "projectReference": {"id": e["PID"], "name": e["PROJECT"]}}]}' "$NAME-$w" "$c")" | get id)
      [ -n "$id" ] || stop "the connection for $w could not be made"
    fi
    [ $w = plan ] && PLAN_ID=$id || APPLY_ID=$id
  done
  pass "two connections, not trusted by Azure yet"
  if [ "$(checks "$APPLY_ID" | get count)" = 0 ]; then
    api POST "$PROJECT/_apis/pipelines/checks/configurations?$VP" "$(json '{"type": {"id": "8C6F20A7-A545-4486-9777-F762FAFE0D4D", "name": "Approval"}, "timeout": 1440, "resource": {"type": "endpoint", "id": a[1], "name": a[2]},
      "settings": {"approvers": [{"id": e["ME"]}], "executionOrder": "anyOrder", "minRequiredApprovers": 1, "requesterCannotBeApprover": False, "blockedApprovers": [], "instructions": "Read the plan first: Extensions tab or the log of the step Plan."}}' "$APPLY_ID" "$NAME-apply")" >/dev/null || stop "the approval could not be set, Azure does not trust the connections"
  fi
  [ "$(checks "$APPLY_ID" | get value.0.type.name)" = Approval ] && pass "your approval stands before every change" || stop "the approval is missing, Azure does not trust the connections"
  ENV=$(environment); [ -n "$ENV" ] || ENV=$(api POST "$PROJECT/_apis/distributedtask/environments?$V" "$(json '{"name": e["NAME"], "description": "Shows which run changed the network"}')" | get id)
  [ -n "$ENV" ] || stop "the environment could not be made"
  VG=$(group)
  B=$(json '{"type": "Vsts", "name": e["NAME"], "description": "Names of the state storage. Not passwords, but not for the logs",
    "variables": {k: {"value": e["TF_VAR_" + v], "isSecret": True} for k, v in {"STATE_ACCOUNT": "state_account", "STATE_CONTAINER": "state_container", "STATE_VAULT_URI": "state_vault_uri", "NETWORK_SUBSCRIPTION": "subscription_id"}.items()},
    "variableGroupProjectReferences": [{"name": e["NAME"], "projectReference": {"id": e["PID"], "name": e["PROJECT"]}}]}')
  if [ -n "$VG" ]; then api PUT "_apis/distributedtask/variablegroups/$VG?$V" "$B" >/dev/null || stop "the variables could not be updated"; else VG=$(api POST "_apis/distributedtask/variablegroups?$V" "$B" | get id); fi
  [ -n "$VG" ] || stop "the variables could not be made"
  PIPE=$(pipeline); [ -n "$PIPE" ] || PIPE=$(api POST "$PROJECT/_apis/pipelines?$V" "$(json '{"name": e["NAME"], "folder": "\\", "configuration": {"type": "yaml", "path": "/azure-pipelines.yml", "repository": {"id": e["REPO"], "type": "azureReposGit"}}}')" | get id)
  [ -n "$PIPE" ] || stop "the pipeline could not be made"
  allow endpoint "$PLAN_ID"; allow endpoint "$APPLY_ID"; allow variablegroup "$VG"; allow environment "$ENV"
  pass "variables, environment and pipeline"

  TF_VAR_devops=$(trust) || stop "Azure DevOps did not give the details for the trust"
  export TF_VAR_devops; show_plan
  if [ "$N" = 0 ]; then pass "the trust is already in place"; else apply "Now Azure trusts these two connections. Free."; pass "created"; fi
  tests; finish "Azure DevOps can deploy the network without a password";;
test) prepare; connect; tests; finish "Azure DevOps can deploy the network without a password";;
try)
  prepare; connect; tests; [ "$bad" = 0 ] || stop "not everything is in order, nothing was changed"
  [ "$(rule)" = 0 ] || stop "the test rule is already there, or Azure did not answer. Remove it: az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE"
  confirm "This adds one harmless rule by hand to an empty network. The pipeline must find and remove it. You get some emails."
  hdr "1/3 A change by hand"; MINE=1
  run az network nsg rule create -g $NET --nsg-name $NSG -n $RULE --priority 3999 --direction Outbound --access Deny --protocol Tcp --source-address-prefixes '*' --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges 65535 --description "test" || stop "Azure refused the rule"
  is "the rule is in Azure, not in the code" 1 "$(rule)"
  hdr "2/3 The pipeline"
  RUN=$(api POST "$PROJECT/_apis/pipelines/$PIPE/runs?$V" '{"resources": {"repositories": {"self": {"refName": "refs/heads/main"}}}}' | get id); [ -n "$RUN" ] || stop "the pipeline did not start"
  URL="https://dev.azure.com/$ORG/$PROJECT/_build/results?buildId=$RUN&view=results"
  pass "started. Tests, scans and the plan take about 5 to 10 minutes"; echo "  $URL"
  ASKED="" S=""
  for _ in $(seq 1 180); do
    S=$(follow "$RUN")
    case "$S" in
    "" | busy) ;;
    permit) [ "$ASKED" = permit ] || printf '\n  %sYour turn:%s open the link above and click View, then Permit.\n' "$Y" "$X"; ASKED=permit;;
    approve)
      if [ "$ASKED" != approve ]; then
        is "without your approval nothing has changed yet" 1 "$(rule)"
        printf '\n  %sYour turn:%s open the link above.\n  1. Read the plan: click the job "Plan, with the identity that can only read", then the step "Plan".\n     It must show 1 change: update of the shared network security group. Nothing else.\n  2. Go back to the run, click Review, then Approve. If the plan shows anything else: Reject.\n  This window waits.\n' "$Y" "$X"
      fi; ASKED=approve;;
    *) break;;
    esac
    sleep "${PAUSE:-20}"
  done
  [ "$S" = succeeded ] || problems "$RUN"
  is "the whole pipeline is green" succeeded "$S"
  is "it waited for your approval" approve "$ASKED"
  hdr "3/3 The result in Azure"
  is "the rule from outside the code is gone" 0 "$(rule)"
  finish "Azure DevOps planned, waited for you and applied";;
off)
  inputs; connect; show_plan
  [ "$N" = 0 ] || apply "This removes the trust in Azure DevOps. The one in GitHub stays."
  for w in plan apply; do is "$w: Azure DevOps cannot sign in" 0 "$(az identity federated-credential list -g $RG --identity-name id-lz-pipeline-$w --query "length([?starts_with(name, 'devops-')])" -o tsv 2>/dev/null)"; done
  [ "$bad" = 0 ] || stop "the trust is still there, nothing else was removed"
  for w in plan apply; do
    id=$(endpoint $w | get value.0.id); [ -z "$id" ] || api DELETE "_apis/serviceendpoint/endpoints/$id?projectIds=$PID&deep=false&$V" >/dev/null || fail "the connection for $w could not be removed"
    is "$w: the connection is gone" 0 "$(endpoint $w | get count)"
  done
  id=$(group); [ -z "$id" ] || api DELETE "_apis/distributedtask/variablegroups/$id?projectIds=$PID&$V" >/dev/null || fail "the variables could not be removed"
  is "the variables are gone" "" "$(group)"
  finish "Azure DevOps is switched off, scripts/devops.sh up switches it on. Code and old runs stay";;
*) echo "use: up, test, try or off"; exit 1;;
esac
