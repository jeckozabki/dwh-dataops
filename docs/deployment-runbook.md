# Deployment and rollback runbook

How DwhDemo is deployed to UAT, and how a failed deployment is recovered (brief §10).

**Recovery strategy:** every deployment generates a **rollback script**. The pipeline does not rely on database backups. Full backups and restores are not practical for real warehouses: they are slow, a restore discards every later ETL load, and backups are usually owned by a DBA function.

## 1. Concepts

| Term | Meaning |
|---|---|
| **Current version** | The dacpac of the latest `deploy.DeploymentHistory` row with `SchemaApplied = 1`, archived under `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/DwhDemo.dacpac`. |
| **Role permissions** | Permissions of the project's roles (`etl_executor`, `dw_reader`) must match the dacpac exactly. SqlPackage only compares permissions with `DropPermissionsNotInSource`, but on a live database that option would also revoke the environment users' CONNECT and PUBLIC's defaults. So the scripts handle role permissions themselves (`role_permission_revokes` in `scripts/lib.sh`): an extra role permission counts as drift, a forward deployment revokes the role permissions the new version drops (listed in `deploy.sql` and applied right after the publish), and the offline rollback script revokes what the deployment granted. |
| **Drift** | The target no longer equals the current version, for example because someone changed it by hand. Deployments and rollbacks refuse to run on a drifted target, because the rollback script would no longer be exact. |
| **Rollback script** | Generated before publishing as `sqlpackage /a:Script /sf:<current version> /tf:<new version>`. This is the reverse diff: drop the objects the deployment adds, restore the previous definitions of views, procedures and functions, and revert table changes. `deploy/rollback/<version>.sql` is appended when a release needs a hand-written data undo. |
| **Reversible** | The forward deployment loses no data, so the rollback can restore the previous schema. The rollback still discards data stored only in objects the deployment added; `rollback-discards.json` lists them. |
| **Irreversible** | The forward deployment would lose data (SqlPackage data-loss alert, or a dropped table or column), so no rollback can bring that data back. **Blocked** (exit 4) unless approved with `--allow-irreversible`. |
| **Baseline** | The first deployment into a database that doesn't exist yet. Its rollback drops the database. |
| **Adopt** | Registers an existing database that has no deployment history as version X. It only succeeds if the database already equals the dacpac. |

## 2. Deploying to UAT

Only `develop` is deployed to UAT, through the pipeline:

1. Merge the MR into `develop`. The `develop` pipeline runs lint, unit, build and integration.
2. In that pipeline, start the manual job **`deploy-uat`**. Starting it is the approval. It runs on the local runner (§8) as the `dwh_deployer` login, and deploys **the dacpac this pipeline built and tested**.
3. Review the job log and its artifact `uat-deployment/<ref>/`, then load data with the manual job **`etl-uat`** if needed.

```bash
make deploy-history                 # what is deployed, and what happened before
make uat-archive                    # list the archive; make uat-archive REF=<ref> exports one entry
```

Only one UAT job runs at a time (`resource_group: uat`). `make deploy-uat` still exists as break-glass for when GitLab is unavailable. It runs on the host as SA and needs the archive exported from the volume (`DEPLOY_ARCHIVE_DIR=<export dir>`). Without it, it refuses because the current version's dacpac is not found.

`scripts/deploy.sh uat` runs these steps and stops at the first failure:

1. **Verify the target.** The server must report the machine name `sqlserver-uat`.
2. **Current version and drift.** The script loads the archived dacpac of the current version, checks its SHA-256 against the history, then checks for drift.
3. **Forward report and script.** It writes `deploy-report.xml` and `deploy.sql`, then classifies the change (`classification.json`). If the change is irreversible, the script stops with exit 4.
4. **Rollback script.** It writes `rollback.sql`, plus `rollback-report.xml` and `rollback-discards.json`.
5. **Publish** with `deploy/profiles/uat.publish.xml` (`BlockOnPossibleDataLoss=True`).
6. **Verify.** The target must now equal the new dacpac exactly.
7. **Smoke tests** (`tests/smoke`). The data-quality smoke test is skipped while nothing has been loaded.
8. **Record** a `deploy.DeploymentHistory` row and the archive manifest, `deployment.json`.

