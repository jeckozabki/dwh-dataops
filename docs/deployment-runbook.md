# Deployment and rollback runbook

How DwhDemo is deployed to UAT, and how a failed deployment is recovered (brief §10).

**Recovery strategy:** every deployment generates a **rollback script**. The pipeline does not rely on database backups. Full backups and restores are not practical for real warehouses: they are slow, a restore discards every later ETL load, and backups are usually owned by a DBA function.

## 1. Concepts

| Term | Meaning |
|---|---|
| **Current version** | The dacpac of the latest `deploy.DeploymentHistory` row with `SchemaApplied = 1`, archived under `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/DwhDemo.dacpac`. |
| **Drift** | The target no longer equals the current version, for example because someone changed it by hand. Deployments and rollbacks refuse to run on a drifted target, because the rollback script would no longer be exact. |
| **Rollback script** | Generated before publishing as `sqlpackage /a:Script /sf:<current version> /tf:<new version>`. This is the reverse diff: drop the objects the deployment adds, restore the previous definitions of views, procedures and functions, and revert table changes. `deploy/rollback/<version>.sql` is appended when a release needs a hand-written data undo. |
| **Reversible** | The forward deployment loses no data, so the rollback can restore the previous schema. The rollback still discards data stored only in objects the deployment added; `rollback-discards.json` lists them. |
| **Irreversible** | The forward deployment would lose data (SqlPackage data-loss alert, or a dropped table or column), so no rollback can bring that data back. **Blocked** (exit 4) unless approved with `--allow-irreversible`. |
| **Baseline** | The first deployment into a database that doesn't exist yet. Its rollback drops the database. |
| **Adopt** | Registers an existing database that has no deployment history as version X. It only succeeds if the database already equals the dacpac. |

## 2. Deploying to UAT

Only `develop` is deployed to UAT. Until M9 the deployment is run manually; after that it is a manual GitLab job on the local runner.

```bash
make deploy-uat                     # build, then scripts/deploy.sh uat
make deploy-history                 # what is deployed, and what happened before
```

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

```bash
make rollback-uat REF=<deployment ref>     # same as: scripts/rollback.sh uat <ref> --confirm
```

The script prints the effect and the list of data it would discard. You then type the database name to confirm. In a manual CI job, set `CONFIRM_DATABASE` instead. The script then:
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
| Archive per deployment | `$DEPLOY_ARCHIVE_DIR/<env>/<ref>/` (default `.data/deployments/`, gitignored). Keep it; rollbacks need it. |
| History | `DwhDemo.deploy.DeploymentHistory` (`make deploy-history`) |
| Profiles | `deploy/profiles/uat.publish.xml`; `ci.publish.xml` for tests |
| Hand-written data undo | `deploy/rollback/<version>.sql` (optional, appended to the generated rollback script) |
| Tests | `tests/deploy/test_rollback.py`. The test container covers baseline, reversible deploy then rollback, an irreversible change blocked, drift refused, and the confirmation required for rollbacks. |
