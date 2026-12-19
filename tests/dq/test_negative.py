"""Every data-quality check fails when its defect is injected, and only the expected checks fail.

Each defect is injected inside a transaction on a non-autocommit connection, the checks are run
in that same transaction (batch start, dq.usp_RunChecks, batch end), and everything is rolled
back, including the temporary DDL that disables the protective index, FK or NOT NULL rule.
Nothing in these procedures raises an error, so XACT_ABORT never dooms the transaction.
"""

from collections.abc import Iterator
from datetime import date
from typing import Any

import pytest

from dwh_etl.config import Settings
from dwh_etl.db import DqReport, SqlServerWarehouse
from support import fixture_db
from support.db import Db

pytestmark = pytest.mark.dq

FROM, TO = date(2024, 2, 1), date(2024, 2, 29)
WINDOW_FACT = "OrderDateKey BETWEEN 20240201 AND 20240229"
ALL_CHECKS = {
    "duplicate_bk_dim_product_category",
    "duplicate_bk_dim_product_current",
    "overlapping_scd2_versions",
    "duplicate_bk_fact_internet_sales",
    "null_bk_dimensions",
    "unresolved_keys_fact_window",
    "orphan_fact_product",
    "orphan_fact_date",
    "orphan_product_category",
    "reconcile_row_count",
    "reconcile_sales_amount",
}

# defect id -> (injection statements, checks that must fail)
DEFECTS: dict[str, tuple[list[str], set[str]]] = {
    "duplicate_category_bk": (
        [
            "ALTER INDEX UX_DimProductCategory_BK ON dw.DimProductCategory DISABLE",
            "INSERT INTO dw.DimProductCategory (ProductCategoryBK, ProductCategoryName) "
            "SELECT ProductCategoryBK, ProductCategoryName FROM dw.DimProductCategory WHERE "
            "ProductCategoryBK = 1",
        ],
        {"duplicate_bk_dim_product_category"},
    ),
    "second_current_product_version": (
        [
            "ALTER INDEX UX_DimProduct_BK_Current ON dw.DimProduct DISABLE",
            "ALTER INDEX UX_DimProduct_BK_ValidFrom ON dw.DimProduct DISABLE",
            "INSERT INTO dw.DimProduct (ProductBK, ProductNumber, ProductName, ProductCategoryKey, "
            "ValidFrom, ValidTo, IsCurrent) SELECT ProductBK, ProductNumber, ProductName, "
            "ProductCategoryKey, "
            "ValidFrom, ValidTo, 1 FROM dw.DimProduct WHERE ProductBK = 870",
        ],
        {"duplicate_bk_dim_product_current", "overlapping_scd2_versions"},
    ),
    "overlapping_history": (
        [
            "INSERT INTO dw.DimProduct (ProductBK, ProductNumber, ProductName, ProductCategoryKey, "
            "ValidFrom, ValidTo, IsCurrent) SELECT ProductBK, ProductNumber, ProductName, "
            "ProductCategoryKey, "
            "'2024-01-01', '2024-12-31', 0 FROM dw.DimProduct WHERE ProductBK = 870",
        ],
        {"overlapping_scd2_versions"},
    ),
    "duplicate_fact_line": (
        [
            "ALTER INDEX PK_FactInternetSales ON dw.FactInternetSales DISABLE",
            "INSERT INTO dw.FactInternetSales (SalesOrderID, SalesOrderDetailID, SalesOrderNumber, "
            "SalesOrderLineNumber, ProductKey, OrderDateKey, DueDateKey, ShipDateKey, "
            "CustomerBK, OrderStatus, "
            "OrderQuantity, UnitPrice, UnitPriceDiscountPct, SalesAmount, BatchId) "
            "SELECT TOP (1) SalesOrderID, SalesOrderDetailID, SalesOrderNumber, "
            "SalesOrderLineNumber, ProductKey, "
            "OrderDateKey, DueDateKey, ShipDateKey, CustomerBK, OrderStatus, OrderQuantity, "
            "UnitPrice, "
            "UnitPriceDiscountPct, SalesAmount, BatchId FROM dw.FactInternetSales WHERE "
            f"{WINDOW_FACT}",
        ],
        {"duplicate_bk_fact_internet_sales", "reconcile_row_count", "reconcile_sales_amount"},
    ),
    "null_business_key": (
        [
            "DROP INDEX UX_DimProductCategory_BK ON dw.DimProductCategory",
            "ALTER TABLE dw.DimProductCategory ALTER COLUMN ProductCategoryBK INT NULL",
            "INSERT INTO dw.DimProductCategory (ProductCategoryBK, ProductCategoryName) VALUES "
            "(NULL, N'Nameless')",
        ],
        {"null_bk_dimensions"},
    ),
    "unresolved_product_key": (
        [
            f"UPDATE TOP (1) dw.FactInternetSales SET ProductKey = -1 WHERE {WINDOW_FACT} AND "
            "ProductKey <> -1"
        ],
        {"unresolved_keys_fact_window"},
    ),
    "orphan_fact_product": (
        [
            "ALTER TABLE dw.FactInternetSales NOCHECK CONSTRAINT FK_FactInternetSales_DimProduct",
            f"UPDATE TOP (1) dw.FactInternetSales SET ProductKey = 999999 WHERE {WINDOW_FACT}",
        ],
        {"orphan_fact_product"},
    ),
    "orphan_fact_date": (
        [
            "ALTER TABLE dw.FactInternetSales NOCHECK CONSTRAINT FK_FactInternetSales_DueDate",
            f"UPDATE TOP (1) dw.FactInternetSales SET DueDateKey = 20991231 WHERE {WINDOW_FACT}",
        ],
        {"orphan_fact_date"},
    ),
    "orphan_product_category": (
        [
            "ALTER TABLE dw.DimProduct NOCHECK CONSTRAINT FK_DimProduct_DimProductCategory",
            "UPDATE dw.DimProduct SET ProductCategoryKey = 999999 WHERE ProductBK = 870",
        ],
        {"orphan_product_category"},
    ),
    "lost_fact_line": (
        [f"DELETE TOP (1) FROM dw.FactInternetSales WHERE {WINDOW_FACT}"],
        {"reconcile_row_count", "reconcile_sales_amount"},
    ),
    "wrong_sales_amount": (
        [
            "UPDATE TOP (1) dw.FactInternetSales SET SalesAmount = SalesAmount + 0.01 WHERE "
            f"{WINDOW_FACT}"
        ],
        {"reconcile_sales_amount"},
    ),
}


