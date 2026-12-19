#!/usr/bin/env bash
# Create or update the dedicated SQL logins of an environment (idempotent). Run as SA through
# the container; passwords travel as environment variables, never on a command line.
#   dwh_deployer  db_owner in DwhDemo                      -> deployments, rollbacks, smoke tests
#   dwh_etl       etl_executor + dw_reader in DwhDemo      -> ETL runs (dwh-etl run / dq / status)
# Both also get CONNECT ANY DATABASE + SELECT ALL USER SECURABLES: read-only access to the
# source database without creating a user inside it (the Microsoft sample databases are never
# modified). Nothing here writes to AdventureWorks*.
# Passwords: MSSQL_<ENV>_DEPLOYER_PASSWORD / MSSQL_<ENV>_ETL_PASSWORD from the environment,
# else from docker/.env.
# Usage: scripts/sql-logins.sh <uat|test>
source "$(dirname "$0")/lib.sh"

env="${1:?usage: sql-logins.sh <uat|test>}"
[[ "$env" == uat || "$env" == test ]] || die "logins are managed for uat and test only"
upper="$(tr '[:lower:]' '[:upper:]' <<<"$env")"
dep_key="MSSQL_${upper}_DEPLOYER_PASSWORD"; etl_key="MSSQL_${upper}_ETL_PASSWORD"
DEPLOYER_PW="${!dep_key:-$(env_value "$dep_key")}"
ETL_PW="${!etl_key:-$(env_value "$etl_key")}"
[[ -n "$DEPLOYER_PW" && -n "$ETL_PW" ]] || die "missing $dep_key / $etl_key (run scripts/init-env.sh)"
[[ "$DEPLOYER_PW$ETL_PW" != *"'"* ]] || die "passwords must not contain single quotes"
export DEPLOYER_PW ETL_PW
ctr="$(container_for "$env")"

log "[$env] logins dwh_deployer, dwh_etl"
docker exec -i -e DEPLOYER_PW -e ETL_PW "$ctr" bash -c \
    'SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" exec /opt/mssql-tools18/bin/sqlcmd -C -S localhost -U sa -b -I -h -1 -W' <<'SQL'
SET NOCOUNT ON;
IF SUSER_ID(N'dwh_deployer') IS NULL
    CREATE LOGIN [dwh_deployer] WITH PASSWORD = N'$(DEPLOYER_PW)', CHECK_POLICY = ON, DEFAULT_DATABASE = [master];
ELSE
    ALTER LOGIN [dwh_deployer] WITH PASSWORD = N'$(DEPLOYER_PW)';
IF SUSER_ID(N'dwh_etl') IS NULL
    CREATE LOGIN [dwh_etl] WITH PASSWORD = N'$(ETL_PW)', CHECK_POLICY = ON, DEFAULT_DATABASE = [master];
ELSE
    ALTER LOGIN [dwh_etl] WITH PASSWORD = N'$(ETL_PW)';
GRANT CONNECT ANY DATABASE TO [dwh_deployer];
GRANT SELECT ALL USER SECURABLES TO [dwh_deployer];
GRANT CONNECT ANY DATABASE TO [dwh_etl];
GRANT SELECT ALL USER SECURABLES TO [dwh_etl];
GO
IF DB_ID(N'DwhDemo') IS NULL
BEGIN
    PRINT 'DwhDemo does not exist yet: database users are created after its first deployment';
    RETURN;
END;
EXEC (N'USE [DwhDemo];
IF USER_ID(N''dwh_deployer'') IS NULL CREATE USER [dwh_deployer] FOR LOGIN [dwh_deployer];
IF USER_ID(N''dwh_etl'') IS NULL CREATE USER [dwh_etl] FOR LOGIN [dwh_etl];
ALTER ROLE [db_owner] ADD MEMBER [dwh_deployer];
ALTER ROLE [etl_executor] ADD MEMBER [dwh_etl];
ALTER ROLE [dw_reader] ADD MEMBER [dwh_etl];');
PRINT 'DwhDemo users and role memberships in place';
GO
SELECT p.name, STRING_AGG(sp.permission_name, ', ') WITHIN GROUP (ORDER BY sp.permission_name)
FROM sys.server_principals AS p
JOIN sys.server_permissions AS sp ON sp.grantee_principal_id = p.principal_id AND sp.permission_name <> 'CONNECT SQL'
WHERE p.name IN (N'dwh_deployer', N'dwh_etl')
GROUP BY p.name;
SQL
