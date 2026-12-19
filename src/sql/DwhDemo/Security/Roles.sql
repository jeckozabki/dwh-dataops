-- Database roles. Logins/users are environment-specific and are NOT part of the project;
-- they are mapped to these roles by environment setup scripts.

-- Runs the ETL: executes etl procedures, which own all writes to stg/dw/dq.
CREATE ROLE [etl_executor] AUTHORIZATION [dbo];
GO

-- Read-only consumer of the warehouse (reporting, analysts, smoke tests).
CREATE ROLE [dw_reader] AUTHORIZATION [dbo];
GO
