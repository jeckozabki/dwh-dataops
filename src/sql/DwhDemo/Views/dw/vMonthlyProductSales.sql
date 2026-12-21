-- Monthly internet sales per product category and subcategory, for the reporting team.
CREATE VIEW [dw].[vMonthlyProductSales]
AS
SELECT
    od.[Year]                  AS [OrderYear],
    od.[Month]                 AS [OrderMonth],
    c.[ProductCategoryName],
    p.[ProductSubcategoryName],
    COUNT_BIG(*)               AS [OrderLines],
    SUM(f.[OrderQuantity])     AS [OrderQuantity],
    SUM(f.[SalesAmount])       AS [SalesAmount]
FROM [dw].[FactInternetSales] AS f
INNER JOIN [dw].[DimDate] AS od ON od.[DateKey] = f.[OrderDateKey]
INNER JOIN [dw].[DimProduct] AS p ON p.[ProductKey] = f.[ProductKey]
INNER JOIN [dw].[DimProductCategory] AS c ON c.[ProductCategoryKey] = p.[ProductCategoryKey]
GROUP BY od.[Year], od.[Month], c.[ProductCategoryName], p.[ProductSubcategoryName];
