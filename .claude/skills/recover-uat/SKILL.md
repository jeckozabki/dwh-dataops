---
name: recover-uat
description: Recover UAT after a bad deployment - decide between applying the deployment's rollback script and fixing forward, run the rollback-uat job with human approval, verify the result, rerun the ETL and report. Use when a UAT deployment, its smoke tests or a UAT ETL run fails because of a deployed change.
---

# Recovering UAT

Recovery applies **the failed deployment's own rollback script**, generated and archived when it was deployed. There are no backups (ADR 0003, runbook §3–§4). Nothing is ever rolled back automatically.

## 1. Diagnose (read-only)
- `make deploy-history`: the latest row is the deployment to recover from; note its ref and versions.
- The failed job's log (`deploy-uat` or `etl-uat`), and `uv run dwh-etl status` for a failed batch.
- **Read the deployment's rollback first:** `make uat-archive REF=<ref>` exports it to `.data/uat-archive-export/<ref>/`. Check:
  - `rollback.sql`: what it does;
  - `rollback-report.xml`;
  - `rollback-discards.json`: data the rollback would lose (usually only new, still-empty columns or objects).

## 2. Decide, and present the choice to the user
| Roll back when | Fix forward when |
|---|---|
| The defect is in the new version and the fix is not quick | The fix is small and can go through CI quickly |
| The discards list holds nothing that matters | The rollback would discard data that matters |
| UAT must work again now (e.g. the ETL is blocked) | Data has already been loaded through the new structures |

Usually it is both: roll back now, then fix forward through a new MR (the `sql-change` and `deploy-uat` skills).

## 3. Apply the rollback (only after explicit approval)
Ask: "Apply the rollback script of deployment `<ref>` (`<new>` → `<prev>`) to UAT DwhDemo?" Then start the manual job **`rollback-uat`** of a `develop` pipeline with two job variables:
- `ROLLBACK_REF=<ref>`;
- `CONFIRM_DATABASE=DwhDemo`.

```bash
# Write the body to a scratch file: GitLab expects job_variables_attributes as a JSON array.
printf '{"job_variables_attributes":[{"key":"ROLLBACK_REF","value":"%s"},{"key":"CONFIRM_DATABASE","value":"DwhDemo"}]}' \
  '<ref>' > "$SCRATCH/play.json"
glab api --method POST projects/:id/jobs/<id>/play -H 'Content-Type: application/json' --input "$SCRATCH/play.json"
```
`play` only works on a job that is still `manual`. Once `rollback-uat` has run in a pipeline, use the job of a newer
`develop` pipeline: `retry` reruns a job without job variables, so the confirmation would be missing.
`rollback.sh` refuses unless that deployment is the current version and the target still matches it (no drift). It then:
1. applies the script;
2. verifies the target equals the previous version (including role permissions);
3. runs the smoke tests;
4. records an `Action = 'rollback'` row.

## 4. After the rollback
- **Rerun the affected ETL window** with `etl-uat`: a separate approval. Reruns are safe.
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
