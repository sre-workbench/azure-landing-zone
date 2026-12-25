#!/usr/bin/env bash
# Two guards against changes outside the code. Both are free and stay on.
#   - Azure sends an email when somebody changes a traffic rule by hand (monitoring/watch.bicep)
#   - GitHub compares Azure with the code every day (.github/workflows/drift.yml)
#
#   scripts/watch.sh up      show the plan, ask, create the alert
#   scripts/watch.sh test    check the alert as it is in Azure
#   scripts/watch.sh try     prove both: add a harmless rule by hand, wait for both guards, remove it again
#   scripts/watch.sh down    remove the alert
# shellcheck disable=SC2016 # the queries hold their own quotes
set -uo pipefail
STACK=monitoring
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
RG=rg-lz-monitor; NAME=lz-watch; ALERT=network-rule-by-hand; NET=rg-lz-network; NSG=nsg-lz-shared; RULE=watch-test; MINE=0
REPO=$(git config remote.origin.url | sed -E 's#^.*github\.com[:/]##; s#\.git$##')
is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected: $2, found: ${3:-nothing})"; }
exists() { [ -n "$(az stack group list -g $RG --query "[?name=='$NAME'].name" -o tsv 2>/dev/null)" ]; }
now() { date -u +%s; }
rule() { az network nsg rule list -g $NET --nsg-name $NSG --query "length([?name=='$RULE'])" -o tsv 2>/dev/null; }
del() { local i; for i in 1 2 3; do run az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE; [ "$(rule)" = 0 ] && return 0; sleep "${PAUSE:-10}"; done; return 1; }

# shellcheck disable=SC2329 # called by the trap
bye() {
  rm -f "$L" "$PLAN" ${PARAMS:+"$PARAMS"}
  [ "$MINE" = 1 ] || return
  MINE=0; if del; then echo "  The test rule is removed."; else printf '\n%sThe test rule could not be removed.%s Run: az network nsg rule delete -g %s --nsg-name %s -n %s\n' "$R" "$X" $NET $NSG $RULE; fi
}
trap bye EXIT; trap 'exit 130' INT TERM

fired() {  # fired <since>: when the alert fired after that moment
  az rest --method get --url "https://management.azure.com/subscriptions/{subscriptionId}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview&timeRange=1d&sortBy=startDateTime&sortOrder=desc" -o json 2>/dev/null </dev/null | python3 -c '
import datetime, json, sys
for a in json.load(sys.stdin).get("value", []):
    e = a["properties"]["essentials"]; t = e.get("startDateTime")
    if e.get("alertRule", "").split("/")[-1].lower() != sys.argv[1] or not t: continue
    s = int(datetime.datetime.fromisoformat(t[:19] + "+00:00").timestamp())
    if s >= int(sys.argv[2]): print(s); break' $ALERT "$1" 2>/dev/null
}

compared() {  # compared <since>: result of the first comparison in GitHub that started after that moment
  curl -fsS -m 20 "https://api.github.com/repos/$REPO/actions/workflows/drift.yml/runs?per_page=5" 2>/dev/null | python3 -c '
import datetime, json, sys
for r in sorted(json.load(sys.stdin)["workflow_runs"], key=lambda r: r["created_at"]):
    if datetime.datetime.fromisoformat(r["created_at"].replace("Z", "+00:00")).timestamp() >= int(sys.argv[1]) and r["status"] == "completed": print(r["conclusion"]); break' "$1" 2>/dev/null
}

ask_github() {  # ask_github <since>: wait for the person to start it, and for the result, in RES
  printf '\n  %sYour turn:%s open https://github.com/%s/actions/workflows/drift.yml\n  Click "Run workflow", keep main, click the green button. This window waits, at most 30 minutes.\n' "$Y" "$X" "$REPO"
  RES=""; for _ in $(seq 1 45); do RES=$(compared "$1"); [ -n "$RES" ] && break; sleep "${PAUSE:-40}"; done
}

