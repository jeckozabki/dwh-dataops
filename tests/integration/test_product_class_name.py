"""Product class names on dw.DimProduct and dw.vInternetSales (feature 102)."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows

pytestmark = pytest.mark.integration


def test_product_class_name(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    load_windows(clean_db, expected, "A")
    names: dict[int, str | None] = dict(
        dwh.rows("SELECT ProductBK, ClassName FROM dw.DimProduct WHERE IsCurrent = 1")
    )
    assert names[749] == "High"
    assert names[707] is None  # no class
    in_view = dwh.rows("SELECT DISTINCT ProductClass FROM dw.vInternetSales WHERE ProductBK = 771")
    assert in_view == [("High",)]
