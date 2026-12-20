-- Staging copy of the Production.Product columns used by the warehouse (full reload every batch).
CREATE TABLE [stg].[Product]
(
    [ProductID]            INT           NOT NULL,
    [Name]                 NVARCHAR (50) NOT NULL,
    [ProductNumber]        NVARCHAR (25) NOT NULL,
    [Color]                NVARCHAR (15) NULL,
    [StandardCost]         MONEY         NOT NULL,
    [ListPrice]            MONEY         NOT NULL,
    [ProductLine]          NCHAR (2)     NULL,
    [Class]                NCHAR (2)     NULL,
    [Style]                NCHAR (2)     NULL,
    [Size]                 NVARCHAR (5)  NULL,
    [Weight]               DECIMAL (8, 2) NULL,
    [WeightUnitMeasureCode] NCHAR (3)    NULL,
    [ProductSubcategoryID] INT           NULL,
    [SellStartDate]        DATETIME      NOT NULL,
    [SellEndDate]          DATETIME      NULL,
    [DiscontinuedDate]     DATETIME      NULL,
    [ModifiedDate]         DATETIME      NOT NULL,
    [BatchId]              INT           NOT NULL,
    CONSTRAINT [PK_stg_Product] PRIMARY KEY CLUSTERED ([ProductID] ASC)
);
