# Ways of working

How the team takes database changes from a feature branch to a release (brief §9, ADR 0007). This guide covers:
- what "done" means, for a feature and for a release;
- recommendations for improving the process;
- the common pitfalls, each with the check or rule in this project that prevents it.

The release steps themselves are in [release-process.md](release-process.md); the deployment and recovery mechanics are in [deployment-runbook.md](deployment-runbook.md).

## The process in one page

```mermaid
flowchart LR
    D[develop] -->|branch| F[feature/123-x]
    F -->|pipeline: tests, change set, overlaps| F
    F -->|deploy-uat1 / deploy-uat2| U[(UAT 1 / UAT 2<br/>composition: develop + features)]
    U -->|etl-uatN, test| S{uat-signoff}
    S -->|rebased, green, signed off, target release is next| M[merge into develop]
    S -.->|target release later| H[held, stays in UAT]
    M --> C[release-cut.sh X.Y]
    C --> R[release/X.Y]
    R -->|tag vX.Y.Z-rc.N| RC[(RC: deploy, verify, rehearse, sign off)]
    RC -->|tag vX.Y.Z| P[package promoted]
    R -->|merge back| D
```

**Branches:**
- `develop` is the only long-lived branch, and it only ever holds accepted features.
- Features branch from `develop`.
- Releases are cut from `develop` into `release/X.Y`.
- Hotfixes branch from a release tag and go into the release branch.
- `main` is frozen at v0.3.1.

