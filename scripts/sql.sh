#!/usr/bin/env bash
# Run a T-SQL query against a project SQL Server container.
# Usage: scripts/sql.sh <dev|uat|rc> "<query>"    or    scripts/sql.sh <dev|uat|rc> < file.sql
# (connects as SA to master; name the database in the query, e.g. DwhDemo_UAT2.deploy...)
source "$(dirname "$0")/lib.sh"

[[ $# -ge 1 ]] || die "usage: $0 <dev|uat|rc> [query]"
env="$1"; shift
if [[ $# -gt 0 ]]; then
    printf '%s\n' "$*" | sql_exec "$env" -W
else
    sql_exec "$env" -W
fi
