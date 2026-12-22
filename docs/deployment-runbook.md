# Deployment and rollback runbook

How DwhDemo is deployed to the shared UAT databases and to RC, and how a failed deployment is recovered (brief §9.3, §10). The release steps are in [release-process.md](release-process.md), the team rules in [ways-of-working.md](ways-of-working.md).

**Recovery strategy:** every deployment generates a **rollback script**. The pipeline does not rely on database backups. Full backups and restores are not practical for real warehouses: they are slow, a restore discards every later ETL load, and backups are usually owned by a DBA function.

## 1. Concepts

| Term | Meaning |
|---|---|
| **Environment** | An instance plus a database: UAT 1 = `sqlserver-uat`/`DwhDemo` (history and archive name `uat`), UAT 2 = `sqlserver-uat`/`DwhDemo_UAT2`, RC = `sqlserver-rc`/`DwhDemo`. Every script verifies both before it changes anything. |
| **Composition** | What a shared UAT database holds: `develop` at a commit, plus each feature under test at a recorded commit, merged and built as one dacpac (`scripts/compose-uat.sh`). Recorded in `deploy.DeploymentHistory.Composition`. |
| **Current version** | The dacpac of the latest `deploy.DeploymentHistory` row with `SchemaApplied = 1`, archived under `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/DwhDemo.dacpac`. |
| **Role permissions** | Permissions of the project's roles (`etl_executor`, `dw_reader`) must match the dacpac exactly. SqlPackage only compares permissions with `DropPermissionsNotInSource`, but on a live database that option would also revoke the environment users' CONNECT and PUBLIC's defaults. So the scripts handle role permissions themselves (`role_permission_revokes` in `scripts/lib.sh`): an extra role permission counts as drift, a forward deployment revokes the role permissions the new version drops (listed in `deploy.sql` and applied right after the publish), and the offline rollback script revokes what the deployment granted. |
| **Drift** | The target no longer equals the current version, for example because someone changed it by hand. Deployments and rollbacks refuse to run on a drifted target, because the rollback script would no longer be exact. |
| **Rollback script** | Generated before publishing as `sqlpackage /a:Script /sf:<current version> /tf:<new version>`. This is the reverse diff: drop the objects the deployment adds, restore the previous definitions of views, procedures and functions, and revert table changes. `deploy/rollback/<version>.sql` is appended when a release needs a hand-written data undo. |
| **Reversible** | The forward deployment loses no data, so the rollback can restore the previous schema. The rollback still discards data stored only in objects the deployment added; `rollback-discards.json` lists them. |
| **Irreversible** | The forward deployment would lose data (SqlPackage data-loss alert, or a dropped table or column), so no rollback can bring that data back. **Blocked** (exit 4) unless approved with `--allow-irreversible`. |
| **Baseline** | The first deployment into a database that doesn't exist yet. Its rollback drops the database. |
| **Adopt** | Registers an existing database that has no deployment history as version X. It only succeeds if the database already equals the dacpac. |

## 2. Deploying to a shared UAT database

UAT 1 and UAT 2 are shared and never restored between features (a data refresh from production: §10). A deployment always builds the database's whole **composition** from `develop` and the features under test. One feature's dacpac alone is never deployed, because it would remove or revert the other features.

| Job (manual, local runner) | Pipeline | Effect |
|---|---|---|
| `deploy-uat1` / `deploy-uat2` | `feature/*` | This commit joins the composition, or replaces the feature's earlier commit. The other features stay at the commits already deployed. |
| `remove-from-uat1` / `remove-from-uat2` | `feature/*` | The feature leaves the composition and its objects are dropped. Data loss blocks it (exit 4). |
| `refresh-uat1` / `refresh-uat2` | `develop` | The new develop comes in, and features merged into it drop out. |
| `restored-uat1` / `restored-uat2` | `develop` | After the DBA team restored the database from production: adopts the release, then redeploys the previous composition (§10). |
| `etl-uat1` / `etl-uat2` | `feature/*`, `develop` | An ETL batch, as `dwh_etl`. |
| `uat-signoff` | `feature/*` | Records the acceptance of this commit (blocking; see ways-of-working). |

