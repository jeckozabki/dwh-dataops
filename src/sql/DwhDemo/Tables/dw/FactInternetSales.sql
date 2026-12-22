-- Internet sales fact, one row per order line.
-- Business key: (SalesOrderID, SalesOrderDetailID). Clustered by order date for window reloads.
CREATE TABLE [dw].[FactInternetSales]
(
    [SalesOrderID]         INT             NOT NULL,
    [SalesOrderDetailID]   INT             NOT NULL,
    [SalesOrderNumber]     NVARCHAR (25)   NOT NULL,
    [SalesOrderLineNumber] SMALLINT        NOT NULL,
    [ProductKey]           INT             NOT NULL,
    [OrderDateKey]         INT             NOT NULL,
    [DueDateKey]           INT             NOT NULL,
    [ShipDateKey]          INT             NOT NULL,
    [CustomerBK]           INT             NOT NULL,
    [OrderStatus]          TINYINT         NOT NULL,
    [OrderQuantity]        SMALLINT        NOT NULL,
    [UnitPrice]            MONEY           NOT NULL,
    [UnitPriceDiscountPct] MONEY           NOT NULL,
    [SalesAmount]          DECIMAL (19, 6) NOT NULL,
    [BatchId]              INT             NOT NULL,
    [LoadedAtUtc]          DATETIME2 (3)   NOT NULL CONSTRAINT [DF_FactInternetSales_LoadedAtUtc] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_FactInternetSales] PRIMARY KEY NONCLUSTERED ([SalesOrderID] ASC, [SalesOrderDetailID] ASC),
    CONSTRAINT [FK_FactInternetSales_DimProduct] FOREIGN KEY ([ProductKey]) REFERENCES [dw].[DimProduct] ([ProductKey]),
    CONSTRAINT [FK_FactInternetSales_OrderDate] FOREIGN KEY ([OrderDateKey]) REFERENCES [dw].[DimDate] ([DateKey]),
    CONSTRAINT [FK_FactInternetSales_DueDate] FOREIGN KEY ([DueDateKey]) REFERENCES [dw].[DimDate] ([DateKey]),
    CONSTRAINT [FK_FactInternetSales_ShipDate] FOREIGN KEY ([ShipDateKey]) REFERENCES [dw].[DimDate] ([DateKey]),
    CONSTRAINT [FK_FactInternetSales_Batch] FOREIGN KEY ([BatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    CONSTRAINT [CK_FactInternetSales_OrderQuantity] CHECK ([OrderQuantity] > (0))
);
GO

CREATE CLUSTERED INDEX [IX_FactInternetSales_OrderDateKey]
    ON [dw].[FactInternetSales] ([OrderDateKey] ASC);
GO

CREATE NONCLUSTERED INDEX [IX_FactInternetSales_ProductKey]
    ON [dw].[FactInternetSales] ([ProductKey] ASC);
GO

-- Hotfix 0.4.1: reports by customer scanned the whole table.
CREATE NONCLUSTERED INDEX [IX_FactInternetSales_CustomerBK]
    ON [dw].[FactInternetSales] ([CustomerBK] ASC);
GO
