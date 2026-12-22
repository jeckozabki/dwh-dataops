"""Post-deployment smoke tests: environment-agnostic and non-destructive.

Run after a deployment (test container, CI, UAT in M7) against whatever DWH_* points to.
They only read, except the last test, which runs the data-quality checks in their own ETL
batch (an etl.Batch row plus dq.CheckResult rows, the same as `dwh-etl dq`).
The window comes from SMOKE_FROM/SMOKE_TO, defaulting to the last successfully loaded batch
(skipped when nothing has been loaded yet, e.g. right after a first deployment).
"""

import os
import subprocess
import sys

import pytest

from support.db import Db

pytestmark = pytest.mark.smoke

PROCEDURES = [
    "etl.usp_StartBatch",
    "etl.usp_EndBatch",
    "etl.usp_StageSource",
    "etl.usp_LoadDimDate",
    "etl.usp_LoadDimProductCategory",
    "etl.usp_LoadDimProduct",
    "etl.usp_LoadFactInternetSales",
    "dq.usp_RunChecks",
]


@pytest.mark.parametrize("schema", ["stg", "dw", "etl", "dq", "deploy"])
def test_schema_exists(dwh: Db, schema: str) -> None:
    assert dwh.scalar("SELECT SCHEMA_ID(?)", schema) is not None


@pytest.mark.parametrize("procedure", PROCEDURES)
def test_procedure_exists(dwh: Db, procedure: str) -> None:
    assert dwh.scalar("SELECT OBJECT_ID(?, 'P')", procedure) is not None


@pytest.mark.parametrize("role", ["etl_executor", "dw_reader"])
def test_role_exists(dwh: Db, role: str) -> None:
    assert (
        dwh.scalar(
            "SELECT COUNT(*) FROM sys.database_principals WHERE type = 'R' AND name = ?", role
        )
        == 1
    )


@pytest.mark.parametrize(
    ("table", "key"),
    [
        ("dw.DimDate", "DateKey"),
        ("dw.DimProduct", "ProductKey"),
        ("dw.DimProductCategory", "ProductCategoryKey"),
    ],
)
def test_unknown_member_exists(dwh: Db, table: str, key: str) -> None:
    # Identifiers come from the fixed parameter list above.
    assert dwh.scalar(f"SELECT COUNT(*) FROM {table} WHERE {key} = -1") == 1


def test_source_is_reachable(dwh: Db) -> None:
    rows = dwh.rows(
        "SELECT OrderLineCount FROM dq.fnSourceInternetSales('1900-01-01', '9999-12-30')"
    )
    assert rows and rows[0][0] > 0


def test_no_batch_left_running(dwh: Db) -> None:
    assert dwh.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Running'") == 0


def test_data_quality_on_last_loaded_window(dwh: Db) -> None:
    window_from, window_to = os.environ.get("SMOKE_FROM"), os.environ.get("SMOKE_TO")
    if not (window_from and window_to):
        last = dwh.rows(
            "SELECT TOP (1) WindowFrom, WindowTo FROM etl.Batch b WHERE Status = 'Succeeded' "
            "AND EXISTS (SELECT 1 FROM etl.BatchStep s WHERE s.BatchId = b.BatchId "
            "AND s.StepName = 'load_fact_internet_sales') "
            # Batches older than the database itself came with a restore from production: they
            # loaded production's source, which this environment's source need not match.
            "AND b.StartedAtUtc >= (SELECT DATEADD(MINUTE, DATEDIFF(MINUTE, GETDATE(), "
            "GETUTCDATE()), create_date) FROM sys.databases WHERE name = DB_NAME()) "
            "ORDER BY BatchId DESC"
        )
        if not last:
            # Valid right after a first deployment or a restore: nothing has been loaded here.
            pytest.skip("nothing loaded yet; set SMOKE_FROM/SMOKE_TO to force a window")
        window_from, window_to = str(last[0][0]), str(last[0][1])
    result = subprocess.run(  # noqa: S603 - fixed interpreter and arguments
        [sys.executable, "-m", "dwh_etl", "dq", "--from", window_from, "--to", window_to],
        capture_output=True,
        text=True,
        timeout=600,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
