"""dw.vMonthlyProductSales adds up to the fact table (feature 103)."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db, load_windows

pytestmark = pytest.mark.integration


def test_monthly_sales_add_up(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    load_windows(clean_db, expected, "A", "B")
    view = dwh.rows("SELECT SUM(OrderLines), SUM(SalesAmount) FROM dw.vMonthlyProductSales")[0]
    fact = dwh.rows("SELECT COUNT_BIG(*), SUM(SalesAmount) FROM dw.FactInternetSales")[0]
    assert view == fact
