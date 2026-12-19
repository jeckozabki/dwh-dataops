-- Run the data-quality checks for a batch, store them in dq.CheckResult and return them.
-- @ErrorCount returns the number of failed checks with Severity = 'Error'; the runner fails
-- the batch when it is > 0. The step itself only fails if a check cannot be executed.
CREATE PROCEDURE [dq].[usp_RunChecks]
    @BatchId    INT,
    @ErrorCount INT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @From DATE, @To DATE, @FromKey INT, @ToKey INT;

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'run_dq_checks', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        SELECT @From = [WindowFrom], @To = [WindowTo] FROM [etl].[Batch] WHERE [BatchId] = @BatchId;
        SET @FromKey = CAST(CONVERT(CHAR (8), @From, 112) AS INT);
        SET @ToKey   = CAST(CONVERT(CHAR (8), @To, 112) AS INT);

        DECLARE @r TABLE
        (
            [CheckName]      VARCHAR (100)   NOT NULL,
            [Severity]       VARCHAR (10)    NOT NULL,
            [FailedRowCount] INT             NOT NULL,
            [ExpectedValue]  DECIMAL (38, 6) NULL,
            [ActualValue]    DECIMAL (38, 6) NULL,
            [Details]        NVARCHAR (4000) NULL
        );

        -- Duplicate business keys -----------------------------------------------------------
        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'duplicate_bk_dim_product_category', 'Error', COUNT(*), N'ProductCategoryBK values with more than one row'
        FROM (SELECT [ProductCategoryBK] FROM [dw].[DimProductCategory] GROUP BY [ProductCategoryBK] HAVING COUNT(*) > 1) AS x;

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'duplicate_bk_dim_product_current', 'Error', COUNT(*), N'ProductBK values with more than one current version'
        FROM (SELECT [ProductBK] FROM [dw].[DimProduct] WHERE [IsCurrent] = 1 GROUP BY [ProductBK] HAVING COUNT(*) > 1) AS x;

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'overlapping_scd2_versions', 'Error', COUNT(*),
               N'DimProduct versions whose validity overlaps another version of the same product'
        FROM [dw].[DimProduct] AS a
        WHERE EXISTS (SELECT 1 FROM [dw].[DimProduct] AS b
                      WHERE b.[ProductBK] = a.[ProductBK] AND b.[ProductKey] <> a.[ProductKey]
                        AND b.[ValidFrom] <= a.[ValidTo] AND a.[ValidFrom] <= b.[ValidTo]);

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'duplicate_bk_fact_internet_sales', 'Error', COUNT(*), N'(SalesOrderID, SalesOrderDetailID) with more than one fact row'
        FROM (SELECT [SalesOrderID], [SalesOrderDetailID] FROM [dw].[FactInternetSales]
              GROUP BY [SalesOrderID], [SalesOrderDetailID] HAVING COUNT(*) > 1) AS x;

        -- Null / unresolved keys --------------------------------------------------------------
        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'null_bk_dimensions', 'Error',
               (SELECT COUNT(*) FROM [dw].[DimProduct] WHERE [ProductBK] IS NULL)
             + (SELECT COUNT(*) FROM [dw].[DimProductCategory] WHERE [ProductCategoryBK] IS NULL),
               N'Dimension rows without a business key';

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'unresolved_keys_fact_window', 'Error', COUNT(*),
               N'Fact rows in the window with NULL or unknown (-1) product, order date or due date key'
        FROM [dw].[FactInternetSales]
        WHERE [OrderDateKey] BETWEEN @FromKey AND @ToKey
          AND (   [ProductKey] IS NULL OR [ProductKey] = -1
               OR [OrderDateKey] IS NULL OR [OrderDateKey] = -1
               OR [DueDateKey] IS NULL OR [DueDateKey] = -1);

        -- Referential integrity (defence in depth: also catches disabled/untrusted FKs) --------
        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'orphan_fact_product', 'Error', COUNT(*), N'Fact rows whose ProductKey is not in DimProduct'
        FROM [dw].[FactInternetSales] AS f
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimProduct] AS d WHERE d.[ProductKey] = f.[ProductKey]);

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'orphan_fact_date', 'Error', COUNT(*), N'Fact rows whose order, due or ship date key is not in DimDate'
        FROM [dw].[FactInternetSales] AS f
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimDate] AS d WHERE d.[DateKey] = f.[OrderDateKey])
           OR NOT EXISTS (SELECT 1 FROM [dw].[DimDate] AS d WHERE d.[DateKey] = f.[DueDateKey])
           OR NOT EXISTS (SELECT 1 FROM [dw].[DimDate] AS d WHERE d.[DateKey] = f.[ShipDateKey]);

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [Details])
        SELECT 'orphan_product_category', 'Error', COUNT(*), N'DimProduct rows whose ProductCategoryKey is not in DimProductCategory'
        FROM [dw].[DimProduct] AS p
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimProductCategory] AS c WHERE c.[ProductCategoryKey] = p.[ProductCategoryKey]);

        -- Sales reconciliation: fact window vs source ------------------------------------------
        DECLARE @SrcLines BIGINT, @SrcAmount DECIMAL (38, 6), @FactLines BIGINT, @FactAmount DECIMAL (38, 6);

        SELECT @SrcLines = [OrderLineCount], @SrcAmount = [SalesAmount]
        FROM [dq].[fnSourceInternetSales](@From, @To);

        SELECT @FactLines = COUNT_BIG(*), @FactAmount = COALESCE(SUM([SalesAmount]), 0)
        FROM [dw].[FactInternetSales]
        WHERE [OrderDateKey] BETWEEN @FromKey AND @ToKey;

        INSERT INTO @r ([CheckName], [Severity], [FailedRowCount], [ExpectedValue], [ActualValue], [Details])
        VALUES ('reconcile_row_count', 'Error', CASE WHEN @SrcLines = @FactLines THEN 0 ELSE 1 END,
                @SrcLines, @FactLines, N'Order lines: source vs fact for the batch window'),
               ('reconcile_sales_amount', 'Error', CASE WHEN @SrcAmount = @FactAmount THEN 0 ELSE 1 END,
                @SrcAmount, @FactAmount, N'Sum of LineTotal: source vs fact SalesAmount for the batch window');

        -- Persist ------------------------------------------------------------------------------
        INSERT INTO [dq].[CheckResult]
            ([BatchId], [CheckName], [Severity], [Passed], [ExpectedValue], [ActualValue], [FailedRowCount], [Details])
        SELECT @BatchId, [CheckName], [Severity], CASE WHEN [FailedRowCount] = 0 THEN 1 ELSE 0 END,
               [ExpectedValue], [ActualValue], [FailedRowCount], [Details]
        FROM @r;
        SET @Inserted = @@ROWCOUNT;

        SELECT @ErrorCount = COUNT(*) FROM @r WHERE [Severity] = 'Error' AND [FailedRowCount] > 0;

        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Succeeded', @RowsInserted = @Inserted;

        SELECT [CheckName], [Severity], CAST(CASE WHEN [FailedRowCount] = 0 THEN 1 ELSE 0 END AS BIT) AS [Passed],
               [FailedRowCount], [ExpectedValue], [ActualValue], [Details]
        FROM @r
        ORDER BY [CheckName];
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @ErrNo INT = ERROR_NUMBER(), @ErrMsg NVARCHAR (4000) = ERROR_MESSAGE();
        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Failed', @ErrorNumber = @ErrNo, @ErrorMessage = @ErrMsg;
        THROW;
    END CATCH;
END;
