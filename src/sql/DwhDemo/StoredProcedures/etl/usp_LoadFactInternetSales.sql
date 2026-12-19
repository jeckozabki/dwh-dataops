-- Step 5: reload dw.FactInternetSales for the batch window (delete + insert in one transaction).
-- Rerunning a window replaces its rows, so reruns never duplicate or lose facts.
-- Product versions are resolved point-in-time on the order date; misses map to -1 (caught by DQ).
CREATE PROCEDURE [etl].[usp_LoadFactInternetSales]
    @BatchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @Deleted INT = 0,
            @FromKey INT, @ToKey INT;

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'load_fact_internet_sales', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        SELECT @FromKey = CAST(CONVERT(CHAR (8), [WindowFrom], 112) AS INT),
               @ToKey   = CAST(CONVERT(CHAR (8), [WindowTo], 112) AS INT)
        FROM [etl].[Batch] WHERE [BatchId] = @BatchId;

        BEGIN TRANSACTION;

        -- Remove the window, plus any staged line that an earlier load stored under another date.
        DELETE f
        FROM [dw].[FactInternetSales] AS f
        WHERE f.[OrderDateKey] BETWEEN @FromKey AND @ToKey
           OR EXISTS (SELECT 1 FROM [stg].[InternetSales] AS s
                      WHERE s.[SalesOrderID] = f.[SalesOrderID] AND s.[SalesOrderDetailID] = f.[SalesOrderDetailID]);
        SET @Deleted = @@ROWCOUNT;

        INSERT INTO [dw].[FactInternetSales]
            ([SalesOrderID], [SalesOrderDetailID], [SalesOrderNumber], [SalesOrderLineNumber], [ProductKey],
             [OrderDateKey], [DueDateKey], [ShipDateKey], [CustomerBK], [OrderStatus], [OrderQuantity],
             [UnitPrice], [UnitPriceDiscountPct], [SalesAmount], [BatchId])
        SELECT s.[SalesOrderID], s.[SalesOrderDetailID], s.[SalesOrderNumber],
               CAST(ROW_NUMBER() OVER (PARTITION BY s.[SalesOrderID] ORDER BY s.[SalesOrderDetailID]) AS SMALLINT),
               COALESCE(p.[ProductKey], -1),
               COALESCE(od.[DateKey], -1),
               COALESCE(dd.[DateKey], -1),
               COALESCE(sd.[DateKey], -1),
               s.[CustomerID], s.[Status], s.[OrderQty], s.[UnitPrice], s.[UnitPriceDiscount],
               CAST(s.[LineTotal] AS DECIMAL (19, 6)),
               @BatchId
        FROM [stg].[InternetSales] AS s
        LEFT JOIN [dw].[DimProduct] AS p
            ON p.[ProductBK] = s.[ProductID]
           AND CAST(s.[OrderDate] AS DATE) BETWEEN p.[ValidFrom] AND p.[ValidTo]
        LEFT JOIN [dw].[DimDate] AS od ON od.[Date] = CAST(s.[OrderDate] AS DATE)
        LEFT JOIN [dw].[DimDate] AS dd ON dd.[Date] = CAST(s.[DueDate] AS DATE)
        LEFT JOIN [dw].[DimDate] AS sd ON sd.[Date] = CAST(s.[ShipDate] AS DATE);
        SET @Inserted = @@ROWCOUNT;

        COMMIT TRANSACTION;

        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Succeeded',
             @RowsInserted = @Inserted, @RowsDeleted = @Deleted;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @ErrNo INT = ERROR_NUMBER(), @ErrMsg NVARCHAR (4000) = ERROR_MESSAGE();
        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Failed', @ErrorNumber = @ErrNo, @ErrorMessage = @ErrMsg;
        THROW;
    END CATCH;
END;
