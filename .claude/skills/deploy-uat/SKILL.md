---
name: deploy-uat
description: Take a feature branch into a shared UAT database (UAT 1 or UAT 2) - push, branch pipeline, the deploy-uatN composition job, ETL, sign-off, rebase and merge request into develop - with the approval gates this repository requires, then verify and report. Also refresh-uatN after develop moves and remove-from-uatN. Use when asked to deploy, test or ship a feature in UAT.
---

# Deploying a feature to shared UAT

UAT 1 (`sqlserver-uat`/`DwhDemo`) and UAT 2 (`sqlserver-uat`/`DwhDemo_UAT2`) are shared and never restored between features. A UAT database is **always deployed as a composition**: `develop` plus each feature under test at a recorded commit, merged and built as one dacpac (`scripts/compose-uat.sh`, runbook §2). One feature's dacpac alone is never deployed. The jobs run on the local runner as `dwh_deployer` / `dwh_etl`.

**Approval gates.** Ask the user before each one, naming the action and its target, and wait for an explicit yes:
1. Pushing the branch (and opening the MR into `develop`).
2. Each UAT job: `deploy-uatN`, `remove-from-uatN`, `refresh-uatN`, `etl-uatN`.
3. `uat-signoff` is the tester's acceptance: only when the user says the feature was accepted.
4. Merging the MR. Normally the user merges.

## Steps
1. **Before pushing:**
   - `make test` passes; `git diff` reviewed.
   - The branch carries its record `changes/<slug>.toml` (`make feature-records`); `DacVersion` unchanged (`uv run python scripts/features.py version-check HEAD`).
   - `make change-set REF=HEAD` and `make overlap REF=HEAD`: name the objects shared with other open branches, and who to talk to.
2. **Push.** Feature branches run **branch pipelines** (also once an MR exists): lint (record required), unit, secret_detection, change-set (MR widget "Overlap report"), version-check, build, integration.
   ```bash
   git push -u origin <branch>
   glab mr create --target-branch develop        # description ends with the attribution line
   glab api "projects/:id/pipelines?ref=<branch>&per_page=1"
   ```
3. **Readiness for UAT:**
   - `make runner-status`: the runner is `online`.
   - `make deploy-history ENV=uat1` (or `uat2`): the composition now deployed. Which UAT database? The one where the overlap report shows no feature that conflicts with this one.
   - Optional dry run: `make compose-uat ENV=uat1 FEATURE=<branch>` builds the composition without deploying.
4. **Start `deploy-uatN`** (after approval): `glab api --method POST projects/:id/jobs/<id>/play`, then follow its trace. `compose-uat.sh` then:
   - plans the composition (merged features drop out) and reports overlaps with the features already in the database;
   - merges and builds it (**exit 5** = conflict or build failure: stop and report which feature, or develop; the answer is rebase, coordination, or the other UAT database);
   - deploys it with `deploy.sh` (drift check, classification: **exit 4** = irreversible and blocked; never re-run with `DEPLOY_ARGS=--allow-irreversible` without explicit approval; rollback script; publish; verify; smoke tests; record).
5. **Load data:** `etl-uatN` (separate approval; the `run-etl` skill). The sign-off needs a successful batch after the deployment.
6. **Sign-off** (when the user reports acceptance): `uat-signoff`, optional job variable `SIGNOFF_NOTE`. It refuses unless this commit is in the latest deployed composition of UAT 1 or 2 with a successful batch after it. It warns when the person signing off authored the commit.
7. **Before merging:** rebase on `develop` if it moved. A rebase is a new commit: deploy it, rerun the ETL, re-test and sign off again. Then the MR can merge ("pipelines must succeed" includes `uat-signoff`).
8. **After the merge:** `refresh-uatN` on the new `develop` pipeline takes the merged feature out of the composition (its objects stay, through develop).
9. **Report:** the job and ref, the composition before and after (`make deploy-history ENV=<env>`), the operations, the classification, what the rollback would discard, the smoke result, overlaps reported. The archive entry is the job artifact `uat-deployment/<ref>/`, or `make uat-archive ENV=<env> REF=<ref>`.

## Documentation-only features
The tests are skipped and `uat-signoff` passes by itself (`scripts/ci-docs-only.sh`): no UAT jobs. Merging still needs approval.

## Other jobs
- **`remove-from-uatN`** (feature pipeline): the feature leaves the composition; its objects are dropped. Data loss blocks it (exit 4).
- **A held feature** (accepted, waiting for another team's date): it stays signed off and in UAT, unmerged; its record says why (`held_reason`, a dated dependency).

- **`restored-uatN`** (develop pipeline): after the DBA team restored the database from production (runbook §10). It adopts the production release and redeploys the previous composition. Same approval gate; needs the DBA script `deploy/dba/uat-post-restore.sql` first. Job variable `PRODUCTION_RELEASE=vX.Y.Z` if production was not at the newest release tag. Then `etl-uatN`.

## If something fails
- **"it was restored":** the database came back from production. Stop, tell the user, and use `restored-uatN`; never `--adopt`.
- **Drift:** someone changed UAT by hand. Show `drift-check.xml` and the role-permission lines. Do not deploy over it.
- **Smoke tests failed after publish:** the new composition is live, the history row is `Failed` with `SchemaApplied=1`. Move to the `recover-uat` skill.
- Never run `make compose-uat ... DEPLOY=1` (host break-glass, as SA) unless the user asks for break-glass explicitly.
