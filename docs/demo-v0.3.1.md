# End-to-end demonstration script

This demo takes one feature from a Git branch through CI validation to a UAT deployment, then simulates a failure, recovers by applying **the deployment's rollback script**, fixes forward, and releases (brief §14). Every push, merge, UAT job and tag below is an explicit, approved action. `scripts/demo.sh` only reads state.

**Feature:** product size and weight (`Size`, `Weight`, `WeightUnitMeasureCode`) on `dw.DimProduct` and `dw.vInternetSales`, as SCD Type 1 attributes.

**Simulated failure: a realistic, deliberately planted data defect.** Version 0.3.0 stores `Weight` as `DECIMAL(5,2)`.
- Every weight in the CI fixtures fits, so CI passes.
- Full AdventureWorks2022 has weights up to 1050.00, so the first UAT ETL run fails with an arithmetic overflow.
- This is the class of defect that fixture-based CI cannot catch ([ADR 0002](adr/0002-deterministic-fixtures-in-ci.md)).

| Act | What happens | Who acts | Version on UAT |
|---|---|---|---|
| 0 | Preflight | `scripts/demo.sh preflight` | 0.2.1 |
| 1 | Feature branch, local tests | developer | 0.2.1 |
| 2 | Push, open MR; CI validates | developer → GitLab | 0.2.1 |
| 3 | Merge; `deploy-uat` | reviewer merges, approver starts the job | **0.3.0** |
| 4 | `etl-uat` fails (overflow) | approver starts the job | 0.3.0 |
| 5 | `rollback-uat`; `etl-uat` succeeds again | approver | **0.2.1** |
| 6 | Fix forward: `DECIMAL(8,2)` plus a regression fixture; MR, CI, `deploy-uat`, `etl-uat` | developer, reviewer, approver | **0.3.1** |
| 7 | Release: MR `develop` → `main`, tag `v0.3.1`, release package | reviewer, approver | 0.3.1 |

## Act 0: preflight
```bash
git switch develop && git pull
scripts/demo.sh preflight     # containers, logins, history, archive, runner, protected develop, CI variables
scripts/demo.sh status        # UAT history, recent ETL batches, recent pipelines
```

## Act 1: feature branch
```bash
git switch -c feature/product-size-weight develop
```
Changes (the `sql-change` skill):
- `stg.Product` and `etl.usp_StageSource`: carry `Size`, `Weight`, `WeightUnitMeasureCode` from the source.
- `dw.DimProduct`: the new columns, with **`Weight DECIMAL(5,2)`** (the planted defect).
- `etl.usp_LoadDimProduct`: Type 1 update of the new attributes.
- `dw.vInternetSales`: exposes `ProductSize`, `ProductWeight`, `WeightUnitMeasureCode`.
- Fixtures and tests: `tests/fixtures/source_seed.sql` sizes and weights (all below 1000), plus an integration test for the loaded values.
- `DacVersion` 0.3.0.

Then:
```bash
make test   # passes: the fixtures do not exercise large weights
```

## Act 2: CI
Push, open the MR into `develop`, and watch the pipeline: `lint`, `unit`, `secret_detection`, `build`, `integration`. Expect it to pass.

## Act 3: deploy to UAT
Merge the MR, then start `deploy-uat` in the `develop` pipeline (the `deploy-uat` skill). Expected log:
- drift check passed against 0.2.1;
- operations: a rebuild of `dw.DimProduct` plus altered views and procedures;
- classification: **reversible**;
- the rollback would discard the new `DimProduct` columns;
- published, verified, smoke tests passed, recorded.

## Act 4: the failure
Start `etl-uat` (full window 2011-05-31..2014-06-30). Expected:
- `load_dim_product` fails with *Arithmetic overflow error converting numeric to data type numeric*;
- batch `Failed`, job exit code 1;
- the step rolled back, so the warehouse holds the previous batch's data.

UAT's ETL is now broken by the deployment.

## Act 5: recovery by rollback
Use the `recover-uat` skill:
1. Read the deployment's `rollback.sql` and `rollback-discards.json` (job artifact, or `make uat-archive REF=<ref>`).
2. Decide: roll back now, then fix forward.
3. Run `rollback-uat` with `ROLLBACK_REF=<ref of act 3>` and `CONFIRM_DATABASE=DwhDemo`.

