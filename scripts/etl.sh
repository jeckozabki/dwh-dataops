#!/usr/bin/env bash
# Run the Python ETL runner (dwh-etl) against a local project container.
# The runner itself only reads DWH_* environment variables; this wrapper maps the local
# docker/.env credentials onto them so nothing is typed or stored elsewhere.
# Usage: scripts/etl.sh <dev|uat> <dwh-etl arguments...>
#   e.g. scripts/etl.sh dev run --from 2013-01-01 --to 2013-12-31
source "$(dirname "$0")/lib.sh"

env="${1:-}"; shift || true
container_for "$env" >/dev/null
upper="$(tr '[:lower:]' '[:upper:]' <<<"$env")"

DWH_SQL_HOST=127.0.0.1 \
DWH_SQL_PORT="$(grep "^MSSQL_${upper}_PORT=" "$ENV_FILE" | cut -d= -f2-)" \
DWH_SQL_USER=sa \
DWH_SQL_PASSWORD="$(grep "^MSSQL_${upper}_SA_PASSWORD=" "$ENV_FILE" | cut -d= -f2-)" \
DWH_DATABASE=DwhDemo \
DWH_TRUST_SERVER_CERT=true \
    exec uv run --project "$REPO_ROOT" dwh-etl "$@"
