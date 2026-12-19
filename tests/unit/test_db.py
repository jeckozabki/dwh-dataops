from datetime import date, datetime
from decimal import Decimal
from typing import Any

import mssql_python
import pytest

from dwh_etl import db
from dwh_etl.config import Settings
from dwh_etl.db import ConnectionFailedError, SqlError, SqlServerWarehouse, translate_error


class DriverError(mssql_python.ProgrammingError):
    def __init__(self, ddbc: str, native: int) -> None:
        Exception.__init__(self, ddbc)
        self.ddbc_error = ddbc
        self.native_error = native


class FakeCursor:
    def __init__(self, conn: "FakeConnection") -> None:
        self.conn = conn
        self.closed = False
        self._sets: list[list[tuple[Any, ...]]] = []

    def execute(self, sql: str, params: tuple[Any, ...]) -> None:
        self.conn.executed.append((sql, params))
        if self.conn.fail_with is not None:
            raise self.conn.fail_with
        self._sets = [list(s) for s in self.conn.result_sets]

    def fetchone(self) -> tuple[Any, ...] | None:
        return self._sets[0].pop(0) if self._sets and self._sets[0] else None

    def fetchall(self) -> list[tuple[Any, ...]]:
        rows, self._sets[0] = self._sets[0], []
        return rows

    def nextset(self) -> bool:
        self._sets.pop(0)
        return bool(self._sets)

    def close(self) -> None:
        self.closed = True
        self.conn.closed_cursors += 1


class FakeConnection:
    def __init__(self, result_sets: list[list[tuple[Any, ...]]] | None = None) -> None:
        self.result_sets = result_sets or [[]]
        self.executed: list[tuple[str, tuple[Any, ...]]] = []
        self.fail_with: Exception | None = None
        self.closed_cursors = 0
        self.closed = False

    def cursor(self) -> FakeCursor:
        return FakeCursor(self)

    def close(self) -> None:
        self.closed = True


def test_translate_error_extracts_server_message_and_number() -> None:
    err = translate_error(
        DriverError(
            "Executing parameters: [Microsoft][ODBC Driver 18 for SQL Server]"
            "[SQL Server]Batch 7 is still Running.",
            50002,
        )
    )
    assert err.message == "Batch 7 is still Running." and err.number == 50002
    assert str(err) == "SQL error 50002: Batch 7 is still Running."


def test_translate_error_without_number() -> None:
    err = translate_error(RuntimeError("plain failure"))
    assert err.number is None and str(err) == "plain failure"


def test_start_batch_binds_iso_dates_and_returns_id() -> None:
    conn = FakeConnection([[(42,)]])
    wh = SqlServerWarehouse(conn)
    assert wh.start_batch(date(2013, 1, 1), date(2013, 12, 31), "test") == 42
    sql, params = conn.executed[0]
    assert "etl.usp_StartBatch" in sql and "OUTPUT" in sql
    assert params == ("2013-01-01", "2013-12-31", "test") and conn.closed_cursors == 1


def test_start_batch_without_id_raises() -> None:
    with pytest.raises(SqlError, match="did not return a batch id"):
        SqlServerWarehouse(FakeConnection([[(None,)]])).start_batch(
            date(2013, 1, 1), date(2013, 1, 2), "t"
        )


def test_run_step_builds_named_parameters() -> None:
    conn = FakeConnection()
    SqlServerWarehouse(conn).run_step(
        "etl.usp_LoadDimProduct", 7, {"EffectiveDate": date(2026, 12, 20)}
    )
    sql, params = conn.executed[0]
    assert sql == "SET NOCOUNT ON; EXEC etl.usp_LoadDimProduct @BatchId = ?, @EffectiveDate = ?;"
    assert params == (7, "2026-12-20")


