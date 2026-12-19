#!/usr/bin/env bash
# Run a T-SQL query against a project SQL Server container.
# Usage: scripts/sql.sh <dev|uat> "<query>"    or    scripts/sql.sh <dev|uat> < file.sql
source "$(dirname "$0")/lib.sh"

[[ $# -ge 1 ]] || die "usage: $0 <dev|uat> [query]"
env="$1"; shift
if [[ $# -gt 0 ]]; then
    printf '%s\n' "$*" | sql_exec "$env" -W
else
    sql_exec "$env" -W
fi
