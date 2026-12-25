#!/usr/bin/env bash
# Private database and the incident register in Azure. THIS PART COSTS MONEY WHILE IT RUNS.
#   scripts/workload.sh up      show the plan, ask, create or update, test
#   scripts/workload.sh test    check it as it runs in Azure (adds and closes one incident)
#   scripts/workload.sh open    open the app in the browser
#   scripts/workload.sh plan    only show what would change
#   scripts/workload.sh down    remove it all, including the stored incidents
set -uo pipefail
STACK=workload
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
APP=ca-register; ARG=rg-lz-app; DRG=rg-lz-data; MRG=rg-lz-monitor; MANAGED=me-lz-app
REPO=sre-workbench/incident-register
# Smallest sizes that are not burstable, tried in this order. Burstable sizes are not offered in this region.
SIZES="GP_Standard_D2ds_v5 GP_Standard_D2ads_v5 GP_Standard_D2ds_v4 GP_Standard_D2s_v3"
PG=Microsoft.DBforPostgreSQL/flexibleServers
BODY=$(mktemp); WATCH=0

left() {  # what still exists of this stack, one name per line; "unknown" when Azure does not answer
  local g x
  for g in $ARG $DRG $MRG; do
    x=$(az resource list -g "$g" --query "[?tags.project=='azure-landing-zone' && tags.part!='watch'].name" -o tsv 2>/dev/null) || { echo unknown; continue; }
    [ -z "$x" ] || printf '%s\n' "$x"
  done
  x=$(az group exists -n $MANAGED 2>/dev/null) || x=unknown
  case $x in false) ;; true) echo $MANAGED;; *) echo unknown;; esac
}

# shellcheck disable=SC2329 # called by the trap
bye() {
  local x; rm -f "$L" "$PLAN" "$BODY"
  [ "$WATCH" = 1 ] || return
  x=$(left)
  [ -z "$x" ] || printf '\n\e[1;97;41m  STILL RUNNING AND COSTING MONEY  \e[0m\n%s  Before you leave: scripts/workload.sh down%s\n' "$R" "$X"
}
trap bye EXIT

is() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (expected $2, found ${3:-nothing})"; }

