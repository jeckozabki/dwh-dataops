# Release process

How a release goes from `develop` to a promoted release package (brief §9.6, ADR 0007). This is for the release manager. Every step that pushes, tags or deploys needs approval; production is deployed by a person from the package, never by CI.

| Step | Command or job | Prevents |
|---|---|---|
| 1. Readiness | `release-readiness` (develop pipeline), `make release-cut-check RELEASE=X.Y` | cutting with a feature merged too early |
| 2. Cut | `make release-cut RELEASE=X.Y`, push `release/X.Y`, MR `chore/start-X.(Y+1)` → develop | parallel version bumps |
| 3. Candidate | tag `vX.Y.Z-rc.N` on `release/X.Y` → `release-package` | rebuilding at release time |
| 4. RC | `rc-deploy` → `rc-verify` → `rc-rehearse` → `rc-signoff` | an untested forward script, untested rollback |
| 5. Release | tag `vX.Y.Z` on the accepted candidate's commit → `release-promote` | shipping something other than what was tested |
| 6. Merge back | `chore/merge-back-X.Y` (develop + merge of `release/X.Y`) → develop; `merge-back-check` | fixes lost, dropped features lost on develop |

## 1. Readiness

Every `develop` pipeline runs `release-readiness`: the cut check for develop's version (`DacVersion` X.Y.0). Before the cut, run it locally too:

```bash
git fetch origin
make release-cut-check RELEASE=0.4
```

It lists the merged features (in the release), the features targeted at this release but not merged yet (left out if you cut now), held features with their dependencies and dates, and open feature branches without a record. It **fails** if a merged feature targets another release. Then either re-target its record, or revert its merge on develop *before* the cut. Never cut and revert it on the release branch.

## 2. Cut

```bash
make release-cut RELEASE=0.4        # local only; nothing is pushed
```

`scripts/release-cut.sh` creates two local branches from `origin/develop` (scratch worktrees, your checkout is untouched):

| Branch | Contents | Next |
|---|---|---|
| `release/0.4` | `DacVersion` 0.4.0, `docs/releases/v0.4.0.md` (generated from the records), records removed; trailer `Release-Cut: 0.4` | push it (approval) |
| `chore/start-0.5` | the same notes and record removal, `DacVersion` 0.5.0 | push it, MR into develop |

After the cut, `release/0.4` receives only fixes for 0.4, by merge request.

## 3. Release candidate

```bash
git tag -a v0.4.0-rc.1 origin/release/0.4 -m "Release candidate 0.4.0-rc.1"
git push origin v0.4.0-rc.1            # approval: starts the candidate pipeline
```

The tag pipeline runs the full validation, then `release-package`:
- builds the package once: the dacpacs, plus `forward.sql`, `deploy-report.xml`, `classification.json`, `rollback.sql`, `rollback-discards.json`, `release.json` and `SHA256SUMS`;
- compares against the previous release: the highest final tag below 0.4.0 by semver, on any branch;
- takes the previous release's dacpacs from its package in the registry (the files production runs, and RC holds), not from a rebuild of its tag: a rebuild has the same schema but other bytes, and `rc-deploy` compares checksums. Only a release without a package is built from its tag;
- refuses a tag that doesn't match `DacVersion`;
- uploads the package to the project's package registry as `DwhDemo/0.4.0-rc.1`.

## 4. RC

The RC jobs are manual, run on the local runner against `sqlserver-rc`/`DwhDemo`, and run one at a time (`resource_group: rc`). Starting a job is the approval.

