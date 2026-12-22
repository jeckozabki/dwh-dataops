# 0007: Release branches, shared UAT compositions and a release-candidate database

**Status.** Accepted (2026-12-21) with brief §9, and implemented in M11–M16. It amends ADRs 0004 and 0005. Amended by [ADR 0008](0008-uat-restored-from-production.md): a UAT database may be restored from production by the DBA team, on request.

**Context.** The demo used `main` + `develop`, with one UAT database that was deployed from `develop` after the merge. The team works differently:

- `develop` is the only long-lived branch. Feature branches and release branches are created from it.
- Features are developed in parallel. Each one is developed, tested and accepted in UAT on its own, before it is merged into `develop`.
- Some accepted features cannot ship until another team is ready. They need a release date coordinated with an upstream team (source changes) or a downstream team (consumers).
- Features are tested in shared UAT databases (UAT 1 and UAT 2). Several features are under test in the same database at the same time. UAT databases are not restored between features: that is too slow, and other features are under test in them.
- A release is tested by deploying it to a release-candidate (RC) database and running an ETL batch.
- The team avoids overlapping features, meaning features that change the same objects, by coordinating with each other.

## Review: gaps in the current process, and the proposed fixes

| # | Gap | Effect | Proposal (brief section) |
|---|---|---|---|
| 1 | A feature is accepted against the `develop` of its branch date. `develop` then moves before the merge. | What was accepted is not what is merged. Features are first tested together on RC, late. | Semi-linear merges: rebase before merge. The sign-off is bound to the feature's commit SHA in the composition deployed in its UAT database. After a rebase, the feature is redeployed, and accepted again if objects overlap (§9.1, §9.2). |
| 2 | Overlaps are found by people coordinating. | Missed overlaps show up as conflicting `ALTER`s on RC, or as one feature silently undoing another in UAT. | The pipeline lists each feature's change set (objects and their dependents) and reports overlaps with every other open feature branch (§9.4). |
| 3 | Every feature bumps `DacVersion`. | Two parallel features always conflict in `.sqlproj`, and the version order means nothing. | The version is set only when the release branch is cut (§9.1). |
| 4 | Features are deployed one by one into a shared UAT database, which is never restored. | A dacpac describes the whole database. Deploying feature B's dacpac removes or reverts feature A, which is still under test. Without dacpacs, nobody knows exactly what UAT contains. | A UAT deployment is a **composition**: `develop` plus each feature under test at a recorded commit, built and deployed as one dacpac. Deploying a feature updates only its own commit. The composition is recorded with every deployment. Git or build conflicts between features stop the deployment early. No restores (§9.3). |
| 5 | RC is deployed from whatever state it is in. | The forward script tested on RC is not the one production will run. | RC is reset to the previous release (the production version) and checked for drift before each candidate (§9.6, step 4). |
| 6 | The release is rebuilt when it is tagged (the `release-package` job builds the tag again). | What ships is not byte-for-byte what RC tested. | Build once on `rc.N`, then promote the package to `vX.Y.Z` with SHA-256 verification (§9.6, steps 3 and 10). |
| 7 | "A batch is run" is the RC acceptance criterion. | Passing is not defined. | Full ETL batch on full data, all DQ checks, an identical rerun, reconciliation with the previous release, and recorded durations (§9.6, step 6). |
| 8 | Rollback scripts are tested only on CI fixtures. | The production rollback has never run on production-shaped data. | Rollback rehearsal on RC for every candidate (§9.6, step 7, and §10). |
| 9 | A rejected feature has no defined path out of a release. | The release slips, or the defect ships. | Revert the feature's merge commit on the release branch. Watch for the classic trap: merging the release back must not revert the feature on `develop` (§9.6, step 9). |
| 10 | Release fixes may never reach `develop`. | The next release regresses. | Mandatory merge back, and the pipeline reports release commits missing from `develop` (§9.1, §9.6). |
| 11 | `release-package.sh` finds the previous release with `git describe` (the nearest ancestor tag). | With release branches, the previous release tag is usually *not* an ancestor, and an `rc` tag would be picked up as a release. | The previous release is the highest final `vX.Y.Z` below this version, on any branch (§9.6, step 3). |
| 12 | A single deployment login can reach every environment. | A feature-branch job could change RC. | One login per environment class. Only the UAT login is available to feature branches and `develop`; RC can be deployed only from protected `release/*` refs and tags (§9.7). |
| 13 | Acceptance means "merge". | A feature accepted but waiting for another team's date either blocks `develop` from being releasable, or is merged and then reverted from the release (pitfall 9). | Acceptance and release are separate decisions. Each feature records its target release and dependencies. It is merged only when its target release is next. Until then it is held unmerged, with its sign-off, and can stay in its UAT composition. A release cut check reports what is missing, merged too early, or held (§9.5). |
| 14 | Parallel features have no rules for depending on each other, or for staying unmerged for a long time. | Stacked work is merged in the wrong order. Held branches drift until the cut. | Dependent features are branched from their prerequisite and merged after it. Held branches are rebased whenever `develop` changes an object they overlap. The overlap report includes held branches and the release branch (§9.4). |
| 15 | Done is defined only for the whole project. | Features and releases are "done" by opinion. Lessons are not kept. | Definitions of done for features and releases (§9.8), plus a ways-of-working guide with recommendations and pitfalls, each tied to the check that prevents it (§14). |

