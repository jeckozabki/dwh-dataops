# 0005: Dedicated SQL logins with server-level read grants, no SA in pipelines

**Status.** Accepted; amended by [ADR 0007](0007-release-branches-and-shared-uat.md). Both logins exist on the UAT and the RC instance, with separate passwords (`RC_*` variables). `dwh_deployer` is `db_owner` of each warehouse database, a member of `dbcreator` and has `VIEW ANY DEFINITION` (SqlPackage reads `model` to plan a new database), so a first deployment (UAT 2, RC, RC's baseline rehearsal) creates the database without SA; `deploy.sh` then adds the `dwh_etl` user. The last consequence below no longer applies.

**Context.** The UAT jobs need credentials. SA would give the pipeline full control of the server. The ETL reads AdventureWorks2022, but the Microsoft sample databases must not be modified, so no database user can be created inside them.

**Decision.** `scripts/sql-logins.sh` manages two logins per environment:
- `dwh_deployer`: `db_owner` of DwhDemo.
- `dwh_etl`: `etl_executor` + `dw_reader`.

Both also get `CONNECT ANY DATABASE` and `SELECT ALL USER SECURABLES`: read-only access to the source without touching it. Their passwords are protected, masked, hidden CI/CD variables. Database users are not part of the SQL project, and the deploy scripts exclude them from every comparison.

**Consequences.**
- Verified: `dwh_etl` cannot create objects, change warehouse tables directly, write to the source, or create databases.
- The server-level read grants are broader than one database. That is acceptable for a sandbox that hosts only sample data. In production, the source would grant the ETL login read access itself.
- Using a non-SA login exposed a missing grant (EXECUTE on `dq` for `etl_executor`), which is now fixed.
- A new baseline deployment, which creates the database, still needs SA (break-glass).
