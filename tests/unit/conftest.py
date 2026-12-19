"""Shared fakes for unit tests: no database is touched."""

from __future__ import annotations

from datetime import date, datetime
from decimal import Decimal
from typing import Any

import pytest

from dwh_etl.db import BatchSummary, DqCheck, DqReport, SqlError, StepResult


def make_dq(error_names: tuple[str, ...] = ()) -> DqReport:
    names = ("duplicate_bk_dim_product_current", "reconcile_row_count", "reconcile_sales_amount")
    checks = tuple(
        DqCheck(
            check_name=n,
            severity="Error",
            passed=n not in error_names,
            failed_row_count=1 if n in error_names else 0,
            expected_value=Decimal("10") if n.startswith("reconcile") else None,
            actual_value=Decimal("9" if n in error_names else "10")
            if n.startswith("reconcile")
            else None,
            details=None,
        )
        for n in names
    )
    return DqReport(checks=checks, error_count=len(error_names))


class FakeWarehouse:
    """Scriptable Warehouse: records calls, fails where told to."""

    def __init__(
        self,
        *,
        fail_start: SqlError | None = None,
        fail_step: str | None = None,
        fail_dq: SqlError | None = None,
        fail_end: bool = False,
        fail_steps_query: bool = False,
        step_exception: BaseException | None = None,
        dq: DqReport | None = None,
    ) -> None:
        self.calls: list[tuple[Any, ...]] = []
        self.fail_start = fail_start
        self.fail_step = fail_step
        self.fail_dq = fail_dq
        self.fail_end = fail_end
        self.fail_steps_query = fail_steps_query
        self.step_exception = step_exception
        self.dq = dq or make_dq()
        self.closed = False

    def start_batch(self, window_from: date, window_to: date, runner_version: str) -> int:
        self.calls.append(("start", window_from, window_to, runner_version))
        if self.fail_start:
            raise self.fail_start
        return 42

    def run_step(self, procedure: str, batch_id: int, params: dict[str, Any] | None = None) -> None:
        self.calls.append(("step", procedure, batch_id, params))
        if self.step_exception is not None:
            raise self.step_exception
        if procedure == self.fail_step:
            raise SqlError("The INSERT statement conflicted with the CHECK constraint", 547)

    def run_dq_checks(self, batch_id: int) -> DqReport:
        self.calls.append(("dq", batch_id))
        if self.fail_dq:
            raise self.fail_dq
        return self.dq

    def end_batch(self, batch_id: int, status: str, error_message: str | None = None) -> None:
        self.calls.append(("end", batch_id, status, error_message))
        if self.fail_end:
            raise SqlError("connection lost")

    def batch_steps(self, batch_id: int) -> list[StepResult]:
        self.calls.append(("steps", batch_id))
        if self.fail_steps_query:
            raise SqlError("connection lost")
        return [StepResult("stage_source", "Succeeded", 10, 0, 0, 5, None, None)]

    def recent_batches(self, limit: int) -> list[BatchSummary]:
        self.calls.append(("recent", limit))
        return [
            BatchSummary(
                7,
                date(2013, 1, 1),
                date(2013, 12, 31),
                "Succeeded",
                datetime(2026, 12, 19, 10, 0),
                datetime(2026, 12, 19, 10, 1),
                6,
                0,
                100,
                None,
            ),
            BatchSummary(
                6,
                date(2014, 6, 1),
                date(2014, 6, 30),
                "Failed",
                datetime(2026, 12, 19, 9, 0),
                None,
                5,
                1,
                50,
                "step failed",
            ),
        ]

    def close(self) -> None:
        self.closed = True


@pytest.fixture
def env() -> dict[str, str]:
    return {
        "DWH_SQL_HOST": "db.example.test",
        "DWH_SQL_PORT": "14330",
        "DWH_SQL_USER": "etl_user",
        "DWH_SQL_PASSWORD": "not-a-real-password",
        "DWH_TRUST_SERVER_CERT": "true",
    }
