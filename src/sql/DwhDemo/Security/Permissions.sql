-- Schema-level grants. Ownership chaining (all schemas owned by dbo) lets etl procedures
-- write to stg/dw/dq without granting table-level DML to the role.
GRANT EXECUTE ON SCHEMA::[etl] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[etl] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[dq] TO [etl_executor];
GO
GRANT SELECT ON SCHEMA::[dw] TO [dw_reader];
GO
GRANT SELECT ON SCHEMA::[dq] TO [dw_reader];
GO