Exit codes: `0` deployed, `1` failed (see the message), `4` blocked as irreversible.

**Before you approve a deployment, review the archive:**
- `deploy-report.xml` and `deploy.sql`: what will change.
- `classification.json`: whether the change is reversible.
- `rollback.sql` and `rollback-discards.json`: what a rollback would do and what data it would discard.

## 3. When a deployment fails

| Symptom | State of UAT | Action |
|---|---|---|
| Blocked (exit 4) | Unchanged | Redesign the change as **expand, migrate, contract** (see §5), or get explicit approval and re-run with `DEPLOY_ARGS=--allow-irreversible`. |
| Drift detected | Unchanged (by this run) | Find out who changed what (`drift-check.xml`). Either put the change into the project, or revert it by hand. Then deploy again. |
| Publish failed | Usually unchanged, because SqlPackage runs the change in a transaction where possible | Read `publish.log`. Re-run `deploy.sh`: its drift check shows whether anything was applied. |
| Smoke tests failed (exit 1) | **New version live**, history row `Failed` with `SchemaApplied = 1` | Decide between **rollback** and **fix forward** (below). |
| Problem found later | New version live | The same decision. |

**Rollback or fix forward?**
- **Roll back** when the defect is in the new schema or code, a fix is not quick, and `rollback-discards.json` contains nothing you need. Usually new objects are still empty.
- **Fix forward** (a new deployment on top) when the fix is small, when the rollback would discard data that matters, or when data has already been loaded through new structures.

## 4. Applying a rollback (human approval)

In the `develop` pipeline, run the manual job **`rollback-uat`** and set two job variables:
- `ROLLBACK_REF`: the deployment's ref, from the `deploy-uat` log or `make deploy-history`.
- `CONFIRM_DATABASE`: the database name, `DwhDemo`.

Read the deployment's `rollback.sql` and `rollback-discards.json` (job artifacts) before you start it. Break-glass on the host: `make rollback-uat REF=<ref>`, which asks you to type the database name. Either way, `scripts/rollback.sh`:
1. Refuses unless the deployment is the **current version**. Only the latest deployment can be rolled back. To go back further, roll back one deployment at a time.
2. Refuses on drift: the target must still equal that deployment's dacpac.
3. Applies `rollback.sql` (SQLCMD mode, via `scripts/deploytool.py apply`, which stops at the first error).
4. Verifies the target equals the previous version, runs the smoke tests, and records an `Action = 'rollback'` row.

What a rollback does **not** do:
- It doesn't remove data loaded by ETL after the deployment.
- It doesn't restore data lost through an approved irreversible change.

If an ETL batch ran on the new version, rerun the affected windows after the rollback. Reruns are safe.

## 5. Avoiding irreversible changes: expand, migrate, contract

Split a destructive change across releases, so that each release stays reversible:

1. **Expand**: add the new structure next to the old one (new column or table, nullable or with a default). Keep writing both.
2. **Migrate**: backfill and switch readers to the new structure. ETL and views use it.
3. **Contract**: in a later release, once nothing uses the old structure, drop it. This step is irreversible by nature. It runs with explicit approval, after the data has been verified elsewhere.

## 6. Production

Production deployment is not automated (brief §9). A release tag `vX.Y.Z` runs the `release-package` CI job (`scripts/release-package.sh`). It packages the dacpac with its forward script and deploy report, the classification, and the rollback script against the previous release tag. A production deployment, done outside this project, uses the same `deploy.sh`/`rollback.sh` rules: drift check, classification and approval.

## 7. Where things are

| Item | Location |
|---|---|
| Archive per deployment | UAT: docker volume `dwh-uat-deployments`, mounted at `/deployments` in UAT jobs (`make uat-archive`). Elsewhere: `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/` (default `.data/deployments/`, gitignored). Keep it; rollbacks need it. Entries are found by ref, so the archive can move. |
| UAT job artifacts | `uat-deployment/<ref>/` on each `deploy-uat` / `rollback-uat` job (1 year) |
| History | `DwhDemo.deploy.DeploymentHistory` (`make deploy-history`) |
| Profiles | `deploy/profiles/uat.publish.xml`; `ci.publish.xml` for tests |
| Hand-written data undo | `deploy/rollback/<version>.sql` (optional, appended to the generated rollback script) |
| Tests | `tests/deploy/test_rollback.py`. The test container covers baseline, reversible deploy then rollback, an irreversible change blocked, drift refused, and the confirmation required for rollbacks. |

