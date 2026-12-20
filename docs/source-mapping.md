# Source Mapping: AdventureWorks2022 → DwhDemo

This document records what the warehouse reads from the OLTP source and how it maps to the target.
All types and figures come from the restored `AdventureWorks2022` database on the dev
container: SQL Server 2022 CU28, backup SHA-256 `d17567ad…ce5e`, inspected 2026-12-19.

## 1. Source access

- DwhDemo procedures read the source through cross-database three-part names: `[$(SourceDatabase)].[Schema].[Table]`.
- The SQLCMD variable defaults to `AdventureWorks2022`.
- The source databases are restored **READ_ONLY**, so the ETL can never write to them.
- DwhDemo compiles against `src/sql/AdventureWorksSource`. This is a reference-only stub project generated from the live database by `scripts/gen_source_stub.py`. It contains exactly the objects listed in §2, plus schemas `Production` and `Sales` and user-defined types `dbo.Name` (nvarchar(50)), `dbo.Flag` (bit), `dbo.OrderNumber` (nvarchar(25)) and `dbo.AccountNumber` (nvarchar(15)).
- **Stub transformations:**
  - Extended properties and triggers are removed.
  - Foreign keys to tables outside the subset are removed. These are UnitMeasure, ProductModel, Customer, SalesPerson, SalesTerritory, Address, ShipMethod, CreditCard, CurrencyRate and SpecialOfferProduct.
  - Everything else is kept verbatim: all columns, defaults, checks, PKs, indexes, and the three FKs inside the subset.
- **Drift check:** `scripts/check-source-stub.sh` builds the stub and runs a read-only SqlPackage DeployReport against the real database. It must report zero operations.

## 2. Source objects and columns used

Only the columns marked **used** feed the warehouse. Types are as reported by `sys.columns`.

### Production.ProductCategory (4 rows)
| Column | Type | Null | Used | Notes |
|---|---|---|---|---|
| ProductCategoryID | int IDENTITY | NOT NULL | ✅ | PK → `ProductCategoryBK` |
| Name | dbo.Name (nvarchar(50)) | NOT NULL | ✅ | unique (`AK_ProductCategory_Name`) |
| rowguid | uniqueidentifier | NOT NULL | | |
| ModifiedDate | datetime | NOT NULL | ✅ | change tracking/audit only |

### Production.ProductSubcategory (37 rows)
| Column | Type | Null | Used | Notes |
|---|---|---|---|---|
| ProductSubcategoryID | int IDENTITY | NOT NULL | ✅ | PK → `ProductSubcategoryBK` attribute of DimProduct |
| ProductCategoryID | int | NOT NULL | ✅ | FK → ProductCategory |
| Name | dbo.Name (nvarchar(50)) | NOT NULL | ✅ | unique |
| rowguid | uniqueidentifier | NOT NULL | | |
| ModifiedDate | datetime | NOT NULL | ✅ | |

### Production.Product (504 rows)
| Column | Type | Null | Used | Notes |
|---|---|---|---|---|
| ProductID | int IDENTITY | NOT NULL | ✅ | PK → `ProductBK` |
| Name | dbo.Name (nvarchar(50)) | NOT NULL | ✅ | unique; SCD1 |
| ProductNumber | nvarchar(25) | NOT NULL | ✅ | unique (504 distinct); SCD1 attribute |
| MakeFlag, FinishedGoodsFlag | dbo.Flag (bit) | NOT NULL | | |
| Color | nvarchar(15) | NULL | ✅ | SCD1 |
| SafetyStockLevel, ReorderPoint | smallint | NOT NULL | | |
| StandardCost | money | NOT NULL | ✅ | **SCD2** |
| ListPrice | money | NOT NULL | ✅ | **SCD2** |
| Size | nvarchar(5) | NULL | ✅ | SCD1; `dw.vInternetSales.ProductSize` |
| SizeUnitMeasureCode | nchar(3) | NULL | | |
| WeightUnitMeasureCode | nchar(3) | NULL | ✅ | SCD1; `G` or `LB` |
| Weight | decimal(8,2) | NULL | ✅ | SCD1; `dw.vInternetSales.ProductWeight`; 205 products have a weight, up to 1050.00 (G) |
| DaysToManufacture | int | NOT NULL | | |
| ProductLine, Class, Style | nchar(2) | NULL | ✅ | SCD1 |
| ProductSubcategoryID | int | NULL | ✅ | **SCD2**, as is the derived category; 209 products have NULL |
| ProductModelID | int | NULL | | |
| SellStartDate | datetime | NOT NULL | ✅ | SCD1 |
| SellEndDate, DiscontinuedDate | datetime | NULL | ✅ | SCD1 |
| rowguid | uniqueidentifier | NOT NULL | | |
| ModifiedDate | datetime | NOT NULL | ✅ | |

