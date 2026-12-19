from datetime import date

import pytest
from conftest import FakeWarehouse, make_dq

from dwh_etl.db import SqlError
from dwh_etl.pipeline import STEPS, ExitCode, run_dq_only, run_pipeline

FROM, TO = date(2013, 1, 1), date(2013, 12, 31)


def test_steps_run_in_documented_order() -> None:
    assert [s.procedure for s in STEPS] == [
        "etl.usp_StageSource",
        "etl.usp_LoadDimDate",
        "etl.usp_LoadDimProductCategory",
        "etl.usp_LoadDimProduct",
        "etl.usp_LoadFactInternetSales",
    ]


def test_success() -> None:
    wh = FakeWarehouse()
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.OK and result.status == "Succeeded"
    assert result.batch_id == 42 and result.failed_step is None and result.error is None
    kinds = [c[0] for c in wh.calls]
    assert kinds == ["start", "step", "step", "step", "step", "step", "dq", "end", "steps"]
    assert wh.calls[-2] == ("end", 42, "Succeeded", None)
    assert [c[1] for c in wh.calls if c[0] == "step"] == [s.procedure for s in STEPS]
    assert result.steps and result.steps[0].step_name == "stage_source"


def test_effective_date_only_passed_to_product_step() -> None:
    wh = FakeWarehouse()
    run_pipeline(wh, FROM, TO, effective_date=date(2026, 12, 20))
    params = {c[1]: c[3] for c in wh.calls if c[0] == "step"}
    assert params["etl.usp_LoadDimProduct"] == {"EffectiveDate": date(2026, 12, 20)}
    assert all(v is None for k, v in params.items() if k != "etl.usp_LoadDimProduct")


def test_no_effective_date_by_default() -> None:
    wh = FakeWarehouse()
    run_pipeline(wh, FROM, TO)
    assert all(c[3] is None for c in wh.calls if c[0] == "step")


def test_step_failure_stops_and_fails_batch() -> None:
    wh = FakeWarehouse(fail_step="etl.usp_LoadDimProduct")
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.STEP_FAILED and result.status == "Failed"
    assert result.failed_step == "load_dim_product"
    procs = [c[1] for c in wh.calls if c[0] == "step"]
    assert procs[-1] == "etl.usp_LoadDimProduct" and "etl.usp_LoadFactInternetSales" not in procs
    assert not any(c[0] == "dq" for c in wh.calls)
    end = next(c for c in wh.calls if c[0] == "end")
    assert end[2] == "Failed" and "load_dim_product" in end[3] and "547" in end[3]


def test_dq_failure_exit_2() -> None:
    wh = FakeWarehouse(dq=make_dq(("reconcile_row_count", "reconcile_sales_amount")))
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.DQ_FAILED and result.status == "Failed"
    end = next(c for c in wh.calls if c[0] == "end")
    assert end[2] == "Failed" and "2 data-quality check(s) failed" in end[3]
    assert "reconcile_row_count" in end[3]


def test_dq_execution_error_is_step_failure() -> None:
    wh = FakeWarehouse(fail_dq=SqlError("timeout"))
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.STEP_FAILED and result.failed_step == "run_dq_checks"


def test_start_failure_does_not_end_any_batch() -> None:
    wh = FakeWarehouse(fail_start=SqlError("Batch 7 is still Running.", 50002))
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.STEP_FAILED and result.status == "NotStarted"
    assert result.batch_id is None and "50002" in (result.error or "")
    assert [c[0] for c in wh.calls] == ["start"]


def test_end_batch_failure_after_success_is_reported() -> None:
    wh = FakeWarehouse(fail_end=True)
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.STEP_FAILED and result.status == "Failed"
    assert [c[2] for c in wh.calls if c[0] == "end"] == ["Succeeded", "Failed"]


def test_secondary_failure_keeps_original_error(caplog: pytest.LogCaptureFixture) -> None:
    wh = FakeWarehouse(fail_step="etl.usp_StageSource", fail_end=True)
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.STEP_FAILED
    assert "stage_source" in (result.error or "")
    assert "release it manually" in caplog.text


def test_step_query_failure_is_tolerated(caplog: pytest.LogCaptureFixture) -> None:
    wh = FakeWarehouse(fail_steps_query=True)
    result = run_pipeline(wh, FROM, TO)
    assert result.exit_code == ExitCode.OK and result.steps == []
    assert "could not read step results" in caplog.text


@pytest.mark.parametrize("exc", [RuntimeError("boom"), KeyboardInterrupt()])
def test_unexpected_exception_fails_batch_and_propagates(exc: BaseException) -> None:
    wh = FakeWarehouse(step_exception=exc)
    with pytest.raises(type(exc)):
        run_pipeline(wh, FROM, TO)
    end = next(c for c in wh.calls if c[0] == "end")
    assert end[2] == "Failed"


def test_dq_only_runs_no_load_steps() -> None:
    wh = FakeWarehouse()
    result = run_dq_only(wh, FROM, TO)
    assert result.exit_code == ExitCode.OK
    assert [c[0] for c in wh.calls] == ["start", "dq", "end", "steps"]
    assert "(dq)" in wh.calls[0][3]


def test_result_to_dict_is_json_ready() -> None:
    wh = FakeWarehouse(dq=make_dq(("reconcile_row_count",)))
    d = run_pipeline(wh, FROM, TO).to_dict()
    assert d["exit_code"] == 2 and d["window_from"] == "2013-01-01"
    failed = [c for c in d["dq"]["checks"] if not c["passed"]]
    assert failed == [
        {
            "check": "reconcile_row_count",
            "severity": "Error",
            "passed": False,
            "failed_rows": 1,
            "expected": "10",
            "actual": "9",
        }
    ]
    assert d["steps"][0]["step"] == "stage_source"
