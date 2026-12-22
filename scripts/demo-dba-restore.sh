#!/usr/bin/env bash
# DEMO ONLY, DESTRUCTIVE: plays the DBA team, which the demo setup does not have. In the real process
# the DWH team never restores a database (ADR 0008, docs/deployment-runbook.md §10).
#
#   scripts/demo-dba-restore.sh <uat1|uat2|test>
#
# 1. Takes a COPY_ONLY backup of RC, the stand-in for production (RC is at the production version
#    between releases; it is only read).
# 2. Restores it over the UAT database, after asking for the database name (or CONFIRM_DATABASE):
#    the test data of every feature in it is lost.
# 3. Runs deploy/dba/uat-post-restore.sql, as the DBA team does.
# Then it is the DWH team's turn: the restored-uatN job. test: the disposable container, to try it.
source "$(dirname "$0")/lib.sh"

env="${1:-}"
case "$env" in uat1|uat2|test) ;; *) die "usage: scripts/demo-dba-restore.sh <uat1|uat2|test>" ;; esac
db="$(env_database "$env")"; ctr="$(container_for "$env")"; rc="$(container_for rc)"
echo "Simulated DBA restore: a backup of RC REPLACES $db on $ctr, with all its data."
typed="${CONFIRM_DATABASE:-}"
if [[ -z "$typed" ]]; then
    [[ -t 0 ]] || die "type the database name to confirm (interactive), or set CONFIRM_DATABASE"
    read -r -p "Type the database name ($db) to confirm: " typed
fi
[[ "$typed" == "$db" ]] || die "confirmation did not match; nothing was changed"

bak=/var/opt/mssql/backup/demo-production.bak
cleanup() { docker exec "$rc" rm -f -- "$bak" || true; docker exec "$ctr" rm -f -- "$bak" || true; }
trap cleanup EXIT
log "backup of RC (the production stand-in)"
sql_exec rc <<<"BACKUP DATABASE [$(env_database rc)] TO DISK = N'$bak' WITH COPY_ONLY, INIT, COMPRESSION, CHECKSUM;"
docker exec "$ctr" mkdir -p "$(dirname "$bak")"
docker exec "$rc" cat "$bak" | docker exec -i "$ctr" bash -c 'cat > "$1"' _ "$bak"

# MOVE clauses from the backup's own file list.
moves="$(sql_exec "$env" -h -1 -W -s '|' <<<"SET NOCOUNT ON; RESTORE FILELISTONLY FROM DISK = N'$bak';" \
    | awk -F'|' -v db="$db" '$3 == "D" || $3 == "L" {
        printf "%sMOVE N'\''%s'\'' TO N'\''/var/opt/mssql/data/%s_restored%d.%s'\''", (n++ ? ", " : ""), $1, db, n, ($3 == "D" ? "mdf" : "ldf") }')"
[[ -n "$moves" ]] || die "could not read the file list of the backup"
log "restoring $db"
sql_exec "$env" <<SQL
IF DB_ID(N'$db') IS NOT NULL
    ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
RESTORE DATABASE [$db] FROM DISK = N'$bak' WITH REPLACE, CHECKSUM, $moves;
SQL
log "deploy/dba/uat-post-restore.sql"
sql_exec "$env" -v DatabaseName="$db" UatServer="sqlserver-$(env_instance "$env")" < "$REPO_ROOT/deploy/dba/uat-post-restore.sql"
log "handed over: $db holds the release RC is at. Next, the DWH team: the restored-$env job"
