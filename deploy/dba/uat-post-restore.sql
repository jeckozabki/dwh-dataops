/* Run by the DBA team, as an administrator, right after restoring a shared UAT database from a
   production backup (docs/deployment-runbook.md §10). The restore brings production's users, whose
   SIDs do not match the logins of the UAT instance, so the UAT pipeline has no access until then.

   sqlcmd -S <uat server> -b -I -v DatabaseName="DwhDemo_UAT2" UatServer="sqlserver-uat" -i uat-post-restore.sql

   It changes only the restored database: its owner, access mode, and the two dedicated users. It
   creates no login and holds no password. Safe to run again. UatServer (the machine name the
   server must report) keeps it from being run on another instance by mistake. */
USE [master];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @db SYSNAME = N'$(DatabaseName)', @sql NVARCHAR(MAX);

IF CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) <> N'$(UatServer)'
    THROW 50100, N'This is not the UAT server (UatServer): nothing was changed.', 1;
IF ISNULL(CAST(DATABASEPROPERTYEX(@db, 'Status') AS NVARCHAR(60)), N'') <> N'ONLINE'
    THROW 50101, N'The database does not exist or is not ONLINE (restored WITH NORECOVERY?).', 1;
IF SUSER_ID(N'dwh_deployer') IS NULL OR SUSER_ID(N'dwh_etl') IS NULL
    THROW 50102, N'Login dwh_deployer or dwh_etl is missing on this instance: nothing was changed.', 1;

SET @sql = N'ALTER DATABASE ' + QUOTENAME(@db) + N' SET MULTI_USER;
ALTER DATABASE ' + QUOTENAME(@db) + N' SET READ_WRITE;
ALTER AUTHORIZATION ON DATABASE::' + QUOTENAME(@db) + N' TO [' + SUSER_SNAME(0x01) + N'];';
EXEC (@sql);

SET @sql = N'USE ' + QUOTENAME(@db) + N';
IF USER_ID(N''dwh_deployer'') IS NULL CREATE USER [dwh_deployer] FOR LOGIN [dwh_deployer];
ELSE ALTER USER [dwh_deployer] WITH LOGIN = [dwh_deployer];
IF USER_ID(N''dwh_etl'') IS NULL CREATE USER [dwh_etl] FOR LOGIN [dwh_etl];
ELSE ALTER USER [dwh_etl] WITH LOGIN = [dwh_etl];
ALTER ROLE [db_owner] ADD MEMBER [dwh_deployer];
ALTER ROLE [etl_executor] ADD MEMBER [dwh_etl];
ALTER ROLE [dw_reader] ADD MEMBER [dwh_etl];';
EXEC (@sql);
PRINT @db + N': access restored. Tell the DWH team which release and backup time it holds.';
GO
