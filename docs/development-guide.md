# Development Guide

This guide takes a developer from a fresh clone to a working local environment.
Sections are added as milestones land.

## 1. Prerequisites

| Tool | Version | Check |
|---|---|---|
| Docker Engine + Compose v2 | 24+ | `docker compose version` |
| .NET SDK | 10.0.4xx (pinned in `global.json`) | `dotnet --version` |
| uv | 0.9+ | `uv --version` |
| Git | 2.40+ | `git --version` |
| openssl, curl, sha256sum | any | used by setup scripts |

Nothing else is installed globally:
- SqlPackage is a .NET local tool (`dotnet-tools.json`).
- Python 3.13 and all Python packages are managed by uv in `.venv`.
- No ODBC driver is needed: the `mssql-python` driver ships its own native library.

## 2. Bootstrap the toolchain

```bash
make bootstrap     # dotnet tool restore + uv sync
make check-tools   # prints pinned versions
```

## 3. Start SQL Server (dev + UAT)

```bash
make up
```

`make up` does the following:
1. Creates `docker/.env` with randomly generated SA passwords on first run. The file is gitignored, has mode 600 and is never overwritten. `docker/.env.example` lists the variables.
2. Creates the `.data/samples/` folder and the `dwh-uat` Docker network. The local GitLab runner uses that network to reach UAT.
3. Starts both containers and waits until they are healthy (timeout 120 s, `UP_TIMEOUT` to override).

| Instance | Container | Host endpoint | Purpose |
|---|---|---|---|
| dev | `dwh-sqlserver-dev` | `127.0.0.1,14330` | development: AdventureWorks2022, AdventureWorksDW2022, DwhDemo |
| UAT | `dwh-sqlserver-uat` | `127.0.0.1,14331` | user acceptance: AdventureWorks2022, DwhDemo |

- **Image:** `mcr.microsoft.com/mssql/server:2022-CU28-GDR1-ubuntu-22.04`, pinned and overridable via `MSSQL_IMAGE`.
- **Ports:** bound to localhost only.
- **Storage:** data and backups live in named Docker volumes (`dwh_mssql-<env>-data`, `dwh_mssql-<env>-backup`), so they survive `make down`. A one-shot `volume-perms` service makes the backup volumes writable by the `mssql` user (uid 10001).

Other targets:
- `make ps`, `make logs`, `make restart` and `make down` manage the containers.
- `make down` keeps the volumes. To wipe everything, use `docker compose -f docker/compose.yaml down -v`. This is destructive: you need to run `make samples` again afterwards.

## 4. Restore the sample databases

```bash
make samples
```

