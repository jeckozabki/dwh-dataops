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
- **Features of the demo:** small, real changes to the warehouse, pushed as real branches and MRs. The planted defects (A, E) are designed for the recording and documented as planted.

| Feature | Changes | Target | Plays |
|---|---|---|---|
| A `feature/101-product-line-name` | `dw.DimProduct.ProductLineName` (SCD Type 1, loaded by `etl.usp_LoadDimProduct`) + `dw.vInternetSales` | 0.4 | the normal path; carries a planted defect that only full data and RC's rerun check reveal (Touring products labelled only on the second run) |
| B `feature/102-product-class-name` | computed `dw.DimProduct.ClassName` + `dw.vInternetSales` | 0.4 | overlaps A |
| C `feature/103-monthly-product-sales` | new view `dw.vMonthlyProductSales` for the reporting team | 0.5 | accepted, held for the reporting team's date (2027-01-15) |
| D `feature/104-product-line-computed` | the same `dw.DimProduct` lines as A, as a computed column | unscheduled | conflicts with A; rejected and removed |
| E `feature/105-product-style-name` | `dw.DimProduct.StyleName NVARCHAR(6)` (planted: "Women's" has 7 characters; the fixtures only have style U) | 0.5 | failed UAT deployment, rolled back |
| hotfix `hotfix/106-fact-customer-index` | index `IX_FactInternetSales_CustomerBK`, `DacVersion` 0.4.1 | 0.4.1 | hotfix through the full RC cycle |

## Acts

| # | Act | Jobs and checks it shows |
|---|---|---|
| 0 | **The platform change goes in.** Push `feature/m16-docs-site` (M11–M16). Its pipeline: tests, change set, and a `version-check` warning (this branch moved `DacVersion` to 0.4.0 before the rule existed). `deploy-uat1` deploys develop + the branch to UAT 1, its first composition. `etl-uat1`, `uat-signoff`, merge. Then `refresh-uat1` (the branch drops out), and `refresh-uat2` creates `DwhDemo_UAT2` with develop. | first compositions; `dbcreator` and the environment users; sign-off gate on a real merge |
| 1 | **Feature A.** Developer branches, adds `changes/101-product-line-name.toml`, pushes. | `lint` (record required), `change-set` |
| 2 | **A in UAT 1.** `deploy-uat1`, `etl-uat1`, tester tests, `uat-signoff`. | composition develop + A; sign-off bound to A's commit |
| 3 | **Feature B overlaps A.** Push B: the overlap report names `dw.DimProduct` and `dw.vInternetSales` shared with A. `deploy-uat1`: B joins A. | overlap report; the compose log reports the overlap in the database; A still deployed |
| 4 | **Feature D conflicts.** `deploy-uat1` for D fails with exit 5: "conflicts with: feature/101-product-line-name". D goes to UAT 2 instead (`deploy-uat2`), is rejected by the tester, and `remove-from-uat2` takes it out. | composition conflict; removal |
| 5 | **A merges.** Rebase (already current), pipeline green, signed off; maintainer merges. `refresh-uat1`: A drops out of the composition, its objects stay through develop. | semi-linear merge; "pipelines must succeed"; merged features drop out |
| 6 | **B rebases.** B's MR can't merge (not up to date). Developer rebases onto develop: new commit, new pipeline. `deploy-uat1`, `etl-uat1`, acceptance repeated (the overlap report shows A's objects), `uat-signoff`, merge. | the sign-off of the old commit no longer counts |
| 7 | **Feature C is held.** C goes to UAT 2, is accepted and signed off. Its record targets 0.5, with the reporting team's date. It stays unmerged and in UAT 2. | `held_reason`, dependency with a date |
| 8 | **A failed deployment, recovered.** Feature E's planted defect (a label column one character too short) passes CI on the fixtures; its first full-data batch in UAT 1 fails with a truncation error. `rollback-uat1` (develop pipeline, `ROLLBACK_REF`, `CONFIRM_DATABASE`) applies its rollback script and restores the previous composition; `etl-uat1` succeeds again; E's MR is closed. | rollback script; composition restored; ETL rerun |
| 9 | **Release cut.** `make release-cut RELEASE=0.4`: the cut check lists A and B in the release and C as held (0.5, reporting team). Push `release/0.4`; MR `chore/start-0.5` into develop. | release cut check; generated release notes |
| 10 | **Candidate 1 is rejected.** Tag `v0.4.0-rc.1`: `release-package` builds the package once and stores it. `rc-deploy` with `RC_ALLOW_BASELINE=true` (RC's first release). `rc-verify` fails: the rerun of the batch changes `dw.DimProduct` (feature A's planted defect: 52 Touring products get their label only on the second run; the fixtures have no Touring product). `rollback-rc` returns RC to no database. | package built once; RC-only check; candidate rejected |
| 11 | **Fix on the release branch.** MR into `release/0.4`, tag `v0.4.0-rc.2`. `rc-deploy` (`RC_ALLOW_BASELINE=true` again: rejecting rc.1 dropped the database), `rc-verify` (all checks pass; totals become the baseline), `rc-rehearse` (drops and re-creates the database), `rc-signoff`. | full RC flow; sign-off needs verify and rehearsal |
| 12 | **Release 0.4.0.** Tag `v0.4.0` on rc.2's commit: `release-promote` verifies and publishes the package unchanged. Merge back through `chore/merge-back-0.4` (develop + a merge of `release/0.4`: semi-linear merges refuse an MR from the release branch, which is never rebased); `merge-back-check` clean. | promotion, not rebuild; merge back |
| 13 | **Hotfix 0.4.1.** `hotfix/106-fact-customer-index` from `v0.4.0` (`DacVersion` 0.4.1), MR into `release/0.4`, tag `v0.4.1-rc.1`. In the recording, `rc-deploy` refused rc.1 (a real defect of the release tooling, see Findings); fixed on the release branch, candidate `v0.4.1-rc.2`. `rc-deploy` checks RC is at 0.4.0 and gets exactly the package's changes; `rc-verify` reconciles totals with 0.4.0; `rc-rehearse`; `rc-signoff`; tag `v0.4.1`; merge back (keep develop's `DacVersion`). | RC at the production version; reconciliation; hotfix flow |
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