**Shared UAT:**
- UAT 1 and UAT 2 are never restored to clean them up or to recover. The DBA team restores one from production when we ask for recent data; `restored-uatN` then brings its features back ([runbook §10](deployment-runbook.md#10-uat-restored-from-production)).
- Each one holds a **composition**: `develop` plus every feature under test, each at a recorded commit, built and deployed together.

## Definition of done: a feature

| Done when | How you can tell |
|---|---|
| The pipeline is green, and the overlap report has been reviewed | The `lint`, `unit`, `build` and `integration` jobs pass. `change-set` shows the change set and overlaps (MR widget "Overlap report"). |
| It is reversible, or its irreversible step is approved and moved to a later release | `deploy.sh` classifies every deployment, and an irreversible one is blocked (exit 4) unless approved. |
| It is deployed to UAT 1 or 2 in its composition, an ETL batch ran, and DQ passes | The `deploy-uatN` and `etl-uatN` jobs succeed. `deploy.DeploymentHistory.Composition` lists the feature at its commit. |
| The sign-off matches the merged commit (documentation-only changes need no UAT, and `uat-signoff` passes by itself) | `uat-signoff` passes only for this commit, deployed, with a successful batch after the deployment. Semi-linear merges plus "pipelines must succeed" mean the signed-off commit is the merged one. |
| Its target release and dependencies are recorded | `changes/<slug>.toml` exists, and `lint` fails a feature branch without it. |
| It is merged, or held with a target release and a reason | A held feature has `target_release` later than the next cut, and a `held_reason`. The release cut check lists it. |
| The documentation is updated | The merge request review. |

## Definition of done: a release

| Done when | How you can tell |
|---|---|
| The release cut check is clean | `make release-cut-check RELEASE=X.Y` (and `release-cut.sh`, which refuses otherwise). |
| RC was at the production version, then deployed, verified, rolled back and deployed again | The `rc-deploy`, `rc-verify` and `rc-rehearse` jobs. `rc-deploy` refuses unless RC is at the previous release and gets exactly the package's changes. |
| The candidate is signed off | `rc-signoff` passes only after a passed verification and rehearsal of this candidate. |
| The final tag points to the accepted commit, and its package matches the candidate's checksums | `release-promote` refuses a tag without a candidate on the same commit, and any package whose files don't match `SHA256SUMS`. |
| The release notes are published | `docs/releases/vX.Y.0.md`, generated at the cut. |
| The release branch is merged back into develop | `merge-back-check` reports missing fixes, and feature drops that reached develop. |

## Recommendations

| Recommendation | How this project supports it |
|---|---|
| **Small, short-lived features.** Rebase often, at least whenever develop changes an object your feature overlaps. | The overlap report names the objects. Semi-linear merges force a rebase before merging. |
| **Limit parallel work on the same object** (for example, at most two open features changing `dw.DimProduct`). | The overlap report across all open branches gives the count. Agree the limit in planning. |
| **Put features that change the same objects into the same UAT database,** so their conflicts show up when they are composed, not on RC. | `compose-uat.sh` reports Git and build conflicts between features in one database (exit 5), and prints overlaps with the features already there. |
| **Review the overlap report in planning,** not only at merge. | `make overlap REF=<branch>` works on any branch, before any MR exists. |
| **Name owners for shared objects** such as `dw.DimProduct`. | A suggestion: a `CODEOWNERS`-style list of shared objects, with the owner reviewing every MR that changes them. GitLab Free enforces no code owners, so this stays a review rule. |
| **A fixed release calendar,** with a cut date and a target release for each feature. | `target_release` in each record, and `release-readiness` on every develop pipeline shows what a cut now would contain. |
| **Contracts with downstream teams:** versioned or additive views, and a deprecation period before a contract step. | Expand/migrate/contract (runbook §5). Record the downstream team as a dependency with its agreed date. |
| **Automate a check instead of relying on coordination.** | Each pitfall below names its check. Where there's only a rule, the guide says so: it's a candidate for automation. |
| **Measure** lead time, change failure rate, time to restore, rollbacks, and RC defects per release. | The data exists: `deploy.DeploymentHistory` (deployments, failures, rollbacks, times), sign-off records, RC reports per candidate (`rc.N` count = RC defects). A report over it is a next step. |
| **A retrospective after each release,** whose findings update this guide. | A rule: the release manager opens an MR against this file after each release. |

## Common pitfalls

| Pitfall | What prevents it here |
|---|---|
| Deploying an outdated commit of a feature from an older pipeline (before a fix or a rebase). | **Check.** `compose.py` deploys a feature only at its branch's current commit. GitLab's own *Prevent outdated deployment jobs* is off: it compares pipelines across all branches of an environment, so it blocked develop's refresh and rollback jobs. |
| Accepting a feature against an outdated develop, and merging without a rebase. | **Check.** Semi-linear merges: GitLab refuses to merge a branch that isn't up to date. A rebase makes a new commit, and a new commit needs a new deployment and `uat-signoff`, which is bound to the commit SHA. |
| Long-held branches that drift until the release cut. | **Check + rule.** The overlap report includes held branches. The rule is to rebase a held branch whenever develop changes an object it overlaps. `release-readiness` lists held features on every develop pipeline. |
| Deploying one feature's dacpac to a shared UAT database, which removes or reverts the other features under test. | **Check.** There is no job that deploys a single feature to UAT. `deploy-uatN` always builds the whole composition (`compose-uat.sh`). |
| Accepting a feature that only works because another unmerged feature is in the same UAT database. | **Check + rule.** The feature's own pipeline builds and tests it alone, on develop (`integration`). The overlap report shows which features share objects. The rule: accept dependent features in order, and declare the dependency in the record. |
| Restoring a shared UAT database to clean it up, which discards every other feature's test state. | **Rule + mechanism.** UAT is never restored for that. `remove-from-uatN` takes one feature out, and `refresh-uatN` brings in the new develop. |
| Deploying to a UAT database after a restore from production as if nothing had happened: the features under test silently disappear. | **Check.** Every composition job refuses a restored database until `restored-uatN` has run, which redeploys the composition kept in the archive (`test_uat_restored.py`). |
| Merging a feature that isn't ready, then reverting it on the release branch. The merge back then reverts it on develop too. | **Check + rule.** A record targeted at a later release fails the release cut check while it's merged. `merge-back-check` reports a feature drop (`Dropped-Feature:` trailer) that reached develop, and tells you to undo it there. |
| Release fixes never merged back into develop. | **Check.** `merge-back-check` on develop and release pipelines lists release commits missing from develop. |
| Rebasing the release branch so that its merge request into develop can be merged, which rewrites the tagged commits. | **Mechanism.** `release/*` can't be force-pushed. The merge back goes through `chore/merge-back-X.Y`: develop plus a merge of the release branch (release-process §6). |
| Every feature bumping the version. | **Check (warning).** `version-check` on feature pipelines. The version is set only by `release-cut.sh`. |
| Rebuilding at tag time, so the shipped package wasn't the tested one. | **Check.** The package is built once on the candidate tag. `release-promote` downloads it, verifies `SHA256SUMS` and the commit, and never rebuilds. |
| RC not at the production version, so the forward script was never tested. | **Check.** `rc-deploy` refuses unless RC is at the package's previous release with no drift, and RC's own deploy report must list the package's operations (`deploy.sh --expect-report`). |
| Changes made by hand in UAT or RC (drift), which make rollback scripts inexact. | **Check.** Every deployment and rollback compares the target with the archived current version, including role permissions, and refuses on drift. |
| An irreversible step shipped in the same release as its expand step. | **Check + rule.** An irreversible deployment is blocked (exit 4) without explicit approval. Expand/migrate/contract puts the contract step in a later release. |
| Renaming or removing columns that downstream consumers use, without a contract period. | **Check + rule.** Dropping a column with data is irreversible and blocked. The overlap report shows views that read the changed table. Record the downstream team as a dependency. |
| Depending on source objects that production doesn't have yet. | **Rule.** Record the upstream team as a dependency with its date, and hold the feature until then. The CI fixture source stub only contains what the source really has. |
| Tests that pass on fixtures and fail on full data volumes. | **Check.** UAT and RC run the ETL on the full AdventureWorks data. `rc-verify` needs every DQ check passing, an identical rerun, and totals reconciled with the previous release. |
| Fixtures without a value that production has (no Touring product, no 7-character style), so a code path is never tested. | **Check + rule.** The full-data batches in UAT and RC catch it (M17: a truncation in UAT, a non-idempotent first load on RC). The rule: the fix adds the missing case to a test, not only the code. |
| A comparison that can't see the change it is meant to catch, such as an XOR checksum that cancels out the same change in two rows. | **Check.** `rc-verify` fingerprints each row with SHA-256 (M17 found the old `CHECKSUM_AGG` blind to 52 changed rows). `tests/integration/test_fingerprint.py` changes two rows identically and expects a different fingerprint. |
| Tests skipped silently in CI (shallow clone, missing tag, an override variable), so a green pipeline proves less than it seems. | **Check.** The integration job fetches full history and tags. Tests that need them fail instead of skipping when `CI` is set. Read the skipped count, not only the result. |
| Deployment scripts that change data without being idempotent or undone by the rollback. | **Check + rule.** `make check-idempotent` confirms a second publish has nothing to do. A data change needs a hand-written undo in `deploy/rollback/<version>.sql`. `rc-rehearse` applies the rollback on RC. |
| Forgetting to rerun ETL windows after a rollback. | **Rule.** The `recover-uat` skill and the runbook end every rollback with an ETL rerun. `uat-signoff` refuses until a batch has succeeded after the latest deployment. |
| The developer signing off their own feature instead of the business tester. | **Check (warning).** `uat-signoff` records who ran it, and flags `signed_off_by_author` with a warning when that person is the commit's author. GitLab Free can't restrict who runs a job, so it's recorded, not blocked. |

## Who does what

| Role | Does |
|---|---|
| Developer | Feature branch, record, MR; `deploy-uatN` and `etl-uatN` for their feature; rebases. |
| Tester (business) | Tests in UAT; runs `uat-signoff`. |
| Reviewer / maintainer | Reviews the MR and the overlap report; merges. |
| Release manager | `release-cut.sh`; tags candidates; runs the RC jobs; tags the release; merge back. |
| Production change board | Receives the promoted package (`forward.sql`, `rollback.sql`, classification). Production is deployed by a person, never by CI. |
