# Demo script: the team's release process, live on GitLab

The live demonstration of the phase 2 process (brief §9, §14; ADR 0007). Every act runs on GitLab and the local runner, and the evidence table at the end links each act to its jobs. The phase 1 demo (feature → UAT → failure → rollback → fix → release v0.3.1) and its evidence are in [demo-v0.3.1.md](demo-v0.3.1.md).

**Audience:** the team (how to work) and management (what is controlled, and the evidence). The short version is the overview site and deck, published from `site/` on GitLab Pages.

**Recording:** one person plays every role; each act names the role. Every push, merge, tag and job is an approval. For the recording, approval is given once for the whole run (blanket approval). Nothing is deployed to production.

## Cast and starting point

| Role | Acts as |
|---|---|
| Developer | creates features, records, MRs; deploys to UAT |
| Tester | tests in UAT, runs `uat-signoff` |
| Maintainer | reviews, merges |
| Release manager | cuts the release, runs the RC jobs, tags, merges back |

Before the first act:

```bash
./scripts/demo.sh preflight     # instances, logins, archive, runner, GitLab settings, CI variables
./scripts/demo.sh status        # UAT 1, UAT 2, RC: version, composition, batches
```

- **Expected:** UAT 1 at 0.3.1, UAT 2 and RC not deployed yet. `develop` holds only the revised brief; the release-process changes (M11–M16) are one stacked branch, `feature/m16-docs-site`, which goes in through the process itself (act 0).
- **Features of the demo:** small, real changes to the warehouse. Their SQL is part of the recording branch, not of this script.

| Feature | Changes | Target | Plays |
|---|---|---|---|
| A `feature/101-product-model` | `dw.DimProduct` (product model name) + `dw.vInternetSales` | 0.4 | the normal path |
| B `feature/102-product-line-label` | `dw.DimProduct` + `dw.vInternetSales`, other columns | 0.4 | overlaps A |
| C `feature/103-territory-view` | a new view for the reporting team | 0.5 | accepted, held for the reporting team's date |
| D `feature/104-dimproduct-rename` | the same lines of `dw.DimProduct` as A | unscheduled | conflicts with A; rejected and removed |

## Acts

| # | Act | Jobs and checks it shows |
|---|---|---|
| 0 | **The platform change goes in.** Push `feature/m16-docs-site` (M11–M16). Its pipeline: tests, change set, and a `version-check` warning (this branch moved `DacVersion` to 0.4.0 before the rule existed). `deploy-uat1` deploys develop + the branch to UAT 1, its first composition. `etl-uat1`, `uat-signoff`, merge. Then `refresh-uat1` (the branch drops out), and `refresh-uat2` creates `DwhDemo_UAT2` with develop. | first compositions; `dbcreator` and the environment users; sign-off gate on a real merge |
| 1 | **Feature A.** Developer branches, adds `changes/101-product-model.toml`, pushes. | `lint` (record required), `change-set` |
| 2 | **A in UAT 1.** `deploy-uat1`, `etl-uat1`, tester tests, `uat-signoff`. | composition develop + A; sign-off bound to A's commit |
| 3 | **Feature B overlaps A.** Push B: the overlap report names `dw.DimProduct` and `dw.vInternetSales` shared with A. `deploy-uat1`: B joins A. | overlap report; the compose log reports the overlap in the database; A still deployed |
| 4 | **Feature D conflicts.** `deploy-uat1` for D fails with exit 5: "conflicts with: feature/101-product-model". D goes to UAT 2 instead (`deploy-uat2`), is rejected by the tester, and `remove-from-uat2` takes it out. | composition conflict; removal |
| 5 | **A merges.** Rebase (already current), pipeline green, signed off; maintainer merges. `refresh-uat1`: A drops out of the composition, its objects stay through develop. | semi-linear merge; "pipelines must succeed"; merged features drop out |
| 6 | **B rebases.** B's MR can't merge (not up to date). Developer rebases onto develop: new commit, new pipeline. `deploy-uat1`, `etl-uat1`, acceptance repeated (the overlap report shows A's objects), `uat-signoff`, merge. | the sign-off of the old commit no longer counts |
| 7 | **Feature C is held.** C goes to UAT 2, is accepted and signed off. Its record targets 0.5, with the reporting team's date. It stays unmerged and in UAT 2. | `held_reason`, dependency with a date |
| 8 | **A failed deployment, recovered.** A planted defect in a feature deployment to UAT 1 (designed for the recording, documented as planted) fails its ETL batch. `rollback-uat1` applies its rollback script and restores the previous composition; `etl-uat1` succeeds again. | rollback script; composition restored; ETL rerun |
| 9 | **Release cut.** `make release-cut RELEASE=0.4`: the cut check lists A and B in the release and C as held (0.5, reporting team). Push `release/0.4`; MR `chore/start-0.5` into develop. | release cut check; generated release notes |
| 10 | **Candidate 1 is rejected.** Tag `v0.4.0-rc.1`: `release-package` builds the package once and stores it. `rc-deploy` with `RC_ALLOW_BASELINE=true` (RC's first release). `rc-verify` fails: the rerun of the batch changes a warehouse table (a planted defect, documented as planted). `rollback-rc` returns RC to no database. | package built once; RC-only check; candidate rejected |
| 11 | **Fix on the release branch.** MR into `release/0.4`, tag `v0.4.0-rc.2`. `rc-deploy` (`RC_ALLOW_BASELINE=true` again: rejecting rc.1 dropped the database), `rc-verify` (all checks pass; totals become the baseline), `rc-rehearse` (drops and re-creates the database), `rc-signoff`. | full RC flow; sign-off needs verify and rehearsal |
| 12 | **Release 0.4.0.** Tag `v0.4.0` on rc.2's commit: `release-promote` verifies and publishes the package unchanged. MR `release/0.4` → develop; `merge-back-check` clean. | promotion, not rebuild; merge back |
| 13 | **Hotfix 0.4.1.** `hotfix/105-...` from `v0.4.0` (`DacVersion` 0.4.1), MR into `release/0.4`, tag `v0.4.1-rc.1`. `rc-deploy` checks RC is at 0.4.0 and gets exactly the package's changes; `rc-verify` reconciles totals with 0.4.0; `rc-rehearse`; `rc-signoff`; tag `v0.4.1`; merge back (keep develop's `DacVersion`). | RC at the production version; reconciliation; hotfix flow |
| 14 | **Wrap-up.** `./scripts/demo.sh status`; C is still held in UAT 2 for 0.5. | |

## What each act proves

| Requirement (brief §14) | Acts |
|---|---|
| Parallel features, one overlapping another, reported by the pipeline | 1, 3, 6 |
| A feature accepted but held for another team's date | 7, 9 |
| Features through CI, the same shared UAT database, ETL, sign-off and merge, while others stay under test | 0, 2, 3, 5, 6 |
| A feature removed from UAT, and a composition conflict | 4 |
| A failed deployment recovered with its rollback script | 8 |
| Release branch, RC with ETL and rollback rehearsal, a defect fixed on the release branch, final tag, package, merge back | 9–13 |

## Evidence

Filled in during the recording (M17): one row per act, with links to the MR, pipeline and jobs, and the key line of each log.

| # | Evidence |
|---|---|
| 0–14 | *to be recorded* |