Starting a job is the approval. Each database runs one job at a time (`resource_group: uat1` / `uat2`).

`scripts/compose-uat.sh <uat1|uat2> (--feature BRANCH@SHA | --remove BRANCH | --refresh) [--deploy]`:
1. fetches `develop` and the feature branches, verifies the target (instance and database), and reads the deployed composition;
2. plans the next one (`scripts/compose.py`), where features already merged into develop drop out;
3. prints overlaps of the feature with the features already in the database;
4. merges it in a scratch worktree. A conflict exits 5 and names the feature, or develop, meaning rebase;
5. builds it. A build failure also exits 5;
6. with `--deploy`, runs `deploy.sh` with the dacpac and `composition.json`.

```bash
make compose-uat ENV=uat1 FEATURE=feature/123-x      # build only: see what would be deployed
make deploy-history ENV=uat2                         # what is deployed, and what happened before
make uat-archive ENV=uat2                            # the archive; REF=<ref> exports one entry
```

Host break-glass, for when GitLab is unavailable: `make compose-uat ... DEPLOY=1`. It runs as SA and needs the archive exported from the volume (`DEPLOY_ARCHIVE_DIR=<export dir>`).

`scripts/deploy.sh` then runs these steps and stops at the first failure:

1. **Verify the target.** The server must be the environment's instance (`sqlserver-uat`, `sqlserver-rc`) and `DWH_DATABASE` its database.
2. **Current version and drift.** The script loads the archived dacpac of the current version, checks its SHA-256 against the history, then checks for drift. If only the composition changed and not the schema, the deployment is still recorded, because the sign-off checks the deployed composition.
3. **Forward report and script.** It writes `deploy-report.xml` and `deploy.sql`, then classifies the change (`classification.json`). If the change is irreversible, the script stops with exit 4. With `--expect-report` (RC), it also refuses if the target would get changes other than the release package's.
4. **Rollback script.** It writes `rollback.sql`, plus `rollback-report.xml` and `rollback-discards.json`.
5. **Publish** with the environment's profile (`BlockOnPossibleDataLoss=True`). After a first (baseline) deployment, it adds the environment users (`deploytool ensure-users`).
6. **Verify.** The target must now equal the new dacpac exactly.
7. **Smoke tests** (`tests/smoke`). The data-quality smoke test is skipped while nothing has been loaded.
8. **Record** a `deploy.DeploymentHistory` row (with the composition, and the one it replaced) and the archive manifest, `deployment.json`.

Exit codes: `0` deployed, `1` failed (see the message), `4` blocked as irreversible, `5` (compositions) conflict or build failure.

**Before you approve a deployment, review the archive:**
- `deploy-report.xml` and `deploy.sql`: what will change.
- `classification.json`: whether the change is reversible.
- `rollback.sql` and `rollback-discards.json`: what a rollback would do and what data it would discard.
- `composition.json`: what the database will hold.

## 3. When a deployment fails

| Symptom | State of UAT | Action |
|---|---|---|
| Blocked (exit 4) | Unchanged | Redesign the change as **expand, migrate, contract** (see §5), or get explicit approval and re-run with `DEPLOY_ARGS=--allow-irreversible`. |
| Composition conflict (exit 5) | Unchanged | The log names the conflicting feature, or develop. Rebase the feature, or agree a merge order and deploy the other feature to the other UAT database. |
| "it was restored" | Production's copy | Follow §10. |
| Drift detected | Unchanged (by this run) | Find out who changed what (`drift-check.xml`). Either put the change into the project, or revert it by hand. Then deploy again. |
| Publish failed | Usually unchanged, because SqlPackage runs the change in a transaction where possible | Read `publish.log`. Re-run `deploy.sh`: its drift check shows whether anything was applied. |
| Smoke tests failed (exit 1) | **New version live**, history row `Failed` with `SchemaApplied = 1` | Decide between **rollback** and **fix forward** (below). |
| Problem found later | New version live | The same decision. |

