#!/usr/bin/env bash
# Start the dev, UAT and RC SQL Server containers and wait until they are healthy.
source "$(dirname "$0")/lib.sh"

TIMEOUT="${UP_TIMEOUT:-120}"

"$REPO_ROOT/scripts/init-env.sh"
mkdir -p "$SAMPLES_DIR"

if ! docker network inspect dwh-uat >/dev/null 2>&1; then
    log "creating docker network dwh-uat"
    docker network create dwh-uat >/dev/null
fi

start=$(date +%s)
compose up -d

for ctr in dwh-sqlserver-dev dwh-sqlserver-uat dwh-sqlserver-rc; do
    while :; do
        status="$(docker inspect -f '{{.State.Health.Status}}' "$ctr" 2>/dev/null || echo missing)"
        [[ "$status" == "healthy" ]] && break
        (( $(date +%s) - start > TIMEOUT )) && die "$ctr not healthy after ${TIMEOUT}s (status: $status); see 'make logs'"
        sleep 2
    done
    log "$ctr healthy after $(( $(date +%s) - start ))s"
done
