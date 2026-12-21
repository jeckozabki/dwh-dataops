-- Step 4: load dw.DimProduct from staging.
--   SCD Type 2 attributes: StandardCost, ListPrice, ProductSubcategoryBK, ProductCategoryKey.
--     A change closes the current version (ValidTo = @EffectiveDate - 1, IsCurrent = 0) and opens a
--     new version from @EffectiveDate. If the current version already starts on/after
--     @EffectiveDate (second change on the same day), it is corrected in place instead.
--   SCD Type 1 attributes: everything else (including Size, Weight, WeightUnitMeasureCode,
--     and ProductLineName, the label of ProductLine);
--     overwritten on every version of the product
--     (ProductSubcategoryName on every version referencing that subcategory).
--   New products get an initial version valid from 1900-01-01, so all historical orders resolve.
-- Idempotent: a rerun with unchanged staging changes nothing.
CREATE PROCEDURE [etl].[usp_LoadDimProduct]
    @BatchId       INT,
    @EffectiveDate DATE = NULL   -- defaults to today (UTC)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @Updated INT = 0,
            @Now DATETIME2 (3) = SYSUTCDATETIME();
    SET @EffectiveDate = COALESCE(@EffectiveDate, CAST(SYSUTCDATETIME() AS DATE));

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'load_dim_product', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        CREATE TABLE #src
        (
            [ProductBK]              INT           NOT NULL PRIMARY KEY,
            [ProductNumber]          NVARCHAR (25) NOT NULL,
            [ProductName]            NVARCHAR (50) NOT NULL,
            [Color]                  NVARCHAR (15) NULL,
            [StandardCost]           MONEY         NOT NULL,
            [ListPrice]              MONEY         NOT NULL,
            [ProductLine]            NCHAR (2)     NULL,
            [ProductLineName]        NVARCHAR (10) NULL,
            [Class]                  NCHAR (2)     NULL,
            [Style]                  NCHAR (2)     NULL,
            [StyleName]              NVARCHAR (10) NULL,
            [Size]                   NVARCHAR (5)  NULL,
            [Weight]                 DECIMAL (8, 2) NULL,
            [WeightUnitMeasureCode]  NCHAR (3)     NULL,
            [ProductSubcategoryBK]   INT           NULL,
            [ProductSubcategoryName] NVARCHAR (50) NULL,
            [ProductCategoryKey]     INT           NOT NULL,
            [SellStartDate]          DATE          NOT NULL,
            [SellEndDate]            DATE          NULL,
            [DiscontinuedDate]       DATE          NULL,
            [SourceModifiedDate]     DATETIME      NOT NULL
        );

        INSERT INTO #src
        SELECT p.[ProductID], p.[ProductNumber], p.[Name] AS [ProductName], p.[Color], p.[StandardCost], p.[ListPrice],
               p.[ProductLine],
               CASE p.[ProductLine]
                   WHEN N'R' THEN N'Road' WHEN N'M' THEN N'Mountain'
                   WHEN N'T' THEN N'Touring' WHEN N'S' THEN N'Standard'
               END,
               p.[Class], p.[Style],
               CASE p.[Style] WHEN N'W' THEN N'Women''s' WHEN N'M' THEN N'Men''s' WHEN N'U' THEN N'Unisex' END,
               p.[Size], p.[Weight], p.[WeightUnitMeasureCode],
               p.[ProductSubcategoryID], sc.[Name] AS [ProductSubcategoryName],
               COALESCE(c.[ProductCategoryKey], -1),
               CAST(p.[SellStartDate] AS DATE), CAST(p.[SellEndDate] AS DATE), CAST(p.[DiscontinuedDate] AS DATE),
               p.[ModifiedDate]
        FROM [stg].[Product] AS p
        LEFT JOIN [stg].[ProductSubcategory] AS sc
            ON sc.[ProductSubcategoryID] = p.[ProductSubcategoryID]
        LEFT JOIN [dw].[DimProductCategory] AS c
            ON c.[ProductCategoryBK] = sc.[ProductCategoryID];

        BEGIN TRANSACTION;

        -- 1. SCD1: overwrite non-historised attributes on every version of a product.
        UPDATE d
        SET d.[ProductNumber]          = s.[ProductNumber],
            d.[ProductName]            = s.[ProductName],
            d.[Color]                  = s.[Color],
            d.[ProductLine]            = s.[ProductLine],
            d.[ProductLineName]        = s.[ProductLineName],
            d.[Class]                  = s.[Class],
            d.[Style]                  = s.[Style],
            d.[StyleName]              = s.[StyleName],
            d.[Size]                   = s.[Size],
            d.[Weight]                 = s.[Weight],
            d.[WeightUnitMeasureCode]  = s.[WeightUnitMeasureCode],
            d.[SellStartDate]          = s.[SellStartDate],
            d.[SellEndDate]            = s.[SellEndDate],
            d.[DiscontinuedDate]       = s.[DiscontinuedDate],
            d.[SourceModifiedDate]     = s.[SourceModifiedDate],
            d.[UpdatedBatchId]         = @BatchId,
            d.[UpdatedAtUtc]           = @Now
        FROM [dw].[DimProduct] AS d
        INNER JOIN #src AS s
            ON s.[ProductBK] = d.[ProductBK]
        -- Null-safe change detection; sqlfluff cannot resolve correlated references inside EXCEPT.
        -- noqa: disable=RF01
        WHERE EXISTS (
            SELECT s.[ProductNumber], s.[ProductName], s.[Color], s.[ProductLine], s.[Class], s.[Style],
                   s.[ProductLineName], s.[StyleName],
                   s.[Size], s.[Weight], s.[WeightUnitMeasureCode],
                   s.[SellStartDate], s.[SellEndDate], s.[DiscontinuedDate]
            EXCEPT
            SELECT d.[ProductNumber], d.[ProductName], d.[Color], d.[ProductLine], d.[Class], d.[Style],
                   d.[ProductLineName], d.[StyleName],
                   d.[Size], d.[Weight], d.[WeightUnitMeasureCode],
                   d.[SellStartDate], d.[SellEndDate], d.[DiscontinuedDate]
        );
        -- noqa: enable=RF01
        SET @Updated += @@ROWCOUNT;

        -- 1b. SCD1 at subcategory level: a renamed subcategory is renamed on every version that references it.
        UPDATE d
        SET d.[ProductSubcategoryName] = sc.[Name],
            d.[UpdatedBatchId]         = @BatchId,
            d.[UpdatedAtUtc]           = @Now
        FROM [dw].[DimProduct] AS d
        INNER JOIN [stg].[ProductSubcategory] AS sc
            ON sc.[ProductSubcategoryID] = d.[ProductSubcategoryBK]
        -- Correlated null-safe comparison (see the RF01 note above).
        WHERE EXISTS (SELECT sc.[Name] EXCEPT SELECT d.[ProductSubcategoryName]); -- noqa: RF01
        SET @Updated += @@ROWCOUNT;

        -- 2. SCD2: find current versions whose historised attributes changed.
        CREATE TABLE #changed
        (
            [ProductKey] INT  NOT NULL PRIMARY KEY,
            [ProductBK]  INT  NOT NULL,
            [InPlace]    BIT  NOT NULL
        );

        INSERT INTO #changed ([ProductKey], [ProductBK], [InPlace])
        SELECT d.[ProductKey], d.[ProductBK], CASE WHEN d.[ValidFrom] >= @EffectiveDate THEN 1 ELSE 0 END
        FROM [dw].[DimProduct] AS d
        INNER JOIN #src AS s
            ON s.[ProductBK] = d.[ProductBK]
        WHERE d.[IsCurrent] = 1
          AND EXISTS (
            SELECT s.[StandardCost], s.[ListPrice], s.[ProductSubcategoryBK], s.[ProductCategoryKey]
            EXCEPT
            SELECT d.[StandardCost], d.[ListPrice], d.[ProductSubcategoryBK], d.[ProductCategoryKey]
          );

        -- 2a. Same-day correction: update the current version in place.
        UPDATE d
        SET d.[StandardCost]         = s.[StandardCost],
            d.[ListPrice]            = s.[ListPrice],
            d.[ProductSubcategoryBK] = s.[ProductSubcategoryBK],
            d.[ProductCategoryKey]   = s.[ProductCategoryKey],
            d.[UpdatedBatchId]       = @BatchId,
            d.[UpdatedAtUtc]         = @Now
        FROM [dw].[DimProduct] AS d
        INNER JOIN #changed AS ch ON ch.[ProductKey] = d.[ProductKey] AND ch.[InPlace] = 1
        INNER JOIN #src AS s ON s.[ProductBK] = d.[ProductBK];
        SET @Updated += @@ROWCOUNT;

        -- 2b. Close the current version ...
        UPDATE d
        SET d.[ValidTo]        = DATEADD(DAY, -1, @EffectiveDate),
            d.[IsCurrent]      = 0,
            d.[UpdatedBatchId] = @BatchId,
            d.[UpdatedAtUtc]   = @Now
        FROM [dw].[DimProduct] AS d
        INNER JOIN #changed AS ch ON ch.[ProductKey] = d.[ProductKey] AND ch.[InPlace] = 0;
        SET @Updated += @@ROWCOUNT;

        -- ... and open the new one.
        INSERT INTO [dw].[DimProduct]
            ([ProductBK], [ProductNumber], [ProductName], [Color], [StandardCost], [ListPrice], [ProductLine],
             [ProductLineName], [Class], [Style], [StyleName], [Size], [Weight], [WeightUnitMeasureCode],
             [ProductSubcategoryBK], [ProductSubcategoryName], [ProductCategoryKey],
             [SellStartDate], [SellEndDate], [DiscontinuedDate], [ValidFrom], [ValidTo], [IsCurrent],
             [SourceModifiedDate], [InsertedBatchId], [InsertedAtUtc])
        SELECT s.[ProductBK], s.[ProductNumber], s.[ProductName], s.[Color], s.[StandardCost], s.[ListPrice], s.[ProductLine],
               s.[ProductLineName], s.[Class], s.[Style], s.[StyleName], s.[Size], s.[Weight], s.[WeightUnitMeasureCode],
               s.[ProductSubcategoryBK], s.[ProductSubcategoryName], s.[ProductCategoryKey],
               s.[SellStartDate], s.[SellEndDate], s.[DiscontinuedDate], @EffectiveDate, '9999-12-31', 1,
               s.[SourceModifiedDate], @BatchId, @Now
        FROM #src AS s
        INNER JOIN #changed AS ch ON ch.[ProductBK] = s.[ProductBK] AND ch.[InPlace] = 0;
        SET @Inserted += @@ROWCOUNT;

        -- 3. New products: initial version covering all history.
        INSERT INTO [dw].[DimProduct]
            ([ProductBK], [ProductNumber], [ProductName], [Color], [StandardCost], [ListPrice], [ProductLine],
             [ProductLineName], [Class], [Style], [StyleName], [Size], [Weight], [WeightUnitMeasureCode],
             [ProductSubcategoryBK], [ProductSubcategoryName], [ProductCategoryKey],
             [SellStartDate], [SellEndDate], [DiscontinuedDate], [ValidFrom], [ValidTo], [IsCurrent],
             [SourceModifiedDate], [InsertedBatchId], [InsertedAtUtc])
        SELECT s.[ProductBK], s.[ProductNumber], s.[ProductName], s.[Color], s.[StandardCost], s.[ListPrice], s.[ProductLine],
               CASE s.[ProductLine] WHEN N'R' THEN N'Road' WHEN N'M' THEN N'Mountain' WHEN N'S' THEN N'Standard' END,
               s.[Class], s.[Style], s.[StyleName], s.[Size], s.[Weight], s.[WeightUnitMeasureCode],
               s.[ProductSubcategoryBK], s.[ProductSubcategoryName], s.[ProductCategoryKey],
               s.[SellStartDate], s.[SellEndDate], s.[DiscontinuedDate], '1900-01-01', '9999-12-31', 1,
               s.[SourceModifiedDate], @BatchId, @Now
        FROM #src AS s
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimProduct] AS d WHERE d.[ProductBK] = s.[ProductBK]);
        SET @Inserted += @@ROWCOUNT;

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
