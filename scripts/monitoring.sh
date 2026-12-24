#!/usr/bin/env bash
# Email alerts for the incident register, in Bicep. Needs a running app (scripts/workload.sh up).
#   scripts/monitoring.sh up      check, show the plan, ask, create
#   scripts/monitoring.sh test    check the alerts as they are in Azure
#   scripts/monitoring.sh down    remove them all. scripts/workload.sh down does this too
# shellcheck disable=SC2016 # the queries hold their own quotes
set -uo pipefail
STACK=monitoring
# Bicep needs no language library this way, which a small Linux often does not have. The result is the same.
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
RG=rg-lz-monitor; NAME=lz-monitoring; BICEP=v0.50.24
RULES="register-database-server-down register-database-unreachable register-restarts register-silent"
is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected: $2, found: ${3:-nothing})"; }
exists() { [ -n "$(az stack group list -g $RG --query "[?name=='$NAME'].name" -o tsv 2>/dev/null)" ]; }

ask_logs() {  # ask_logs <query>: first value of the answer
  local id
  id=$(az resource show -g $RG --resource-type Microsoft.OperationalInsights/workspaces -n log-lz --query properties.customerId -o tsv 2>/dev/null); [ -n "$id" ] || return 1
  python3 -c 'import json,sys; print(json.dumps({"query": sys.argv[1]}))' "$1" > "$PLAN"
  az rest --method post --url "https://api.loganalytics.io/v1/workspaces/$id/query" --resource https://api.loganalytics.io --headers Content-Type=application/json --body "@$PLAN" --query 'tables[0].rows[0][0]' -o tsv 2>/dev/null </dev/null
}

tests() {
  hdr "Tests, read-only"
  local x
  is "the stack is complete" succeeded "$(az stack group show -g $RG -n $NAME --query provisioningState -o tsv 2>/dev/null | tr '[:upper:]' '[:lower:]')"
  x=$( { az resource list -g $RG --resource-type Microsoft.Insights/scheduledQueryRules --query '[].name' -o tsv; az resource list -g $RG --resource-type Microsoft.Insights/metricAlerts --query '[].name' -o tsv; } 2>/dev/null | sort | paste -sd' ')
  is "the four alerts exist" "$RULES" "$x"
  x=0; for r in register-database-unreachable register-silent; do [ "$(az resource show -g $RG --resource-type Microsoft.Insights/scheduledQueryRules -n $r --query "[properties.enabled, length(properties.actions.actionGroups)]" -o tsv 2>/dev/null | paste -sd' ' | tr '\t' ' ' | tr '[:upper:]' '[:lower:]')" = "true 1" ] && x=$((x + 1)); done
  for r in register-database-server-down register-restarts; do [ "$(az resource show -g $RG --resource-type Microsoft.Insights/metricAlerts -n $r --query "[properties.enabled, length(properties.actions)]" -o tsv 2>/dev/null | paste -sd' ' | tr '\t' ' ' | tr '[:upper:]' '[:lower:]')" = "true 1" ] && x=$((x + 1)); done
  is "all four are on and send to the on-call group" 4 "$x"
  is "the on-call group has one email address (not shown)" 1 "$(az resource show -g $RG --resource-type Microsoft.Insights/actionGroups -n ag-lz-oncall --query 'length(properties.emailReceivers[?status==`Enabled`])' -o tsv 2>/dev/null)"
  x=$(ask_logs 'ContainerAppConsoleLogs | where TimeGenerated > ago(10m) and Log has "database_check" | summarize countif(tobool(parse_json(Log).ok) == true)')
  if [[ $x =~ ^[0-9]+$ ]] && [ "$x" -gt 0 ]; then pass "the app reports: $x good database checks in the last 10 minutes"; else fail "no good database checks in the last 10 minutes"; fi
}

