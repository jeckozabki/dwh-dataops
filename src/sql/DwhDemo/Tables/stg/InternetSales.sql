-- Staging copy of internet order lines (OnlineOrderFlag = 1) for the batch's order-date window.
CREATE TABLE [stg].[InternetSales]
(
    [SalesOrderID]       INT              NOT NULL,
    [SalesOrderDetailID] INT              NOT NULL,
    [SalesOrderNumber]   NVARCHAR (25)    NOT NULL,
    [OrderDate]          DATETIME         NOT NULL,
    [DueDate]            DATETIME         NOT NULL,
    [ShipDate]           DATETIME         NULL,
    [Status]             TINYINT          NOT NULL,
    [CustomerID]         INT              NOT NULL,
    [ProductID]          INT              NOT NULL,
    [OrderQty]           SMALLINT         NOT NULL,
    [UnitPrice]          MONEY            NOT NULL,
    [UnitPriceDiscount]  MONEY            NOT NULL,
    [LineTotal]          NUMERIC (38, 6)  NOT NULL,
    [BatchId]            INT              NOT NULL,
    CONSTRAINT [PK_stg_InternetSales] PRIMARY KEY CLUSTERED ([SalesOrderID] ASC, [SalesOrderDetailID] ASC)
);