### Sales.SalesOrderHeader (31,465 rows; 27,659 online)
| Column | Type | Null | Used | Notes |
|---|---|---|---|---|
| SalesOrderID | int IDENTITY | NOT NULL | ✅ | PK; part of the fact business key |
| RevisionNumber | tinyint | NOT NULL | | |
| OrderDate | datetime | NOT NULL | ✅ | → `OrderDateKey`; batch window filter; never has a time part |
| DueDate | datetime | NOT NULL | ✅ | → `DueDateKey` |
| ShipDate | datetime | NULL | ✅ | → `ShipDateKey` (unknown member when NULL) |
| Status | tinyint | NOT NULL | ✅ | degenerate attribute |
| OnlineOrderFlag | dbo.Flag (bit) | NOT NULL | ✅ | **filter: = 1** (internet sales) |
| SalesOrderNumber | nvarchar(25), computed | NOT NULL | ✅ | degenerate dimension (`SO43697`…) |
| PurchaseOrderNumber | dbo.OrderNumber | NULL | | |
| AccountNumber | dbo.AccountNumber | NULL | | |
| CustomerID | int | NOT NULL | ✅ | degenerate `CustomerBK`; no customer dimension is in scope |
| SalesPersonID … CurrencyRateID | int / varchar(15) | mixed | | |
| SubTotal | money | NOT NULL | ✅ | reconciliation cross-check only |
| TaxAmt, Freight, TotalDue | money | NOT NULL | | header-level; not allocated to lines |
| Comment | nvarchar(128) | NULL | | |
| rowguid, ModifiedDate | | NOT NULL | | |

### Sales.SalesOrderDetail (121,317 rows; 60,398 online)
| Column | Type | Null | Used | Notes |
|---|---|---|---|---|
| SalesOrderID | int | NOT NULL | ✅ | FK → header (ON DELETE CASCADE) |
| SalesOrderDetailID | int IDENTITY | NOT NULL | ✅ | PK part; the **fact business key** with SalesOrderID |
| CarrierTrackingNumber | nvarchar(25) | NULL | | |
| OrderQty | smallint | NOT NULL | ✅ | measure |
| ProductID | int | NOT NULL | ✅ | → `ProductKey`. In the source, the FK goes via SpecialOfferProduct, not directly to Product |
| SpecialOfferID | int | NOT NULL | | |
| UnitPrice | money | NOT NULL | ✅ | measure |
| UnitPriceDiscount | money | NOT NULL | ✅ | measure; always 0 for online orders |
| LineTotal | numeric(38,6), computed | NOT NULL | ✅ | → `SalesAmount`; the reconciliation measure |
| rowguid, ModifiedDate | | NOT NULL | | |

## 3. Target mapping (implemented in M4)

| Target | Grain | Business key | Source |
|---|---|---|---|
| `dw.DimProductCategory` | one row per category | `ProductCategoryBK` = ProductCategoryID | ProductCategory |
| `dw.DimProduct` | one row per product **version** (SCD2) | `ProductBK` = ProductID, unique where `IsCurrent = 1` | Product ⟕ ProductSubcategory |
| `dw.DimDate` | one row per day | `DateKey` = yyyymmdd int | generated |
| `dw.FactInternetSales` | one row per order line | (`SalesOrderID`, `SalesOrderDetailID`) | SalesOrderDetail ⋈ SalesOrderHeader where OnlineOrderFlag = 1 |

**Conventions:**
- Surrogate keys are `<Entity>Key INT IDENTITY`.
- The unknown member has key `-1`. Products without a subcategory map to category `-1`.
- **SCD2 versioning:**
  - The initial version of each product gets `ValidFrom = '1900-01-01'`, so every historical order finds a version.
  - Later versions get `ValidFrom` = the batch's business date. The previous version is closed with `ValidTo` = the new version's `ValidFrom` minus 1 day, and `IsCurrent = 0`.
  - Fact rows look up the version whose validity range contains `OrderDate`.

## 4. Data profile and findings

| Finding | Value | Design consequence |
|---|---|---|
| Online order date range | 2011-05-31 → 2014-06-30 | the ETL batch window is parameterised by order date |
| Online lines per year | 2011: 1,201 · 2012: 2,743 · 2013: 28,959 · 2014: 27,495 | a one-year window (e.g. 2013) is a "representative" demo batch |
| Online lines with NULL subcategory | 0 (209 products overall have NULL) | the unknown category member exists but isn't hit by online sales |
| Distinct products sold online | 130 | |
| Online lines with a discount | 0 | `SalesAmount = UnitPrice × OrderQty`, exact at 4 dp |
| `OrderDate` with a time component | 0 | date keys derived by `CONVERT(date, …)` without loss |
| Σ header `SubTotal` (online) vs Σ detail `LineTotal` (online) | 29,358,677.2207 = 29,358,677.220700 | the header and detail levels reconcile exactly |
| `ProductListPriceHistory` / `ProductCostHistory` rows | 395 / 395 | not used. SCD2 history comes from ETL change detection, but these tables could seed back-history later |

## 5. Reconciliation reference: AdventureWorksDW2022

AdventureWorksDW2022 is used as an **independent reference**, not as a source. Its `FactInternetSales` matches the OLTP online slice exactly on totals:

| Measure | OLTP online slice | AdventureWorksDW2022.FactInternetSales |
|---|---|---|
| Rows (order lines) | 60,398 | 60,398 |
| Distinct orders | 27,659 | 27,659 |
| Σ sales | 29,358,677.2207 | 29,358,677.2207 |
| Date range | 2011-05-31 → 2014-06-30 | 2010-12-29 → 2014-01-28 (**shifted**) |

The reference warehouse's dates are shifted relative to OLTP, so per-date or per-year comparisons are **not** valid. A full-range load of DwhDemo must match the totals above. This is an informational cross-check in addition to the mandatory source-vs-fact reconciliation in the DQ suite.

The reference warehouse uses `ProductAlternateKey` = ProductNumber as the product business key. DwhDemo uses `ProductBK` = ProductID, the immutable source primary key, and keeps ProductNumber as an attribute.