case "${1:-}" in
up)
  hdr "Preparing"
  az account show >/dev/null 2>&1 || stop "not logged in to Azure, run: az login --use-device-code"
  [ "$(az containerapp show -g rg-lz-app -n ca-register --query properties.runningStatus -o tsv 2>/dev/null)" = Running ] || stop "the app does not run. First: scripts/workload.sh up"
  DB=$(az resource list -g rg-lz-data --resource-type Microsoft.DBforPostgreSQL/flexibleServers --query '[0].name' -o tsv 2>/dev/null); [ -n "$DB" ] || stop "the database server was not found"
  pass "the app and the database are there"
  az bicep version 2>/dev/null | grep -qF "${BICEP#v}" || run az bicep install --version $BICEP || stop "Bicep $BICEP could not be installed"
  run az bicep lint --file main.bicep || stop "the Bicep code has a problem"
  pass "Bicep ${BICEP#v} is ready, the code is clean"
  echo "  Waiting until the first checks of the app arrive in the logs, usually 3 to 10 minutes"
  for _ in $(seq 1 60); do x=$(ask_logs 'ContainerAppConsoleLogs | where Log has "database_check" | count'); [[ $x =~ ^[1-9] ]] && break; sleep "${PAUSE:-20}"; done
  [[ ${x:-} =~ ^[1-9] ]] && pass "the checks of the app arrive in the logs" || stop "no checks arrived in the logs. Alerts would be blind, so nothing was created"
  while :; do
    printf '\n  Email address for the alerts. You do not see what you type. It only goes to Azure: '; read -rs EMAIL || stop "no address was given"
    printf '\n  The same address again: '; read -rs AGAIN || stop "no address was given"; echo
    [ "$EMAIL" = "$AGAIN" ] || { echo "  The two are not the same."; continue; }
    [[ $EMAIL =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] && break; echo "  That is not a complete email address."
  done
  # Through a file that only you can read: an address on the command line can be seen by other programs.
  PARAMS=$(mktemp); trap 'rm -f "$L" "$PLAN" "$PARAMS"' EXIT
  python3 -c 'import json,sys; print(json.dumps({"$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#", "contentVersion": "1.0.0.0", "parameters": {"email": {"value": sys.stdin.read().strip()}, "databaseName": {"value": sys.argv[1]}}}))' "$DB" <<<"$EMAIL" > "$PARAMS"
  az deployment group what-if -g $RG --template-file main.bicep --parameters "@$PARAMS" --no-pretty-print -o json >"$L" 2>"$PLAN" </dev/null || { cp "$PLAN" "$L"; why; stop "Azure refused the plan, nothing was created"; }
  hdr "Plan (names only)"
  python3 -c '
import json, sys
c = [(x["changeType"], x["resourceId"].split("/")[-1]) for x in json.load(open(sys.argv[1]))["changes"] if x["changeType"] not in ("Ignore", "NoChange")]
for a, n in c: print("  %-10s %s" % (a, n))
print("  %d change(s)" % len(c))' "$L" || stop "the plan could not be read, nothing was created"
  confirm "This makes the alerts. They cost less than a cent per hour."
  echo "  Working, this can take some minutes."
  run az stack group create -g $RG -n $NAME --template-file main.bicep --parameters "@$PARAMS" --action-on-unmanage deleteResources --deny-settings-mode none --tags env=lab owner=platform project=azure-landing-zone managed_by=bicep --yes || stop "Azure refused a step (shown above). Running the same command again is safe"
  pass "created"
  tests; finish "Azure now sends you an email. For a new address it holds a code: enter it within 30 minutes, or no alert will arrive";;
test) tests; finish "the alerts are on";;
down)
  if exists; then run az stack group delete -g $RG -n $NAME --action-on-unmanage deleteResources --yes || stop "the alerts could not be removed"; fi
  exists && fail "the stack still exists" || pass "the alerts are gone"
  is "nothing of them is left" 0 "$( { az resource list -g $RG --query "length([?tags.managed_by=='bicep'])" -o tsv; } 2>/dev/null)"
  finish "no alerts are sent any more";;
*) echo "use: up, test or down"; exit 1;;
esac