**Rollback or fix forward?**
- **Roll back** when the defect is in the new schema or code, a fix is not quick, and `rollback-discards.json` contains nothing you need. Usually new objects are still empty.
- **Fix forward** (a new deployment on top) when the fix is small, when the rollback would discard data that matters, or when data has already been loaded through new structures.

## 4. Applying a rollback (human approval)

Run the manual job **`rollback-uat1`** / **`rollback-uat2`** (develop pipeline) or **`rollback-rc`** (release candidate tag pipeline), with two job variables:
- `ROLLBACK_REF`: the deployment's ref, from the deploy job's log or `make deploy-history ENV=<env>`;
- `CONFIRM_DATABASE`: the database name (`DwhDemo`, or `DwhDemo_UAT2` for UAT 2).

Any develop pipeline's job can be used: GitLab's *Prevent outdated deployment jobs* is off (`scripts/runner.sh gitlab-settings`). It refused every job of a pipeline older than the last one that deployed to the environment, across all branches, so one feature deployment blocked develop's `refresh-uatN` and `rollback-uatN` (found in the M17 demo run). What it protected against, an old feature pipeline putting an outdated commit into UAT, `compose.py` refuses itself: a feature is deployed only at its branch's current commit.

Read the deployment's `rollback.sql` and `rollback-discards.json` (job artifacts) before you start it. Break-glass on the host: `make rollback-uat ENV=<env> REF=<ref>`, which asks you to type the database name. Either way, `scripts/rollback.sh`:
1. Refuses unless the deployment is the **current version**. Only the latest deployment can be rolled back. To go back further, roll back one deployment at a time.
2. Refuses on drift: the target must still equal that deployment's dacpac.
3. Applies `rollback.sql` (SQLCMD mode, via `scripts/deploytool.py apply`, which stops at the first error).
4. Verifies the target equals the previous version, runs the smoke tests, and records an `Action = 'rollback'` row. In a shared UAT database, the row restores the **previous composition**, so the next composition starts from what is really deployed.

What a rollback does **not** do:
- It doesn't remove data loaded by ETL after the deployment.
- It doesn't restore data lost through an approved irreversible change.

If an ETL batch ran on the new version, rerun the affected windows after the rollback. Reruns are safe. A feature's sign-off then needs a new successful batch anyway.

## 5. Avoiding irreversible changes: expand, migrate, contract

Split a destructive change across releases, so that each release stays reversible:

1. **Expand**: add the new structure next to the old one (new column or table, nullable or with a default). Keep writing both.
2. **Migrate**: backfill and switch readers to the new structure. ETL and views use it.
3. **Contract**: in a later release, once nothing uses the old structure, drop it. This step is irreversible by nature. It runs with explicit approval, after the data has been verified elsewhere.

## 6. RC and production

**RC** (`sqlserver-rc`/`DwhDemo`) receives only release candidates, from their tag pipelines:
1. `rc-deploy` refuses unless RC is at the production version (the previous release) without drift, and RC gets exactly the package's changes;
2. `rc-verify` runs the ETL, the DQ checks, an identical rerun and the reconciliation;
3. `rc-rehearse` rolls back, verifies and redeploys;
4. `rc-signoff`.

All of them run `scripts/rc.sh` with the release package. RC is never restored. A rejected candidate is rolled back with `rollback-rc`. Details: [release-process.md](release-process.md).

**Production** deployment is not automated (brief §9). The final tag `vX.Y.Z` promotes the accepted candidate's release package unchanged (`release-promote`). The package holds the dacpac, its forward script and deploy report, the classification, and the rollback script against the previous release. A production deployment, done outside this project, uses the same rules: drift check, classification and approval.

## 7. Where things are

