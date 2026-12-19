/*
Data-quality negative tests: each check must FAIL when its defect is injected.
Everything runs inside a transaction that is ROLLED BACK (including the temporary
DDL that disables protective constraints), so the database is left unchanged.
Defects injected for the June-2014 window:
  * duplicate business key: second current version of a product (unique index disabled)
  * unresolved key:         a fact row pointing at the unknown product (-1)
  * referential integrity:  a fact row pointing at a non-existent product (FK set NOCHECK)
  * reconciliation:         one fact row deleted
Any FAIL raises error 50102.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
USE [DwhDemo];

DECLARE @r TABLE ([Seq] INT IDENTITY, [Assertion] VARCHAR (80), [Expected] VARCHAR (40), [Actual] VARCHAR (40));
DECLARE @b INT, @dq INT, @clean INT;
DECLARE @checks TABLE ([CheckName] VARCHAR (100), [Severity] VARCHAR (10), [Passed] BIT, [FailedRowCount] INT,
                       [ExpectedValue] DECIMAL (38, 6), [ActualValue] DECIMAL (38, 6), [Details] NVARCHAR (4000));

BEGIN TRANSACTION;

-- Baseline: a clean window passes every check.
EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'dq-negative-test', @BatchId = @b OUTPUT;
INSERT @checks EXEC dq.usp_RunChecks @BatchId = @b, @ErrorCount = @clean OUTPUT;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';
INSERT @r VALUES ('baseline: DQ errors on clean data', '0', CAST(@clean AS VARCHAR (40)));
DELETE @checks;

-- Duplicate business key / overlapping SCD2 versions.
ALTER INDEX [UX_DimProduct_BK_Current] ON dw.DimProduct DISABLE;
ALTER INDEX [UX_DimProduct_BK_ValidFrom] ON dw.DimProduct DISABLE;
INSERT INTO dw.DimProduct (ProductBK, ProductNumber, ProductName, ProductCategoryKey, ValidFrom, ValidTo, IsCurrent)
SELECT ProductBK, ProductNumber, ProductName, ProductCategoryKey, ValidFrom, ValidTo, 1
FROM dw.DimProduct WHERE ProductBK = 870 AND IsCurrent = 1;

-- Unresolved key (unknown member) on one fact row in the window.
UPDATE TOP (1) dw.FactInternetSales SET ProductKey = -1
WHERE OrderDateKey BETWEEN 20140601 AND 20140630 AND ProductKey <> -1;

-- Orphan: FK not checked, product key that does not exist.
ALTER TABLE dw.FactInternetSales NOCHECK CONSTRAINT [FK_FactInternetSales_DimProduct];
UPDATE TOP (1) dw.FactInternetSales SET ProductKey = 999999
WHERE OrderDateKey BETWEEN 20140601 AND 20140630 AND ProductKey > 0;

-- Reconciliation: lose one fact row.
DELETE TOP (1) FROM dw.FactInternetSales
WHERE OrderDateKey BETWEEN 20140601 AND 20140630 AND ProductKey > 0 AND ProductKey <> 999999;

EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'dq-negative-test', @BatchId = @b OUTPUT;
INSERT @checks EXEC dq.usp_RunChecks @BatchId = @b, @ErrorCount = @dq OUTPUT;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';

ROLLBACK TRANSACTION;

INSERT @r SELECT CONCAT('detects: ', [CheckName]), 'failed', CASE WHEN [Passed] = 0 THEN 'failed' ELSE 'passed' END
FROM @checks
WHERE [CheckName] IN ('duplicate_bk_dim_product_current', 'overlapping_scd2_versions', 'unresolved_keys_fact_window',
                      'orphan_fact_product', 'reconcile_row_count', 'reconcile_sales_amount');
INSERT @r SELECT 'unaffected checks still pass', '0', COUNT(*) FROM @checks
WHERE [Passed] = 0 AND [CheckName] NOT IN ('duplicate_bk_dim_product_current', 'overlapping_scd2_versions',
      'unresolved_keys_fact_window', 'orphan_fact_product', 'reconcile_row_count', 'reconcile_sales_amount');
INSERT @r VALUES ('DQ error count with defects', '6', CAST(@dq AS VARCHAR (40)));

SELECT [Assertion], [Expected], [Actual], CASE WHEN [Expected] = [Actual] THEN 'PASS' ELSE 'FAIL' END AS [Result]
FROM @r ORDER BY [Seq];
SELECT [CheckName], [Passed], [FailedRowCount], [ExpectedValue], [ActualValue] FROM @checks ORDER BY [CheckName];

IF EXISTS (SELECT 1 FROM @r WHERE [Expected] <> [Actual] OR [Actual] IS NULL)
    THROW 50102, N'DQ negative test: one or more assertions failed.', 1;
