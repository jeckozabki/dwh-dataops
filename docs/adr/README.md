# Architecture decision records

| # | Decision | Status |
|---|---|---|
| [0001](0001-sql-database-project-and-dacpac.md) | The warehouse schema is a SQL Database Project deployed as a dacpac | Accepted |
| [0002](0002-deterministic-fixtures-in-ci.md) | CI tests against deterministic fixtures, not full AdventureWorks | Accepted |
| [0003](0003-rollback-scripts-not-backups.md) | Recovery by per-deployment rollback scripts, not backups | Accepted (brief revised) |
| [0004](0004-local-docker-runner-for-uat.md) | UAT is deployed by a local GitLab runner container | Accepted (amended by 0007) |
| [0005](0005-dedicated-logins.md) | Dedicated SQL logins with server-level read grants, no SA in pipelines | Accepted (amended by 0007) |
| [0006](0006-python-runner-mssql-python.md) | The ETL runner is Python with mssql-python; the logic stays in T-SQL | Accepted |
| [0007](0007-release-branches-and-shared-uat.md) | Release branches, shared UAT compositions and an RC database | Accepted (amended by 0008) |
| [0008](0008-uat-restored-from-production.md) | A shared UAT database restored from production rejoins the process | Accepted |
