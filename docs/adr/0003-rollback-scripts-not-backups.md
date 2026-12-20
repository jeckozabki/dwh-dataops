# 0003: Recovery by per-deployment rollback scripts, not backups

**Context.** The original brief asked for a backup before each UAT deployment. That is impractical for real warehouses. Backups are large and slow; a restore also discards every ETL load after the backup; and backups are usually owned by a DBA function. The brief was revised (brief §10).

**Decision.** Every deployment generates, reviews, archives and tests a **rollback script**: SqlPackage compares the previously deployed dacpac (taken from the archive) with the new one, offline. The script is exact because of two checks: a drift check before the deployment (target equals previous version, including role permissions) and a verification after it (target equals new version).
- Irreversible changes, meaning data-loss alerts or dropped tables or columns, are blocked (exit 4) unless explicitly approved. They should be split into expand, migrate and contract steps.
- Rollbacks require human approval. They apply only to the latest deployment, and are verified and smoke-tested.
- The first deployment of a database is a baseline; its rollback drops the database.

**Consequences.**
- Recovery takes seconds and keeps ETL data loaded since the deployment. The exception is data held only in objects the deployment added; `rollback-discards.json` lists it.
- The archive (`dwh-uat-deployments`) is now critical state and must be kept.
- Data lost by an approved irreversible change cannot be recovered by a rollback.
- Rollback scripts generated before role permissions were handled lack REVOKEs. This is documented in runbook §9, and archived scripts are never edited.
