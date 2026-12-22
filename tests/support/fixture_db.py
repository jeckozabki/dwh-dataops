"""Administration of the *test* databases (AwFixture source + DwhDemo warehouse).

Used by scripts/deploy-test-dbs.sh (as a CLI) and by the pytest suites (as a module).
Every destructive operation first calls ``assert_test_instance``: it refuses to touch a
server that holds a real AdventureWorks database or UAT deployment history, so these
helpers can only ever reset the disposable sqlserver-test container or a CI service.

CLI: python -m support.fixture_db {guard|drop|seed|reset-warehouse}
"""

from __future__ import annotations

import dataclasses
import re
import sys
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
from typing import Any

import mssql_python

from dwh_etl.config import Settings

FIXTURE_SOURCE_DB = "AwFixture"
WAREHOUSE_DB = "DwhDemo"
REAL_SOURCE_DBS = ("AdventureWorks2022", "AdventureWorksDW2022")
FIXTURES_DIR = Path(__file__).resolve().parents[1] / "fixtures"
SEED_FILE = FIXTURES_DIR / "source_seed.sql"
_GO = re.compile(r"^\s*GO\s*$", re.IGNORECASE | re.MULTILINE)


class NotATestInstanceError(RuntimeError):
    """The target server is not a disposable test instance."""


def connect(settings: Settings, database: str, autocommit: bool = True) -> Any:
    cs = dataclasses.replace(settings, database=database).connection_string()
    return mssql_python.connect(cs, autocommit=autocommit, timeout=settings.login_timeout)


@contextmanager
def cursor(settings: Settings, database: str = "master") -> Iterator[Any]:
    conn = connect(settings, database)
    try:
        cur = conn.cursor()
        try:
            yield cur
        finally:
            cur.close()
    finally:
        conn.close()


def database_exists(settings: Settings, name: str) -> bool:
    with cursor(settings) as cur:
        cur.execute("SELECT COUNT(*) FROM sys.databases WHERE name = ?", (name,))
        row = cur.fetchone()
    return bool(row and row[0])


def assert_test_instance(settings: Settings) -> None:
    """Refuse to continue on anything that looks like dev, UAT, RC or a real source."""
    for name in REAL_SOURCE_DBS:
        if database_exists(settings, name):
            raise NotATestInstanceError(
                f"{settings.describe()} hosts {name}: not a disposable test instance; refusing"
            )
    if database_exists(settings, WAREHOUSE_DB):
        with cursor(settings, WAREHOUSE_DB) as cur:
            cur.execute(
                "IF OBJECT_ID('deploy.DeploymentHistory') IS NULL SELECT 0 "
                "ELSE SELECT COUNT(*) FROM deploy.DeploymentHistory "
                "WHERE Environment IN ('uat', 'uat2', 'rc')"
            )
            row = cur.fetchone()
        if row and row[0]:
            raise NotATestInstanceError(
                f"{settings.describe()} has UAT or RC deployment history; refusing"
            )


def split_batches(script: str) -> list[str]:
    return [b.strip() for b in _GO.split(script) if b.strip()]


def run_script(settings: Settings, database: str, script: str) -> None:
    with cursor(settings, database) as cur:
        for batch in split_batches(script):
            cur.execute(batch)
            while cur.nextset():
                pass


def drop_test_databases(settings: Settings) -> None:
    assert_test_instance(settings)
    with cursor(settings) as cur:
        for name in (WAREHOUSE_DB, FIXTURE_SOURCE_DB):
            # Names are module constants, never user input.
            cur.execute(
                f"IF DB_ID(N'{name}') IS NOT NULL BEGIN "
                f"ALTER DATABASE [{name}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
                f"DROP DATABASE [{name}]; END"
            )


# Extra databases the deployment tests may create and drop on a test instance.
SCRATCH_DATABASES = (
    "DwhDemoDeployTest",
    "DwhDemoBaselineTest",
    "DwhDemoComposeTest",
    "DwhDemoRcTest",
    "DwhDemoRestoreTest",
    "DwhDemoProductionTest",
)


def drop_scratch_database(settings: Settings, name: str) -> None:
    if name not in SCRATCH_DATABASES:
        raise ValueError(f"{name} is not a scratch test database")
    assert_test_instance(settings)
    with cursor(settings) as cur:
        cur.execute(
            f"IF DB_ID(N'{name}') IS NOT NULL BEGIN "
            f"ALTER DATABASE [{name}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; "
            f"DROP DATABASE [{name}]; END"
        )


def seed_source(settings: Settings) -> None:
    assert_test_instance(settings)
    run_script(settings, FIXTURE_SOURCE_DB, SEED_FILE.read_text(encoding="utf-8"))


# Children before parents; unknown members (-1) are created by the post-deploy script and kept.
_RESET_WAREHOUSE = """
SET NOCOUNT ON; SET XACT_ABORT ON;
BEGIN TRANSACTION;
DELETE FROM dw.FactInternetSales;
DELETE FROM dw.DimProduct WHERE ProductKey <> -1;
DELETE FROM dw.DimProductCategory WHERE ProductCategoryKey <> -1;
DELETE FROM dw.DimDate WHERE DateKey <> -1;
DELETE FROM stg.InternetSales; DELETE FROM stg.Product;
DELETE FROM stg.ProductSubcategory; DELETE FROM stg.ProductCategory;
DELETE FROM dq.CheckResult;
DELETE FROM etl.BatchStep;
UPDATE dw.DimProduct SET InsertedBatchId = NULL, UpdatedBatchId = NULL WHERE ProductKey = -1;
UPDATE dw.DimProductCategory SET InsertedBatchId = NULL, UpdatedBatchId = NULL
    WHERE ProductCategoryKey = -1;
DELETE FROM etl.Batch;
COMMIT TRANSACTION;
"""


def reset_warehouse(settings: Settings) -> None:
    """Empty every data table of the test warehouse (schema and unknown members stay)."""
    assert_test_instance(settings)
    run_script(settings, WAREHOUSE_DB, _RESET_WAREHOUSE)


def main(argv: Sequence[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    commands = {
        "guard": assert_test_instance,
        "drop": drop_test_databases,
        "seed": seed_source,
        "reset-warehouse": reset_warehouse,
    }
    if len(args) != 1 or args[0] not in commands:
        print(f"usage: python -m support.fixture_db {{{'|'.join(commands)}}}", file=sys.stderr)
        return 3
    try:
        commands[args[0]](Settings.from_env())
    except NotATestInstanceError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main())
