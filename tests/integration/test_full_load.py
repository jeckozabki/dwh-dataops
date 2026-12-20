"""A full load of fixture windows A and B through the real pipeline matches expected_totals.json."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, dec

pytestmark = pytest.mark.integration


def _key(d: str) -> int:
    return int(d.replace("-", ""))


@pytest.mark.parametrize("name", ["A", "B"])
def test_window_totals(loaded_db: Settings, dwh: Db, expected: dict[str, Any], name: str) -> None:
    w = expected["windows"][name]
    lines, orders, amount = dwh.rows(
        "SELECT COUNT(*), COUNT(DISTINCT SalesOrderID), SUM(SalesAmount) FROM dw.FactInternetSales "
        "WHERE OrderDateKey BETWEEN ? AND ?",
        _key(w["window_from"]),
        _key(w["window_to"]),
    )[0]
    assert (lines, orders, dec(amount)) == (w["order_lines"], w["orders"], dec(w["sales_amount"]))


@pytest.mark.parametrize("name", ["A", "B"])
def test_category_totals(loaded_db: Settings, dwh: Db, expected: dict[str, Any], name: str) -> None:
    w = expected["windows"][name]
    rows = dwh.rows(
        "SELECT ProductCategoryName, COUNT(*), SUM(SalesAmount) FROM dw.vInternetSales "
        "WHERE OrderDate BETWEEN ? AND ? GROUP BY ProductCategoryName",
        w["window_from"],
        w["window_to"],
    )
    actual = {name: {"lines": n, "sales_amount": dec(a)} for name, n, a in rows}
    want = {
        k: {"lines": v["lines"], "sales_amount": dec(v["sales_amount"])}
        for k, v in w["by_category"].items()
    }
    assert actual == want


def test_warehouse_matches_source_function(
    loaded_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    """Defence in depth: fact totals equal what the source reconciliation function reports."""
    src = dwh.rows(
        "SELECT OrderLineCount, OrderCount, SalesAmount FROM "
        "dq.fnSourceInternetSales('2024-01-01', '2024-02-29')"
    )[0]
    fact = dwh.rows(
        "SELECT COUNT(*), COUNT(DISTINCT SalesOrderID), SUM(SalesAmount) FROM dw.FactInternetSales"
    )[0]
    assert (src[0], src[1], dec(src[2])) == (fact[0], fact[1], dec(fact[2]))
    a, b = expected["windows"]["A"], expected["windows"]["B"]
    assert fact[0] == a["order_lines"] + b["order_lines"]


def test_dimension_counts(loaded_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    e = expected["after_windows_a_and_b"]
    assert dwh.scalar("SELECT COUNT(*) FROM dw.DimProduct") == e["dim_product_rows"]
    assert (
        dwh.scalar("SELECT COUNT(*) FROM dw.DimProductCategory") == e["dim_product_category_rows"]
    )
    assert dwh.rows(
        "SELECT COUNT(*), MIN(DateKey), MAX(DateKey) FROM dw.DimDate WHERE DateKey <> -1"
    )[0] == (
        e["dim_date_rows_excluding_unknown"],
        e["dim_date_first"],
        e["dim_date_last"],
    )
    assert (
        dwh.scalar("SELECT COUNT(*) FROM dw.FactInternetSales WHERE ShipDateKey = -1")
        == e["fact_rows_without_ship_date"]
    )


def test_window_boundaries_and_offline_orders(
    loaded_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    loaded = {r[0] for r in dwh.rows("SELECT DISTINCT SalesOrderID FROM dw.FactInternetSales")}
    assert loaded == set(expected["included_order_ids"])
    assert loaded.isdisjoint(int(k) for k in expected["excluded_order_ids"])


def test_product_without_subcategory_maps_to_unknown_category(loaded_db: Settings, dwh: Db) -> None:
    assert dwh.scalar("SELECT ProductCategoryKey FROM dw.DimProduct WHERE ProductBK = 4") == -1


def test_product_size_and_weight(loaded_db: Settings, dwh: Db) -> None:
    """Size, Weight and WeightUnitMeasureCode flow from the source (values in source_seed.sql)."""
    rows = dwh.rows(
        "SELECT ProductBK, Size, Weight, WeightUnitMeasureCode FROM dw.DimProduct "
        "WHERE IsCurrent = 1 AND ProductBK IN (714, 749, 771, 870) ORDER BY ProductBK"
    )
    got = [(bk, size, None if w is None else dec(w), unit) for bk, size, w, unit in rows]
    assert got == [
        (714, "M", None, None),
        (749, "62", dec("15.00"), "LB "),  # NCHAR(3) keeps its padding
        (771, "38", dec("20.35"), "LB "),
        (870, None, None, None),
    ]
    # Regression: 0.3.0 stored Weight as DECIMAL(5,2) and the UAT load overflowed on 1050.00.
    weight = dwh.scalar("SELECT Weight FROM dw.DimProduct WHERE ProductBK = 826")
    assert dec(weight) == dec("1050.00")
    # The reporting view exposes them per sales line.
    view = dwh.rows(
        "SELECT DISTINCT ProductBK, ProductSize, ProductWeight FROM dw.vInternetSales "
        "WHERE ProductBK = 771"
    )
    assert [(bk, size, dec(w)) for bk, size, w in view] == [(771, "38", dec("20.35"))]


def test_line_numbers_follow_detail_order(loaded_db: Settings, dwh: Db) -> None:
    rows = dwh.rows(
        "SELECT SalesOrderDetailID, SalesOrderLineNumber FROM dw.FactInternetSales WHERE "
        "SalesOrderID = 75002 ORDER BY 1"
    )
    assert rows == [(3, 1), (4, 2), (5, 3)]


def test_batches_and_steps_are_logged(
    loaded_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    batches = dwh.rows(
        "SELECT BatchId, WindowFrom, Status, EndedAtUtc, RunnerVersion FROM etl.Batch ORDER BY "
        "BatchId"
    )
    assert [(str(b[1]), b[2]) for b in batches] == [
        ("2024-01-01", "Succeeded"),
        ("2024-02-01", "Succeeded"),
    ]
    assert all(b[3] is not None and b[4].startswith("dwh-etl ") for b in batches)
    for (batch_id, *_), name in zip(batches, ["A", "B"], strict=True):
        steps = dict(
            (s[0], s[1:])
            for s in dwh.rows(
                "SELECT StepName, Status, RowsInserted, EndedAtUtc FROM etl.BatchStep WHERE "
                "BatchId = ?",
                batch_id,
            )
        )
        assert set(steps) == {
            "stage_source",
            "load_dim_date",
            "load_dim_product_category",
            "load_dim_product",
            "load_fact_internet_sales",
            "run_dq_checks",
        }
        assert all(s[0] == "Succeeded" and s[2] is not None for s in steps.values())
        assert steps["stage_source"][1] == expected["windows"][name]["stage_rows"]
        assert steps["load_fact_internet_sales"][1] == expected["windows"][name]["order_lines"]
        checks = dwh.rows(
            "SELECT COUNT(*), SUM(CAST(Passed AS INT)) FROM dq.CheckResult WHERE BatchId = ?",
            batch_id,
        )
        assert checks == [(11, 11)]
