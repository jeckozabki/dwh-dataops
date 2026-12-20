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
        test) echo "dwh-sqlserver-test" ;;
        *)   die "unknown environment '${1:-}' (expected: dev|uat|test)" ;;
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

# Populate the TARGET_ARGS array with SqlPackage target connection arguments for an environment.
# NOTE: SqlPackage only accepts the password as an argument, so it is briefly visible in the
# local process list. Acceptable for the local containers; CI/UAT handling is in M7/M8.
# Database users and logins are managed per environment (scripts/sql-logins.sh), not by the
# project, so every comparison against a live database ignores them. SqlPackage 170.5 ignores
# ExcludeObjectTypes/DoNotDropObjectTypes in publish profiles (seen in M9); on the command line
# it honours them, so the option goes with the target arguments.
PRINCIPAL_EXCLUDES=("/p:ExcludeObjectTypes=Users;Logins")

sqlpackage_target_args() {
    local env="$1" upper port pw
    container_for "$env" >/dev/null
    upper="$(tr '[:lower:]' '[:upper:]' <<<"$env")"
    port="$(grep "^MSSQL_${upper}_PORT=" "$ENV_FILE" | cut -d= -f2-)"
    pw="$(grep "^MSSQL_${upper}_SA_PASSWORD=" "$ENV_FILE" | cut -d= -f2-)"
    [[ -n "$port" && -n "$pw" ]] || die "missing MSSQL_${upper}_PORT/PASSWORD in docker/.env"
    TARGET_ARGS=(/tsn:"127.0.0.1,$port" /tu:sa /tp:"$pw" /ttsc:True "${PRINCIPAL_EXCLUDES[@]}")
}

# Read one key from docker/.env.
env_value() { grep "^$1=" "$ENV_FILE" | cut -d= -f2- || true; }

# Export the DWH_* variables the Python runner and tests read, for a local container.
# The runner itself never reads docker/.env; only these local wrappers do.
export_dwh_env() {
    local env="$1" upper
    container_for "$env" >/dev/null
    upper="$(tr '[:lower:]' '[:upper:]' <<<"$env")"
    export DWH_SQL_HOST=127.0.0.1
    DWH_SQL_PORT="$(env_value "MSSQL_${upper}_PORT")"
    DWH_SQL_PASSWORD="$(env_value "MSSQL_${upper}_SA_PASSWORD")"
    [[ -n "$DWH_SQL_PORT" && -n "$DWH_SQL_PASSWORD" ]] \
        || die "missing MSSQL_${upper}_PORT/SA_PASSWORD in docker/.env (run scripts/init-env.sh)"
    export DWH_SQL_PORT DWH_SQL_PASSWORD
    export DWH_SQL_USER=sa DWH_DATABASE=DwhDemo DWH_TRUST_SERVER_CERT=true
}

# Print the operations contained in a SqlPackage DeployReport XML; return 1 if there are any.
report_operations() {
    local report="$1"
    if grep -q '<Operation ' "$report"; then
        grep -o '<Operation Name="[^"]*">\(<Item Value="[^"]*"[^>]*>\)*' "$report" \
            | sed -E 's/<Operation Name="([^"]*)">/  \1: /; s/<Item Value="([^"]*)"[^>]*>/\1 /g'
        return 1
    fi
    echo "  (no operations)"
}

# ---------------------------------------------------------------------------------------------
# Deployment helpers (scripts/deploy.sh, scripts/rollback.sh). Connection: DWH_SQL_* variables.
# ---------------------------------------------------------------------------------------------
DEPLOY_ENVS="uat test"

deploy_profile() {
    case "$1" in
        uat)  echo "$REPO_ROOT/deploy/profiles/uat.publish.xml" ;;
        test) echo "$REPO_ROOT/deploy/profiles/ci.publish.xml" ;;
        *)    die "deployments target only: $DEPLOY_ENVS (dev uses scripts/publish.sh)" ;;
    esac
}

# Machine name the target server must report; guards against deploying to the wrong instance.
expected_server() {
    if [[ -n "${DEPLOY_EXPECTED_SERVER:-}" ]]; then echo "$DEPLOY_EXPECTED_SERVER"; return; fi
    case "$1" in
        uat)  echo "sqlserver-uat" ;;
        test) echo "sqlserver-test" ;;
    esac
}

# Use DWH_* from the environment (CI, runner); fall back to docker/.env for local containers.
ensure_dwh_env() {
    if [[ -z "${DWH_SQL_HOST:-}" ]]; then export_dwh_env "$1"; fi
    DWH_TARGET=(/tsn:"$DWH_SQL_HOST,$DWH_SQL_PORT" /tu:"$DWH_SQL_USER" /tp:"$DWH_SQL_PASSWORD" /ttsc:True
                /tdn:"${DWH_DATABASE:-DwhDemo}" "${PRINCIPAL_EXCLUDES[@]}")
}

dtool() { uv run --project "$REPO_ROOT" python "$REPO_ROOT/scripts/deploytool.py" "$@"; }

# Read one key of a JSON file (empty string if missing or null).
jget() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else (str(v).lower() if isinstance(v,bool) else v))' "$1" "$2"; }

# Role permissions the target has beyond the dacpac -> REVOKE statements in <out> (empty if none).
# SqlPackage compares permissions only with DropPermissionsNotInSource, which against a live
# database would also revoke the environment users' CONNECT and PUBLIC's defaults; so the script
# is generated with it and only the REVOKEs aimed at database roles are kept (deploytool).
role_permission_revokes() {
    local dacpac="$1" profile="$2" out="$3"
    dotnet sqlpackage /a:Script /q:True /sf:"$dacpac" /pr:"$profile" "${DWH_TARGET[@]}" \
        /p:DropPermissionsNotInSource=True /op:"$out.full.sql" >/dev/null
    dtool role-revokes "$out.full.sql" > "$out"
    rm -f -- "$out.full.sql"
}

# Fail unless the target database equals the dacpac: DeployReport without operations, and no
# role permissions beyond the dacpac (<report>-role-permissions.sql lists any).
assert_target_matches() {
    local dacpac="$1" profile="$2" report="$3" extra="${3%.xml}-role-permissions.sql"
    dotnet sqlpackage /a:DeployReport /q:True /sf:"$dacpac" /pr:"$profile" "${DWH_TARGET[@]}" \
        /op:"$report" >/dev/null
    report_operations "$report" >/dev/null || return 1
    role_permission_revokes "$dacpac" "$profile" "$extra"
    if [[ -s "$extra" ]]; then
        printf '  role permissions not in the dacpac:\n' >&2; sed 's/^/    /' "$extra" >&2
        return 1
    fi
}