| Item | Location |
|---|---|
| Archive per deployment | Docker volume `dwh-uat-deployments`, mounted at `/deployments` in the UAT and RC jobs: `uat/` (UAT 1), `uat2/`, `rc/` (`make uat-archive ENV=<env>`). Elsewhere: `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/` (default `.data/deployments/`, gitignored). Keep it; rollbacks need it. Entries are found by ref, so the archive can move. |
| Sign-offs | UAT: `/deployments/<uat|uat2>/signoffs/<branch>/<sha>.json`. RC: `/deployments/rc/signoffs/<tag>.json`. Both are also job artifacts. |
| RC reports | `/deployments/rc/reports/<tag>.json` (each verification), `reports/vX.Y.Z.json` (the accepted candidate's, the next release's reconciliation baseline), `rehearsals/<tag>.json` |
| Job artifacts | `uat-deployment/<ref>/` and `artifacts/composition/` (UAT jobs); `rc-deployment/` and `artifacts/rc/` (RC jobs); `release/` (packages) |
| Release packages | The package registry, `DwhDemo/<version>-rc.N` (built once per candidate) |
| History | `deploy.DeploymentHistory` in each database (`make deploy-history ENV=<env>`) |
| Profiles | `deploy/profiles/uat.publish.xml` (UAT 1 and 2), `rc.publish.xml`; `ci.publish.xml` for tests |
| Hand-written data undo | `deploy/rollback/<version>.sql` (optional, appended to the generated rollback script) |
| Tests | `tests/deploy/`. `test_rollback.py` covers baseline, a reversible deploy then rollback, an irreversible change blocked, drift refused, and the confirmation rollbacks need. `test_compose_deploy.py` covers compositions: join, keep, remove blocked, merged drops out, conflict, rollback, sign-off. `test_uat_restored.py` covers a restore from production, with a real backup. `test_rc_flow.py` covers the RC flow with a real package. |

## 8. Local runner and logins

**Runners.** All jobs run on GitLab runners in one container on this machine (`docker/compose.yaml`, profile `runner`, image pinned by digest), with the **docker executor**. The container holds two registrations with different powers:

- **UAT runner** (`register`): the UAT and RC jobs. Each job runs in the pinned CI image, attached to the `dwh-uat` network to reach `sqlserver-uat` and `sqlserver-rc`, with the archive volume mounted at `/deployments`.
- **CI runner** (`register-ci`): every other job (lint, tests, build, packages, Pages), from any ref. It is on neither the `dwh-uat` network nor the archive volume, so a feature or MR pipeline cannot reach UAT or RC. It may start one service, the integration job's SQL Server image.

The gitlab.com instance runners are off for the project (`scripts/runner.sh shared-runners off`), so pipelines use no CI minutes. `shared-runners on` brings them back, for example while this machine is off.

| Control | Setting |
|---|---|
| Scope | Project runner, `locked` to this project |
| Which jobs (UAT) | `access_level = ref_protected`: protected refs only (`develop`, `feature/*`, `hotfix/*`, `release/*`, tags `v*`); tag `uat-local`; `run_untagged = false`; `limit = 1` |
| Which jobs (CI) | `access_level = not_protected`, `run_untagged = true` (tag `ci-local`); `limit = 3` (`scripts/runner.sh ci-limit N`): each job has its own containers, and each integration job its own SQL Server (about 2 GB). The protected UAT/RC passwords are never given to unprotected refs. |
| Concurrency | `concurrent = 4`: three CI jobs and one UAT job at a time; the UAT and RC jobs are serialized per database by their resource groups anyway |
| Containers | `privileged = false`; pull policy `if-not-present` only. UAT: `allowed_images = mcr.microsoft.com/dotnet/sdk:*`, no services. CI: also `registry.gitlab.com/security-products/*` (secret detection); services only `mcr.microsoft.com/mssql/server:*` |
| Secrets | The runner token lives only in the `dwh-runner-config` volume. `scripts/runner.sh` never prints it; don't run `gitlab-runner list`, which does. |

The runner mounts the Docker socket, which is root-equivalent on this host. That is accepted for a personal demo machine, given the controls above. Note what protected `feature/*` branches mean: anyone allowed to push one can change `.gitlab-ci.yml` on it, and so reach the UAT passwords. Developers are trusted with UAT. A team that must keep developers away from those passwords runs its deployments from a separate project that feature branches cannot edit.

