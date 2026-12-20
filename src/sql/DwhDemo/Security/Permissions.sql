-- Schema-level grants. Ownership chaining (all schemas owned by dbo) lets etl procedures
-- write to stg/dw/dq without granting table-level DML to the role.
GRANT EXECUTE ON SCHEMA::[etl] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[etl] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[dq] TO [etl_executor];
GO
-- The runner's last step runs dq.usp_RunChecks; without this an ETL login cannot run the
-- data-quality checks (found in M9 with the dedicated dwh_etl login).
GRANT EXECUTE ON SCHEMA::[dq] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[dw] TO [dw_reader];
GO
GRANT SELECT ON SCHEMA::[dq] TO [dw_reader];
GO