`make samples` does the following:
1. Downloads `AdventureWorks2022.bak` and `AdventureWorksDW2022.bak` from Microsoft's
   [sql-server-samples releases](https://github.com/Microsoft/sql-server-samples/releases/tag/adventureworks) into `.data/samples/`. The folder is gitignored and backups are never committed.
2. Verifies each file against the SHA-256 checksums committed in `scripts/samples.sha256`. A mismatch aborts the run.
3. Restores AW2022 and AWDW2022 on dev, and AW2022 on UAT. The logical file names are read from the backup itself.
4. Sets the sample databases to **READ_ONLY**. The project must never modify them, and SQL Server now enforces this: writes fail with Msg 3906.

Re-running is safe because existing databases are skipped. `scripts/restore-samples.sh <dev|uat> --force` re-restores, after you type the database name to confirm.

Verify with:

```bash
make db-check     # row counts, read-only flags, versions
make db-connect   # Python connectivity via mssql-python
```

Reference values for AdventureWorks2022, observed 2026-12-19:

| Measure | Value |
|---|---|
| `Sales.SalesOrderHeader` rows | 31,465 |
| online orders (`OnlineOrderFlag = 1`) | 27,659 |
| `Sales.SalesOrderDetail` rows | 121,317 |
| `Production.Product` rows | 504 |
| online order date range | 2011-05-31 → 2014-06-30 |
| AdventureWorksDW2022 `FactInternetSales` rows | 60,398 |

## 5. Running ad-hoc SQL

```bash
scripts/sql.sh dev "SELECT name FROM sys.databases"
scripts/sql.sh uat < some-script.sql
```

The helper runs `sqlcmd` inside the container. The SA password is read from the container's environment, so it never appears in your shell history or the process list.

## 6. Build and publish the DwhDemo database

```bash
make build             # dotnet build -> artifacts/dacpac/DwhDemo.dacpac (+ SHA256SUMS)
make report-dev        # DeployReport.xml + Deploy.sql in artifacts/dev/, nothing published
make publish-dev       # report, script, then publish to DwhDemo on dev
make check-idempotent  # fails if dev differs from the dacpac (expect "no operations")
```

**Project layout (`src/sql/DwhDemo`, SDK-style `Microsoft.Build.Sql`, target SQL Server 2022):**

| Folder | Contents |
|---|---|
| `Schemas/` | `stg`, `dw`, `etl`, `dq`, `deploy` |
| `Security/` | roles `etl_executor` and `dw_reader`, plus schema-level grants. Logins and users are per environment and are not in the project |
| `Tables/<schema>/` | `etl.Batch`, `etl.BatchStep`, `dq.CheckResult`, `deploy.DeploymentHistory` (warehouse tables follow in M4) |
| `Functions/<schema>/` | `dq.fnSourceInternetSales`, which gives source-side totals for reconciliation |
| `Views/`, `StoredProcedures/` | added in M4 |

**Build rules:**
- `TreatTSqlWarningsAsErrors` is on. An accepted warning must be suppressed in its own file, with a justification.
- Cross-database source access uses `[$(SourceDatabase)].Schema.Table`. The build resolves it against the `AdventureWorksSource` project, so a misspelt source column fails the build (SQL71561).
- The SQLCMD variable `SourceDatabase` defaults to `AdventureWorks2022` and is set per environment in `deploy/profiles/<env>.publish.xml`.

**Dev publish profile (`deploy/profiles/dev.publish.xml`):**
- `BlockOnPossibleDataLoss=True`.
- `DropObjectsNotInSource=True`, except users, logins and role membership.
- `ScriptDatabaseOptions=False`: database options are managed per environment.

UAT is never published with `publish.sh`. It goes through the controlled deployment in `scripts/deploy.sh` (M7).

**Idempotency:** publishing the same dacpac twice must report no operations. Write CHECK constraints the way SQL Server stores them. For example, `[Status] IN ('A','B')` must be written as `[Status] = 'B' OR [Status] = 'A'`. Otherwise every publish drops and re-creates the constraint.

## 7. ETL: warehouse model and procedures

**Warehouse objects:**

| Object | Purpose |
|---|---|
| `stg.ProductCategory`, `stg.ProductSubcategory`, `stg.Product` | full copy of product reference data, reloaded every batch |
| `stg.InternetSales` | online order lines for the batch window |
| `dw.DimDate` | calendar, key `yyyymmdd`; names independent of session language |
| `dw.DimProductCategory` | SCD1, `ProductCategoryBK` = ProductCategoryID |
| `dw.DimProduct` | SCD2 on cost, price, subcategory and category; SCD1 on everything else (see the header of `usp_LoadDimProduct`) |
| `dw.FactInternetSales` | one row per order line, business key (`SalesOrderID`, `SalesOrderDetailID`) |
| `dw.vInternetSales`, `etl.vBatchSummary` | consumer view and batch monitoring view |

The unknown members (key `-1`) of every dimension are created by the post-deployment script, which is idempotent.

**Batch flow** (one batch = one inclusive order-date window; only one batch can run at a time):

```
etl.usp_StartBatch @WindowFrom, @WindowTo -> @BatchId
  etl.usp_StageSource             delete + reload staging (products in full, order lines in the window)
  etl.usp_LoadDimDate             insert any missing dates (window + due/ship dates)
  etl.usp_LoadDimProductCategory  SCD1 upsert
  etl.usp_LoadDimProduct          SCD1 overwrite, SCD2 versioning (@EffectiveDate, default today UTC)
  etl.usp_LoadFactInternetSales   delete the window + insert, in one transaction
  dq.usp_RunChecks                11 checks -> dq.CheckResult, @ErrorCount
etl.usp_EndBatch @BatchId, 'Succeeded' | 'Failed'
```

**How each step behaves:**
- Each step logs to `etl.BatchStep` (status, timestamps, rows inserted/updated/deleted) before and after its own transaction.
- When a step fails, its changes are rolled back, the step is logged `Failed` with the error number and message, and the error is re-raised.
- **Reruns are safe.** Rerunning a window produces identical results: dimensions report 0 changes and facts are replaced one-for-one. A failed batch is recovered simply by running the window again.
- **A batch stuck as `Running`** (for example after a crashed runner) blocks new batches with error 50002. Release it with `EXEC etl.usp_EndBatch @BatchId = <id>, @Status = 'Failed', @ErrorMessage = N'...'`.

**Running the ETL.** The supported orchestrator is the Python runner (section 8). For direct verification of the procedures:

```bash
make etl-sql FROM=2013-01-01 TO=2013-12-31   # one SQL-only batch on dev
make test-sql                                # SCD2, DQ negative and failure-recovery tests (dev)
```

The SQL tests run in rolled-back transactions, except `failure_recovery.sql`. That test checks a step's own rollback, so it leaves one `Failed` batch in the history.

**Reference results on dev (full AdventureWorks2022):**

| Window | Order lines | Sales |
|---|---|---|
| 2011 | 1,201 | 3,863,120.2134 |
| 2012 | 2,743 | 6,390,599.9473 |
| 2013 | 28,959 | 10,732,127.33 |
| 2014 | 27,495 | 8,372,829.73 |
| **all** | **60,398** (27,659 orders) | **29,358,677.2207**, equal to AdventureWorksDW2022, including per category |

## 8. Python ETL runner (`dwh-etl`)

The supported orchestrator. It runs the T-SQL steps of section 7 in order, captures every step's result, and returns a meaningful exit code.

```bash
make etl FROM=2013-01-01 TO=2013-12-31          # dev, via scripts/etl.sh
make etl-status                                  # recent batches
scripts/etl.sh dev run --from 2014-01-01 --to 2014-12-31 --json
scripts/etl.sh dev dq  --from 2013-01-01 --to 2013-12-31   # checks only (smoke test)
uv run dwh-etl --help                            # any environment: configure DWH_* variables
```

| Command | Does |
|---|---|
| `run --from D --to D [--effective-date D] [--json]` | full batch: load steps, then data-quality checks |
| `dq --from D --to D [--json]` | data-quality checks only, in their own batch |
| `status [--limit N] [--json]` | most recent batches from `etl.vBatchSummary` |

| Exit code | Meaning |
|---|---|
| 0 | batch succeeded, all checks passed |
| 1 | a step failed, or the batch could not start (for example, another batch is Running) |
| 2 | data-quality failure: one or more `Error` checks failed, and the batch is marked Failed |
| 3 | configuration, usage or connection error. Usage errors deliberately use 3, not argparse's default 2 |

**Configuration (environment variables only; no credentials in code or files):**
- `DWH_SQL_HOST`, `DWH_SQL_PORT`, `DWH_SQL_USER`, `DWH_SQL_PASSWORD`, `DWH_DATABASE`, `DWH_ENCRYPT`, `DWH_TRUST_SERVER_CERT`, `DWH_LOGIN_TIMEOUT`. See `.env.example` and `dwh_etl/config.py`.
- `scripts/etl.sh <dev|uat>` sets them from `docker/.env` for the local containers.
- The password is never logged or printed. Settings show as `user@host,port/database`.

**Code layout (`src/python/dwh_etl`):**
- `config.py`: settings.
- `db.py`: the `Warehouse` protocol and the mssql-python implementation. Only allow-listed procedures can be executed, and all values are bound parameters.
- `pipeline.py`: step order and outcome rules. A batch is never left `Running`: any failure, including unexpected exceptions and Ctrl-C, marks it `Failed`.
- `cli.py`: the command line.

**Quality gates:**

```bash
make lint-py     # ruff check, ruff format --check, mypy --strict
make test-unit   # pytest with coverage, fails under 85%
```

Unit tests use a fake `Warehouse` and a fake driver connection, so no database is needed. Live behaviour is covered by the integration tests (M6).

## Troubleshooting

- **Python or other host clients can't connect to `localhost`.** On this host `localhost` resolves to IPv6 `::1` first, but the ports are published on `127.0.0.1` only. Use `127.0.0.1,14330` as the server address, not `localhost`.
- **The container is unhealthy or keeps restarting.** Run `make logs`. Common causes are an SA password that fails the complexity rules (regenerate `docker/.env`) or less than 2 GB of memory available to Docker.
- **btrfs hosts.** SQL Server officially supports XFS and ext4. On btrfs (tested on kernel 7.3) the 2022 CU28 image starts and restores normally, using Docker named volumes on overlay2. If you see I/O errors, move the Docker data root, or the volumes, to an ext4/XFS filesystem or a `chattr +C` (no copy-on-write) directory.
- **"no checksum recorded".** `get-samples.sh` refuses unknown files. `--record` is only for first-time setup of a new sample file, after reviewing its source.
