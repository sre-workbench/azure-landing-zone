#!/usr/bin/env bash
# A planned failure: the app network may no longer reach the database port, as after a wrong change to the rules.
#   scripts/drill.sh start    break it, and measure how long the alert takes
#   scripts/drill.sh watch    after the repair: measure until users can work again, then show the timeline
#   scripts/drill.sh fix      emergency brake: remove the wrong rule directly
#   scripts/drill.sh report   show the timeline again
set -uo pipefail
STACK=monitoring
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
NET=rg-lz-network; NSG=nsg-lz-apps; RULE=wrong-change; LOG=${LZ_DRILL:-$HOME/.lz-drill}; ALERT=register-database-unreachable

now() { date -u +%s; }
mark() { printf '%s=%s\n' "$1" "${2:-$(now)}" >> "$LOG"; }
at() { sed -n "s/^$1=//p" "$LOG" 2>/dev/null | tail -n 1; }
after() { local s=$(( $1 - $2 )); printf '%d min %02d s' $((s / 60)) $((s % 60)); }
rule() { az network nsg rule list -g $NET --nsg-name $NSG --query "length([?name=='$RULE'])" -o tsv 2>/dev/null; }
page() { curl -4 -sS -m 20 -o /dev/null -w '%{http_code}' "https://$APP$1" 2>/dev/null; }
alert() {  # alert <field>: the newest alert of this rule since the drill began
  az rest --method get --url "https://management.azure.com/subscriptions/{subscriptionId}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-05-05-preview&timeRange=1d&sortBy=startDateTime&sortOrder=desc" -o json 2>/dev/null </dev/null | python3 -c '
import datetime, json, sys
def when(t): return int(datetime.datetime.fromisoformat(t[:19] + "+00:00").timestamp()) if t else ""
for a in json.load(sys.stdin).get("value", []):
    e = a["properties"]["essentials"]
    if e.get("alertRule", "").split("/")[-1] == sys.argv[1] and when(e.get("startDateTime")) >= int(sys.argv[2]):
        print({"start": when(e.get("startDateTime")), "end": when(e.get("monitorConditionResolvedDateTime"))}[sys.argv[3]]); break' "$ALERT" "$(at broken)" "$1" 2>/dev/null
}

begin() {
  az account show >/dev/null 2>&1 || stop "not logged in to Azure, run: az login --use-device-code"
  APP=$(az containerapp show -g rg-lz-app -n ca-register --query properties.configuration.ingress.fqdn -o tsv 2>/dev/null); [ -n "$APP" ] || stop "the app was not found in Azure"
}

report() {
  hdr "Timeline"
  local b x v; b=$(at broken); [ -n "$b" ] || stop "no drill was started"
  printf '  %-34s %s UTC\n' "rule changed" "$(date -u -d "@$b" '+%Y-%m-%d %H:%M:%S')"
  for x in "noticed:users get an error page" "alert:alert fired" "repaired:repair seen in Azure" "recovered:users can work again" "resolved:alert closed itself"; do
    v=$(at "${x%%:*}"); if [ -n "$v" ]; then printf '  %-34s after %s\n' "${x#*:}" "$(after "$v" "$b")"; else printf '  %-34s not yet\n' "${x#*:}"; fi
  done
  x=$(az resource list -g rg-lz-data --resource-type Microsoft.DBforPostgreSQL/flexibleServers --query '[0].id' -o tsv 2>/dev/null)
  v=$(az monitor metrics list --resource "$x" --metrics is_db_alive --aggregation Minimum --interval PT1M --start-time "$(date -u -d "@$b" +%Y-%m-%dT%H:%M:%SZ)" --end-time "$(date -u -d "@$(at recovered || now)" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)" --query 'min(value[0].timeseries[0].data[].minimum)' -o tsv 2>/dev/null)
  case "$v" in 1 | 1.0) echo "  Database server's own signal       healthy all the time, so it did not see this failure";; 0 | 0.0) echo "  Database server's own signal       reported a problem";; *) echo "  Database server's own signal       could not be read";; esac
}

