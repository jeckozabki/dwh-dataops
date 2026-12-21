-- Product dimension, one row per product version.
--   ProductBK = Production.Product.ProductID.
--   SCD Type 2: StandardCost, ListPrice, ProductSubcategoryBK, ProductCategoryKey
--               (a change closes the current version and opens a new one).
--   SCD Type 1: all other attributes (overwritten on every version of the product).
--   ProductLineName: the label of ProductLine (Road, Mountain, Touring, Standard), SCD Type 1.
--   ValidFrom/ValidTo are inclusive dates; the current version has ValidTo = 9999-12-31.
--   Key -1 is the unknown member, created by the post-deployment script.
CREATE TABLE [dw].[DimProduct]
(
    [ProductKey]             INT           IDENTITY (1, 1) NOT NULL,
    [ProductBK]              INT           NOT NULL,
    [ProductNumber]          NVARCHAR (25) NOT NULL,
    [ProductName]            NVARCHAR (50) NOT NULL,
    [Color]                  NVARCHAR (15) NULL,
    [StandardCost]           MONEY         NULL,
    [ListPrice]              MONEY         NULL,
    [ProductLine]            NCHAR (2)     NULL,
    [ProductLineName]        NVARCHAR (10) NULL,
    [Class]                  NCHAR (2)     NULL,
    [Style]                  NCHAR (2)     NULL,
    [StyleName]              NVARCHAR (6)  NULL,   -- label of Style, SCD Type 1
    [Size]                   NVARCHAR (5)  NULL,
    [Weight]                 DECIMAL (8, 2) NULL,   -- same precision as the source (max 1050.00 in AdventureWorks)
    [WeightUnitMeasureCode]  NCHAR (3)     NULL,
    [ProductSubcategoryBK]   INT           NULL,
    [ProductSubcategoryName] NVARCHAR (50) NULL,
    [ProductCategoryKey]     INT           NOT NULL,
    [SellStartDate]          DATE          NULL,
    [SellEndDate]            DATE          NULL,
    [DiscontinuedDate]       DATE          NULL,
    -- label of Class, computed
    [ClassName]              AS (CASE [Class] WHEN N'H' THEN N'High' WHEN N'M' THEN N'Medium' WHEN N'L' THEN N'Low' END),
    [ValidFrom]              DATE          NOT NULL,
    [ValidTo]                DATE          NOT NULL CONSTRAINT [DF_DimProduct_ValidTo] DEFAULT ('9999-12-31'),
    [IsCurrent]              BIT           NOT NULL CONSTRAINT [DF_DimProduct_IsCurrent] DEFAULT ((1)),
    [SourceModifiedDate]     DATETIME      NULL,
    [InsertedBatchId]        INT           NULL,
    [UpdatedBatchId]         INT           NULL,
    [InsertedAtUtc]          DATETIME2 (3) NOT NULL CONSTRAINT [DF_DimProduct_InsertedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [UpdatedAtUtc]           DATETIME2 (3) NULL,
    CONSTRAINT [PK_DimProduct] PRIMARY KEY CLUSTERED ([ProductKey] ASC),
    CONSTRAINT [FK_DimProduct_DimProductCategory] FOREIGN KEY ([ProductCategoryKey])
        REFERENCES [dw].[DimProductCategory] ([ProductCategoryKey]),
    CONSTRAINT [FK_DimProduct_InsertedBatch] FOREIGN KEY ([InsertedBatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    CONSTRAINT [FK_DimProduct_UpdatedBatch] FOREIGN KEY ([UpdatedBatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    CONSTRAINT [CK_DimProduct_ValidRange] CHECK ([ValidTo] >= [ValidFrom]),
    CONSTRAINT [CK_DimProduct_CurrentIsOpen] CHECK ([IsCurrent] = (0) OR [ValidTo] = '9999-12-31')
);
GO

-- At most one current version per product.
CREATE UNIQUE NONCLUSTERED INDEX [UX_DimProduct_BK_Current]
    ON [dw].[DimProduct] ([ProductBK] ASC)
    WHERE [IsCurrent] = (1);
GO

-- Point-in-time lookup used by the fact load; also prevents two versions starting the same day.
CREATE UNIQUE NONCLUSTERED INDEX [UX_DimProduct_BK_ValidFrom]
    ON [dw].[DimProduct] ([ProductBK] ASC, [ValidFrom] ASC)
    INCLUDE ([ValidTo], [ProductKey]);
GO
