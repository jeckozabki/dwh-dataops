"""Product line names on dw.DimProduct and dw.vInternetSales (feature 101)."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows

pytestmark = pytest.mark.integration


def test_product_line_name(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    load_windows(clean_db, expected, "A", "B")
    names: dict[int, str | None] = dict(
        dwh.rows("SELECT ProductBK, ProductLineName FROM dw.DimProduct WHERE IsCurrent = 1")
    )
    assert names[749] == "Road"
    assert names[771] == "Mountain"
    assert names[707] == "Standard"
    assert names[1] is None  # no product line
    in_view = dwh.rows(
        "SELECT DISTINCT ProductLineName FROM dw.vInternetSales WHERE ProductBK = 749"
    )
    assert in_view == [("Road",)]


def test_touring_label_on_the_first_load_and_rerun_unchanged(
    clean_db: Settings, dwh: Db, source: Db, expected: dict[str, Any]
) -> None:
    # Regression: v0.4.0-rc.1 was rejected on RC. The insert for new products had its own label
    # mapping without Touring, so Touring products got their label only on the second run. The
    # fixtures had no Touring product; full AdventureWorks has 52.
    source.execute("UPDATE Production.Product SET ProductLine = N'T' WHERE ProductID = 771")
    load_windows(clean_db, expected, "A")
    label = "SELECT ProductLineName FROM dw.DimProduct WHERE ProductBK = 771 AND IsCurrent = 1"
    assert dwh.scalar(label) == "Touring"
    state = "SELECT ProductKey, ProductLineName, UpdatedBatchId FROM dw.DimProduct ORDER BY 1"
    before = dwh.rows(state)
    load_windows(clean_db, expected, "A")
    assert dwh.rows(state) == before, "an identical rerun must not change dw.DimProduct"