**Other suggestions that are not requirements:**
- Keep features small and short-lived. The overlap window is the branch lifetime.
- Write a feature's purpose and its objects in the MR description. The overlap report then has a human counterpart.
- Allow at most one release branch in stabilisation at a time.
- Agree a contract with downstream teams: additive or versioned views, with a deprecation period before a contract step. This keeps the number of held features low.

## Decision (proposed)

- Branches: `develop`, `feature/*`, `release/X.Y`, `hotfix/*`. Tags `vX.Y.Z-rc.N` and `vX.Y.Z` on release branches. `main` is frozen at v0.3.1.
- Environments:

| Environment | Demo implementation (recommended) | Deployed from |
|---|---|---|
| dev, test, CI | unchanged | unchanged |
| UAT 1, UAT 2 | Two databases on the existing `sqlserver-uat` instance. `DwhDemo` becomes UAT 1 and keeps its deployment history (v0.3.1). `DwhDemo_UAT2` is new. Each has its own archive and history. | Manual jobs on `feature/*` pipelines (deploy or remove one feature) and on `develop` pipelines (bring in the new `develop`). The whole composition is always deployed. |
| RC | A new instance, `sqlserver-rc`, set up from the v0.3.1 release package plus a full ETL load. It is a separate instance because the UAT logins have server-level read grants (ADR 0005), which would reach an RC database on the same instance. | Manual job on `vX.Y.Z-rc.N` tags |

- **Composition:** each UAT deployment writes `composition.json` to its archive entry and history row. It holds the `develop` commit and, for each feature, the branch and commit. The UAT job on the local runner works from the previous deployment's composition:
  1. it updates the deploying feature's commit, adds the feature, or removes it;
  2. it drops features whose commits are already in `develop`;
  3. it checks out `develop` in a scratch worktree and merges each feature commit;
  4. it builds the dacpac, then runs `deploy.sh` with the usual drift check, classification and rollback script.

  A merge or build failure stops the job and names the features in conflict.

  The composition branch is never pushed or merged anywhere. It exists only inside the job.