@pytest.fixture
def tx_warehouse(loaded_db: Settings) -> Iterator[tuple[Any, SqlServerWarehouse]]:
    """A warehouse on a non-autocommit connection; everything it does is rolled back."""
    conn = fixture_db.connect(loaded_db, loaded_db.database, autocommit=False)
    try:
        yield conn, SqlServerWarehouse(conn)
    finally:
        conn.rollback()
        conn.close()


def _run_checks(wh: SqlServerWarehouse) -> DqReport:
    batch = wh.start_batch(FROM, TO, "dq-negative-test")
    report = wh.run_dq_checks(batch)
    wh.end_batch(batch, "Succeeded")
    return report


def test_clean_window_passes_every_check(tx_warehouse: tuple[Any, SqlServerWarehouse]) -> None:
    report = _run_checks(tx_warehouse[1])
    assert {c.check_name for c in report.checks} == ALL_CHECKS
    assert report.error_count == 0 and all(c.passed for c in report.checks)


@pytest.mark.parametrize("defect", sorted(DEFECTS))
def test_defect_is_detected(tx_warehouse: tuple[Any, SqlServerWarehouse], defect: str) -> None:
    conn, wh = tx_warehouse
    statements, must_fail = DEFECTS[defect]
    cur = conn.cursor()
    try:
        for sql in statements:
            cur.execute(sql)
    finally:
        cur.close()
    report = _run_checks(wh)
    failed = {c.check_name for c in report.checks if not c.passed}
    assert failed == must_fail
    assert report.error_count == len(must_fail)
    assert all(c.failed_row_count > 0 for c in report.checks if not c.passed)


def test_every_check_has_a_negative_test() -> None:
    covered = set().union(*(checks for _, checks in DEFECTS.values()))
    assert covered == ALL_CHECKS


def test_protections_are_intact_after_rollbacks(loaded_db: Settings, dwh: Db) -> None:
    """Runs last in this module: the rolled-back DDL left every index, FK and column rule in "
    "place."""
    assert dwh.scalar("SELECT COUNT(*) FROM sys.indexes WHERE is_disabled = 1") == 0
    assert (
        dwh.scalar(
            "SELECT COUNT(*) FROM sys.foreign_keys WHERE is_disabled = 1 OR is_not_trusted = 1"
        )
        == 0
    )
    assert (
        dwh.scalar(
            "SELECT COUNT(*) FROM sys.check_constraints WHERE is_disabled = 1 OR is_not_trusted = 1"
        )
        == 0
    )
    assert (
        dwh.scalar(
            "SELECT is_nullable FROM sys.columns WHERE object_id = "
            "OBJECT_ID('dw.DimProductCategory') "
            "AND name = 'ProductCategoryBK'"
        )
        is False
    )
    assert (
        dwh.scalar(
            "SELECT INDEXPROPERTY(OBJECT_ID('dw.DimProductCategory'), "
            "'UX_DimProductCategory_BK', 'IsUnique')"
        )
        == 1
    )
    assert (
        dwh.scalar("SELECT COUNT(*) FROM etl.Batch WHERE RunnerVersion = 'dq-negative-test'") == 0
    )
