-- Step 1: reload staging from the source database.
-- Product reference data is staged in full; order lines only for the batch window.
-- DELETE (not TRUNCATE) keeps the procedure runnable by etl_executor without ALTER permission.
CREATE PROCEDURE [etl].[usp_StageSource]
    @BatchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @Deleted INT = 0,
            @From DATE, @To DATE;

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'stage_source', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        SELECT @From = [WindowFrom], @To = [WindowTo] FROM [etl].[Batch] WHERE [BatchId] = @BatchId;

        BEGIN TRANSACTION;

        DELETE FROM [stg].[InternetSales];      SET @Deleted += @@ROWCOUNT;
        DELETE FROM [stg].[Product];            SET @Deleted += @@ROWCOUNT;
        DELETE FROM [stg].[ProductSubcategory]; SET @Deleted += @@ROWCOUNT;
        DELETE FROM [stg].[ProductCategory];    SET @Deleted += @@ROWCOUNT;

        INSERT INTO [stg].[ProductCategory] ([ProductCategoryID], [Name], [ModifiedDate], [BatchId])
        SELECT c.[ProductCategoryID], c.[Name], c.[ModifiedDate], @BatchId
        FROM [$(SourceDatabase)].[Production].[ProductCategory] AS c;
        SET @Inserted += @@ROWCOUNT;

        INSERT INTO [stg].[ProductSubcategory] ([ProductSubcategoryID], [ProductCategoryID], [Name], [ModifiedDate], [BatchId])
        SELECT s.[ProductSubcategoryID], s.[ProductCategoryID], s.[Name], s.[ModifiedDate], @BatchId
        FROM [$(SourceDatabase)].[Production].[ProductSubcategory] AS s;
        SET @Inserted += @@ROWCOUNT;

        INSERT INTO [stg].[Product]
            ([ProductID], [Name], [ProductNumber], [Color], [StandardCost], [ListPrice], [ProductLine],
             [Class], [Style], [Size], [Weight], [WeightUnitMeasureCode], [ProductSubcategoryID],
             [SellStartDate], [SellEndDate], [DiscontinuedDate], [ModifiedDate], [BatchId])
        SELECT p.[ProductID], p.[Name], p.[ProductNumber], p.[Color], p.[StandardCost], p.[ListPrice], p.[ProductLine],
               p.[Class], p.[Style], p.[Size], p.[Weight], p.[WeightUnitMeasureCode], p.[ProductSubcategoryID],
               p.[SellStartDate], p.[SellEndDate], p.[DiscontinuedDate], p.[ModifiedDate], @BatchId
        FROM [$(SourceDatabase)].[Production].[Product] AS p;
        SET @Inserted += @@ROWCOUNT;

        INSERT INTO [stg].[InternetSales]
            ([SalesOrderID], [SalesOrderDetailID], [SalesOrderNumber], [OrderDate], [DueDate], [ShipDate],
             [Status], [CustomerID], [ProductID], [OrderQty], [UnitPrice], [UnitPriceDiscount], [LineTotal], [BatchId])
        SELECT h.[SalesOrderID], d.[SalesOrderDetailID], h.[SalesOrderNumber], h.[OrderDate], h.[DueDate], h.[ShipDate],
               h.[Status], h.[CustomerID], d.[ProductID], d.[OrderQty], d.[UnitPrice], d.[UnitPriceDiscount], d.[LineTotal], @BatchId
        FROM [$(SourceDatabase)].[Sales].[SalesOrderHeader] AS h
        INNER JOIN [$(SourceDatabase)].[Sales].[SalesOrderDetail] AS d
            ON d.[SalesOrderID] = h.[SalesOrderID]
        WHERE h.[OnlineOrderFlag] = 1
          AND h.[OrderDate] >= @From
          AND h.[OrderDate] <  DATEADD(DAY, 1, CAST(@To AS DATETIME));
        SET @Inserted += @@ROWCOUNT;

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