## 8. Local runner and UAT logins

**Runner.** The UAT jobs run on a GitLab runner in a container on this machine (`docker/compose.yaml`, profile `runner`, image pinned by digest). It uses the **docker executor**: each job runs in the pinned CI image, attached to the `dwh-uat` network to reach `sqlserver-uat`, with the archive volume mounted at `/deployments`.

| Control | Setting |
|---|---|
| Scope | Project runner, `locked` to this project |
| Which jobs | `access_level = ref_protected` (protected branches only: `develop`, `main`); tag `uat-local`; `run_untagged = false`; `concurrent = 1` |
| Containers | `privileged = false`; `allowed_images = mcr.microsoft.com/dotnet/sdk:*`; no services allowed; pull policy `if-not-present` only |
| Secrets | The runner token lives only in the `dwh-runner-config` volume. `scripts/runner.sh` never prints it; don't run `gitlab-runner list`, which does. |

The runner mounts the Docker socket, which is root-equivalent on this host. That is accepted for a personal demo machine, given the controls above: only protected branches (Maintainers) can reach it.

**Logins.** The pipeline never gets SA. `scripts/sql-logins.sh uat` (`make uat-logins`, idempotent) manages two logins:

| Login | Database rights | Server rights | Used by |
|---|---|---|---|
| `dwh_deployer` | `db_owner` in DwhDemo | `CONNECT ANY DATABASE`, `SELECT ALL USER SECURABLES` | `deploy-uat`, `rollback-uat` (with smoke tests) |
| `dwh_etl` | `etl_executor` + `dw_reader` | the same two | `etl-uat` |

- **Server-level grants:** these are needed because the ETL reads AdventureWorks2022, and the Microsoft sample databases are never modified, so no user can be created inside them. Both grants are read-only.
- **What each login cannot do:** `dwh_etl` cannot create objects, change warehouse tables directly, or write to the source (checked when M9 was built). `dwh_deployer` cannot create databases, so a new baseline deployment needs SA (break-glass).
- **Passwords:** they live in `docker/.env` (`MSSQL_UAT_DEPLOYER_PASSWORD`, `MSSQL_UAT_ETL_PASSWORD`). `scripts/runner.sh ci-variables` copies them into the CI/CD variables `UAT_DEPLOYER_PASSWORD` and `UAT_ETL_PASSWORD`, which are protected (`develop`/`main` only), masked and hidden.
- **Database users are not part of the project:** the deployment scripts exclude users and logins from every comparison (`scripts/lib.sh`, `PRINCIPAL_EXCLUDES`). A deployment never drops them, and drift checks ignore them.

**Setup from scratch** (once per machine):

```bash
make up                           # SQL Server containers + dwh-uat network
make uat-logins                   # logins + DwhDemo users
make runner-up runner-register    # runner container; creates the project runner on GitLab
./scripts/runner.sh protect-develop
./scripts/runner.sh ci-variables  # UAT_* CI/CD variables from docker/.env
./scripts/runner.sh migrate-archive   # only if an archive exists in .data/deployments/uat
make runner-status
```

To rotate a login password, change it in `docker/.env`, then run `make uat-logins` and `./scripts/runner.sh ci-variables`. To retire the runner, run `scripts/runner.sh unregister --confirm`, which deletes it on GitLab and in the container.

## 9. Known limitations

- **UAT deployment 2** (`20261219T220843Z-af40fb7e`, 0.2.0 → 0.2.1) was generated before role permissions were handled. Its archived `rollback.sql` re-applies two unchanged definitions but does **not** revoke `EXECUTE ON SCHEMA::[dq]` from `etl_executor`. Archived rollback scripts are never edited. If it is ever applied, `rollback.sh`'s verification now reports the leftover grant as a difference. Revoke the grant by hand, with approval, or fix forward instead.
- **Harmless re-applied definitions:** rollback scripts generated offline also re-apply the definitions of objects that reference `$(SourceDatabase)`, here `dq.fnSourceInternetSales` and `etl.usp_StageSource`. The resulting definitions are identical, so this is noise, not a change.
