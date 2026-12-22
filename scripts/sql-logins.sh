#!/usr/bin/env bash
# Create or update the dedicated SQL logins of an instance (idempotent). Run as SA through
# the container; passwords travel as environment variables, never on a command line.
#   dwh_deployer  db_owner in each warehouse database      -> deployments, rollbacks, smoke tests
#   dwh_etl       etl_executor + dw_reader in each one     -> ETL runs (dwh-etl run / dq / status)
# Warehouse databases per instance: uat -> DwhDemo (UAT 1), DwhDemo_UAT2 (UAT 2); rc -> DwhDemo;
# test -> DwhDemo. Each instance has its own passwords, so UAT credentials cannot change RC.
# dwh_deployer is also in dbcreator on the uat and rc instances: a first (baseline) deployment
# creates its database, and on RC the rollback rehearsal of that baseline drops and re-creates it.
# SQL Server makes the creating login the database's owner; the login still cannot change other
# databases. It also gets VIEW ANY DEFINITION there (read-only): SqlPackage reads model to plan a
# new database. deploy.sh then creates the environment users in the new database (ensure-users).
# Both also get CONNECT ANY DATABASE + SELECT ALL USER SECURABLES: read-only access to the
# source database without creating a user inside it (the Microsoft sample databases are never
# modified). Nothing here writes to AdventureWorks*.
# Passwords: MSSQL_<ENV>_DEPLOYER_PASSWORD / MSSQL_<ENV>_ETL_PASSWORD from the environment,
# else from docker/.env.
# Usage: scripts/sql-logins.sh <uat|rc|test>
source "$(dirname "$0")/lib.sh"

env="${1:?usage: sql-logins.sh <uat|rc|test>}"
case "$env" in
    uat)     DATABASES="DwhDemo DwhDemo_UAT2" ;;
    rc|test) DATABASES="DwhDemo" ;;
    *)       die "logins are managed for the uat, rc and test instances only" ;;
esac
export DATABASES
upper="$(tr '[:lower:]' '[:upper:]' <<<"$env")"
dep_key="MSSQL_${upper}_DEPLOYER_PASSWORD"; etl_key="MSSQL_${upper}_ETL_PASSWORD"
DEPLOYER_PW="${!dep_key:-$(env_value "$dep_key")}"
ETL_PW="${!etl_key:-$(env_value "$etl_key")}"
[[ -n "$DEPLOYER_PW" && -n "$ETL_PW" ]] || die "missing $dep_key / $etl_key (run scripts/init-env.sh)"
[[ "$DEPLOYER_PW$ETL_PW" != *"'"* ]] || die "passwords must not contain single quotes"
export DEPLOYER_PW ETL_PW
ctr="$(container_for "$env")"
# sqlcmd reads environment variables as scripting variables: $(DB_VALUES) below is the list of
# warehouse databases as a VALUES literal, built here from the fixed names above.
DB_VALUES="$(printf "(N'%s')," $DATABASES)"; DB_VALUES="${DB_VALUES%,}"; export DB_VALUES
export INSTANCE="$env"

log "[$env] logins dwh_deployer, dwh_etl"
docker exec -i -e DEPLOYER_PW -e ETL_PW -e DB_VALUES -e INSTANCE "$ctr" bash -c \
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
IF '$(INSTANCE)' IN ('uat', 'rc')
BEGIN
    ALTER SERVER ROLE [dbcreator] ADD MEMBER [dwh_deployer];
    GRANT VIEW ANY DEFINITION TO [dwh_deployer];   -- SqlPackage reads model to plan a new database
END;
GRANT CONNECT ANY DATABASE TO [dwh_etl];
GRANT SELECT ALL USER SECURABLES TO [dwh_etl];
GO
DECLARE @db SYSNAME, @sql NVARCHAR(MAX);
DECLARE dbs CURSOR LOCAL FAST_FORWARD FOR SELECT name FROM (VALUES $(DB_VALUES)) AS d (name);
OPEN dbs;
FETCH NEXT FROM dbs INTO @db;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF DB_ID(@db) IS NULL
        PRINT @db + ' does not exist yet: its first deployment creates it and adds the users (deploy.sh)';
    ELSE
    BEGIN
        SET @sql = N'USE ' + QUOTENAME(@db) + N';
-- A database created by dwh_deployer (baseline deployment) is owned by it: the login is dbo.
-- A database restored from another instance has users with that instance''s SIDs: re-map them.
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE sid = SUSER_SID(N''dwh_deployer''))
BEGIN
    IF USER_ID(N''dwh_deployer'') IS NULL CREATE USER [dwh_deployer] FOR LOGIN [dwh_deployer];
    ELSE ALTER USER [dwh_deployer] WITH LOGIN = [dwh_deployer];
END;
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE sid = SUSER_SID(N''dwh_etl''))
BEGIN
    IF USER_ID(N''dwh_etl'') IS NULL CREATE USER [dwh_etl] FOR LOGIN [dwh_etl];
    ELSE ALTER USER [dwh_etl] WITH LOGIN = [dwh_etl];
END;
IF USER_ID(N''dwh_deployer'') IS NOT NULL ALTER ROLE [db_owner] ADD MEMBER [dwh_deployer];
ALTER ROLE [etl_executor] ADD MEMBER [dwh_etl];
ALTER ROLE [dw_reader] ADD MEMBER [dwh_etl];';
        EXEC (@sql);
        PRINT @db + ': users and role memberships in place';
    END;
    FETCH NEXT FROM dbs INTO @db;
END;
CLOSE dbs; DEALLOCATE dbs;
GO
SELECT p.name, STRING_AGG(sp.permission_name, ', ') WITHIN GROUP (ORDER BY sp.permission_name)
FROM sys.server_principals AS p
JOIN sys.server_permissions AS sp ON sp.grantee_principal_id = p.principal_id AND sp.permission_name <> 'CONNECT SQL'
WHERE p.name IN (N'dwh_deployer', N'dwh_etl')
GROUP BY p.name;
SQL
