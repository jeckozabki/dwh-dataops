-- Consumer-facing internet sales view: fact joined to its dimensions.
CREATE VIEW [dw].[vInternetSales]
AS
SELECT
    f.[SalesOrderNumber],
    f.[SalesOrderLineNumber],
    od.[Date]                  AS [OrderDate],
    od.[Year]                  AS [OrderYear],
    od.[Month]                 AS [OrderMonth],
    p.[ProductBK],
    p.[ClassName]              AS [ProductClass],
    p.[ProductNumber],
    p.[ProductName],
    p.[ProductLineName],
    p.[StyleName]              AS [ProductStyle],
    p.[Size]                   AS [ProductSize],
    p.[Weight]                 AS [ProductWeight],
    p.[WeightUnitMeasureCode],
    p.[ProductSubcategoryName],
    c.[ProductCategoryName],
    f.[CustomerBK],
    f.[OrderQuantity],
    f.[UnitPrice],
    f.[SalesAmount]
FROM [dw].[FactInternetSales] AS f
INNER JOIN [dw].[DimDate] AS od ON od.[DateKey] = f.[OrderDateKey]
INNER JOIN [dw].[DimProduct] AS p ON p.[ProductKey] = f.[ProductKey]
INNER JOIN [dw].[DimProductCategory] AS c ON c.[ProductCategoryKey] = p.[ProductCategoryKey];
