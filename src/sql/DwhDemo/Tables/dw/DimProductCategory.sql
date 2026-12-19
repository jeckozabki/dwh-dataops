-- Product category dimension (SCD Type 1). ProductCategoryBK = Production.ProductCategory.ProductCategoryID.
-- Key -1 is the unknown member (products without a subcategory), created by the post-deployment script.
CREATE TABLE [dw].[DimProductCategory]
(
    [ProductCategoryKey]  INT           IDENTITY (1, 1) NOT NULL,
    [ProductCategoryBK]   INT           NOT NULL,
    [ProductCategoryName] NVARCHAR (50) NOT NULL,
    [SourceModifiedDate]  DATETIME      NULL,
    [InsertedBatchId]     INT           NULL,
    [UpdatedBatchId]      INT           NULL,
    [InsertedAtUtc]       DATETIME2 (3) NOT NULL CONSTRAINT [DF_DimProductCategory_InsertedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [UpdatedAtUtc]        DATETIME2 (3) NULL,
    CONSTRAINT [PK_DimProductCategory] PRIMARY KEY CLUSTERED ([ProductCategoryKey] ASC),
    CONSTRAINT [FK_DimProductCategory_InsertedBatch] FOREIGN KEY ([InsertedBatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    CONSTRAINT [FK_DimProductCategory_UpdatedBatch] FOREIGN KEY ([UpdatedBatchId]) REFERENCES [etl].[Batch] ([BatchId])
);
GO

CREATE UNIQUE NONCLUSTERED INDEX [UX_DimProductCategory_BK]
    ON [dw].[DimProductCategory] ([ProductCategoryBK] ASC);
GO