Expected:
- the rollback script is applied;
- **target equals version 0.2.1**, including role permissions;
- smoke tests passed;
- an `Action = 'rollback'` row is recorded.

Then rerun `etl-uat`: it succeeds, with 11/11 DQ checks passing and the reference totals (60,398 lines, 29,358,677.2207).

## Act 6: fix forward
```bash
git switch -c feature/fix-product-weight-precision develop
```
- `Weight DECIMAL(8,2)`, the source type.
- A regression fixture product weighing 1050.00, with the hand-computed expected totals updated, and a test that would have caught the defect.
- `DacVersion` 0.3.1.

Then repeat the flow: `make test`, MR, CI, merge, `deploy-uat` (0.2.1 → 0.3.1), `etl-uat`. Weights now load: 205 products have a weight in AdventureWorks2022.

## Act 7: release
Use the `release` skill:
1. MR `develop` → `main`, merged.
2. Tag `v0.3.1` on `main`.
3. The tag pipeline's `release-package` job produces the dacpac, forward and rollback scripts, classification and checksums.
   For the first tag there is no previous release, so the package is a **baseline**: the dacpacs, `release.json` and `SHA256SUMS` only.

## Evidence
Live run of 2026-12-20, every gate approved in the session. Fact totals after each successful UAT load:
60,398 lines, 27,659 orders, 29,358,677.2207.

| Act | Evidence |
|---|---|
| 0 | `scripts/demo.sh preflight`: 12/12. UAT on 0.2.1 (deployment 2, `20261219T220843Z-af40fb7e`). |
| 1 | `feature/product-size-weight`, commit `e66fb33` (0.3.0). `make test`: 62 unit, 23 integration, 14 DQ, 21 smoke, 8 deploy. |
| 2 | [MR !6](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/6), pipeline 3224895449: green, 128 tests. The defect passes CI. |
| 3 | [`deploy-uat`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19159741513): deployment 3, ref `20261220T145555Z-db8edf1a`, 0.2.1 → 0.3.0, reversible, smoke 21/21. |
| 4 | [`etl-uat`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19159741514): batch 6 `Failed` in `load_dim_product`, error 8115 (arithmetic overflow; products 826 and 827 weigh 1050.00 and 1000.00 g). Fact table unchanged. |
| 5 | [`rollback-uat`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19159741515) with `ROLLBACK_REF=20261220T145555Z-db8edf1a`: history 4, ref `20261220T145923Z-rollback-of-20261220T145555Z-db8edf1a`, verified equal to 0.2.1, smoke ok. [`etl-uat` retry](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19159838770): batch 8 `Succeeded`, DQ 11/11. |
| 6 | [MR !7](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/7), pipeline 3224944838: green, 128 tests. The regression fixture fails with error 8115 on `DECIMAL(5,2)` (checked locally). [`deploy-uat`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19160046252): deployment 5, ref `20261220T152659Z-da051273`, 0.2.1 → 0.3.1. [`etl-uat`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19160046253): batch 10 `Succeeded`, DQ 11/11, 205 products with a weight (max 1050.00). |
| 7 | [MR !8](https://gitlab.com/andrea-galliano/dwh-dataops/-/merge_requests/8) `develop` → `main`, merged as `6bf6d55`. Tag `v0.3.1`; tag pipeline 3225008829 green. [`release-package`](https://gitlab.com/andrea-galliano/dwh-dataops/-/jobs/19160347454): baseline package `DwhDemo-v0.3.1` (DwhDemo and AdventureWorksSource dacpacs, `release.json`, `SHA256SUMS` verified). |

**Observations from the run**
- Fixture-based CI cannot catch data-dependent defects: it passed the planted overflow (ADR 0002). The UAT ETL caught it, and the regression fixture now keeps it out of CI.
- The rollback script removed the new columns while they were still empty, so nothing of value was lost. Had UAT kept loading for a while, the archived `rollback-discards.json` would have listed the same columns, with data.
- Batch ids skip (5, 7, 9): the smoke tests after deployments 3 and 5 and after the rollback each run a one-step DQ batch.
- A manual job can be played with variables only once. A second rollback in the same pipeline needs a newer `develop` pipeline (`recover-uat` skill).
