"""DimProduct history: SCD Type 2 for price/cost/category, Type 1 for cosmetic attributes."""

from datetime import date
from decimal import Decimal
from typing import Any

import pytest

from dwh_etl.config import Settings
from dwh_etl.db import SqlServerWarehouse
from dwh_etl.pipeline import ExitCode, run_pipeline
from support.db import Db, load_windows, window

pytestmark = pytest.mark.integration

EFFECTIVE = date(2024, 2, 15)


def _versions(dwh: Db, product: int) -> list[tuple[Any, ...]]:
    return dwh.rows(
        "SELECT ProductKey, ListPrice, ValidFrom, ValidTo, IsCurrent, Color FROM dw.DimProduct "
        "WHERE ProductBK = ? ORDER BY ValidFrom",
        product,
    )


def _fact_product_key(dwh: Db, detail_id: int) -> int:
    return int(
        dwh.scalar(
            "SELECT ProductKey FROM dw.FactInternetSales WHERE SalesOrderDetailID = ?", detail_id
        )
    )


def _run(
    settings: Settings, expected: dict[str, Any], name: str, effective: date | None = None
) -> None:
    wh = SqlServerWarehouse.connect(settings)
    try:
        result = run_pipeline(wh, *window(expected, name), effective_date=effective)
    finally:
        wh.close()
    assert result.exit_code == ExitCode.OK, result.to_dict()


def test_price_change_creates_exactly_one_new_version(
    clean_db: Settings, dwh: Db, source: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A", "B")
    [(old_key, *_)] = _versions(dwh, 749)

    source.execute("UPDATE Production.Product SET ListPrice = 3299.99 WHERE ProductID = 749")
    _run(clean_db, expected, "B", EFFECTIVE)

    old, new = _versions(dwh, 749)
    assert old[0] == old_key
    assert (old[1], old[2], old[3], old[4]) == (
        Decimal("3578.27"),
        date(1900, 1, 1),
        date(2024, 2, 14),
        False,
    )
    assert (new[1], new[2], new[3], new[4]) == (
        Decimal("3299.99"),
        EFFECTIVE,
        date(9999, 12, 31),
        True,
    )
    # Point-in-time resolution: the Feb 29 sale (after the change) gets the new version,
    # the Jan 15 sale keeps the old one.
    assert _fact_product_key(dwh, 16) == new[0]
    assert _fact_product_key(dwh, 7) == old_key

    # Rerunning both windows changes nothing: no further version, Jan sale still on the old version.
    _run(clean_db, expected, "A", EFFECTIVE)
    _run(clean_db, expected, "B", EFFECTIVE)
    assert len(_versions(dwh, 749)) == 2
    assert _fact_product_key(dwh, 7) == old_key
    assert (
        dwh.scalar("SELECT COUNT(*) FROM dw.DimProduct WHERE IsCurrent = 1 AND ProductBK = 749")
        == 1
    )


def test_cosmetic_change_is_applied_in_place(
    clean_db: Settings, dwh: Db, source: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A", "B")
    [(key, *_)] = _versions(dwh, 707)

    source.execute("UPDATE Production.Product SET Color = N'Blue' WHERE ProductID = 707")
    _run(clean_db, expected, "B", EFFECTIVE)

    [(key_after, _, valid_from, _, current, color)] = _versions(dwh, 707)
    assert (key_after, valid_from, current, color) == (key, date(1900, 1, 1), True, "Blue")


def test_unchanged_products_get_no_new_versions(
    clean_db: Settings, dwh: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A", "B")
    before = dwh.scalar("SELECT COUNT(*) FROM dw.DimProduct")
    _run(clean_db, expected, "B", EFFECTIVE)
    assert dwh.scalar("SELECT COUNT(*) FROM dw.DimProduct") == before