tests() {
  hdr "Tests, read-only"
  is "the stack is complete" succeeded "$(az stack group show -g $RG -n $NAME --query provisioningState -o tsv 2>/dev/null | tr '[:upper:]' '[:lower:]')"
  is "the alert is on and has one group to tell" "true 1" "$(az resource show -g $RG --resource-type Microsoft.Insights/activityLogAlerts -n $ALERT --query '[properties.enabled, length(properties.actions.actionGroups)]' -o tsv 2>/dev/null | paste -sd' ' | tr '\t' ' ' | tr '[:upper:]' '[:lower:]')"
  is "it watches exactly the network group" "$NET" "$(az resource show -g $RG --resource-type Microsoft.Insights/activityLogAlerts -n $ALERT --query 'properties.scopes[]' -o tsv 2>/dev/null | sed 's#.*/##' | paste -sd' ')"
  is "one email address gets it (not shown)" 1 "$(az resource show -g $RG --resource-type Microsoft.Insights/actionGroups -n ag-lz-watch --query 'length(properties.emailReceivers[?status==`Enabled`])' -o tsv 2>/dev/null)"
}

case "${1:-}" in
up)
  hdr "Preparing"
  az account show >/dev/null 2>&1 || stop "not logged in to Azure, run: az login --use-device-code"
  need_bicep watch.bicep; ask_email
  # Through a file that only you can read: an address on the command line can be seen by other programs.
  PARAMS=$(mktemp)
  python3 -c 'import json,sys; print(json.dumps({"$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#", "contentVersion": "1.0.0.0", "parameters": {"email": {"value": sys.stdin.read().strip()}}}))' <<<"$EMAIL" > "$PARAMS"
  az deployment group what-if -g $RG --template-file watch.bicep --parameters "@$PARAMS" --no-pretty-print -o json >"$L" 2>"$PLAN" </dev/null || { cp "$PLAN" "$L"; why; stop "Azure refused the plan, nothing was created"; }
  hdr "Plan (names only)"
  python3 -c '
import json, sys
c = [(x["changeType"], x["resourceId"].split("/")[-1]) for x in json.load(open(sys.argv[1]))["changes"] if x["changeType"] not in ("Ignore", "NoChange")]
for a, n in c: print("  %-10s %s" % (a, n))
print("  %d change(s)" % len(c))' "$L" || stop "the plan could not be read, nothing was created"
  confirm "This makes a permanent alert. It is free."
  echo "  Working, this can take some minutes."
  run az stack group create -g $RG -n $NAME --template-file watch.bicep --parameters "@$PARAMS" --action-on-unmanage deleteResources --deny-settings-mode none --tags env=lab owner=platform project=azure-landing-zone managed_by=bicep part=watch --yes || stop "Azure refused a step (shown above). Running the same command again is safe"
  pass "created"; tests; finish "the alert is on";;
test) tests; finish "the alert is on";;
try)
  tests; [ "$bad" = 0 ] || stop "the alert is not in order, nothing was changed"
  [ "$(rule)" = 0 ] || stop "the test rule is already there, or Azure did not answer. Remove it: az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE"
  confirm "This adds one harmless rule by hand to an empty network, and removes it at the end. You get some emails."
  hdr "1/3 The alert"; MINE=1; T0=$(now); x=""
  for i in 1 2 3; do  # a new alert can need some minutes before it sees anything, so the change is repeated
    run az network nsg rule create -g $NET --nsg-name $NSG -n $RULE --priority 3999 --direction Outbound --access Deny --protocol Tcp --source-address-prefixes '*' --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges 65535 --description "test $i" || stop "Azure refused the rule"
    [ "$i" = 1 ] && pass "a rule was added by hand" || echo "  No alert yet, the rule was changed again"
    for _ in $(seq 1 24); do x=$(fired "$T0"); [ -n "$x" ] && break 2; sleep "${PAUSE:-15}"; done
  done
  [ -n "$x" ] && pass "the alert fired, $(( (x - T0) / 60 )) min $(( (x - T0) % 60 )) s after the first change" || fail "no alert after about 18 minutes"
  hdr "2/3 The comparison must find it"; ask_github "$(now)"
  is "GitHub found the difference, so this run is red" failure "$RES"
  hdr "3/3 Back to normal"
  del && { MINE=0; pass "the test rule is removed"; } || stop "the test rule could not be removed yet"
  ask_github "$(now)"
  is "GitHub says that Azure is the same as the code" success "$RES"
  finish "both guards work";;
down)
  if exists; then run az stack group delete -g $RG -n $NAME --action-on-unmanage deleteResources --yes || stop "the alert could not be removed"; fi
  exists && fail "the stack still exists" || pass "the alert is gone"
  finish "GitHub still compares every day. Switch that off in GitHub: Actions, drift, Disable workflow";;
*) echo "use: up, test, try or down"; exit 1;;
esac
