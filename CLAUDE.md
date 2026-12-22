# CLAUDE.md — working rules for this repository

Personal learning project: SQL Server 2022 DWH DataOps demonstrator. Requirements live in
`PROJECT_BRIEF.md`; read it before any significant task.

## Hard rules
- Never access corporate databases, repositories, credentials or systems. Only the local
  Docker SQL Server instances of this project and public AdventureWorks sample data.
- Never commit passwords, tokens, `.env` files, database backups (`*.bak`), or personal data.
- Never push, merge, tag, or deploy without explicit approval from the user in the current conversation.
- Never run destructive database operations (drop, publish with data loss, applying a rollback
  script, UAT deployments) without explicit human approval.
- Never modify the AdventureWorks / AdventureWorksDW sample databases.
- Never claim tests or builds passed unless they were executed in this session; report output.
- Never suppress SQL build errors or delete objects just to make a build pass.
- Do not introduce Kubernetes, Airflow, cloud infrastructure or other platforms.

## Workflow for each significant task
Inspect → identify dependencies → explain plan → define acceptance criteria → identify risks →
implement in small increments → run build/tests → fix → review `git diff` → report done/remaining.

## Skills (`.claude/skills/`)
`sql-change` (SQL project changes), `run-etl` (ETL runs and diagnosis), `deploy-uat` (feature
branch → shared UAT composition → sign-off → MR, with approval gates), `deploy-rc` (release
candidate tag → RC deploy, verify, rehearse, sign-off), `recover-uat` (rollback vs fix-forward on
UAT 1/2 and RC), `release` (release cut, candidates, final tag, merge back, hotfix).
Architecture: `docs/architecture.md`, decisions in `docs/adr/`, process in
`docs/ways-of-working.md` and `docs/release-process.md`.

## Branching
ADR 0007: `develop` is the only long-lived branch. `feature/*` and `release/X.Y` from `develop`,
`hotfix/*` from a release tag; feature MRs target `develop`, fixes during a release target
`release/X.Y`. Tags `vX.Y.Z-rc.N` and `vX.Y.Z` on the release branch. `main` is frozen at v0.3.1.
Semi-linear merges (rebase first). Each feature carries `changes/<slug>.toml`; features never
change `DacVersion` (the release cut does).

## Toolchain (all pinned, nothing global)
- .NET SDK 10 LTS via `global.json`; `Microsoft.Build.Sql` SDK version pinned there too.
- SqlPackage: .NET local tool in `dotnet-tools.json` → `dotnet sqlpackage ...`
  (pinned to 170.5.96; 170.6.x needs a newer .NET 10 runtime than the dev machine has).
- Python 3.13 (uv-managed, `python-preference = only-managed`), deps in `pyproject.toml` / `uv.lock`.
  Run everything via `uv run ...`. DB driver: `mssql-python`.
- Entry point for all tasks: `make help`.

## Key design decisions
- Environments (scripts/lib.sh): UAT 1 `sqlserver-uat`/`DwhDemo` (history name `uat`), UAT 2
  `sqlserver-uat`/`DwhDemo_UAT2`, RC `sqlserver-rc`/`DwhDemo`, all long-lived. RC is never restored; a UAT database only by the DBA team, on request, from production.
  RC gets only release candidates (`scripts/rc.sh`, one package built once per rc tag, promoted
  unchanged by the final tag) and must be at the production version before a candidate.
- CI uses deterministic AdventureWorks-shaped fixtures (stub source project + seed data);
  full AdventureWorks2022 is used locally and in UAT.
- `dw.DimProduct` is SCD Type 2 for price/cost/category attributes, Type 1 for cosmetic ones.
- Publishing must be idempotent (`scripts/publish.sh dev --assert-no-changes` after a publish).
  Write CHECK constraints in the form SQL Server stores them: `IN ('a','b')` must be written as
  `[c] = 'b' OR [c] = 'a'` (reversed), or every publish drops/re-creates the constraint.
- ETL procedures use `SET XACT_ABORT ON`: an error inside them dooms any caller transaction, so
  error-path tests cannot run inside an outer transaction. In pytest: defects that do *not* raise
  are injected and rolled back on a non-autocommit connection (tests/dq); anything that raises runs
  on autocommit connections with the `clean_db` fixture (tests/integration).
- Tests: `make test` (lint, unit, then DB suites on the disposable `sqlserver-test` container with
  AwFixture fixtures). Expected totals in tests/fixtures/expected_totals.json are hand-computed;
  never regenerate them from ETL output. DB test helpers refuse servers hosting AdventureWorks.
- Recovery = per-deployment rollback scripts, not backups (brief §10, docs/deployment-runbook.md).
  `scripts/deploy.sh` blocks irreversible changes (exit 4) and refuses drift; `scripts/rollback.sh`
  needs `--confirm` plus the typed database name. Keep schema changes reversible
  (expand/migrate/contract); never edit an archived rollback script (its SHA-256 is recorded).
- Shared UAT (UAT 1 `DwhDemo`, UAT 2 `DwhDemo_UAT2`) is deployed only as a composition
  (develop + features at recorded commits, `scripts/compose-uat.sh`), never one feature's
  dacpac. Feature pipelines: `deploy-uatN`, `remove-from-uatN`, `etl-uatN` and the blocking
  `uat-signoff`; develop: `refresh-uatN`, `etl-uatN`, `restored-uatN`, `rollback-uatN`.
- After a production restore of a UAT database (ADR 0008, runbook §10): the DBA team runs
  `deploy/dba/uat-post-restore.sql`, then the develop job `restored-uatN` (`scripts/uat-restored.sh`)
  adopts the release and redeploys the composition kept in the archive. Never restore one yourself
  (the demo's stand-in, `scripts/demo-dba-restore.sh`, only with explicit approval),
  and never use `--adopt` directly for this: it would lose the composition.
- UAT ops: manual jobs on the local runner (container,
  docker executor, tag `uat-local`, protected refs only). All other jobs run on a second
  registration in the same container (`register-ci`: untagged, any ref, no UAT network or archive);
  gitlab.com instance runners are off for the project (`runner.sh shared-runners on|off`). Logins `dwh_deployer` (`dbcreator`) /
  `dwh_etl`, separate per instance, never SA. Archive in volume `dwh-uat-deployments`. Never print the runner token (`gitlab-runner list`
  shows it). Running a UAT or RC job needs explicit approval, like any UAT deployment.
- Role permissions are compared by the deploy scripts themselves (`role_permission_revokes`):
  never pass `DropPermissionsNotInSource=True` against a live database (it revokes the users' CONNECT);
  it is used only for offline dacpac-vs-dacpac scripts (rollback, release package).
- CI: `.gitlab-ci.yml` (branch pipelines on feature/hotfix/release/develop, rc and final tags). The integration job runs
  `scripts/run-db-suites.sh`, the same script as `make test`. Keep the two in step. `unit` and `integration` skip
  their tests on documentation-only changes, and `uat-signoff` passes by itself (`scripts/ci-docs-only.sh`: unknown
  files count as code; a new top-level path also goes into the `paths` of `uat-signoff`); images are pinned by digest.
- SQL lint: `make lint-sql` (sqlfluff, `.sqlfluff`). Do not add rule exclusions or `noqa`
  without a written reason.
- Conventions: surrogate keys `<Entity>Key INT IDENTITY`, business keys `<Entity>BK`,
  unknown member `-1`, explicitly named constraints (`PK_`, `FK_`, `UX_`, `IX_`, `CK_`, `DF_`).