**Logins.** The pipeline never gets SA. `scripts/sql-logins.sh <uat|rc>` (`make uat-logins`, `make rc-logins`, idempotent) manages two logins per instance, each instance with its own passwords, so UAT credentials cannot change RC:

| Login | Database rights | Server rights | Used by |
|---|---|---|---|
| `dwh_deployer` | `db_owner` in each warehouse database (or its owner, if it created it) | `CONNECT ANY DATABASE`, `SELECT ALL USER SECURABLES`, `dbcreator`, `VIEW ANY DEFINITION` | compose/deploy, remove, refresh, rollback, sign-off, RC jobs (with smoke tests) |
| `dwh_etl` | `etl_executor` + `dw_reader` | `CONNECT ANY DATABASE`, `SELECT ALL USER SECURABLES` | `etl-uatN`, the RC batches |

- **Server-level grants:** the ETL reads AdventureWorks2022, and the Microsoft sample databases are never modified, so no user can be created inside them. Both grants are read-only.
- **`dbcreator`:** the first deployment of a database (UAT 2, RC) creates it, and RC's first rollback rehearsal drops and re-creates it. The creating login owns the new database. `deploy.sh` then adds the `dwh_etl` user. The login cannot change databases it does not own. `VIEW ANY DEFINITION` (read-only metadata) is needed because SqlPackage reads `model` to plan a new database; a user in `model` would be copied into every new database, so it is not used. Tested as a non-SA login in `test_rc_flow.py`.
- **What each login cannot do:** `dwh_etl` cannot create objects, change warehouse tables directly, or write to the source (checked when M9 was built).
- **Passwords:** they live in `docker/.env` (`MSSQL_UAT_*`, `MSSQL_RC_*`). `scripts/runner.sh ci-variables` copies them into the CI/CD variables `UAT_DEPLOYER_PASSWORD`, `UAT_ETL_PASSWORD`, `RC_DEPLOYER_PASSWORD` and `RC_ETL_PASSWORD`, which are protected (protected refs only), masked and hidden.
- **Database users are not part of the project:** the deployment scripts exclude users and logins from every comparison (`scripts/lib.sh`, `PRINCIPAL_EXCLUDES`). A deployment never drops them, and drift checks ignore them.

**Setup from scratch** (once per machine):

```bash
make up                           # SQL Server containers (dev, UAT, RC) + dwh-uat network
make samples                      # restore AdventureWorks into each instance
make uat-logins rc-logins         # logins (+ users in databases that exist)
make runner-up runner-register    # runner container; creates the project runner on GitLab
make runner-register-ci           # second registration for the CI jobs
./scripts/runner.sh shared-runners off   # every job on this machine
./scripts/runner.sh gitlab-settings   # branches, protections, merge method (ADR 0007)
./scripts/runner.sh ci-variables  # UAT_* and RC_* CI/CD variables from docker/.env
./scripts/runner.sh migrate-archive   # only if an archive exists in .data/deployments/uat
make runner-status
```

To rotate a login password, change it in `docker/.env`, then run `make uat-logins` (or `rc-logins`) and `./scripts/runner.sh ci-variables`. To retire a runner, run `scripts/runner.sh unregister --confirm` (or `unregister-ci --confirm`), which deletes it on GitLab and in the container; turn the instance runners back on first (`shared-runners on`) if pipelines should keep running.

## 9. Known limitations