## Findings of the recording

The run found real defects, beyond the two planted ones. Each was fixed through the process itself.

| # | Found in | Defect | Fix |
|---|---|---|---|
| 1 | preparation | `rc-verify`'s rerun fingerprint used `CHECKSUM_AGG(BINARY_CHECKSUM())`, which is XOR-based: the same change in an even number of rows cancels out (52 Touring rows changed, fingerprint unchanged). The RC check would have passed feature A's defect. | SHA-256 per row as JSON, summed (`3a0a1f0`); regression test changes two rows identically. |
| 2 | act 0 | CI skipped the RC flow tests (shallow clone, no tag) and one test failed only in CI (an override variable). | Full history and tags in the integration job; tests fail instead of skipping when `CI` is set (`8792767`). |
| 3 | act 8 | `rollback-uat1` on the develop pipeline was refused (403): GitLab's *Prevent outdated deployment jobs* compares pipelines across all branches of an environment, so one feature deployment blocked develop's rollback and refresh jobs. | Setting off; `compose.py` deploys a feature only at its branch's current commit. |
| 4 | preparation of act 12 | An MR from `release/0.4` into develop can't be merged with semi-linear merges (the release branch is never rebased). | Merge back through `chore/merge-back-X.Y` (release-process §6). |
| 5 | act 13 | `rc-deploy` refused the hotfix candidate: the package rebuilt v0.4.0 from its tag, and a dacpac rebuild has other bytes than the promoted package RC holds. The check could never pass for the first release after a promoted one. | The previous release's dacpacs come from its registry package ([!21](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/21)). |
| 6 | act 8 | The truncation error's “Truncated value” text is garbled (driver decoding); table and column are named correctly. | Noted; no change. |
| 7 | the run | The gitlab.com CI minutes ran out. | All jobs on local runners: a CI registration without UAT access; instance runners off; 3 CI jobs in parallel. |

## Evidence

Recorded on 2026-12-21/22 (the project is private: links open for project members).

