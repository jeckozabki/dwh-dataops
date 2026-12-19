/*
Post-deployment script: idempotent reference data.
Creates the unknown members (key -1) of every dimension. Runs after every publish; each
statement only inserts when the row is missing, so re-running it changes nothing.
*/
SET NOCOUNT ON;

IF NOT EXISTS (SELECT 1 FROM [dw].[DimDate] WHERE [DateKey] = -1)
    INSERT INTO [dw].[DimDate]
        ([DateKey], [Date], [Year], [Quarter], [Month], [MonthName], [DayOfMonth], [DayOfWeek], [DayName], [IsWeekend])
    VALUES (-1, '1900-01-01', 1900, 1, 1, 'Unknown', 1, 1, 'Unknown', 0);

IF NOT EXISTS (SELECT 1 FROM [dw].[DimProductCategory] WHERE [ProductCategoryKey] = -1)
BEGIN
    SET IDENTITY_INSERT [dw].[DimProductCategory] ON;
    INSERT INTO [dw].[DimProductCategory] ([ProductCategoryKey], [ProductCategoryBK], [ProductCategoryName])
    VALUES (-1, -1, N'Unknown');
    SET IDENTITY_INSERT [dw].[DimProductCategory] OFF;
END;

IF NOT EXISTS (SELECT 1 FROM [dw].[DimProduct] WHERE [ProductKey] = -1)
BEGIN
    SET IDENTITY_INSERT [dw].[DimProduct] ON;
    INSERT INTO [dw].[DimProduct]
        ([ProductKey], [ProductBK], [ProductNumber], [ProductName], [ProductCategoryKey], [ValidFrom], [ValidTo], [IsCurrent])
    VALUES (-1, -1, N'UNKNOWN', N'Unknown', -1, '1900-01-01', '9999-12-31', 1);
    SET IDENTITY_INSERT [dw].[DimProduct] OFF;
END;
