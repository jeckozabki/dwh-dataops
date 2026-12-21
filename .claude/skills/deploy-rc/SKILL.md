---
name: deploy-rc
description: Test a release candidate on the RC database - from the vX.Y.Z-rc.N tag pipeline, run rc-deploy, rc-verify (ETL, DQ, rerun, reconciliation), rc-rehearse (rollback rehearsal) and rc-signoff on the local runner, with approval gates, and interpret the RC report. Also rejecting a candidate with rollback-rc. Use when asked to deploy, verify or sign off a release candidate on RC.
---

# Release candidate on RC

RC (`sqlserver-rc`/`DwhDemo`) receives only release candidates, as the package built once by the candidate's tag pipeline (`release-package`, stored in the package registry). RC is never restored; it must be at the production version (the previous release) before a candidate is deployed. Steps: `docs/release-process.md` §4. Script: `scripts/rc.sh`.

**Approval gates.** Every RC job is an approval: ask, naming the job and the candidate, and wait for an explicit yes. `RC_ALLOW_BASELINE`, `RC_ALLOW_IRREVERSIBLE` and `RC_RECONCILIATION_NOTE` are each a separate decision of the user; never set one on your own.

## Steps
1. **Find the pipeline:** `glab api "projects/:id/pipelines?ref=v0.4.0-rc.1&per_page=1"`, then its jobs. `release-package` must have passed; `make runner-status` online.
2. **`rc-deploy`.** It refuses unless RC is at the package's previous release without drift, and RC's own deploy report lists exactly the package's operations (it tolerates only the re-alters of objects that read `$(SourceDatabase)`, which an offline compare always lists).
   - RC has no database (its first release, 0.4.0): `RC_ALLOW_BASELINE=true`. `dwh_deployer` creates it (`dbcreator`), and the ETL user is added.
   - **Exit 4**: the package is irreversible. Stop and report; `RC_ALLOW_IRREVERSIBLE=true` only after explicit approval.
   - "RC is at X, not the production version": a rejected candidate is still deployed. Reject it first (below).
3. **`rc-verify`.** Full ETL batch as `dwh_etl`, all DQ checks, a rerun of the same batch that must leave every warehouse table unchanged (fingerprints), totals reconciled with the previous release's RC report, durations. Read `artifacts/rc/rc-report.md` and report each check. A totals difference is a failure unless the user explains it as intended (`RC_RECONCILIATION_NOTE`, recorded in the report).
4. **`rc-rehearse`** with `CONFIRM_DATABASE=DwhDemo`: applies the candidate's rollback script, verifies RC equals the previous release (or no database, for a baseline), deploys the candidate again.
5. **`rc-signoff`** (blocking; when the user accepts): needs a passed verify and rehearsal of this candidate. The candidate's report becomes the next release's reconciliation baseline.
6. **Report:** the candidate, the previous release, the classification, each RC check with its value, the rehearsal, the sign-off record (`/deployments/rc/signoffs/<tag>.json`, job artifact `artifacts/rc/`).

Job variables are given when playing a manual job:
```bash
printf '{"job_variables_attributes":[{"key":"CONFIRM_DATABASE","value":"DwhDemo"}]}' > "$SCRATCH/play.json"
glab api --method POST projects/:id/jobs/<id>/play -H 'Content-Type: application/json' --input "$SCRATCH/play.json"
```

## Rejecting a candidate
A defect found on RC: run **`rollback-rc`** on the candidate's tag pipeline with `ROLLBACK_REF=<the rc-deploy ref>` and `CONFIRM_DATABASE=DwhDemo` (approval; read its `rollback.sql` and `rollback-discards.json` first). RC returns to the production version (or to no database, after a baseline). The fix goes by MR into `release/X.Y`, then a new candidate tag `rc.N+1` (the `release` skill).

## Never
Deploy anything to RC other than a candidate's package; restore RC; set RC options without the user's decision; sign off a candidate whose verify or rehearsal failed.
