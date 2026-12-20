"""ETL orchestration: run the T-SQL steps of one batch in order and decide the outcome."""

from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import date
from enum import IntEnum
from typing import Any

from dwh_etl import __version__
from dwh_etl.db import DqReport, SqlError, StepResult, Warehouse

log = logging.getLogger(__name__)


class ExitCode(IntEnum):
    OK = 0
    STEP_FAILED = 1
    DQ_FAILED = 2
    CONFIG_ERROR = 3


@dataclass(frozen=True)
class Step:
    name: str
    procedure: str
    takes_effective_date: bool = False


# Execution order matters: dimensions before facts, categories before products.
STEPS: tuple[Step, ...] = (
    Step("stage_source", "etl.usp_StageSource"),
    Step("load_dim_date", "etl.usp_LoadDimDate"),
    Step("load_dim_product_category", "etl.usp_LoadDimProductCategory"),
    Step("load_dim_product", "etl.usp_LoadDimProduct", takes_effective_date=True),
    Step("load_fact_internet_sales", "etl.usp_LoadFactInternetSales"),
)


@dataclass
class RunResult:
    window_from: date
    window_to: date
    batch_id: int | None = None
    status: str = "NotStarted"
    exit_code: ExitCode = ExitCode.STEP_FAILED
    failed_step: str | None = None
    error: str | None = None
    steps: list[StepResult] = field(default_factory=list)
    dq: DqReport | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "batch_id": self.batch_id,
            "window_from": self.window_from.isoformat(),
            "window_to": self.window_to.isoformat(),
            "status": self.status,
            "exit_code": int(self.exit_code),
            "failed_step": self.failed_step,
            "error": self.error,
            "steps": [
                {
                    "step": s.step_name,
                    "status": s.status,
                    "rows_inserted": s.rows_inserted,
                    "rows_updated": s.rows_updated,
                    "rows_deleted": s.rows_deleted,
                    "duration_ms": s.duration_ms,
                    "error_number": s.error_number,
                    "error_message": s.error_message,
                }
                for s in self.steps
            ],
            "dq": None
            if self.dq is None
            else {
                "error_count": self.dq.error_count,
                "checks": [
                    {
                        "check": c.check_name,
                        "severity": c.severity,
                        "passed": c.passed,
                        "failed_rows": c.failed_row_count,
                        "expected": None if c.expected_value is None else str(c.expected_value),
                        "actual": None if c.actual_value is None else str(c.actual_value),
                    }
                    for c in self.dq.checks
                ],
            },
        }


def _fail_batch(wh: Warehouse, result: RunResult, message: str) -> None:
    """Mark the batch Failed; never let a secondary error hide the original one."""
    result.status = "Failed"
    result.error = message
    if result.batch_id is None:
        return
    try:
        wh.end_batch(result.batch_id, "Failed", message)
    except SqlError as exc:
        log.error(
            "could not mark batch %s as Failed (%s); release it manually with "
            "EXEC etl.usp_EndBatch @BatchId = %s, @Status = 'Failed'",
            result.batch_id,
            exc,
            result.batch_id,
        )


def _collect_steps(wh: Warehouse, result: RunResult) -> None:
    if result.batch_id is None:
        return
    try:
        result.steps = wh.batch_steps(result.batch_id)
    except SqlError as exc:
        log.warning("could not read step results for batch %s: %s", result.batch_id, exc)


def _run(
    wh: Warehouse,
    window_from: date,
    window_to: date,
    steps: tuple[Step, ...],
    effective_date: date | None,
    runner_version: str,
) -> RunResult:
    result = RunResult(window_from=window_from, window_to=window_to)
    try:
        result.batch_id = wh.start_batch(window_from, window_to, runner_version)
    except SqlError as exc:
        result.status = "NotStarted"
        result.error = str(exc)
        log.error("could not start batch: %s", exc)
        return result

    result.status = "Running"
    log.info("batch %s started for %s .. %s", result.batch_id, window_from, window_to)

    try:
        for step in steps:
            params = (
                {"EffectiveDate": effective_date}
                if step.takes_effective_date and effective_date
                else None
            )
            log.info("step %s (%s)", step.name, step.procedure)
            try:
                wh.run_step(step.procedure, result.batch_id, params)
            except SqlError as exc:
                result.failed_step = step.name
                log.error("step %s failed: %s", step.name, exc)
                _fail_batch(wh, result, f"step {step.name} failed: {exc}")
                result.exit_code = ExitCode.STEP_FAILED
                return result

        log.info("step run_dq_checks (dq.usp_RunChecks)")
        try:
            result.dq = wh.run_dq_checks(result.batch_id)
        except SqlError as exc:
            result.failed_step = "run_dq_checks"
            log.error("data-quality checks could not run: %s", exc)
            _fail_batch(wh, result, f"step run_dq_checks failed: {exc}")
            result.exit_code = ExitCode.STEP_FAILED
            return result

        if result.dq.error_count > 0:
            failed = [
                c.check_name for c in result.dq.checks if not c.passed and c.severity == "Error"
            ]
            message = f"{result.dq.error_count} data-quality check(s) failed: {', '.join(failed)}"
            log.error(message)
            _fail_batch(wh, result, message)
            result.exit_code = ExitCode.DQ_FAILED
            return result

        try:
            wh.end_batch(result.batch_id, "Succeeded")
        except SqlError as exc:
            log.error("could not mark batch %s as Succeeded: %s", result.batch_id, exc)
            _fail_batch(wh, result, f"could not end batch: {exc}")
            result.exit_code = ExitCode.STEP_FAILED
            return result

        result.status = "Succeeded"
        result.exit_code = ExitCode.OK
        log.info("batch %s succeeded", result.batch_id)
        return result
    except KeyboardInterrupt:
        _fail_batch(wh, result, "interrupted by user")
        result.exit_code = ExitCode.STEP_FAILED
        raise
    except Exception as exc:
        # Never leave a batch Running: it would block every later batch.
        _fail_batch(wh, result, f"unexpected error: {type(exc).__name__}: {exc}")
        result.exit_code = ExitCode.STEP_FAILED
        raise
    finally:
        _collect_steps(wh, result)


def run_pipeline(
    wh: Warehouse,
    window_from: date,
    window_to: date,
    effective_date: date | None = None,
    runner_version: str = f"dwh-etl {__version__}",
) -> RunResult:
    """Run a full ETL batch: all load steps followed by the data-quality checks."""
    return _run(wh, window_from, window_to, STEPS, effective_date, runner_version)


def run_dq_only(
    wh: Warehouse,
    window_from: date,
    window_to: date,
    runner_version: str = f"dwh-etl {__version__} (dq)",
) -> RunResult:
    """Run only the data-quality checks for a window, in their own batch (e.g. smoke tests)."""
    return _run(wh, window_from, window_to, (), None, runner_version)
