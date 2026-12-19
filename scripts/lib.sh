#!/usr/bin/env bash
# Shared helpers for project scripts. Source this file; do not execute it.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COMPOSE_FILE="$REPO_ROOT/docker/compose.yaml"
ENV_FILE="$REPO_ROOT/docker/.env"
SAMPLES_DIR="$REPO_ROOT/.data/samples"

log()  { printf '==> %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

compose() { docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" "$@"; }

# Map an environment name to its container.
container_for() {
    case "${1:-}" in
        dev) echo "dwh-sqlserver-dev" ;;
        uat) echo "dwh-sqlserver-uat" ;;
        *)   die "unknown environment '${1:-}' (expected: dev|uat)" ;;
    esac
}

# Run T-SQL read from stdin inside the container as sa.
# The password is taken from the container's own environment, so it never
# appears in host process arguments or in this script's output.
# Extra args are passed to sqlcmd (e.g. -h -1 -W -s '|').
sql_exec() {
    local env="$1"; shift
    local ctr; ctr="$(container_for "$env")"
    docker exec -i "$ctr" bash -c \
        'SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" exec /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -b -I "$@"' \
        sqlcmd "$@"
}
