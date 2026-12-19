/*
Step-failure test. A staged order line is made invalid (OrderQty = 0, violating
CK_FactInternetSales_OrderQuantity) so the fact load fails mid-batch. Expected:
  * the failed step is logged with Status = Failed and the error number,
  * the batch ends Failed,
  * the fact load's delete is rolled back: the window's facts are exactly as before.
Not wrapped in a transaction (the step's own rollback is what is tested), so it leaves one
Failed batch in etl.Batch history. Any FAIL raises error 50101.
*/
SET NOCOUNT ON;
USE [DwhDemo];

DECLARE @r TABLE ([Seq] INT IDENTITY, [Assertion] VARCHAR (80), [Expected] VARCHAR (60), [Actual] VARCHAR (60));
DECLARE @b INT, @Msg NVARCHAR (4000), @Err INT,
        @LinesBefore INT, @SalesBefore DECIMAL (38, 6), @CkBefore INT,
        @LinesAfter INT, @SalesAfter DECIMAL (38, 6), @CkAfter INT;

SELECT @LinesBefore = COUNT(*), @SalesBefore = SUM(SalesAmount),
       @CkBefore = CHECKSUM_AGG(CHECKSUM(SalesOrderID, SalesOrderDetailID, ProductKey, SalesAmount, BatchId))
FROM dw.FactInternetSales WHERE OrderDateKey BETWEEN 20140601 AND 20140630;

EXEC etl.usp_StartBatch @WindowFrom = '2014-06-01', @WindowTo = '2014-06-30', @RunnerVersion = 'failure-test', @BatchId = @b OUTPUT;
BEGIN TRY
    EXEC etl.usp_StageSource @BatchId = @b;
    EXEC etl.usp_LoadDimDate @BatchId = @b;
    EXEC etl.usp_LoadDimProductCategory @BatchId = @b;
    EXEC etl.usp_LoadDimProduct @BatchId = @b;
    UPDATE TOP (1) stg.InternetSales SET OrderQty = 0;      -- inject the failure
    EXEC etl.usp_LoadFactInternetSales @BatchId = @b;
    EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Succeeded';
END TRY
BEGIN CATCH
    SELECT @Err = ERROR_NUMBER(), @Msg = ERROR_MESSAGE();
    EXEC etl.usp_EndBatch @BatchId = @b, @Status = 'Failed', @ErrorMessage = @Msg;
END CATCH;

SELECT @LinesAfter = COUNT(*), @SalesAfter = SUM(SalesAmount),
       @CkAfter = CHECKSUM_AGG(CHECKSUM(SalesOrderID, SalesOrderDetailID, ProductKey, SalesAmount, BatchId))
FROM dw.FactInternetSales WHERE OrderDateKey BETWEEN 20140601 AND 20140630;

INSERT @r SELECT 'error raised to caller', '547', CAST(@Err AS VARCHAR (60));
INSERT @r SELECT 'batch status', 'Failed', Status FROM etl.Batch WHERE BatchId = @b;
INSERT @r SELECT 'batch error message recorded', 'yes', CASE WHEN ErrorMessage LIKE '%CK_FactInternetSales_OrderQuantity%' THEN 'yes' ELSE 'no' END
    FROM etl.Batch WHERE BatchId = @b;
INSERT @r SELECT 'failed step logged', 'load_fact_internet_sales/Failed/547',
    CONCAT(StepName, '/', Status, '/', ErrorNumber) FROM etl.BatchStep WHERE BatchId = @b AND Status = 'Failed';
INSERT @r SELECT 'earlier steps succeeded', '4', COUNT(*) FROM etl.BatchStep WHERE BatchId = @b AND Status = 'Succeeded';
INSERT @r SELECT 'no step left Running', '0', COUNT(*) FROM etl.BatchStep WHERE BatchId = @b AND Status = 'Running';
INSERT @r VALUES ('window fact lines unchanged', CAST(@LinesBefore AS VARCHAR (60)), CAST(@LinesAfter AS VARCHAR (60)));
INSERT @r VALUES ('window sales unchanged', CAST(@SalesBefore AS VARCHAR (60)), CAST(@SalesAfter AS VARCHAR (60)));
INSERT @r VALUES ('window fact checksum unchanged', CAST(@CkBefore AS VARCHAR (60)), CAST(@CkAfter AS VARCHAR (60)));
INSERT @r SELECT 'no batch left Running', '0', COUNT(*) FROM etl.Batch WHERE Status = 'Running';

SELECT [Assertion], [Expected], [Actual], CASE WHEN [Expected] = [Actual] THEN 'PASS' ELSE 'FAIL' END AS [Result]
FROM @r ORDER BY [Seq];

IF EXISTS (SELECT 1 FROM @r WHERE [Expected] <> [Actual] OR [Actual] IS NULL)
    THROW 50101, N'Failure-recovery test: one or more assertions failed.', 1;
