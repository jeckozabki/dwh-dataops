"""Product style names on dw.DimProduct and dw.vInternetSales (feature 105)."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows

pytestmark = pytest.mark.integration


def test_product_style_name(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    load_windows(clean_db, expected, "A")
    names: dict[int, str | None] = dict(
        dwh.rows("SELECT ProductBK, StyleName FROM dw.DimProduct WHERE IsCurrent = 1")
    )
    assert names[749] == "Unisex"
    assert names[707] is None  # no style
