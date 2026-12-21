# 0006: The ETL runner is Python with mssql-python; the logic stays in T-SQL

**Context.** The ETL needs orchestration with batch tracking, ordered steps, effective dates for SCD2, exit codes for schedulers and CI, and configuration without secrets in code.

**Decision.**
- The transformations live in T-SQL procedures inside the dacpac, so they are versioned, deployed and rolled back with the schema.
- `dwh_etl` (Python 3.13, uv-managed) only orchestrates. It calls the procedures in a fixed order, reads the step results, and maps outcomes to exit codes 0, 1, 2 and 3.
- The database driver is Microsoft's `mssql-python`, which needs no ODBC driver installation. On Debian or Ubuntu it does need `libltdl7`.
- Configuration comes only from `DWH_*` environment variables.

**Consequences.**
- One code path serves `make etl`, the tests, CI, `etl-uatN` and the RC verification. Unit tests cover the orchestration without a database.
- Logic changes are SQL project changes, with the same review, tests and rollback scripts as schema changes.
