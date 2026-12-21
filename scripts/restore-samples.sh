#!/usr/bin/env bash
# Restore the AdventureWorks sample databases into a project container and mark them READ_ONLY
# (the project must never modify the Microsoft sample databases).
#   dev: AdventureWorks2022 + AdventureWorksDW2022      uat, rc: AdventureWorks2022
# Usage: scripts/restore-samples.sh <dev|uat|rc> [--force]
#   --force  re-restore databases that already exist (asks for confirmation)
source "$(dirname "$0")/lib.sh"

env="${1:-}"; force="${2:-}"
container_for "$env" >/dev/null
case "$env" in
    dev) DBS=(AdventureWorks2022 AdventureWorksDW2022) ;;
    uat|rc) DBS=(AdventureWorks2022) ;;
    *) die "samples are restored on the dev, uat and rc instances only" ;;
esac

"$REPO_ROOT/scripts/get-samples.sh"

db_exists() {
    local n
    n="$(printf "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name = N'%s';\n" "$1" \
        | sql_exec "$env" -h -1 -W)"
    [[ "$n" == "1" ]]
}

for db in "${DBS[@]}"; do
    if db_exists "$db"; then
        if [[ "$force" != "--force" ]]; then
            log "[$env] $db already exists; skipping (use --force to re-restore)"
            continue
        fi
        read -r -p "Re-restore will REPLACE [$db] on $env. Type the database name to confirm: " answer
        [[ "$answer" == "$db" ]] || die "confirmation did not match; aborting"
    fi

    bak="/var/opt/mssql/samples/$db.bak"
    # Build MOVE clauses from the backup's own file list instead of hard-coding logical names.
    moves="$(printf "SET NOCOUNT ON; RESTORE FILELISTONLY FROM DISK = N'%s';\n" "$bak" \
        | sql_exec "$env" -h -1 -W -s '|' \
        | awk -F'|' -v db="$db" '
            $3 == "D" { ext = (nd++ == 0) ? ".mdf" : "_" nd ".ndf" }
            $3 == "L" { ext = (nl++ == 0) ? "_log.ldf" : "_log" nl ".ldf" }
            $3 != "D" && $3 != "L" { print "UNSUPPORTED " $3 > "/dev/stderr"; exit 1 }
            { printf "%s MOVE N'\''%s'\'' TO N'\''/var/opt/mssql/data/%s%s'\''", (NR > 1 ? "," : ""), $1, db, ext }')"
    [[ -n "$moves" ]] || die "could not read file list from $bak"

    log "[$env] restoring $db"
    sql_exec "$env" <<SQL
IF DB_ID(N'$db') IS NOT NULL
    ALTER DATABASE [$db] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
RESTORE DATABASE [$db] FROM DISK = N'$bak' WITH $moves, REPLACE, RECOVERY, STATS = 25;
ALTER DATABASE [$db] SET MULTI_USER;
ALTER DATABASE [$db] SET READ_ONLY WITH ROLLBACK IMMEDIATE;
SQL
    log "[$env] $db restored and set READ_ONLY"
done
