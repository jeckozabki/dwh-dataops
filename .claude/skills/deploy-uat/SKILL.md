---
name: deploy-uat
description: Take a change from a feature branch to UAT - push, merge request, CI, merge to develop, and the manual deploy-uat job on the local runner - with the approval gates this repository requires, then verify and report the deployment. Use when asked to ship, deploy or release a change to UAT.
---

# Deploying to UAT

UAT is deployed **only** by the manual `deploy-uat` job of a `develop` pipeline, running on the local runner. The runner uses the `dwh_deployer` login and the archive volume `dwh-uat-deployments`.

**Approval gates.** Ask the user before each one, naming the action and its target, and wait for an explicit yes:
1. Pushing the branch and opening an MR into `develop`.
2. Merging the MR. Normally the user merges.
3. Starting `deploy-uat`.

## Steps
1. **Before pushing:** `make test` passes locally; `git diff` reviewed; the DacVersion is bumped if the schema changed.
2. **Push and open the MR.**
   ```bash
   git push -u origin <branch>
   glab mr create --target-branch develop
   ```
   End the description with the attribution line.
3. **Watch the MR pipeline:**
   ```bash
   glab api "projects/:id/merge_requests/<iid>/pipelines"
   ```
   Wait until the jobs pass: lint, unit, secret_detection, build, integration (about 8 minutes). If one fails, fix it on the branch; never weaken a test.
4. **After the merge,** wait for the `develop` pipeline. Its UAT jobs show as `manual`.
5. **Readiness checks before starting** `deploy-uat`:
   - `make runner-status`: the runner is `online`.
   - `make deploy-history`: the current version.
6. **Start the job** (after approval): `glab api --method POST projects/:id/jobs/<id>/play`, then follow its trace. `deploy.sh` then:
   - verifies the server;
   - runs the drift check, including role permissions;
   - writes the deploy report;
   - classifies the change (**exit 4 means irreversible and blocked**: stop and report; never re-run with `--allow-irreversible` without explicit approval);
   - generates the rollback script;
   - publishes;
   - verifies the result;
   - runs the smoke tests;
   - records the deployment.
7. **Report:**
   - the ref and the version change (e.g. 0.2.1 → 0.3.0);
   - the operations;
   - the classification;
   - what the rollback would discard;
   - the smoke result;
   - the history row (`make deploy-history`).

   The archive entry is the job artifact `uat-deployment/<ref>/`, or `make uat-archive REF=<ref>`.
8. **Loading data** with `etl-uat` is a separate approval (see the `run-etl` skill).

## If something fails
- **Drift:** someone changed UAT by hand. Show `drift-check.xml` and the role-permission lines. Do not deploy over it.
- **Smoke tests failed after publish:** the new version is live, and the history row is `Failed` with `SchemaApplied=1`. Move to the `recover-uat` skill.
- Never run `make deploy-uat` (host break-glass, as SA) unless the user asks for break-glass explicitly.
