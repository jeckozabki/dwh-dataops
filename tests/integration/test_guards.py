"""Batch-control procedures reject invalid use with their documented error numbers."""

from datetime import date

import pytest

from dwh_etl.config import Settings
from dwh_etl.db import SqlError, SqlServerWarehouse
from support.db import Db

pytestmark = pytest.mark.integration

D1, D2 = date(2024, 1, 1), date(2024, 1, 31)


def _error(fn: object, *args: object) -> int | None:
    with pytest.raises(SqlError) as info:
        fn(*args)  # type: ignore[operator]
    return info.value.number


def test_invalid_window_50001(clean_db: Settings, wh: SqlServerWarehouse) -> None:
    assert _error(wh.start_batch, D2, D1, "guard-test") == 50001


def test_second_running_batch_50002(clean_db: Settings, wh: SqlServerWarehouse, dwh: Db) -> None:
    first = wh.start_batch(D1, D2, "guard-test")
    assert _error(wh.start_batch, D1, D2, "guard-test") == 50002
    wh.end_batch(first, "Failed", "guard test")
    assert dwh.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Running'") == 0


def test_invalid_status_50003(clean_db: Settings, wh: SqlServerWarehouse) -> None:
    batch = wh.start_batch(D1, D2, "guard-test")
    assert _error(wh.end_batch, batch, "Done") == 50003
    wh.end_batch(batch, "Failed", "guard test")


def test_end_finished_batch_50004(clean_db: Settings, wh: SqlServerWarehouse) -> None:
    batch = wh.start_batch(D1, D2, "guard-test")
    wh.end_batch(batch, "Succeeded")
    assert _error(wh.end_batch, batch, "Failed") == 50004


def test_step_on_finished_batch_50005(clean_db: Settings, wh: SqlServerWarehouse, dwh: Db) -> None:
    batch = wh.start_batch(D1, D2, "guard-test")
    wh.end_batch(batch, "Succeeded")
    assert _error(wh.run_step, "etl.usp_StageSource", batch) == 50005
    assert dwh.scalar("SELECT COUNT(*) FROM stg.InternetSales") == 0
