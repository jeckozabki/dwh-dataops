-- Step 2: make sure dw.DimDate covers the batch window and every order/due/ship date in staging.
-- Insert-only and idempotent: existing dates are never changed.
CREATE PROCEDURE [etl].[usp_LoadDimDate]
    @BatchId INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @StepId INT, @Inserted INT = 0, @From DATE, @To DATE;

    EXEC [etl].[usp_StepStart] @BatchId = @BatchId, @StepName = 'load_dim_date', @BatchStepId = @StepId OUTPUT;

    BEGIN TRY
        SELECT @From = [WindowFrom], @To = [WindowTo] FROM [etl].[Batch] WHERE [BatchId] = @BatchId;

        SELECT @From = CASE WHEN MIN(x.[d]) < @From THEN MIN(x.[d]) ELSE @From END,
               @To   = CASE WHEN MAX(x.[d]) > @To   THEN MAX(x.[d]) ELSE @To   END
        FROM (
            SELECT CAST([OrderDate] AS DATE) FROM [stg].[InternetSales]
            UNION ALL SELECT CAST([DueDate] AS DATE) FROM [stg].[InternetSales]
            UNION ALL SELECT CAST([ShipDate] AS DATE) FROM [stg].[InternetSales] WHERE [ShipDate] IS NOT NULL
        ) AS x ([d]);

        BEGIN TRANSACTION;

        WITH [n] AS (
            -- 0 .. 99,999 days (~273 years) from a cross join of digits: no loops, no number table.
            SELECT TOP (DATEDIFF(DAY, @From, @To) + 1)
                   CAST(ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS INT) AS [i]
            FROM (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS a ([v])
            CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS b ([v])
            CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS c ([v])
            CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS d ([v])
            CROSS JOIN (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS e ([v])
        ),

        [dates] AS (
            SELECT DATEADD(DAY, [i], @From) AS [d] FROM [n]
        ),

        [cal] AS (
            -- 1900-01-01 was a Monday, so this is ISO day of week regardless of SET DATEFIRST.
            SELECT [d], (DATEDIFF(DAY, '19000101', [d]) % 7) + 1 AS [dow]
            FROM [dates]
        )

        INSERT INTO [dw].[DimDate]
            ([DateKey], [Date], [Year], [Quarter], [Month], [MonthName], [DayOfMonth], [DayOfWeek], [DayName], [IsWeekend])
        SELECT CAST(CONVERT(CHAR (8), c.[d], 112) AS INT),
               c.[d],
               DATEPART(YEAR, c.[d]),
               DATEPART(QUARTER, c.[d]),
               DATEPART(MONTH, c.[d]),
               CHOOSE(DATEPART(MONTH, c.[d]), 'January', 'February', 'March', 'April', 'May', 'June',
                      'July', 'August', 'September', 'October', 'November', 'December'),
               DATEPART(DAY, c.[d]),
               c.[dow],
               CHOOSE(c.[dow], 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'),
               CASE WHEN c.[dow] IN (6, 7) THEN 1 ELSE 0 END
        FROM [cal] AS c
        WHERE NOT EXISTS (SELECT 1 FROM [dw].[DimDate] AS dd WHERE dd.[Date] = c.[d]);
        SET @Inserted = @@ROWCOUNT;

        COMMIT TRANSACTION;

        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Succeeded', @RowsInserted = @Inserted;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DECLARE @ErrNo INT = ERROR_NUMBER(), @ErrMsg NVARCHAR (4000) = ERROR_MESSAGE();
        EXEC [etl].[usp_StepEnd] @BatchStepId = @StepId, @Status = 'Failed', @ErrorNumber = @ErrNo, @ErrorMessage = @ErrMsg;
        THROW;
    END CATCH;
END;
