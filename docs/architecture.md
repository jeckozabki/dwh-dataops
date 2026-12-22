# Architecture

A small but complete DataOps setup for a SQL Server 2022 data warehouse: the warehouse schema is a SQL Database Project, the ETL is T-SQL orchestrated by Python, every change goes through tests and GitLab CI, and UAT is deployed by a manually approved pipeline job that generates a rollback script for every deployment. Requirements: [PROJECT_BRIEF.md](../PROJECT_BRIEF.md). Design decisions: [adr/](adr/).

## 1. Overview

```mermaid
flowchart LR
    subgraph Source["AdventureWorks2022 (read-only sample)"]
        P[Production.Product / Subcategory / Category]
        S[Sales.SalesOrderHeader / Detail]
    end
    subgraph DwhDemo["DwhDemo (SQL Database Project → dacpac)"]
        STG[stg.*<br/>landing copies]
        DW[dw.Dim* / dw.FactInternetSales]
        ETL[etl.Batch / BatchStep]
        DQ[dq.CheckResult]
        DEP[deploy.DeploymentHistory]
    end
    R[dwh-etl<br/>Python runner] -- "EXEC etl.usp_* in order" --> STG
    Source -- "cross-database SELECT<br/>[$(SourceDatabase)]" --> STG
    STG --> DW
    R -- "EXEC dq.usp_RunChecks" --> DQ
    R -. "batch id, status, row counts" .-> ETL
```

| Component | Where | Technology |
|---|---|---|
| Warehouse schema, ETL and DQ procedures | `src/sql/DwhDemo` | SQL Database Project (Microsoft.Build.Sql 2.4.0, Sql160) → `DwhDemo.dacpac` |
| Source model for compilation and CI | `src/sql/AdventureWorksSource` | A stub project with the AdventureWorks objects the ETL reads, generated from the restored database |
| ETL orchestration | `src/python/dwh_etl` | Python 3.13, `mssql-python`; CLI `dwh-etl run / dq / status` |
| Environments | `docker/compose.yaml` | SQL Server 2022 CU28 containers: dev, UAT, test (disposable); GitLab runner |
| Tests | `tests/` | pytest (unit, integration, DQ, smoke, deploy), sqlfluff, ruff, mypy |
| CI/CD | `.gitlab-ci.yml` | gitlab.com, all jobs on local runners (one for CI, one for UAT and RC) |
| Deployment and recovery | `scripts/deploy.sh`, `scripts/rollback.sh`, `scripts/deploytool.py` | SqlPackage 170.5.96 (local .NET tool) |

## 2. Environments

| Environment | Instance | Data | Deployed by | Purpose |
|---|---|---|---|---|
| dev | `sqlserver-dev`, `127.0.0.1:14330` | AdventureWorks2022, AdventureWorksDW2022 (reference) | `make publish-dev` | Development and exploration |
| test | `sqlserver-test`, `127.0.0.1:14332`, no volumes | Fixture source `AwFixture` (stub dacpac + `tests/fixtures/source_seed.sql`) | `scripts/deploy-test-dbs.sh` | `make test`; created and removed on each run |
| CI | `mssql` service container of the integration job | The same fixtures | The same script | Merge request and branch pipelines |
| UAT 1 (`uat1`, alias `uat`) | `sqlserver-uat`, `127.0.0.1:14331`, network `dwh-uat`; database `DwhDemo` | AdventureWorks2022 | Manual pipeline jobs | Shared acceptance of several features at once; long-lived, restored only from production by the DBA team (ADR 0008). Its history and archive keep the name `uat`. |
| UAT 2 (`uat2`) | the same instance; database `DwhDemo_UAT2` | AdventureWorks2022 (shared) | Manual pipeline jobs | A second shared acceptance database |
| RC (`rc`) | `sqlserver-rc`, `127.0.0.1:14333`, network `dwh-uat`; database `DwhDemo` | AdventureWorks2022 | Manual jobs on release candidate tags | Release verification at the production version; its own instance and logins |
| production | not part of the demo | | A person, from a release package | Never deployed by CI |

