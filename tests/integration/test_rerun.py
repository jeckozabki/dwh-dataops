"""Rerunning windows must neither duplicate nor lose anything."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows, snapshot

pytestmark = pytest.mark.integration


def test_rerun_gives_identical_warehouse(
    clean_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A", "B")
    first = snapshot(dwh)
    load_windows(clean_db, expected, "A", "B")
    second = snapshot(dwh)
    assert second == first
    assert (
        len(first["facts"])
        == expected["windows"]["A"]["order_lines"] + expected["windows"]["B"]["order_lines"]
    )


def test_rerun_replaces_window_facts(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    load_windows(clean_db, expected, "A", "A")
    last = dwh.scalar("SELECT MAX(BatchId) FROM etl.Batch")
    inserted, deleted, updated = dwh.rows(
        "SELECT RowsInserted, RowsDeleted, RowsUpdated FROM etl.BatchStep "
        "WHERE BatchId = ? AND StepName = 'load_fact_internet_sales'",
        last,
    )[0]
    lines = expected["windows"]["A"]["order_lines"]
    assert (inserted, deleted, updated) == (lines, lines, 0)
    dims = dwh.rows(
        "SELECT RowsInserted + RowsUpdated FROM etl.BatchStep WHERE BatchId = ? "
        "AND StepName IN ('load_dim_product', 'load_dim_product_category')",
        last,
    )
    assert dims == [(0,), (0,)], "an unchanged source must not touch the dimensions"
    assert dwh.scalar("SELECT COUNT(*) FROM dw.FactInternetSales WHERE BatchId = ?", last) == lines
