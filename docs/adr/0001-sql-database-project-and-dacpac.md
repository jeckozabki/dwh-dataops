# 0001: The warehouse schema is a SQL Database Project deployed as a dacpac

**Context.** The schema, the ETL procedures and the permissions must be versioned, built and validated before deployment, and deployed the same way to every environment.

**Decision.**
- `src/sql/DwhDemo` is an SDK-style SQL Database Project (Microsoft.Build.Sql, pinned in `global.json`) targeting SQL Server 2022. T-SQL warnings are treated as errors.
- Cross-database references to the source compile against a stub project, `AdventureWorksSource`, through the SQLCMD variable `$(SourceDatabase)`. The stub is generated from the restored database and checked for drift with `make check-source-stub`.
- Deployments use SqlPackage, a pinned .NET local tool, with per-environment publish profiles.

**Consequences.**
- Builds catch broken references before deployment: a broken view fails CI with SQL71501.
- Publishing must be idempotent, so CHECK constraints are written in SQL Server's stored form (`make check-idempotent`).
- SqlPackage 170.5 ignores object-type lists in publish profiles. Exclusions such as users and logins are therefore passed on the command line (`scripts/lib.sh`).
