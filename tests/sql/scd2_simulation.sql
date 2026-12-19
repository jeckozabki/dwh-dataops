/*
SCD Type 2 simulation for dw.DimProduct. Runs entirely inside a transaction that is ROLLED BACK,
so the database is left unchanged. The source is read-only, so changes are simulated by editing
staged rows between the staging and dimension steps.

Scenarios (product 870 has 161 online order lines in June 2014, the test window):
  A. ListPrice +100 effective 2026-12-20  -> exactly 1 new version, previous version closed,
                                             historical facts keep pointing at the old version.
  B. Same change, same effective date      -> no inserts, no updates (idempotent).
  C. Another change on the same day        -> current version corrected in place, no new version.
  D. SCD1 change (Color)                   -> all versions overwritten, no new version.
Prints one row per assertion; any FAIL row raises error 50100 after the rollback.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
USE [DwhDemo];

DECLARE @r TABLE ([Seq] INT IDENTITY, [Assertion] VARCHAR (80), [Expected] VARCHAR (40), [Actual] VARCHAR (40));
DECLARE @b INT, @dq INT, @OldPrice MONEY, @OldKey INT, @Eff DATE = '2026-12-20';

BEGIN TRANSACTION;

-- Scenario A ---------------------------------------------------------------------------
EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'scd2-test', @BatchId = @b OUTPUT;
EXEC etl.usp_StageSource @BatchId = @b;
EXEC etl.usp_LoadDimDate @BatchId = @b;
EXEC etl.usp_LoadDimProductCategory @BatchId = @b;
SELECT @OldPrice = ListPrice, @OldKey = ProductKey FROM dw.DimProduct WHERE ProductBK = 870 AND IsCurrent = 1;
UPDATE stg.Product SET ListPrice = ListPrice + 100 WHERE ProductID = 870;
EXEC etl.usp_LoadDimProduct @BatchId = @b, @EffectiveDate = @Eff;
EXEC etl.usp_LoadFactInternetSales @BatchId = @b;
EXEC dq.usp_RunChecks @BatchId = @b, @ErrorCount = @dq OUTPUT;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';

INSERT @r SELECT 'A: step rows inserted/updated', '1/1',
    CONCAT(RowsInserted, '/', RowsUpdated) FROM etl.BatchStep WHERE BatchId = @b AND StepName = 'load_dim_product';
INSERT @r SELECT 'A: versions of product 870', '2', COUNT(*) FROM dw.DimProduct WHERE ProductBK = 870;
INSERT @r SELECT 'A: current version price = old + 100', CAST(@OldPrice + 100 AS VARCHAR (40)),
    CAST(ListPrice AS VARCHAR (40)) FROM dw.DimProduct WHERE ProductBK = 870 AND IsCurrent = 1;
INSERT @r SELECT 'A: current version ValidFrom', '2026-12-20',
    CONVERT(VARCHAR (10), ValidFrom, 23) FROM dw.DimProduct WHERE ProductBK = 870 AND IsCurrent = 1;
INSERT @r SELECT 'A: old version closed (ValidTo, IsCurrent)', '2026-12-19/0',
    CONCAT(CONVERT(VARCHAR (10), ValidTo, 23), '/', CAST(IsCurrent AS INT)) FROM dw.DimProduct WHERE ProductKey = @OldKey;
INSERT @r SELECT 'A: precondition: June-2014 facts of 870 exist', '161',
    COUNT(*) FROM dw.FactInternetSales f JOIN dw.DimProduct p ON p.ProductKey = f.ProductKey
    WHERE p.ProductBK = 870 AND f.OrderDateKey BETWEEN 20140601 AND 20140630;
INSERT @r SELECT 'A: June-2014 facts of 870 not on old version', '0',
    COUNT(*) FROM dw.FactInternetSales f JOIN dw.DimProduct p ON p.ProductKey = f.ProductKey
    WHERE p.ProductBK = 870 AND f.OrderDateKey BETWEEN 20140601 AND 20140630 AND f.ProductKey <> @OldKey;
INSERT @r SELECT 'A: other products unchanged (versions = products)', '0',
    COUNT(*) FROM dw.DimProduct WHERE ProductBK <> 870 AND IsCurrent = 0;
INSERT @r SELECT 'A: DQ error count', '0', @dq;

-- Scenario B ---------------------------------------------------------------------------
EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'scd2-test', @BatchId = @b OUTPUT;
EXEC etl.usp_StageSource @BatchId = @b;
EXEC etl.usp_LoadDimProductCategory @BatchId = @b;
UPDATE stg.Product SET ListPrice = ListPrice + 100 WHERE ProductID = 870;
EXEC etl.usp_LoadDimProduct @BatchId = @b, @EffectiveDate = @Eff;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';
INSERT @r SELECT 'B: same change rerun: rows inserted/updated', '0/0',
    CONCAT(RowsInserted, '/', RowsUpdated) FROM etl.BatchStep WHERE BatchId = @b AND StepName = 'load_dim_product';
INSERT @r SELECT 'B: versions of product 870', '2', COUNT(*) FROM dw.DimProduct WHERE ProductBK = 870;

-- Scenario C ---------------------------------------------------------------------------
EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'scd2-test', @BatchId = @b OUTPUT;
EXEC etl.usp_StageSource @BatchId = @b;
EXEC etl.usp_LoadDimProductCategory @BatchId = @b;
UPDATE stg.Product SET ListPrice = ListPrice + 150 WHERE ProductID = 870;
EXEC etl.usp_LoadDimProduct @BatchId = @b, @EffectiveDate = @Eff;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';
INSERT @r SELECT 'C: same-day correction: rows inserted/updated', '0/1',
    CONCAT(RowsInserted, '/', RowsUpdated) FROM etl.BatchStep WHERE BatchId = @b AND StepName = 'load_dim_product';
INSERT @r SELECT 'C: versions of product 870', '2', COUNT(*) FROM dw.DimProduct WHERE ProductBK = 870;
INSERT @r SELECT 'C: current price = old + 150', CAST(@OldPrice + 150 AS VARCHAR (40)),
    CAST(ListPrice AS VARCHAR (40)) FROM dw.DimProduct WHERE ProductBK = 870 AND IsCurrent = 1;

-- Scenario D ---------------------------------------------------------------------------
EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'scd2-test', @BatchId = @b OUTPUT;
EXEC etl.usp_StageSource @BatchId = @b;
EXEC etl.usp_LoadDimProductCategory @BatchId = @b;
UPDATE stg.Product SET ListPrice = ListPrice + 150, Color = N'Purple' WHERE ProductID = 870;
EXEC etl.usp_LoadDimProduct @BatchId = @b, @EffectiveDate = @Eff;
EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';
INSERT @r SELECT 'D: SCD1 change: rows inserted/updated', '0/2',
    CONCAT(RowsInserted, '/', RowsUpdated) FROM etl.BatchStep WHERE BatchId = @b AND StepName = 'load_dim_product';
INSERT @r SELECT 'D: versions with new color', '2',
    COUNT(*) FROM dw.DimProduct WHERE ProductBK = 870 AND Color = N'Purple';

ROLLBACK TRANSACTION;

SELECT [Assertion], [Expected], [Actual], CASE WHEN [Expected] = [Actual] THEN 'PASS' ELSE 'FAIL' END AS [Result]
FROM @r ORDER BY [Seq];

IF EXISTS (SELECT 1 FROM @r WHERE [Expected] <> [Actual] OR [Actual] IS NULL)
    THROW 50100, N'SCD2 simulation: one or more assertions failed.', 1;
