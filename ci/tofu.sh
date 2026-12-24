#!/usr/bin/env bash
# Runs OpenTofu in the pipeline without showing its output: the logs are public.
#   ci/tofu.sh <folder> <command> [options]      STATE=<name> opens the state of another part
# On an error only the end of the message is shown, without IDs, addresses and names of the state storage.
set -uo pipefail
folder=$1 command=$2; shift 2
log="$RUNNER_TEMP/tofu.log"
mask() {
  sed -E 's/[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}/<id>/g; s/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/x.x.x.x/g; s#https?://[^ "]+#<url>#g; s/eyJ[A-Za-z0-9_.-]+/<token>/g'
}
case "$command" in
init) set -- -backend-config="storage_account_name=$ACCOUNT" -backend-config="container_name=$CONTAINER" -backend-config="key=azure-landing-zone/${STATE:-$folder}.tfstate" -reconfigure -lockfile=readonly -input=false -no-color;;
plan | apply) set -- -input=false -no-color "$@";;
state) tofu -chdir="$folder" state "$@" 2> "$log"; exit;;
*) echo "not allowed: $command"; exit 1;;
esac
tofu -chdir="$folder" "$command" "$@" > "$log" 2>&1
result=$?
if [ "$result" != 0 ]; then grep -vE '^[[:space:]]*$|(Creating|Modifying|Destroying|Refreshing|Reading)|Still ' "$log" | mask | tail -n 25; fi
exit "$result"
