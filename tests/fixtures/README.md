# Test fixtures

`source_seed.sql` fills the **AwFixture** database. AwFixture is the `AdventureWorksSource` stub project deployed under that name, and the seed gives it small, deterministic, AdventureWorks-shaped data.

- The DwhDemo test warehouse is published with `deploy/profiles/ci.publish.xml` (`SourceDatabase=AwFixture`), so the ETL reads this data instead of AdventureWorks2022.
- `scripts/deploy-test-dbs.sh` deploys both databases and seeds the source. It runs locally against the `sqlserver-test` container and in CI against the service container.

`expected_totals.json` holds the expected results. They were worked out by hand from the seed and cross-checked against `dq.fnSourceInternetSales`. If you change the seed, recompute them by hand. Never regenerate them from the ETL's own output, because that would make the ETL its own oracle.

## Test windows

- **A**: 2024-01-01 to 2024-01-31.
- **B**: 2024-02-01 to 2024-02-29. 2024 is a leap year.

## What the rows exercise

| Rows | Purpose |
|---|---|
| Categories 1, 3, 4 | Business keys that are not contiguous, so the business key differs from the surrogate key. |
| Product 1 | No subcategory and never sold. Still loaded into DimProduct. |
| Product 4 | No subcategory, but sold online. Resolves to the **Unknown (-1)** category, so totals include an "Unknown" group. |
| Product 749 | SCD2 subject for `test_scd2` (ListPrice change). Sold in both windows. |
| Product 707 | SCD1 subject (Color change). |
| Product 870 | NULL colour. |
| Product 999 | Discontinued and never sold. |
| Product 826 | Weight 1050.00 (the AdventureWorks maximum): regression for the 0.3.0 `DECIMAL(5,2)` overflow in UAT. No subcategory, never sold. |
| Order 75000 | Online, at `2023-12-31 23:59:59.997`, just before window A. **Excluded.** |
| Order 75001 | At `2024-01-01 00:00:00`, the first instant of window A. Included. |
| Order 75002 | An order with three lines (line-number derivation). |
| Orders 75003 and 75009 | **Offline** (`OnlineOrderFlag = 0`) inside windows A and B. **Excluded.** |
| Orders 75004 and 75008 | Discounted lines (10% and 2%). |
| Order 75006 | At `2024-01-31 23:59:59.997`, the last instant of window A. Included. |
| Order 75007 | At `2024-02-01 00:00:00`, the first instant of window B. Included. |
| Order 75010 | Leap day, not shipped (`ShipDate` NULL, so the ship-date key is -1). |
| Order 75011 | At `2024-03-01 00:00:00`, just after window B. **Excluded.** |
| Due and ship dates | Fall after the window end, so `DimDate` is extended beyond the window (up to 2024-03-12). |