Deployment environments are defined in one place, `scripts/lib.sh` (instance, database, history name, publish profile, expected server). `scripts/deploy.sh` and `scripts/rollback.sh` check both the server and the database, because UAT 1 and UAT 2 share an instance. The process around them is in [PROJECT_BRIEF.md §9](../PROJECT_BRIEF.md) and [ADR 0007](adr/0007-release-branches-and-shared-uat.md).

The Microsoft sample databases are restored from checksum-verified backups and set to `READ_ONLY`. Nothing in the project writes to them.

## 3. Warehouse model

- **`dw.DimDate`**: generated for the dates the facts need (keys `yyyymmdd`).
- **`dw.DimProductCategory`**: category grain, with unknown member `-1`.
- **`dw.DimProduct`**: product grain, **SCD Type 2** on list price, standard cost and subcategory or category (`ValidFrom` / `ValidTo` / `IsCurrent`, one open version per business key), and Type 1 on cosmetic attributes such as name and color. Unknown member `-1`.
- **`dw.FactInternetSales`**: one row per `SalesOrderID` + `SalesOrderDetailID`, for online orders only (`OnlineOrderFlag = 1`). It resolves the product version that was valid on the order date, and order, due and ship date keys.
- **`dw.vInternetSales`**: a reporting view over the fact table and its dimensions.

Conventions:
- Surrogate keys are `<Entity>Key INT IDENTITY` and business keys are `<Entity>BK`.
- Constraints are named explicitly (`PK_`, `FK_`, `UX_`, `IX_`, `CK_`, `DF_`).
- CHECK constraints are written in the form SQL Server stores them, so publishing is idempotent.

Source-to-target mapping: [source-mapping.md](source-mapping.md).

## 4. ETL

`dwh-etl run --from D1 --to D2` runs one **batch** over an order-date window:

1. `etl.usp_StartBatch` opens an `etl.Batch` row. A filtered unique index allows only one running batch at a time.
2. Steps, each recorded in `etl.BatchStep` with status, timestamps and rows inserted, updated or deleted:
   - `usp_StageSource`: reloads `stg.*` from the source. It uses DELETE, not TRUNCATE, so the ETL role needs no ALTER permission.
   - `usp_LoadDimDate`
   - `usp_LoadDimProductCategory`
   - `usp_LoadDimProduct` (SCD1/SCD2)
   - `usp_LoadFactInternetSales`: delete and insert for the window, in one transaction.
3. `dq.usp_RunChecks` writes 11 checks to `dq.CheckResult`: duplicate and null business keys, orphan facts, unresolved keys, and reconciliation of row count and sales amount against the source.
4. `etl.usp_EndBatch` closes the batch.

The runner's exit codes are `0` OK, `1` step failure, `2` data-quality failure, and `3` configuration or connection error.

**Reruns are safe.** A window can be loaded again at any time, and the result is the same: staging is reloaded, the dimensions are merged, and the facts are replaced per window. All procedures use `SET XACT_ABORT ON`, so a failing step rolls back completely and the batch is marked `Failed`.

## 5. Testing

| Layer | What | Where it runs |
|---|---|---|
| Lint | ruff, mypy (strict), sqlfluff (T-SQL) | `make test`, CI `lint` |
| Unit | Runner logic, configuration, CLI, exit codes (coverage ≥ 85%) | `make test`, CI `unit` |
| Build | Both SQL projects; warnings are errors | `make build`, CI `build` |
| Integration | Full load against hand-computed expected totals; reruns; SCD2; failure recovery; guards; live CLI | test container, CI `integration` |
| Data quality | Each defect injected and detected (negative tests) | the same |
| Smoke | Read-only checks after a deployment, plus DQ on the last loaded window | test, CI, and every UAT deployment |
| Deploy | `deploy.sh` and `rollback.sh` round trips: reversible changes, irreversible changes blocked, drift, role permissions, baseline. Shared UAT compositions end to end (join, keep, remove, merged drops out, conflict, rollback, sign-off). The RC flow with a real release package (deploy, verify, rehearse, sign-off, reconciliation) | test container, CI |

Expected totals (`tests/fixtures/expected_totals.json`) are worked out by hand from the seed data and never regenerated from ETL output. Database test helpers refuse any server that hosts AdventureWorks.

## 6. CI/CD

