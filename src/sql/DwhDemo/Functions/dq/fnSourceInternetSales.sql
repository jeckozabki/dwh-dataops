-- Source-side totals of internet sales (OnlineOrderFlag = 1) for an inclusive order-date window.
-- Used by the data-quality reconciliation check (fact vs source).
CREATE FUNCTION [dq].[fnSourceInternetSales]
(
    @FromDate DATE,
    @ToDate   DATE
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        COUNT_BIG(*)                         AS [OrderLineCount],
        COUNT_BIG(DISTINCT h.[SalesOrderID]) AS [OrderCount],
        COALESCE(SUM(d.[LineTotal]), 0)      AS [SalesAmount]
    FROM [$(SourceDatabase)].[Sales].[SalesOrderHeader] AS h
    INNER JOIN [$(SourceDatabase)].[Sales].[SalesOrderDetail] AS d
        ON d.[SalesOrderID] = h.[SalesOrderID]
    WHERE h.[OnlineOrderFlag] = 1
      AND h.[OrderDate] >= @FromDate
      AND h.[OrderDate] <  DATEADD(DAY, 1, CAST(@ToDate AS DATETIME))
);