case "${1:-}" in
start)
  hdr "Before the failure"; begin
  [ "$(rule)" = 0 ] || stop "the wrong rule is already there, or Azure did not answer. Run: scripts/drill.sh fix"
  [ "$(page /readyz)" = 200 ] && pass "the app works and reaches its database" || stop "the app does not work now, so this is no moment for a drill"
  ../scripts/monitoring.sh test >/dev/null 2>&1 && pass "the alerts are on" || stop "the alerts are not in order. Look with: scripts/monitoring.sh test"
  confirm "This breaks the connection between the app and its database on purpose. No data is lost."
  [ ! -e "$LOG" ] || mv "$LOG" "$LOG.$(now)"
  hdr "Failure"; mark broken
  run az network nsg rule create -g $NET --nsg-name $NSG -n $RULE --priority 100 --direction Outbound --access Deny --protocol Tcp --source-address-prefixes '*' --source-port-ranges '*' --destination-address-prefixes '*' --destination-port-ranges 5432 || stop "Azure refused the rule, nothing is broken"
  pass "a wrong traffic rule is active"
  for _ in $(seq 1 60); do [ "$(page /readyz)" = 503 ] && { mark noticed; break; }; sleep "${PAUSE:-5}"; done
  [ -n "$(at noticed)" ] && pass "users get an error page, after $(after "$(at noticed)" "$(at broken)")" || { fail "the app still works after 5 minutes"; run az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE && echo "  The wrong rule was removed again."; exit 1; }
  up=$(page /healthz); [ "$up" = 200 ] && pass "the app itself stays up and is not restarted for nothing" || fail "the app itself went down as well (answer $up)"
  echo "  Waiting for the alert, at most 25 minutes. Look in your mailbox as well"
  for _ in $(seq 1 100); do x=$(alert start); [ -n "$x" ] && { mark alert "$x"; break; }; sleep "${PAUSE:-15}"; done
  [ -n "$(at alert)" ] && pass "the alert fired after $(after "$(at alert)" "$(at broken)")" || fail "no alert after 25 minutes. That is a finding too"
  printf '\n%sIT IS STILL BROKEN%s  Now find the cause:  scripts/network.sh test\n' "$R" "$X"
  [ "$bad" = 0 ] || exit 1;;
watch)
  begin; [ -n "$(at broken)" ] || stop "no drill was started"
  echo "  Waiting until users can work again, at most 60 minutes"
  for _ in $(seq 1 360); do
    [ -n "$(at repaired)" ] || [ "$(rule)" != 0 ] || mark repaired
    [ -n "$(at repaired)" ] && [ "$(page /readyz)" = 200 ] && { mark recovered; break; }; sleep "${PAUSE:-10}"
  done
  [ -n "$(at recovered)" ] && pass "users can work again, after $(after "$(at recovered)" "$(at broken)")" || stop "still broken. Emergency brake: scripts/drill.sh fix"
  echo "  Waiting until the alert closes itself, usually 10 to 20 minutes"
  for _ in $(seq 1 120); do x=$(alert end); [ -n "$x" ] && { mark resolved "$x"; break; }; sleep "${PAUSE:-15}"; done
  [ -n "$(at resolved)" ] && pass "the alert closed itself" || fail "the alert is still open after 30 minutes"
  report; finish "the drill is finished";;
fix)
  begin; case "$(rule)" in 0) pass "the wrong rule is not there";; 1) run az network nsg rule delete -g $NET --nsg-name $NSG -n $RULE || stop "it could not be removed"; [ "$(rule)" = 0 ] && pass "the wrong rule is removed" || fail "the wrong rule is still there";; *) stop "Azure did not answer";; esac
  for _ in $(seq 1 60); do [ "$(page /readyz)" = 200 ] && break; sleep "${PAUSE:-5}"; done
  [ "$(page /readyz)" = 200 ] && pass "the app works again" || fail "the app does not work yet"
  finish "now run: scripts/drill.sh watch";;
report) report;;
*) echo "use: start, watch, fix or report"; exit 1;;
esac