| # | Evidence |
|---|---|
| 0 | Stack MR [!11](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/11): first [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230178072) failed in `integration` (two CI gaps, fixed before the run: RC flow tests skipped on a shallow clone; a test overridden by a CI variable). Green [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230232952): [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196293313) 0.3.1 → 0.4.0, UAT 1's first composition; [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196293317) 11/11 DQ; [`uat-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196293319) with the warning “the commit's author signed off their own feature”. Merged. Develop [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230297722): [`refresh-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196779260) (“feature/m16-docs-site … merged into origin/develop”, no operations), [`refresh-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196779261) (“DwhDemo_UAT2 does not exist: baseline deployment”, `dwh_deployer: database owner`), [`etl-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196779263); `pages` published the site. |
| 1 | A [!12](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/12), B [!13](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/13), C [!14](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/14) pushed in parallel; each [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230298823) runs `change-set` and requires the record. |
| 2 | [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196787973): develop + A, `TableRebuild: [dw].[DimProduct]`, reversible (“rollback would discard: … ProductLineName”); [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196787977): 278 labels filled, 11/11 DQ; [`uat-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196787979). |
| 3 | B's [`change-set`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196792564) overlap report: shares `[dw].[DimProduct]`, `[dw].[vInternetSales]` with A (indirect `[etl].[usp_LoadDimProduct]`). [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196792568): develop + A + B, “overlap: feature/102-product-class-name shares objects with feature/101-product-line-name in this database”; [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196792572); [`uat-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196792574). |
| 4 | D [!15](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/15): [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19197274011) exit 5, “feature/104-product-line-computed@df83a2c9 conflicts with: feature/101-product-line-name”, before any database change. [`deploy-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19197274012): develop + C + D; rejected; [`remove-from-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19197274014): “- feature/104-product-line-computed (removed)”, C stays. MR closed. |
| 5 | A merged; develop [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230463512) [`refresh-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198036683): A drops out as merged, B stays, no operations. B's MR then shows `need_rebase`. |
| 6 | B rebased (new commit, [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230517747), all jobs on the local CI runner): [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198444185), [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198444189), [`uat-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198444191) on the new commit; merged. Develop [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230580613) [`refresh-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198942128): develop only. |
| 7 | C: [`deploy-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196794032) develop + C; [`etl-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196794036); [`uat-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19196794037). Record: `target_release = "0.5"`, `held_reason`, dependency “Reporting team” 2027-01-15. The release cut check lists it as held (act 9). |
| 8 | E [!16](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/16): [`deploy-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198950201) reversible (“rollback would discard: … StyleName”); [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19198950205) **failed**: “error 2628: String or binary data would be truncated in table 'DwhDemo.dw.DimProduct', column 'StyleName'”. [`rollback-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19199476997): “schema verified: target equals version 0.4.0”, previous composition restored; [`etl-uat1`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19199476995) 11/11. MR closed. (The rollback job of the older develop pipeline was refused with 403: see Findings.) |
| 9 | `make release-cut-check RELEASE=0.4`: 8 features in, C held for 0.5 (Reporting team, 2027-01-15). `release/0.4` (`DacVersion` 0.4.0, `docs/releases/v0.4.0.md`); `chore/start-0.5` [!17](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/17) merged: develop at 0.5.0. |
| 10 | `v0.4.0-rc.1` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230661461): `release-package`; [`rc-deploy`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19199538430) baseline (“DwhDemo does not exist”, created by `dwh_deployer`); [`rc-verify`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19199538431) **failed**: “FAIL rerun leaves the warehouse unchanged: changed: dw.DimProduct”; [`rollback-rc`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19199538435): “baseline rolled back: DwhDemo dropped”. |
| 11 | Fix [!18](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/18) into `release/0.4` (regression test: a Touring product in the fixtures). `v0.4.0-rc.2` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230742872): [`rc-deploy`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19200137813); [`rc-verify`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19200137814) “ok rerun leaves the warehouse unchanged: identical fingerprints”, totals become the baseline; [`rc-rehearse`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19200137815) “rollback rehearsal of v0.4.0-rc.2 passed”; [`rc-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19200137816). |
| 12 | `v0.4.0` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230776091): `release-promote` “promoted the package of v0.4.0-rc.2 unchanged (checksums verified)”. Merge back [!19](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/19) (`chore/merge-back-0.4`), develop keeps 0.5.0; develop [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230805536) `merge-back-check`: “fixes not yet in develop: 0 … up to date”. |
| 13 | Hotfix [!20](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/20) into `release/0.4` (no record needed). `v0.4.1-rc.1` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230814461): [`rc-deploy`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19200630295) **refused**: “RC is at 0.4.0 … not at the production version 0.4.0 of the package” (finding 5; RC untouched). Fix [!21](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/21). `v0.4.1-rc.2` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230879778): [`release-package`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201097525) “previous release v0.4.0: the dacpacs of its package (v0.4.0-rc.2, from the registry; not rebuilt)”; [`rc-deploy`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201097526) 0.4.0 → 0.4.1 (`Create: … IX_FactInternetSales_CustomerBK`); [`rc-verify`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201097527) identical fingerprints, “same totals as v0.4.0-rc.2”; [`rc-rehearse`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201097528); [`rc-signoff`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201097529). `v0.4.1` [pipeline](https://gitlab.com/andrea-galliano/dwh-dataops/-/pipelines/3230914678): [`release-promote`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201344338) “promoted the package of v0.4.1-rc.2 unchanged”. Merge back [!22](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/22) (`DacVersion` conflict: develop keeps 0.5.0). |
| 14 | `make demo-status` (2026-12-22): RC at **0.4.1** (the hotfix, promoted); UAT 2 at 0.5.0 = develop + `feature/103-monthly-product-sales` (held for 0.5; [`refresh-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201368080) brought in the new develop, [`etl-uat2`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19201541315) 11/11); UAT 1 gets this branch's own composition, then develop only after its merge. `release/0.4` carries v0.4.0 and v0.4.1; develop is at 0.5.0. |
