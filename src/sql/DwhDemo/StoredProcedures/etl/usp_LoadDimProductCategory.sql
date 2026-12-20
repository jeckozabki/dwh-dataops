-- Step 3: upsert dw.DimProductCategory from staging (SCD Type 1). Idempotent.
CREATE PROCEDURE [etl].[usp_LoadDimProductCategory]
    @BatchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @Updated INT = 0;

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'load_dim_product_category', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE d
        SET d.[ProductCategoryName] = s.[Name],
            d.[SourceModifiedDate]  = s.[ModifiedDate],
            d.[UpdatedBatchId]      = @BatchId,
            d.[UpdatedAtUtc]        = SYSUTCDATETIME()
        FROM [dw].[DimProductCategory] AS d
        INNER JOIN [stg].[ProductCategory] AS s
            ON s.[ProductCategoryID] = d.[ProductCategoryBK]
        -- Null-safe change detection; sqlfluff cannot resolve correlated references inside EXCEPT.
        WHERE EXISTS (SELECT s.[Name] EXCEPT SELECT d.[ProductCategoryName]); -- noqa: RF01
        SET @Updated = @@ROWCOUNT;

        INSERT INTO [dw].[DimProductCategory] ([ProductCategoryBK], [ProductCategoryName], [SourceModifiedDate], [InsertedBatchId])
        SELECT s.[ProductCategoryID], s.[Name], s.[ModifiedDate], @BatchId
        FROM [stg].[ProductCategory] AS s
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimProductCategory] AS d WHERE d.[ProductCategoryBK] = s.[ProductCategoryID]);
        SET @Inserted = @@ROWCOUNT;

        COMMIT TRANSACTION;

        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Succeeded',
             @RowsInserted = @Inserted, @RowsUpdated = @Updated;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @ErrNo INT = ERROR_NUMBER(), @ErrMsg NVARCHAR (4000) = ERROR_MESSAGE();
        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Failed', @ErrorNumber = @ErrNo, @ErrorMessage = @ErrMsg;
        THROW;
    END CATCH;
END;
