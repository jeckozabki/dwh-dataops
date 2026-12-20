"""A failing step leaves the batch Failed and the warehouse unchanged; a rerun recovers."""

from typing import Any

import pytest

from dwh_etl.config import Settings
from dwh_etl.db import SqlServerWarehouse
from dwh_etl.pipeline import ExitCode, run_pipeline
from support.db import Db, load_windows, snapshot, window

pytestmark = pytest.mark.integration


def test_step_failure_rolls_back_and_rerun_recovers(
    clean_db: Settings, dwh: Db, source: Db, expected: dict[str, Any]
) -> None:
    load_windows(clean_db, expected, "A", "B")
    before = snapshot(dwh)

    # Bad source data the source itself would normally reject: quantity 0 on a window-B line.
    # The fact table's CK_FactInternetSales_OrderQuantity then fails the fact load mid-batch.
    source.execute(
        "ALTER TABLE Sales.SalesOrderDetail NOCHECK CONSTRAINT CK_SalesOrderDetail_OrderQty"
    )
    try:
        source.execute(
            "UPDATE Sales.SalesOrderDetail SET OrderQty = 0 WHERE SalesOrderDetailID = 16"
        )
        wh = SqlServerWarehouse.connect(clean_db)
        try:
            failed = run_pipeline(wh, *window(expected, "B"))
        finally:
            wh.close()
    finally:
        source.execute(
            "UPDATE Sales.SalesOrderDetail SET OrderQty = 1 WHERE SalesOrderDetailID = 16"
        )
        source.execute(
            "ALTER TABLE Sales.SalesOrderDetail WITH CHECK CHECK CONSTRAINT "
            "CK_SalesOrderDetail_OrderQty"
        )

    assert failed.exit_code == ExitCode.STEP_FAILED
    assert failed.failed_step == "load_fact_internet_sales"
    status, error = dwh.rows(
        "SELECT Status, ErrorMessage FROM etl.Batch WHERE BatchId = ?", failed.batch_id
    )[0]
    assert status == "Failed" and "load_fact_internet_sales" in error
    step = dwh.rows(
        "SELECT Status, ErrorNumber FROM etl.BatchStep WHERE BatchId = ? AND StepName = "
        "'load_fact_internet_sales'",
        failed.batch_id,
    )
    assert step == [("Failed", 547)]
    # The fact load's delete was rolled back: facts exactly as before the failed batch.
    assert snapshot(dwh)["facts"] == before["facts"]
    assert dwh.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Running'") == 0

    load_windows(clean_db, expected, "B")
    assert snapshot(dwh) == before
