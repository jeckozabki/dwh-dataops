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
