-- Staging copy of Production.ProductSubcategory (full reload every batch).
CREATE TABLE [stg].[ProductSubcategory]
(
    [ProductSubcategoryID] INT           NOT NULL,
    [ProductCategoryID]    INT           NOT NULL,
    [Name]                 NVARCHAR (50) NOT NULL,
    [ModifiedDate]         DATETIME      NOT NULL,
    [BatchId]              INT           NOT NULL,
    CONSTRAINT [PK_stg_ProductSubcategory] PRIMARY KEY CLUSTERED ([ProductSubcategoryID] ASC)
);
