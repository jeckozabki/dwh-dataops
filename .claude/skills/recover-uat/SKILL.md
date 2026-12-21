---
name: recover-uat
description: Recover a shared UAT database (UAT 1, UAT 2) or RC after a bad deployment - decide between applying the deployment's rollback script and fixing forward, run the rollback-uatN or rollback-rc job with human approval, verify the result, rerun the ETL and report. Use when a UAT or RC deployment, its smoke tests or an ETL run fails because of a deployed change.
---

# Recovering UAT and RC

Recovery applies **the failed deployment's own rollback script**, generated and archived when it was deployed. There are no backups, and UAT and RC are never restored (ADR 0003, ADR 0007, runbook §3–§4). Nothing is ever rolled back automatically.

| Environment | Database | Rollback job | `CONFIRM_DATABASE` | `ENV=` |
|---|---|---|---|---|
| UAT 1 | `sqlserver-uat`/`DwhDemo` | `rollback-uat1` (develop pipeline) | `DwhDemo` | `uat1` |
| UAT 2 | `sqlserver-uat`/`DwhDemo_UAT2` | `rollback-uat2` (develop pipeline) | `DwhDemo_UAT2` | `uat2` |
| RC | `sqlserver-rc`/`DwhDemo` | `rollback-rc` (the candidate's tag pipeline) | `DwhDemo` | `rc` |

In a shared UAT database, a rollback undoes a whole composition deployment and restores the previous composition: tell the owners of the other features in it. On RC, a rollback rejects the candidate (the `deploy-rc` skill).

## 1. Diagnose (read-only)
- `make deploy-history ENV=<env>`: the latest row is the deployment to recover from; note its ref, versions and composition.
- The failed job's log (`deploy-uatN`, `refresh-uatN`, `etl-uatN`, `rc-deploy`, `rc-verify`), and `dwh-etl status` for a failed batch.
- **Read the deployment's rollback first:** `make uat-archive ENV=<env> REF=<ref>` exports it. Check:
  - `rollback.sql`: what it does;
  - `rollback-report.xml`;
  - `rollback-discards.json`: data the rollback would lose (usually only new, still-empty columns or objects).

## 2. Decide, and present the choice to the user
| Roll back when | Fix forward when |
|---|---|
| The defect is in the new version and the fix is not quick | The fix is small and can go through CI quickly |
| The discards list holds nothing that matters | The rollback would discard data that matters |
| UAT must work again now (e.g. the ETL is blocked) | Data has already been loaded through the new structures |

Usually it is both: roll back now, then fix forward (UAT: a new commit on the feature branch, the `sql-change` and `deploy-uat` skills; RC: an MR into the release branch and a new candidate, the `release` skill).

## 3. Apply the rollback (only after explicit approval)
Ask: "Apply the rollback script of deployment `<ref>` (`<new>` → `<prev>`) to <environment> <database>?" Then start the manual rollback job of the table above with two job variables:
- `ROLLBACK_REF=<ref>`;
- `CONFIRM_DATABASE=<database>`.

```bash
# Write the body to a scratch file: GitLab expects job_variables_attributes as a JSON array.
printf '{"job_variables_attributes":[{"key":"ROLLBACK_REF","value":"%s"},{"key":"CONFIRM_DATABASE","value":"DwhDemo"}]}' \
  '<ref>' > "$SCRATCH/play.json"   # CONFIRM_DATABASE: the environment's database
glab api --method POST projects/:id/jobs/<id>/play -H 'Content-Type: application/json' --input "$SCRATCH/play.json"
```
`play` only works on a job that is still `manual`. Once a rollback job has run in a pipeline, use the job of a newer
pipeline (`develop`; for RC, the candidate's pipeline only has one): `retry` reruns a job without job variables, so the
confirmation would be missing. Break-glass on the host: `make rollback-uat ENV=<env> REF=<ref>`.
A `403 Forbidden` on `play` means GitLab's *Prevent outdated deployment jobs*: a newer pipeline (often a feature's) has
deployed to that UAT database since. Start a new develop pipeline (`glab api --method POST projects/:id/pipeline -f ref=develop`)
and play its job; the UAT jobs have `needs: []`.
`rollback.sh` refuses unless that deployment is the current version and the target still matches it (no drift). It then:
1. applies the script;
2. verifies the target equals the previous version (including role permissions);
3. runs the smoke tests;
4. records an `Action = 'rollback'` row, with the composition it restores (UAT).

## 4. After the rollback
- **Rerun the affected ETL window** with `etl-uatN`: a separate approval. Reruns are safe. A feature's sign-off then needs a new successful batch.
- **Report:**
  - the rollback ref;
  - the verified version;
  - the smoke result;
  - the ETL batch status and DQ result;
  - what was discarded.
- **Follow-up:** open the fix-forward branch and add a regression test (for data-range defects: a fixture row that reproduces the case).

## Never
- Edit an archived rollback script (its SHA-256 is recorded) or apply one outside `rollback.sh`.
- Roll back a deployment that is not the latest. Roll back one at a time.
- Fix UAT by hand with ad-hoc DDL: it becomes drift and blocks the next deployment.
