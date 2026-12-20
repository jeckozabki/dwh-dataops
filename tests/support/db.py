"""pytest plugin for the database test suites (integration, dq, smoke).

Load with ``pytest_plugins = ["support.db"]`` in a suite's conftest.py.
Connection settings come from the DWH_* environment variables (see .env.example).
If they are missing the database tests are skipped, unless DWH_REQUIRE_DB=1 (set by
scripts/test.sh and CI), in which case they fail: a green run can never mean "nothing ran".
"""

from __future__ import annotations

import json
import os
from collections.abc import Iterator
from datetime import date
from decimal import Decimal
from typing import Any

import pytest

from dwh_etl.config import ConfigError, Settings
from dwh_etl.db import SqlServerWarehouse
from dwh_etl.pipeline import ExitCode, run_pipeline
from support import fixture_db

Rows = list[tuple[Any, ...]]


def _settings_or_skip() -> Settings:
    try:
        return Settings.from_env()
    except ConfigError as exc:
        if os.environ.get("DWH_REQUIRE_DB") == "1":
            pytest.fail(f"database tests required but not configured: {exc}", pytrace=False)
        pytest.skip(f"database not configured ({exc})")


@pytest.fixture(scope="session")
def settings() -> Settings:
    return _settings_or_skip()


@pytest.fixture(scope="session")
def expected() -> dict[str, Any]:
    with (fixture_db.FIXTURES_DIR / "expected_totals.json").open(encoding="utf-8") as fh:
        data: dict[str, Any] = json.load(fh)
    return data


@pytest.fixture(scope="session")
def test_instance(settings: Settings) -> Settings:
    """Settings, after proving the server is a disposable test instance (for destructive tests)."""
    try:
        fixture_db.assert_test_instance(settings)
    except fixture_db.NotATestInstanceError as exc:
        pytest.fail(str(exc), pytrace=False)
    if not fixture_db.database_exists(settings, fixture_db.FIXTURE_SOURCE_DB):
        pytest.fail("AwFixture not found: run scripts/deploy-test-dbs.sh first", pytrace=False)
    return settings


class Db:
    """Small query helper bound to one database (autocommit)."""

    def __init__(self, settings: Settings, database: str) -> None:
        self.settings = settings
        self.database = database

    def rows(self, sql: str, *params: Any) -> Rows:
        with fixture_db.cursor(self.settings, self.database) as cur:
            cur.execute(sql, params)
            return [tuple(r) for r in cur.fetchall()]

    def scalar(self, sql: str, *params: Any) -> Any:
        rows = self.rows(sql, *params)
        return rows[0][0] if rows else None

    def execute(self, sql: str, *params: Any) -> None:
        with fixture_db.cursor(self.settings, self.database) as cur:
            cur.execute(sql, params)
            while cur.nextset():
                pass


@pytest.fixture(scope="session")
def dwh(settings: Settings) -> Db:
    return Db(settings, settings.database)


@pytest.fixture(scope="session")
def source(test_instance: Settings) -> Db:
    return Db(test_instance, fixture_db.FIXTURE_SOURCE_DB)


@pytest.fixture
def wh(settings: Settings) -> Iterator[SqlServerWarehouse]:
    warehouse = SqlServerWarehouse.connect(settings)
    try:
        yield warehouse
    finally:
        warehouse.close()


def window(expected: dict[str, Any], name: str) -> tuple[date, date]:
    w = expected["windows"][name]
    return date.fromisoformat(w["window_from"]), date.fromisoformat(w["window_to"])


def reset(settings: Settings) -> None:
    """Fresh fixture source and an empty warehouse (schema and unknown members kept)."""
    fixture_db.seed_source(settings)
    fixture_db.reset_warehouse(settings)


def load_windows(settings: Settings, expected: dict[str, Any], *names: str) -> None:
    warehouse = SqlServerWarehouse.connect(settings)
    try:
        for name in names:
            result = run_pipeline(warehouse, *window(expected, name))
            assert result.exit_code == ExitCode.OK, result.to_dict()
    finally:
        warehouse.close()


@pytest.fixture
def clean_db(test_instance: Settings) -> Iterator[Settings]:
    """Function scope: reset before the test and again afterwards (tests may change the source)."""
    reset(test_instance)
    yield test_instance
    reset(test_instance)


@pytest.fixture(scope="module")
def loaded_db(test_instance: Settings, expected: dict[str, Any]) -> Settings:
    """Module scope: fixture source loaded through the real pipeline for windows A and B."""
    reset(test_instance)
    load_windows(test_instance, expected, "A", "B")
    return test_instance


def snapshot(db: Db) -> dict[str, Rows]:
    """Business content of the warehouse (no surrogate keys, batch ids or timestamps)."""
    return {
        "categories": db.rows(
            "SELECT ProductCategoryBK, ProductCategoryName FROM dw.DimProductCategory ORDER BY 1"
        ),
        "products": db.rows(
            "SELECT p.ProductBK, p.ProductName, p.Color, p.ListPrice, p.StandardCost, "
            "c.ProductCategoryBK, p.ValidFrom, p.ValidTo, p.IsCurrent "
            "FROM dw.DimProduct AS p JOIN dw.DimProductCategory AS c "
            "ON c.ProductCategoryKey = p.ProductCategoryKey ORDER BY p.ProductBK, p.ValidFrom"
        ),
        "dates": db.rows("SELECT COUNT(*), MIN(DateKey), MAX(DateKey) FROM dw.DimDate"),
        "facts": db.rows(
            "SELECT f.SalesOrderID, f.SalesOrderDetailID, f.SalesOrderLineNumber, p.ProductBK, "
            "p.ValidFrom, f.OrderDateKey, f.DueDateKey, f.ShipDateKey, f.OrderQuantity, "
            "f.UnitPrice, f.UnitPriceDiscountPct, f.SalesAmount "
            "FROM dw.FactInternetSales AS f JOIN dw.DimProduct AS p ON p.ProductKey = f.ProductKey "
            "ORDER BY 1, 2"
        ),
    }


def dec(value: str | Decimal) -> Decimal:
    return Decimal(value).quantize(Decimal("0.000001"))
