#!/usr/bin/env bash
# Print a health summary of the sample databases in a project container.
# Usage: scripts/check-db.sh <dev|uat|rc>
source "$(dirname "$0")/lib.sh"
env="${1:-}"; container_for "$env" >/dev/null

sql_exec "$env" -W <<'SQL'
SET NOCOUNT ON;
SELECT @@SERVERNAME AS server_name, SERVERPROPERTY('ProductVersion') AS version,
       SERVERPROPERTY('Edition') AS edition;
SELECT name, state_desc, is_read_only, compatibility_level, recovery_model_desc
FROM sys.databases WHERE database_id > 4 ORDER BY name;
IF DB_ID(N'AdventureWorks2022') IS NOT NULL
    EXEC (N'SELECT ''AdventureWorks2022'' AS db,
        (SELECT COUNT(*) FROM AdventureWorks2022.Sales.SalesOrderHeader)                        AS sales_order_headers,
        (SELECT COUNT(*) FROM AdventureWorks2022.Sales.SalesOrderHeader WHERE OnlineOrderFlag = 1) AS online_orders,
        (SELECT COUNT(*) FROM AdventureWorks2022.Sales.SalesOrderDetail)                        AS sales_order_details,
        (SELECT COUNT(*) FROM AdventureWorks2022.Production.Product)                            AS products,
        (SELECT MIN(OrderDate) FROM AdventureWorks2022.Sales.SalesOrderHeader WHERE OnlineOrderFlag = 1) AS online_min_date,
        (SELECT MAX(OrderDate) FROM AdventureWorks2022.Sales.SalesOrderHeader WHERE OnlineOrderFlag = 1) AS online_max_date');
IF DB_ID(N'AdventureWorksDW2022') IS NOT NULL
    EXEC (N'SELECT ''AdventureWorksDW2022'' AS db,
        (SELECT COUNT(*) FROM AdventureWorksDW2022.dbo.FactInternetSales) AS fact_internet_sales,
        (SELECT COUNT(*) FROM AdventureWorksDW2022.dbo.DimProduct)        AS dim_product');
SQL