- **Feature record:** one file per feature, `changes/<slug>.toml` (TOML, read with Python's standard library, so no new dependency), holding:
  - the target release, or `unscheduled`;
  - its dependencies on features or teams, with agreed dates;
  - a release-notes line.

  One file per feature means parallel features do not conflict. The files are read by the release notes, the release cut check and the overlap report. At the cut, the files are collected into the release notes and removed.
- Approval gates (playing a manual job is the approval):
  - UAT deployment (updates a composition);
  - feature sign-off;
  - MR merge;
  - removing a feature from a UAT database (it drops the feature's objects);
  - release branch cut;
  - RC deployment, rollback rehearsal and sign-off;
  - final tag.

## Alternatives considered

- **Keep `main` as the release baseline.** The team does not use it, and with release branches it would only mirror the latest tag.
- **Acceptance after the merge (current demo).** Contradicts how the team works, and lets unaccepted work into `develop`.
- **Restore or reset UAT between features.** Rejected: it is too slow, and it would discard the other features' test state (team experience).
- **Deploy each feature's own dacpac to the shared database.** Rejected: it removes or reverts the other features under test (gap 4).
- **One database per feature** (the earlier draft of this ADR). Isolates features, but it is not how the team works, it costs a database per feature, and features are first combined on RC. The composition model works with any number of UAT databases, so a dedicated database for a risky feature remains possible.
- **Long-lived environment branches (`uat1`) that features are merged into.** These branches collect stale merges, fixes made on them leak, and they drift from `develop`. A composition rebuilt from recorded commits in every job gives the same result without a branch to maintain.
- **UAT and RC on one instance.** Uses less memory, but the UAT logins' server-level read grants would reach RC.
- **Change set from a dacpac deploy report** (build both commits, compare with SqlPackage). It is exact, but needs two builds for each pair of branches, so the overlap report would cost minutes per open branch. Instead, the change set is read from the project's files: a changed file marks the objects it defines as changed. It works on any two commits, in seconds, without a build. A dependency the text does not show (dynamic SQL) is missed. A missed overlap still surfaces as a composition conflict or on RC.
- **Overlap check through the GitLab API (open MRs).** Needs an access token, which is a Premium feature on gitlab.com. Instead, comparing the `origin/feature/*` branches against `develop` needs only Git.
- **Dark features** (merge with the effect switched off, behind a switch row read by the ETL and views, and switch on at the agreed date). This avoids long-held branches, but adds a switch mechanism, two code paths per feature and clean-up work. **Out of scope** by decision; a possible later improvement. If it is ever added, the switch must be data, not grants: grants are compared by the drift check, so switching through grants would block the next deployment.
- **Merge, then revert on the release branch.** Rejected. Revert commits are carried back into `develop` by the merge back, which is a classic gitflow trap. Reverts are kept for RC defects.
- **GitLab milestones as the target release.** Visible in the UI, but CI cannot read them without an API token (Premium on gitlab.com). A file in the repository is versioned with the code and needs only Git. Milestones can mirror the files.
- **Merge trains / merged-results pipelines.** They would solve gap 1 automatically, but are Premium. Semi-linear merge plus SHA-bound sign-off reaches the same guarantee on the Free tier.

## Consequences

- Every UAT deployment rebuilds its composition on the runner. A Git or build conflict between features in the same UAT database stops the deployment. This is intended: the overlap becomes concrete before RC.
- Features are accepted alongside each other. The MR pipeline still tests each feature on its own against `develop`, and RC tests the real release content.
- Removing a feature from UAT can lose data held in its objects. It is classified like any deployment, and needs approval when irreversible.
- A rebase after another feature is merged costs a redeployment, and a second acceptance when objects overlap. This cost is intended: it makes overlaps visible.
- Branch protection must cover `feature/*` so that feature jobs can use the local runner and the UAT login. Any developer who can push a feature branch can deploy to UAT, but not to RC.
- Gitflow merge-back and revert handling must be documented and tested in the demo.
- Held branches can live for a long time. They must be rebased regularly and accepted again when they overlap, which costs effort at the cut.
- The release package's forward script is generated offline (dacpac against dacpac). It re-defines, unchanged, the objects that read the source through `$(SourceDatabase)`, and refreshes what depends on them. Before the RC deployment, `deploy.sh --expect-report` checks that RC gets the package's operations. It refuses anything RC would get that the package does not list, and any package-only `Create` or `Drop`. It accepts, and lists, package-only `Alter` and `Refresh`, because the drift check has just shown that RC equals the previous release.
- Reconciliation compares each candidate's totals with the RC report of the previous accepted release (the report its RC sign-off kept). The first release verified on RC has nothing to compare with: its totals become the baseline.
- Release content becomes explicit: merged, or held for a later release. That is the information the coordinating teams need.

## Implementation impact

As planned, with these differences in the result: release notes come from `features.py notes` (no `release-notes.sh`); RC has no reset job, because RC is never restored and a rejected candidate is rolled back (`rollback-rc`); `dwh_deployer` gets `dbcreator`, so first deployments (UAT 2, RC) need no SA; a `version-check` job warns when a feature changes `DacVersion`.

| Area | Change |
|---|---|
| GitLab settings | Default branch `develop`. Protect `release/*`, `feature/*` and `hotfix/*` (feature and hotfix branches allow force push, because they are rebased before merge) and the tags `v*`. Merge method: semi-linear. "Pipelines must succeed". Freeze `main`. Feature and hotfix branches run branch pipelines only: on a protected branch they get the protected UAT variables and the protected local runner, which merge request pipelines do not. |
| `docker/compose.yaml`, `scripts/sql-logins.sh` | New `sqlserver-rc` instance. RC starts at 0.4.0, the first release with an RC database (v0.3.1 cannot record an `rc` deployment); later releases and hotfixes find RC at the production version. UAT 2 database on the UAT instance. Separate logins for UAT and RC. |
| `scripts/lib.sh`, `deploy.sh`, `rollback.sh` | Environments become instance + database pairs: `uat1`, `uat2` and `rc`. Target verification checks both. The deployment records `composition.json`. |
| New scripts | `compose-uat.sh` (rebuild a composition: add, update or remove a feature, drop merged features, report conflicts), `features.py` (feature records; change set: objects, their dependents and what they read vs `develop`; overlap report, including held branches and the release branch; release cut check, from `changes/*.toml`), `release-notes.sh`, `signoff` recording, and a merge-back check. |
| `release-package.sh` | Previous release found by semver ordering. Promote mode (verify checksums, no rebuild). |
| `.gitlab-ci.yml` | `workflow` rules for `release/*`, `hotfix/*` and `rc` tags. UAT jobs on `feature/*` pipelines (deploy to UAT 1 or 2, remove) and on `develop` (refresh), sign-off gates, RC jobs (reset, deploy, ETL, verification, rollback rehearsal, sign-off), and promotion. |
| Skills | `deploy-uat` is reworked for compositions; a new `deploy-rc`. `release` is rewritten. `recover-uat` covers both environment classes. `sql-change` no longer bumps the version. |
| Docs | `CLAUDE.md` branching and design decisions, runbook, architecture, development guide, demo script, and ADRs 0004 and 0005 (marked as amended). New `docs/ways-of-working.md` with the definitions of done, recommendations and pitfalls (brief §9.8, §14). |
