#!/usr/bin/env bash
# Run the Python ETL runner (dwh-etl) against a local project container.
# The runner itself only reads DWH_* environment variables; this wrapper maps the local
# docker/.env credentials onto them so nothing is typed or stored elsewhere.
# Usage: scripts/etl.sh <dev|uat1|uat2|rc|test> <dwh-etl arguments...>   (uat = uat1)
#   e.g. scripts/etl.sh dev run --from 2013-01-01 --to 2013-12-31
source "$(dirname "$0")/lib.sh"

env="${1:-}"; shift || true
export_dwh_env "$env"
exec uv run --project "$REPO_ROOT" dwh-etl "$@"