find_image() {  # the image that CI built from the app code in this commit, by digest
  local c t d first
  t=$(curl -fsS -m 20 "https://ghcr.io/token?scope=repository:$REPO:pull" 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' 2>/dev/null)
  # Starts at the commit that last changed the app: later commits have the same app under another digest.
  first=$(git log -1 --format=%H -- ../app)
  for c in $first $(git rev-list --reverse "$first..HEAD"); do
    d=$(curl -fsSI -m 20 -H "Authorization: Bearer $t" -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' "https://ghcr.io/v2/$REPO/manifests/$c" 2>/dev/null | tr -d '\r' | sed -n 's/^docker-content-digest: //Ip')
    [ -z "$d" ] || { echo "ghcr.io/$REPO@$d"; return; }
  done
  return 1
}

inputs() {
  prepare
  TF_VAR_image=$(find_image) || stop "the image cannot be read without signing in. Is the package public, and did CI finish?"
  export TF_VAR_image; pass "the image from the pipeline is public and known by its digest"
  TF_VAR_allowed_address=$(curl -4 -fsS -m 20 https://api.ipify.org 2>/dev/null); export TF_VAR_allowed_address
  [[ $TF_VAR_allowed_address =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || stop "your own public address could not be found"
  pass "your own address is known (not shown)"
}

size() {  # keep the size of a database that is already there
  local s; s=$(az resource list -g $DRG --resource-type $PG --query '[0].sku.name' -o tsv 2>/dev/null) || stop "Azure did not answer"
  case "$s" in Standard_D2*) SIZES="GP_$s";; esac
  export TF_VAR_database_size=${SIZES%% *}
}

failed_env() {  # an environment that Azure could not start is not in the state, so OpenTofu cannot remove it
  local s
  s=$(az containerapp env list -g $ARG --query "[?name=='cae-lz'].properties.provisioningState" -o tsv 2>/dev/null) || stop "Azure did not answer"
  [ "$s" = Failed ] || return 0
  tofu state list 2>/dev/null </dev/null | grep -q '^azurerm_container_app_environment\.this$' && return 0
  run az containerapp env delete -g $ARG -n cae-lz --yes || stop "the failed environment could not be removed"
  pass "removed an environment that Azure had failed to start"
}

failed_db() {  # the same for a database server that Azure refused halfway
  local n s
  n=$(az resource list -g $DRG --resource-type $PG --query '[0].name' -o tsv 2>/dev/null) || stop "Azure did not answer"
  [ -n "$n" ] || return 0
  tofu state list 2>/dev/null </dev/null | grep -q '^azurerm_postgresql_flexible_server\.this$' && return 0
  s=$(az resource show -g $DRG --resource-type $PG -n "$n" --query properties.state -o tsv 2>/dev/null)
  [ "$s" != Ready ] || stop "a working database exists that this code did not make. Nothing was changed"
  run az resource delete -g $DRG --resource-type $PG -n "$n" || stop "the failed database server could not be removed"
  pass "removed a database server that Azure had refused halfway"
}

build() {  # one approved plan; another size only when Azure refuses the size itself
  local s first=1
  for s in $SIZES; do
    export TF_VAR_database_size=$s
    if [ $first = 1 ]; then first=0; else failed_db; hdr "Again with database size ${s#GP_Standard_}"; show_plan; fi
    echo "  Working, this can take some minutes."
    tofu apply -input=false -no-color "$PLAN" >"$L" 2>&1 </dev/null && { pass "created, database size ${s#GP_Standard_}"; return; }
    grep -qE 'SkuNotAvailable|SKU is not supported|[Qq]uota' "$L" || { why; stop "Azure refused a step (shown above). Running the same command again is safe"; }
    printf '  %sNO%s   Azure does not give size %s: %s\n' "$Y" "$X" "${s#GP_Standard_}" "$(grep -oE 'SkuNotAvailable|[A-Za-z]*Quota[A-Za-z]*' "$L" | head -n 1)"
  done
  stop "Azure gives none of the database sizes"
}

one_env() {  # a trial subscription may have one Container Apps environment in total
  local x
  x=$(az containerapp env list --query "length([?name!='cae-lz'])" -o tsv 2>/dev/null) || stop "Azure did not answer"
  [ "$x" = 0 ] || stop "another Container Apps environment exists, and a trial allows only one. Nothing was changed"
}

register() {
  local n s
  for n in Microsoft.App Microsoft.DBforPostgreSQL Microsoft.OperationalInsights Microsoft.ManagedIdentity Microsoft.ContainerService Microsoft.Insights Microsoft.Network; do
    s=$(az provider show -n "$n" --query registrationState -o tsv 2>/dev/null)
    [ "$s" = Registered ] && continue
    echo "  Switching on $n for this subscription (free, some minutes)"
    run az provider register -n "$n" --wait || stop "$n could not be switched on"
  done
  pass "all needed Azure services are switched on"
}

ask() { curl -4 -sS -m 20 -o "$BODY" -w '%{http_code}' "$@" 2>/dev/null; }
field() { python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except Exception: print("")' "$BODY" "$1"; }
listed() { python3 -c 'import json,sys
try: print(next(("closed" if i["closed"] else "open" for i in json.load(open(sys.argv[1])) if str(i["id"]) == sys.argv[2]), "missing"))
except Exception: print("unreadable")' "$BODY" "$1"; }
wait_ready() { local i; for i in $(seq 1 40); do [ "$(ask "$U/readyz")" = 200 ] && return 0; sleep 6; done; return 1; }

tests() {
  hdr "Tests"
  local f host x id r old new i
  f=$(az containerapp show -g $ARG -n $APP --query properties.configuration.ingress.fqdn -o tsv 2>/dev/null)
  [ -n "$f" ] || stop "the app was not found in Azure"
  U="https://$f"
  if wait_ready; then pass "the app runs and the database answers"; else
    fail "the app does not reach the database (health page: $(ask "$U/healthz"), ready page: $(ask "$U/readyz"))"
    az containerapp logs show -g $ARG -n $APP --tail 30 --format text 2>/dev/null | grep -iE 'error|refused|failed' | mask | tail -n 5
    return
  fi
  is "plain HTTP is sent on to HTTPS" 301 "$(ask "http://$f/healthz")"
  x=$(ask -H 'Content-Type: application/json' -d '{"title":"Automatic check","impact":"low","urgency":"low"}' "$U/api/incidents"); id=$(field id)
  is "an incident can be stored" "201 5" "$x $(field priority)"

  r=$(az containerapp show -g $ARG -n $APP --query properties.latestReadyRevisionName -o tsv 2>/dev/null)
  old=$(az containerapp replica list -g $ARG -n $APP --revision "$r" --query '[].name' -o tsv 2>/dev/null | sort | paste -sd' ')
  run az containerapp revision restart -g $ARG -n $APP --revision "$r" || fail "the app could not be restarted"
  new=$old
  for i in $(seq 1 40); do
    new=$(az containerapp replica list -g $ARG -n $APP --revision "$r" --query '[].name' -o tsv 2>/dev/null | sort | paste -sd' ')
    [ -n "$new" ] && [ "$new" != "$old" ] && [[ " $new " != *" $old "* ]] && break; sleep 5
  done
  if [ -n "$old" ] && [ -n "$new" ] && [[ " $new " != *" $old "* ]] && wait_ready; then
    ask "$U/api/incidents" >/dev/null; is "after a restart of the app the incident is still there" open "$(listed "${id:-0}")"
  else fail "no new copy of the app started after the restart"; fi
  is "the incident can be closed" 200 "$(ask -X POST "$U/api/incidents/${id:-0}/close")"
  ask "$U/api/incidents" >/dev/null; is "the closed incident is kept" closed "$(listed "${id:-0}")"

  hdr "Is it private?"
  x=$(az resource list -g $DRG --resource-type $PG --query '[0].name' -o tsv 2>/dev/null)
  host=$(az resource show -g $DRG --resource-type $PG -n "$x" --query properties.fullyQualifiedDomainName -o tsv 2>/dev/null)
  is "public access to the database is off, password sign-in is off" "Disabled Disabled Enabled" "$(az resource show -g $DRG --resource-type $PG -n "$x" --query 'properties.[network.publicNetworkAccess, authConfig.passwordAuth, authConfig.activeDirectoryAuth]' -o tsv 2>/dev/null | paste -sd' ' | tr '\t' ' ')"
  if [ -z "$host" ]; then fail "the name of the database server was not found"
  elif timeout 8 bash -c "exec 3<>/dev/tcp/$host/5432" 2>/dev/null; then fail "this laptop can reach the database"
  else pass "this laptop cannot reach the database"; fi
  x=$(az containerapp show -g $ARG -n $APP --query "properties.configuration.ingress.ipSecurityRestrictions[].[action, ipAddressRange]" -o tsv 2>/dev/null | tr '\t' ' ')
  if [ "$x" = "Allow $TF_VAR_allowed_address/32" ]; then pass "only your own address may open the app"; else fail "other addresses may open the app, or yours changed (then run: scripts/workload.sh up)"; fi
  x=$(az containerapp show -g $ARG -n $APP --query "length(properties.configuration.secrets || \`[]\`)" -o tsv 2>/dev/null)
  is "the app holds no secrets" 0 "$x"
  is "the app runs exactly the image from the pipeline" "$TF_VAR_image" "$(az containerapp show -g $ARG -n $APP --query 'properties.template.containers[0].image' -o tsv 2>/dev/null)"

  hdr "Is Azure the same as the code?"
  tofu plan -input=false -no-color -detailed-exitcode >"$L" 2>&1 </dev/null; x=$?
  case $x in 0) pass "no differences";; 2) fail "Azure differs from the code:"; grep -E '^  # |^ +[~+-] ' "$L" | mask | head -30;; *) fail "the plan could not be made"; mask < "$L" | tail -n 10;; esac
}

OPEN="see it with: scripts/workload.sh open"
case "${1:-}" in
plan) inputs; size; show_plan;;
up)
  az containerapp revision restart --help >/dev/null 2>&1 </dev/null || stop "this Azure CLI has no containerapp commands, update it first"
  WATCH=1; inputs; register; failed_env; failed_db; one_env; size; show_plan
  if [ "$N" = 0 ]; then pass "everything is already in place"; else
    confirm "This starts costing money: about 0.25 euro per hour until you run down. It takes 10 to 25 minutes."
    build
  fi
  tests; finish "$OPEN";;
test) WATCH=1; inputs; size; tests; finish "$OPEN";;
open)
  WATCH=1; f=$(az containerapp show -g $ARG -n $APP --query properties.configuration.ingress.fqdn -o tsv 2>/dev/null)
  [ -n "$f" ] || stop "the app was not found in Azure"
  if command -v powershell.exe >/dev/null 2>&1; then powershell.exe -NoProfile -Command "Start-Process 'https://$f'" </dev/null >/dev/null 2>&1; else xdg-open "https://$f" >/dev/null 2>&1; fi && pass "opened in your browser" || fail "no browser could be started";;
