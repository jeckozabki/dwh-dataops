/*
Deterministic AdventureWorks-shaped fixture data for the AwFixture source database
(schema = src/sql/AdventureWorksSource). Used by the integration, DQ and smoke tests
locally (sqlserver-test container) and in CI. Never run against a real AdventureWorks database.

Idempotent: deletes everything, then inserts. All values are fixed (no GETDATE/NEWID-dependent
column is read by the ETL), so every run produces the same warehouse.
What each row exercises is listed in tests/fixtures/README.md; expected results are in
tests/fixtures/expected_totals.json.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

DELETE FROM [Sales].[SalesOrderDetail];
DELETE FROM [Sales].[SalesOrderHeader];
DELETE FROM [Production].[Product];
DELETE FROM [Production].[ProductSubcategory];
DELETE FROM [Production].[ProductCategory];

-- Categories: non-contiguous business keys (BK <> surrogate key in the warehouse).
SET IDENTITY_INSERT [Production].[ProductCategory] ON;
INSERT INTO [Production].[ProductCategory] ([ProductCategoryID], [Name], [ModifiedDate])
VALUES (1, N'Bikes', '2023-06-01'),
       (3, N'Clothing', '2023-06-01'),
       (4, N'Accessories', '2023-06-01');
SET IDENTITY_INSERT [Production].[ProductCategory] OFF;

SET IDENTITY_INSERT [Production].[ProductSubcategory] ON;
INSERT INTO [Production].[ProductSubcategory] ([ProductSubcategoryID], [ProductCategoryID], [Name], [ModifiedDate])
VALUES (1, 1, N'Mountain Bikes', '2023-06-01'),
       (2, 1, N'Road Bikes', '2023-06-01'),
       (21, 3, N'Jerseys', '2023-06-01'),
       (25, 4, N'Helmets', '2023-06-01'),
       (28, 4, N'Bottles and Cages', '2023-06-01');
SET IDENTITY_INSERT [Production].[ProductSubcategory] OFF;

SET IDENTITY_INSERT [Production].[Product] ON;
INSERT INTO [Production].[Product]
    ([ProductID], [Name], [ProductNumber], [MakeFlag], [FinishedGoodsFlag], [Color], [SafetyStockLevel],
     [ReorderPoint], [StandardCost], [ListPrice], [DaysToManufacture], [ProductLine], [Class], [Style],
     [ProductSubcategoryID], [SellStartDate], [SellEndDate], [DiscontinuedDate], [ModifiedDate],
     [Size], [Weight], [WeightUnitMeasureCode])
VALUES
    -- no subcategory, never sold
    (1, N'Adjustable Race', N'AR-5381', 0, 0, NULL, 1000, 750, 0.00, 0.00, 0, NULL, NULL, NULL,
     NULL, '2008-04-30', NULL, NULL, '2023-06-01', NULL, NULL, NULL),
    -- no subcategory, sold online: resolves to the unknown category (-1)
    (4, N'Headset Ball Bearings', N'BE-2908', 0, 0, NULL, 800, 600, 4.75, 9.50, 0, NULL, NULL, NULL,
     NULL, '2008-04-30', NULL, NULL, '2023-06-01', NULL, NULL, NULL),
    (707, N'Sport-100 Helmet, Red', N'HL-U509-R', 0, 1, N'Red', 4, 3, 13.0863, 34.99, 0, N'S', NULL, NULL,
     25, '2011-05-31', NULL, NULL, '2023-06-01', NULL, NULL, NULL),
    (714, N'Long-Sleeve Logo Jersey, M', N'LJ-0192-M', 0, 1, N'Multi', 4, 3, 38.4923, 49.99, 0, N'S', NULL, N'U',
     21, '2011-05-31', NULL, NULL, '2023-06-01', N'M', NULL, NULL),
    -- SCD2 test subject (price change): sold in both windows
    (749, N'Road-150 Red, 62', N'BK-R93R-62', 1, 1, N'Red', 100, 75, 2171.2942, 3578.27, 4, N'R', N'H', N'U',
     2, '2011-05-31', NULL, NULL, '2023-06-01', N'62', 15.00, N'LB'),
    (771, N'Mountain-100 Silver, 38', N'BK-M82S-38', 1, 1, N'Silver', 100, 75, 1912.1544, 3399.99, 4, N'M', N'H', N'U',
     1, '2011-05-31', NULL, NULL, '2023-06-01', N'38', 20.35, N'LB'),
    (772, N'Mountain-100 Black, 42', N'BK-M82B-42', 1, 1, N'Black', 100, 75, 1898.0944, 3374.99, 4, N'M', N'H', N'U',
     1, '2011-05-31', NULL, NULL, '2023-06-01', N'42', 20.77, N'LB'),
    -- NULL colour
    (870, N'Water Bottle - 30 oz.', N'WB-H098', 0, 1, NULL, 4, 3, 1.8663, 4.99, 0, N'S', NULL, NULL,
     28, '2011-05-31', NULL, NULL, '2023-06-01', NULL, NULL, NULL),
    -- discontinued, never sold
    (999, N'Sport-100 Helmet, Black', N'HL-U509-B', 0, 1, N'Black', 4, 3, 13.0863, 34.99, 0, N'S', NULL, NULL,
     25, '2011-05-31', '2023-12-31', '2023-12-31', '2023-06-01', N'52', 20.42, N'LB'),
    -- weight regression (0.3.0 stored Weight as DECIMAL(5,2) and overflowed in UAT): real weight 1050.00 G;
    -- subcategory left NULL (Wheels is not in the fixture), never sold
    (826, N'LL Road Rear Wheel', N'RW-R623', 1, 1, N'Black', 500, 375, 49.9789, 112.565, 1, N'R', N'L', NULL,
     NULL, '2012-05-30', NULL, NULL, '2023-06-01', NULL, 1050.00, N'G');
SET IDENTITY_INSERT [Production].[Product] OFF;

-- Orders. Windows used by the tests: A = 2024-01-01..2024-01-31, B = 2024-02-01..2024-02-29.
SET IDENTITY_INSERT [Sales].[SalesOrderHeader] ON;
INSERT INTO [Sales].[SalesOrderHeader]
    ([SalesOrderID], [OrderDate], [DueDate], [ShipDate], [Status], [OnlineOrderFlag], [CustomerID],
     [BillToAddressID], [ShipToAddressID], [ShipMethodID], [ModifiedDate])
VALUES
    (75000, '2023-12-31T23:59:59.997', '2024-01-12', '2024-01-07', 5, 1, 11000, 1, 1, 1, '2024-01-07'), -- just before A
    (75001, '2024-01-01T00:00:00.000', '2024-01-13', '2024-01-08', 5, 1, 11001, 1, 1, 1, '2024-01-08'), -- first instant of A
    (75002, '2024-01-05T10:15:00.000', '2024-01-17', '2024-01-12', 5, 1, 11002, 1, 1, 1, '2024-01-12'), -- 3-line order
    (75003, '2024-01-10T09:00:00.000', '2024-01-22', '2024-01-17', 5, 0, 29825, 1, 1, 5, '2024-01-17'), -- offline: excluded
    (75004, '2024-01-15T14:30:00.000', '2024-01-27', '2024-01-22', 5, 1, 11003, 1, 1, 1, '2024-01-22'), -- discount + unknown category
    (75005, '2024-01-20T08:00:00.000', '2024-02-01', '2024-01-27', 5, 1, 11001, 1, 1, 1, '2024-01-27'),
    (75006, '2024-01-31T23:59:59.997', '2024-02-12', '2024-02-07', 5, 1, 11004, 1, 1, 1, '2024-02-07'), -- last instant of A
    (75007, '2024-02-01T00:00:00.000', '2024-02-13', '2024-02-08', 5, 1, 11005, 1, 1, 1, '2024-02-08'), -- first instant of B
    (75008, '2024-02-10T16:45:00.000', '2024-02-22', '2024-02-17', 5, 1, 11002, 1, 1, 1, '2024-02-17'), -- discount
    (75009, '2024-02-14T11:00:00.000', '2024-02-26', '2024-02-21', 5, 0, 29826, 1, 1, 5, '2024-02-21'), -- offline: excluded
    (75010, '2024-02-29T12:00:00.000', '2024-03-12', NULL,         1, 1, 11006, 1, 1, 1, '2024-02-29'), -- leap day, not shipped
    (75011, '2024-03-01T00:00:00.000', '2024-03-13', '2024-03-08', 5, 1, 11007, 1, 1, 1, '2024-03-08'); -- just after B
SET IDENTITY_INSERT [Sales].[SalesOrderHeader] OFF;

SET IDENTITY_INSERT [Sales].[SalesOrderDetail] ON;
INSERT INTO [Sales].[SalesOrderDetail]
    ([SalesOrderID], [SalesOrderDetailID], [OrderQty], [ProductID], [SpecialOfferID], [UnitPrice],
     [UnitPriceDiscount], [ModifiedDate])
VALUES
    (75000, 1, 1, 870, 1, 4.99, 0.00, '2024-01-07'),
    (75001, 2, 1, 771, 1, 3399.99, 0.00, '2024-01-08'),
    (75002, 3, 2, 707, 1, 34.99, 0.00, '2024-01-12'),
    (75002, 4, 3, 870, 1, 4.99, 0.00, '2024-01-12'),
    (75002, 5, 1, 714, 1, 49.99, 0.00, '2024-01-12'),
    (75003, 6, 1, 772, 1, 3374.99, 0.00, '2024-01-17'),
    (75004, 7, 1, 749, 2, 3578.27, 0.10, '2024-01-22'),
    (75004, 8, 2, 4, 1, 9.50, 0.00, '2024-01-22'),
    (75005, 9, 1, 870, 1, 4.99, 0.00, '2024-01-27'),
    (75006, 10, 1, 772, 1, 3374.99, 0.00, '2024-02-07'),
    (75006, 11, 1, 707, 1, 34.99, 0.00, '2024-02-07'),
    (75007, 12, 2, 714, 1, 49.99, 0.00, '2024-02-08'),
    (75008, 13, 1, 771, 2, 3399.99, 0.02, '2024-02-17'),
    (75008, 14, 2, 870, 1, 4.99, 0.00, '2024-02-17'),
    (75009, 15, 5, 707, 1, 34.99, 0.00, '2024-02-21'),
    (75010, 16, 1, 749, 1, 3578.27, 0.00, '2024-02-29'),
    (75010, 17, 1, 4, 1, 9.50, 0.00, '2024-02-29'),
    (75011, 18, 1, 707, 1, 34.99, 0.00, '2024-03-08');
SET IDENTITY_INSERT [Sales].[SalesOrderDetail] OFF;

COMMIT TRANSACTION;
