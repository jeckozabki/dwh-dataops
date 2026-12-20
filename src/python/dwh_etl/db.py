"""Database access for the runner: a small protocol plus its SQL Server implementation."""

from __future__ import annotations

import re
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import date, datetime
from decimal import Decimal
from typing import Any, Protocol

import mssql_python

from dwh_etl.config import Settings

# Only these procedures may be executed by name (names are interpolated into SQL text).
ALLOWED_PROCEDURES = frozenset(
    {
        "etl.usp_StageSource",
        "etl.usp_LoadDimDate",
        "etl.usp_LoadDimProductCategory",
        "etl.usp_LoadDimProduct",
        "etl.usp_LoadFactInternetSales",
    }
)
_PARAM_NAME = re.compile(r"^[A-Za-z][A-Za-z0-9_]*$")


class SqlError(Exception):
    """A database call failed. ``number`` is the SQL Server error number when known."""

    def __init__(self, message: str, number: int | None = None) -> None:
        super().__init__(message)
        self.message = message
        self.number = number

    def __str__(self) -> str:
        return f"SQL error {self.number}: {self.message}" if self.number else self.message


class ConnectionFailedError(SqlError):
    """The initial connection could not be established (maps to exit code 3)."""


@dataclass(frozen=True)
class StepResult:
    step_name: str
    status: str
    rows_inserted: int
    rows_updated: int
    rows_deleted: int
    duration_ms: int | None
    error_number: int | None
    error_message: str | None


@dataclass(frozen=True)
class DqCheck:
    check_name: str
    severity: str
    passed: bool
    failed_row_count: int
    expected_value: Decimal | None
    actual_value: Decimal | None
    details: str | None


@dataclass(frozen=True)
class DqReport:
    checks: tuple[DqCheck, ...]
    error_count: int


@dataclass(frozen=True)
class BatchSummary:
    batch_id: int
    window_from: date
    window_to: date
    status: str
    started_at_utc: datetime
    ended_at_utc: datetime | None
    step_count: int
    failed_steps: int
    rows_inserted: int
    error_message: str | None


class Warehouse(Protocol):
    """Operations the pipeline needs from the warehouse."""

    def start_batch(self, window_from: date, window_to: date, runner_version: str) -> int: ...

    def run_step(
        self, procedure: str, batch_id: int, params: dict[str, Any] | None = None
    ) -> None: ...

    def run_dq_checks(self, batch_id: int) -> DqReport: ...

    def end_batch(self, batch_id: int, status: str, error_message: str | None = None) -> None: ...

    def batch_steps(self, batch_id: int) -> list[StepResult]: ...

    def recent_batches(self, limit: int) -> list[BatchSummary]: ...

    def close(self) -> None: ...


def translate_error(exc: Exception) -> SqlError:
    """Turn a driver exception into SqlError with the SQL Server message and error number."""
    number = getattr(exc, "native_error", None)
    raw = str(getattr(exc, "ddbc_error", "") or exc)
    # The server's own message follows the last "[SQL Server]" marker.
    message = raw.rsplit("[SQL Server]", 1)[-1].strip() or raw
    return SqlError(message, number if isinstance(number, int) and number > 0 else None)


@contextmanager
def driver_errors() -> Iterator[None]:
    """Translate any driver exception raised inside the block into SqlError."""
    try:
        yield
    except mssql_python.Error as exc:
        raise translate_error(exc) from None