down)
  # The real values do not matter for a removal, and must not be able to stop it.
  TF_VAR_image="ghcr.io/$REPO@sha256:$(printf '0%.0s' {1..64})"; TF_VAR_allowed_address=192.0.2.1
  export TF_VAR_image TF_VAR_allowed_address
  WATCH=1; prepare; show_plan -destroy
  alerts=$(az stack group list -g $MRG --query "length([?name=='lz-monitoring'])" -o tsv 2>/dev/null) || stop "Azure did not answer"
  [ "$alerts" = 0 ] || echo "  The alerts are removed first."
  if [ "$N" != 0 ] || [ "$alerts" != 0 ]; then confirm "This removes the app, the database and all stored incidents."; fi
  [ "$alerts" = 0 ] || ../scripts/monitoring.sh down || stop "the alerts could not be removed, nothing else was done"
  [ "$N" = 0 ] || { echo "  Working, this can take some minutes."; run tofu apply -input=false -no-color "$PLAN" || stop "Azure refused a step (shown above). Running the same command again is safe"; }
  failed_env; failed_db
  for i in $(seq 1 12); do x=$(left); [ -z "$x" ] && break; sleep 10; done
  if [ -z "$x" ]; then pass "nothing of this part is left in Azure, so it costs nothing now"; else fail "still there:"; printf '%s\n' "$x" | mask; fi
  finish "network and guardrails stay, they are free";;
*) echo "use: up, test, open, plan or down"; exit 1;;
esac
