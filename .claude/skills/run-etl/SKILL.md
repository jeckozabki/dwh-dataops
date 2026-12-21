---
name: run-etl
description: Run, check or rerun the warehouse ETL (dwh-etl run/dq/status) on dev, the test container, UAT 1/2 or RC, and interpret batches, step row counts, data-quality results and exit codes. Use when asked to load data, rerun a window, check ETL status or investigate a failed batch.
---

# Running the ETL

The runner `dwh-etl` (`src/python/dwh_etl`) calls the T-SQL procedures in a fixed order:
1. stage
2. DimDate
3. DimProductCategory
4. DimProduct
5. fact
6. data-quality checks

Each run is one batch over an order-date window.

| Exit code | Meaning | Next step |
|---|---|---|
| 0 | Loaded, all DQ checks passed | Report the row counts |
| 1 | A step failed; that step's work was rolled back | Read the step error (`status`), fix the cause, rerun the same window |
| 2 | Loaded, but DQ failed | `dq.CheckResult` for the batch says which check; do not hide it |
| 3 | Configuration, usage or connection error | Check the `DWH_*` variables and that the container is healthy |

## Where

| Environment | Command | Notes |
|---|---|---|
| dev | `make etl FROM=2013-01-01 TO=2013-12-31`, `make etl-status` | Free to use. Full range: `FROM=2011-05-31 TO=2014-06-30` |
| test | Run by `make test` | Fixture windows 2024-01 and 2024-02 only |
| UAT 1 / UAT 2 | Manual GitLab jobs **`etl-uat1`** / **`etl-uat2`** in a feature or `develop` pipeline (variables `ETL_FROM`, `ETL_TO`) | Runs as `dwh_etl`. A feature's sign-off needs a successful batch after its deployment. **Ask the user before starting it.** |
| RC | Only inside **`rc-verify`** (the `deploy-rc` skill): a full batch and its rerun | Never run ad-hoc batches on RC: they change what the next verification compares |
| any | `uv run dwh-etl status`, `uv run dwh-etl dq --from D1 --to D2` | `dq` writes a check batch but loads nothing |

Starting a UAT job from the CLI, after approval:
```bash
glab api --method POST projects/:id/jobs/<job id>/play
```
Job ids come from `glab api "projects/:id/pipelines/<pipeline id>/jobs"`.

## Rules
- **Reruns are safe and idempotent:** staging is reloaded, dimensions are merged, and facts are replaced per window. Rerunning a window is the normal fix after a failure.
- Only one batch can run at a time. Error 50002 means another batch is still `Running`: check `status` before touching anything. Mark a batch failed only if it is really dead, and only with approval on UAT.
- **SCD2 effective date:** `--effective-date` (default: today) sets `ValidFrom` for new product versions. Use it only when asked.
- **Reporting:** give the batch id, status, step row counts, and DQ passed/total. Full AdventureWorks reference: 60,398 fact lines, 27,659 orders, sales 29,358,677.2207 for 2011-05-31..2014-06-30.