class SqlServerWarehouse:
    """Warehouse over an mssql-python connection (autocommit: procedures own their transactions)."""

    def __init__(self, connection: Any) -> None:
        self._conn = connection

    @classmethod
    def connect(cls, settings: Settings) -> SqlServerWarehouse:
        try:
            conn = mssql_python.connect(
                settings.connection_string(), autocommit=True, timeout=settings.login_timeout
            )
        except mssql_python.Error as exc:
            err = translate_error(exc)
            raise ConnectionFailedError(
                f"cannot connect to {settings.describe()}: {err.message}", err.number
            ) from None
        return cls(conn)

    def _execute(self, sql: str, params: tuple[Any, ...] = ()) -> Any:
        with driver_errors():
            cursor = self._conn.cursor()
            try:
                cursor.execute(sql, params)
            except BaseException:
                cursor.close()
                raise
        return cursor

    def start_batch(self, window_from: date, window_to: date, runner_version: str) -> int:
        cursor = self._execute(
            "SET NOCOUNT ON; DECLARE @BatchId INT; "
            "EXEC etl.usp_StartBatch @WindowFrom = ?, @WindowTo = ?, @RunnerVersion = ?, "
            "@BatchId = @BatchId OUTPUT; SELECT @BatchId;",
            (window_from.isoformat(), window_to.isoformat(), runner_version),
        )
        try:
            with driver_errors():
                row = cursor.fetchone()
        finally:
            cursor.close()
        if row is None or row[0] is None:
            raise SqlError("etl.usp_StartBatch did not return a batch id")
        return int(row[0])

    def run_step(self, procedure: str, batch_id: int, params: dict[str, Any] | None = None) -> None:
        if procedure not in ALLOWED_PROCEDURES:
            raise ValueError(f"procedure {procedure!r} is not an allowed ETL step")
        extra = params or {}
        for name in extra:
            if not _PARAM_NAME.match(name):
                raise ValueError(f"invalid parameter name {name!r}")
        assignments = ", ".join(["@BatchId = ?", *(f"@{name} = ?" for name in extra)])
        values = (batch_id, *(v.isoformat() if isinstance(v, date) else v for v in extra.values()))
        # Procedure and parameter names are validated above; values are bound parameters.
        sql = f"SET NOCOUNT ON; EXEC {procedure} {assignments};"
        self._execute(sql, values).close()

    def run_dq_checks(self, batch_id: int) -> DqReport:
        cursor = self._execute(
            "SET NOCOUNT ON; DECLARE @ErrorCount INT; "
            "EXEC dq.usp_RunChecks @BatchId = ?, @ErrorCount = @ErrorCount OUTPUT; "
            "SELECT @ErrorCount;",
            (batch_id,),
        )
        try:
            with driver_errors():
                rows = cursor.fetchall()
                has_count = cursor.nextset()
                row = cursor.fetchone() if has_count else None
        finally:
            cursor.close()
        if not has_count:
            raise SqlError("dq.usp_RunChecks did not return an error count")
        checks = tuple(
            DqCheck(
                check_name=r[0],
                severity=r[1],
                passed=bool(r[2]),
                failed_row_count=int(r[3]),
                expected_value=r[4],
                actual_value=r[5],
                details=r[6],
            )
            for r in rows
        )
        error_count = int(row[0]) if row is not None and row[0] is not None else 0
        return DqReport(checks=checks, error_count=error_count)

    def end_batch(self, batch_id: int, status: str, error_message: str | None = None) -> None:
        self._execute(
            "SET NOCOUNT ON; EXEC etl.usp_EndBatch @BatchId = ?, @Status = ?, @ErrorMessage = ?;",
            (batch_id, status, error_message[:4000] if error_message else None),
        ).close()

    def batch_steps(self, batch_id: int) -> list[StepResult]:
        cursor = self._execute(
            "SELECT StepName, Status, RowsInserted, RowsUpdated, RowsDeleted, "
            "DATEDIFF(MILLISECOND, StartedAtUtc, EndedAtUtc), ErrorNumber, ErrorMessage "
            "FROM etl.BatchStep WHERE BatchId = ? ORDER BY BatchStepId;",
            (batch_id,),
        )
        try:
            with driver_errors():
                return [StepResult(*row) for row in cursor.fetchall()]
        finally:
            cursor.close()

    def recent_batches(self, limit: int) -> list[BatchSummary]:
        cursor = self._execute(
            "SELECT TOP (?) BatchId, WindowFrom, WindowTo, Status, StartedAtUtc, EndedAtUtc, "
            "StepCount, FailedSteps, COALESCE(RowsInserted, 0), ErrorMessage "
            "FROM etl.vBatchSummary ORDER BY BatchId DESC;",
            (limit,),
        )
        try:
            with driver_errors():
                return [BatchSummary(*row) for row in cursor.fetchall()]
        finally:
            cursor.close()

    def close(self) -> None:
        with driver_errors():
            self._conn.close()