```mermaid
flowchart LR
    F[feature/* branch pipeline] --> V[validate<br/>lint · unit · secret detection<br/>change set + overlaps · version check]
    V --> B[build<br/>dacpacs]
    B --> T[test<br/>integration on mssql service]
    T -. manual .-> U[uat<br/>deploy-uatN · remove-from-uatN · etl-uatN]
    U -. manual, blocking .-> S[signoff<br/>uat-signoff]
    D[develop pipeline] --> T2[validate · build · test] -. manual .-> R[refresh-uatN · etl-uatN · restored-uatN · rollback-uatN]
    RCT[tag vX.Y.Z-rc.N] --> PKG[package<br/>release-package: build once, registry] -. manual .-> RC[rc<br/>rc-deploy · rc-verify · rc-rehearse · rc-signoff]
    FT[tag vX.Y.Z] --> PR[release-promote<br/>verified, not rebuilt]
```

- **The local CI runner** runs validate, build, test and package: untagged jobs from any ref, with no access to the UAT network or the archive. The gitlab.com instance runners are off for the project, to use no CI minutes (runbook §8).
- **UAT and RC jobs** run on a **local runner**: a container with the docker executor, project-locked, protected refs only, tag `uat-local`. Their jobs join the `dwh-uat` network and mount the deployment archive volume.
- **Feature and hotfix branches run branch pipelines**, even with an open merge request. On a protected branch they get the protected UAT variables and the local runner, which merge request pipelines do not.
- **Release packages** are built once per release candidate: the dacpac, a forward script and report, and a rollback script, all generated offline against the previous release (by semver). The final tag promotes the accepted candidate's package. Nothing is deployed to production.
- **Branching** (ADR 0007, [ways-of-working.md](ways-of-working.md)): `develop` is the only long-lived branch. `feature/*` and `release/X.Y` branch from it, and `hotfix/*` from a release tag. Merges are semi-linear (rebase first), and need a green pipeline and, for features, a UAT sign-off. `main` is frozen at v0.3.1.

## 7. Deployment and recovery

Every deployment runs `scripts/deploy.sh <env>`. Shared UAT databases are deployed through `scripts/compose-uat.sh`, which builds the composition first.

1. Verify the target server and database.
2. Drift check against the archived dacpac of the current version, including role permissions.
3. Deploy report and forward script. RC also checks them against the release package.
4. Classification: an irreversible change is blocked with exit 4 unless approved.
5. **Generate the rollback script**: the new dacpac compared offline with the previous one.
6. Publish. After a first deployment, add the environment users.
7. Verify the target now equals the dacpac exactly.
8. Smoke tests.
9. Record the deployment (and the composition) in `deploy.DeploymentHistory`, and keep its archive in the `dwh-uat-deployments` volume.

Recovery means applying that rollback script (`rollback-uatN`, `rollback-rc`, which need human confirmation), not restoring a backup. Details: [deployment-runbook.md](deployment-runbook.md) and [ADR 0003](adr/0003-rollback-scripts-not-backups.md).

A UAT database restored from production (by the DBA team, for recent data) is not a recovery. `restored-uatN` checks that the copy equals a production release, adopts it, and redeploys the composition kept in the archive ([ADR 0008](adr/0008-uat-restored-from-production.md)).

## 8. Security

- No credentials in the repository. Local passwords are generated into `docker/.env` (gitignored, mode 600). CI and UAT secrets are masked and hidden GitLab variables; the UAT ones are also protected.
- The pipeline never uses SA. It uses `dwh_deployer` (`db_owner` of each warehouse database, `dbcreator`) and `dwh_etl` (`etl_executor` + `dw_reader`), with separate passwords on the UAT and RC instances. Both have read-only server-level grants to read the source ([ADR 0005](adr/0005-dedicated-logins.md)).
- The local runner is locked to the project and limited to protected refs and the pinned CI image. Its token is kept in a Docker volume and never printed.
- Images and tools are pinned: SQL Server and the CI image by digest, uv by version and SHA-256, SqlPackage, the .NET SDK, and Python packages through `uv.lock`.
- GitLab secret detection runs on every pipeline. Backups, `.env` files and dacpacs are gitignored.
