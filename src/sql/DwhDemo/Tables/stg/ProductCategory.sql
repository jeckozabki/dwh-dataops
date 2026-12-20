-- Staging copy of Production.ProductCategory (full reload every batch).
CREATE TABLE [stg].[ProductCategory]
(
    [ProductCategoryID] INT           NOT NULL,
    [Name]              NVARCHAR (50) NOT NULL,
    [ModifiedDate]      DATETIME      NOT NULL,
    [BatchId]           INT           NOT NULL,
    CONSTRAINT [PK_stg_ProductCategory] PRIMARY KEY CLUSTERED ([ProductCategoryID] ASC)
);