- **UAT deployment 2** (`20261219T220843Z-af40fb7e`, 0.2.0 → 0.2.1) was generated before role permissions were handled. Its archived `rollback.sql` re-applies two unchanged definitions but does **not** revoke `EXECUTE ON SCHEMA::[dq]` from `etl_executor`. Archived rollback scripts are never edited. If it is ever applied, `rollback.sh`'s verification now reports the leftover grant as a difference. Revoke the grant by hand, with approval, or fix forward instead.
- **Harmless re-applied definitions:** rollback scripts generated offline also re-apply the definitions of objects that reference `$(SourceDatabase)`, here `dq.fnSourceInternetSales` and `etl.usp_StageSource`. The resulting definitions are identical, so this is noise, not a change.
- **A shared-UAT rollback undoes a whole composition deployment,** not one feature. To take out only one feature, use `remove-from-uatN`. Tell the owners of the other features in the database before a rollback.
- **Rolling back a baseline drops the database, with its deployment history.** The archive keeps the deployment records. On RC this only happens for its first release (0.4.0), whose rehearsal re-creates the database.
- **Sign-offs are recorded, not restricted:** GitLab Free cannot limit who runs `uat-signoff`, so a self sign-off is flagged (`signed_off_by_author`), not blocked.

## 10. UAT restored from production

When we need recent production data, the **DBA team** restores one UAT database, at our request. We cannot do it ourselves. Decision and reasons: [ADR 0008](adr/0008-uat-restored-from-production.md).

**Before the request**
1. Choose the database, and tell the owners of the features in it (`make deploy-history ENV=uat2`, or `make demo-status` for the compositions). Test data entered there is lost; their code comes back.
2. Agree a time, and start no UAT job on that database until step 3 below. The other UAT database keeps working.

Nothing needs to be saved: the composition is in the deployment archive.

**The request to the DBA team**

> Please restore the latest production backup of `DwhDemo` over `DwhDemo_UAT2` on the UAT server, on *date/time*. `DwhDemo` on the same server is UAT 1 and must not be touched.
> Then run the attached `uat-post-restore.sql` with `DatabaseName="DwhDemo_UAT2" UatServer="<UAT server>"`.
> Please tell us when it is done, and **when the backup was taken**.
> *(If the data owner requires it: mask the data before the hand-over.)*

For UAT 1, the target is `DwhDemo` on the UAT server: name the server explicitly, because production's database has the same name.

In the demo there is no DBA team: `make demo-dba-restore ENV=uat2` plays it, with a backup of RC as production's.

**After the hand-over**
3. Run **`restored-uat2`** (develop pipeline). Set `PRODUCTION_RELEASE=vX.Y.Z` if production was not at the newest release tag when the backup was taken. The job:
   - checks its access, and that the copy equals the release exactly;
   - adopts it as that release, with the previous composition pending, and closes a batch that was running during the backup;
   - deploys the composition on the current develop. Features merged meanwhile drop out.
4. Run **`etl-uat2`** for the window under test. It fills the columns the features add, which production's data does not have.
5. Tell the feature owners. A recorded sign-off stays valid for its commit; a feature not yet signed off needs the new batch.

| The job stops with | Meaning | Action |
|---|---|---|
| `not db_owner` | The DBA script has not run | Ask the DBA team to run it, then run the job again. |
| `is not at vX.Y.Z` | The copy differs from the release; the differences are listed. Nothing was registered. | Backup from another release: set `PRODUCTION_RELEASE`. Otherwise production was changed by hand: raise it, and bring the change into the project. The next release would meet the same drift. |
| exit 5 | The composition conflicts with the current develop | It stays pending. Rebase the feature and run its `deploy-uat2`, or take it out with `remove-from-uat2`: both start from the pending composition. |
| exit 4 | Release → composition is irreversible | It stays pending. After approval: `DEPLOY_ARGS=--allow-irreversible`. |
| Smoke tests failed | The composition is deployed | As for any deployment: §3. |

A job variable needs a job that has not run yet: use a newer develop pipeline, or run one for `develop` by hand.

**Good to know**
- Deployments from before the restore can no longer be rolled back. The redeployment can: it returns to the production release, and the composition is pending again.
- UAT's source database is not restored with it. If it is older than production's data, a rerun replaces the facts of its window with the older source's. Ask for the source as well if the test depends on it. The smoke tests skip the reconciliation of batches that were loaded in production.
- The database then shows production's deployment and ETL batch history, followed by UAT's new entries. UAT's earlier history is in the archive only.
- Other users from production stay in the database without a matching login. They have no access, and the drift check ignores users.
