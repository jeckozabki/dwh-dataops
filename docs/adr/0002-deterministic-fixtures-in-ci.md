# 0002: CI tests against deterministic fixtures, not full AdventureWorks

**Context.** CI runs on shared runners. A 200 MB sample restore per job is slow, and totals over real sample data cannot be checked against an independent, hand-computed oracle.

**Decision.**
- CI and `make test` deploy the stub source dacpac as `AwFixture` and seed it from `tests/fixtures/source_seed.sql`: about ten products and two order windows, with boundary, offline and discount cases.
- Expected results (`expected_totals.json`) are computed by hand and never regenerated from ETL output.
- Full AdventureWorks2022 is used in dev and UAT, where the smoke tests and DQ reconciliation run on real data.

**Consequences.**
- Tests are fast and reproducible, and a wrong total fails the build.
- Defects that depend on data volume or value ranges only appear on full data, in UAT. The M10 demo deliberately shows such a defect: a weight column too narrow for real data. That is why UAT has its own ETL run and DQ checks, and why the rollback path exists.