def test_run_step_rejects_unknown_procedure_and_bad_parameter() -> None:
    wh = SqlServerWarehouse(FakeConnection())
    with pytest.raises(ValueError, match="not an allowed"):
        wh.run_step("dbo.DropEverything", 1)
    with pytest.raises(ValueError, match="invalid parameter"):
        wh.run_step("etl.usp_StageSource", 1, {"x; DROP TABLE y": 1})


def test_driver_error_becomes_sql_error_and_cursor_is_closed() -> None:
    conn = FakeConnection()
    conn.fail_with = DriverError("[SQL Server]The INSERT statement conflicted", 547)
    with pytest.raises(SqlError) as info:
        SqlServerWarehouse(conn).run_step("etl.usp_StageSource", 1)
    assert info.value.number == 547 and conn.closed_cursors == 1


def test_run_dq_checks_reads_both_result_sets() -> None:
    rows = [
        ("reconcile_row_count", "Error", False, 1, Decimal("10"), Decimal("9"), "d"),
        ("orphan_fact_product", "Error", True, 0, None, None, None),
    ]
    conn = FakeConnection([rows, [(1,)]])
    report = SqlServerWarehouse(conn).run_dq_checks(5)
    assert report.error_count == 1 and len(report.checks) == 2
    assert report.checks[0].passed is False and report.checks[0].actual_value == Decimal("9")
    assert conn.executed[0][1] == (5,)


def test_run_dq_checks_missing_error_count_raises() -> None:
    with pytest.raises(SqlError, match="error count"):
        SqlServerWarehouse(FakeConnection([[]])).run_dq_checks(5)


def test_end_batch_truncates_long_message() -> None:
    conn = FakeConnection()
    SqlServerWarehouse(conn).end_batch(3, "Failed", "x" * 5000)
    assert conn.executed[0][1] == (3, "Failed", "x" * 4000)


def test_batch_steps_and_recent_batches_map_rows() -> None:
    conn = FakeConnection([[("stage_source", "Succeeded", 1, 2, 3, 4, None, None)]])
    steps = SqlServerWarehouse(conn).batch_steps(9)
    assert steps[0].step_name == "stage_source" and steps[0].rows_deleted == 3
    summary = (
        1,
        date(2013, 1, 1),
        date(2013, 1, 2),
        "Succeeded",
        datetime(2026, 1, 1),
        None,
        6,
        0,
        10,
        None,
    )
    conn = FakeConnection([[summary]])
    batches = SqlServerWarehouse(conn).recent_batches(5)
    assert batches[0].batch_id == 1 and conn.executed[0][1] == (5,)


def test_close_closes_connection() -> None:
    conn = FakeConnection()
    SqlServerWarehouse(conn).close()
    assert conn.closed


def test_connect_uses_settings(monkeypatch: pytest.MonkeyPatch, env: dict[str, str]) -> None:
    seen: dict[str, Any] = {}

    def fake_connect(cs: str, autocommit: bool, timeout: int) -> FakeConnection:
        seen.update(cs=cs, autocommit=autocommit, timeout=timeout)
        return FakeConnection()

    monkeypatch.setattr(db.mssql_python, "connect", fake_connect)
    SqlServerWarehouse.connect(Settings.from_env(env))
    assert (
        seen["autocommit"] is True
        and seen["timeout"] == 15
        and "Server=db.example.test,14330" in seen["cs"]
    )


def test_connect_failure_hides_password(
    monkeypatch: pytest.MonkeyPatch, env: dict[str, str]
) -> None:
    def fake_connect(cs: str, autocommit: bool, timeout: int) -> FakeConnection:
        raise DriverError("[SQL Server]Login failed for user 'etl_user'.", 18456)

    monkeypatch.setattr(db.mssql_python, "connect", fake_connect)
    with pytest.raises(ConnectionFailedError) as info:
        SqlServerWarehouse.connect(Settings.from_env(env))
    assert info.value.number == 18456 and "Login failed" in str(info.value)
    assert "not-a-real-password" not in str(info.value)
