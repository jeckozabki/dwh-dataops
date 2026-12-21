---
name: sql-change
description: Make a change to the DwhDemo SQL Database Project (tables, views, procedures, functions, permissions) the way this repository requires - conventions, reversibility, version bump, build, idempotent publish, SQL lint and tests. Use for any edit under src/sql/DwhDemo.
---

# Changing the DwhDemo SQL project

Work on a `feature/*` branch created from `develop` (a fix during a release: from `release/X.Y`). Read `CLAUDE.md` and, for anything non-trivial, the relevant part of `docs/architecture.md`.

The branch carries its record `changes/<slug>.toml` (`changes/README.md`): target release, dependencies on other teams or features, and notes for testers.

## 1. Before editing
- **Inspect, don't assume.** Read the existing object files, and check source columns against `docs/source-mapping.md` or the stub project `src/sql/AdventureWorksSource`. If the stub lacks a source column, regenerate it with `make source-stub` (it reads dev), never by hand.
- **Who else changes these objects?** `make overlap REF=HEAD` (after a first commit) lists open branches that touch the same objects or their dependents. Talk to them before writing more.
- **Will the change be reversible?** Adding columns, objects or grants is reversible. Dropping or narrowing a column or table loses data: `deploy.sh` blocks it with exit 4. Plan such changes as expand, migrate, contract (runbook §5) and say so in the MR.

## 2. Conventions
- Surrogate keys are `<Entity>Key INT IDENTITY`, business keys `<Entity>BK`, and unknown members are `-1` (created by the post-deployment script).
- Name constraints explicitly: `PK_`, `FK_`, `UX_`, `IX_`, `CK_`, `DF_`.
- Write CHECK constraints the way SQL Server stores them. `IN ('a','b')` becomes `[c] = 'b' OR [c] = 'a'`; otherwise every publish re-creates the constraint.
- Procedures use `SET XACT_ABORT ON` with TRY/CATCH, and log through `etl.usp_StepStart` / `usp_StepEnd`.
- `dw.DimProduct`: say whether a new attribute is SCD2 (versioned) or SCD1 (overwritten), and update `etl.usp_LoadDimProduct` to match.
- **Permissions:** grant to the roles `etl_executor` / `dw_reader` in `Security/Permissions.sql`, never to users. Database users are environment-managed (`scripts/sql-logins.sh`).
- **Source references:** use `[$(SourceDatabase)]`, never a hard-coded `AdventureWorks2022`.

## 3. Version
Do **not** change `<DacVersion>` on a feature branch (brief §9.1): parallel features would conflict on it. `develop` carries the next release's version, and the version is set when a release branch is cut; only a `hotfix/*` sets its patch version. The `version-check` job warns if a feature changes it. Deployments are told apart by commit and deployment ref, not by version.

## 4. Verify, in this order, and report the real output
```bash
make build              # 0 warnings; warnings are errors. Never suppress one without a written reason
make lint-sql           # no new noqa or rule exclusions without a written reason
make publish-dev        # read the DeployReport operations it prints
make check-idempotent   # must print "(no operations)"
make test               # lint, unit, and the DB suites on a disposable SQL Server (about 10 min)
make change-set REF=HEAD  # the objects changed, their dependents, what they read: for the MR
```
- If totals in `tests/fixtures/expected_totals.json` must change, compute them **by hand** from `tests/fixtures/source_seed.sql`, never from ETL output.
- New behaviour needs a test: `tests/integration` for loads, `tests/dq` for new checks, and a fixture row for each new data case.

## 5. Finish
Review `git diff`, commit locally, and report what changed and what remains. Pushing, opening an MR and anything on UAT need the user's explicit approval (see the `deploy-uat` skill).