| Job | What it does | Job variables |
|---|---|---|
| `rc-deploy` | Refuses unless RC is at the package's previous release (the production version) without drift, and RC's own deploy report lists the package's operations. Then deploys with the usual archive, rollback script and history. | `RC_ALLOW_BASELINE=true` only for RC's first release; `RC_ALLOW_IRREVERSIBLE=true` only after approval |
| `rc-verify` | Runs a full ETL batch as `dwh_etl`, requires all DQ checks to pass, reruns the batch, and requires every warehouse table to be unchanged (fingerprints: row count plus the sum of a SHA-256 of each row as JSON; not `CHECKSUM_AGG(BINARY_CHECKSUM())`, which is XOR-based and misses the same change in an even number of rows). It reconciles the totals with the previous release's RC report and records durations in `rc-report.json` / `.md`. | `RC_RECONCILIATION_NOTE` to explain an intended difference |
| `rc-rehearse` | Applies the deployment's rollback script, verifies RC equals the previous release, then deploys the candidate again. | `CONFIRM_DATABASE=DwhDemo` |
| `rc-signoff` | Blocks the pipeline until run. Passes only after a passed `rc-verify` and `rc-rehearse` of this candidate, and records the sign-off. The candidate's report becomes the next release's reconciliation baseline. | `SIGNOFF_NOTE` |

Records go to the archive volume under `/deployments/rc/`: `reports/`, `rehearsals/` and `signoffs/`. The job artifacts are `artifacts/rc/` and `rc-deployment/`.

**A defect found on RC:**
1. Reject the candidate. Run `rollback-rc` with the candidate's deployment ref (`ROLLBACK_REF`) and `CONFIRM_DATABASE=DwhDemo`, so RC is back at the production version.
2. Fix it by a merge request into `release/0.4`.
3. Tag `v0.4.0-rc.2`. Repeat step 4.

**Dropping a feature from the release:** revert its merge commit on `release/0.4` with the trailer `Dropped-Feature: feature/<branch>`. After the merge back, revert that revert on develop, so the feature stays in develop for a later release. `merge-back-check` reports a drop that reached develop and hasn't been undone.

## 5. Release

```bash
git tag -a v0.4.0 v0.4.0-rc.2^{commit} -m "Release 0.4.0"   # the accepted candidate's commit
git push origin v0.4.0                   # approval
```

`release-promote` finds the highest candidate tag on the same commit, downloads its package, verifies every checksum and the commit, and publishes it unchanged with `promotion.json` (`"rebuilt": false`). It fails if there is no candidate on that commit. Hand the package to the production change board, and call out an `irreversible` classification explicitly.

## 6. Merge back

Once the release is tagged (and after each fix, if develop needs it sooner), merge the release branch into develop through a short-lived branch:

```bash
git fetch origin
git switch -c chore/merge-back-0.4 origin/develop
git merge --no-ff origin/release/0.4      # on a DacVersion conflict, keep develop's
git push -u origin chore/merge-back-0.4   # then an MR into develop
```

Not an MR from `release/0.4` itself: with semi-linear merges GitLab merges only a branch that contains develop's head, and the release branch can't be rebased (protected, no force push, and its commits carry the tags). The merge commit on the chore branch keeps the release commits unchanged, so they become ancestors of develop. Found in the M17 demo rehearsal.

`merge-back-check` runs on develop and release pipelines (`make merge-back-check` locally):
- fixes on the release branch that are missing from develop;
- release-only commits (the cut, feature drops), which need nothing;
- feature drops that reached develop, each with the `git revert` that undoes it.

`DacVersion` conflicts only after a hotfix (the release branch has 0.4.1, develop 0.5.0): keep develop's.

## Hotfix

1. Branch `hotfix/<id>-<slug>` from the release tag (`v0.4.0`). Set `DacVersion` 0.4.1 there: on a hotfix, the version is part of the fix.
2. MR into `release/0.4`.
3. Tag `v0.4.1-rc.1`. The previous release is now v0.4.0, so RC must be at 0.4.0, and the reconciliation compares with 0.4.0's report.
4. RC jobs, tag `v0.4.1`, merge back (§6; keep develop's `DacVersion`).

## RC's first release

RC was introduced with 0.4.0, and v0.3.1 cannot record an `rc` deployment. So 0.4.0 is RC's first release:
- `rc-deploy` with `RC_ALLOW_BASELINE=true` creates the database. `dwh_deployer` may create databases on the RC instance (`dbcreator`, `make rc-logins`) and owns the one it creates; `deploy.sh` then adds the `dwh_etl` user with its roles;
- `rc-verify` has no previous report to reconcile with, so its totals become the baseline;
- `rc-rehearse` rolls the baseline back, which drops the database, then deploys it again.

From 0.4.1 on, RC is always at the production version before a candidate is deployed.
