import io
import json
from collections.abc import Callable

import pytest
from conftest import FakeWarehouse, make_dq

from dwh_etl.cli import main
from dwh_etl.config import Settings
from dwh_etl.db import ConnectionFailedError, SqlError, Warehouse

RUN = ["run", "--from", "2013-01-01", "--to", "2013-12-31"]


def connector(wh: FakeWarehouse) -> Callable[[Settings], Warehouse]:
    def connect(settings: Settings) -> Warehouse:
        connect.settings = settings  # type: ignore[attr-defined]
        return wh

    return connect


def run_cli(argv: list[str], env: dict[str, str], wh: FakeWarehouse) -> tuple[int, str]:
    out = io.StringIO()
    code = main(argv, env=env, connect=connector(wh), out=out)
    return code, out.getvalue()


def test_run_success_exit_0(env: dict[str, str]) -> None:
    wh = FakeWarehouse()
    code, out = run_cli(RUN, env, wh)
    assert code == 0
    assert "batch 42" in out and "status Succeeded" in out and "3/3 checks passed" in out
    assert wh.closed


def test_run_step_failure_exit_1(env: dict[str, str]) -> None:
    code, out = run_cli(RUN, env, FakeWarehouse(fail_step="etl.usp_LoadFactInternetSales"))
    assert code == 1 and "status Failed" in out and "load_fact_internet_sales" in out


def test_run_dq_failure_exit_2(env: dict[str, str]) -> None:
    code, out = run_cli(RUN, env, FakeWarehouse(dq=make_dq(("reconcile_sales_amount",))))
    assert code == 2
    assert "FAILED reconcile_sales_amount (Error) rows=1 expected=10 actual=9" in out


def test_run_json_output(env: dict[str, str]) -> None:
    code, out = run_cli([*RUN, "--json"], env, FakeWarehouse())
    data = json.loads(out)
    assert code == 0 and data["status"] == "Succeeded" and data["batch_id"] == 42


def test_effective_date_is_forwarded(env: dict[str, str]) -> None:
    wh = FakeWarehouse()
    run_cli([*RUN, "--effective-date", "2026-12-20"], env, wh)
    step = next(c for c in wh.calls if c[0] == "step" and c[1] == "etl.usp_LoadDimProduct")
    assert str(step[3]["EffectiveDate"]) == "2026-12-20"


def test_dq_command(env: dict[str, str]) -> None:
    wh = FakeWarehouse()
    code, _ = run_cli(["dq", "--from", "2013-01-01", "--to", "2013-01-31"], env, wh)
    assert code == 0 and not any(c[0] == "step" for c in wh.calls)


def test_status_text_and_json(env: dict[str, str]) -> None:
    code, out = run_cli(["status", "--limit", "2"], env, FakeWarehouse())
    assert code == 0 and "2013-01-01 .. 2013-12-31  Succeeded" in out and "step failed" in out
    code, out = run_cli(["status", "--json"], env, FakeWarehouse())
    data = json.loads(out)
    assert code == 0 and data[0]["batch_id"] == 7 and data[1]["ended_at_utc"] is None


@pytest.mark.parametrize(
    "argv",
    [
        [],
        ["run", "--from", "2013-13-01", "--to", "2013-12-31"],
        ["run", "--from", "2013-01-01"],
        ["bogus"],
        ["run", "--from", "2013-12-31", "--to", "2013-01-01"],
    ],
)
def test_usage_errors_exit_3_not_2(env: dict[str, str], argv: list[str]) -> None:
    wh = FakeWarehouse()
    code, _ = run_cli(argv, env, wh)
    assert code == 3 and wh.calls == []


def test_missing_configuration_exit_3(env: dict[str, str]) -> None:
    del env["DWH_SQL_PASSWORD"]
    code, _ = run_cli(RUN, env, FakeWarehouse())
    assert code == 3


def test_connection_failure_exit_3(env: dict[str, str]) -> None:
    def failing(settings: Settings) -> Warehouse:
        raise ConnectionFailedError("cannot connect", 18456)

    assert main(RUN, env=env, connect=failing, out=io.StringIO()) == 3


def test_settings_from_env_reach_connect(env: dict[str, str]) -> None:
    connect = connector(FakeWarehouse())
    main(RUN, env=env, connect=connect, out=io.StringIO())
    assert connect.settings.port == 14330  # type: ignore[attr-defined]


def test_sql_error_outside_pipeline_exit_1(env: dict[str, str]) -> None:
    wh = FakeWarehouse()
    wh.recent_batches = lambda limit: (_ for _ in ()).throw(SqlError("gone"))  # type: ignore[method-assign]
    code, _ = run_cli(["status"], env, wh)
    assert code == 1 and wh.closed


def test_unexpected_error_exit_1(env: dict[str, str]) -> None:
    code, _ = run_cli(RUN, env, FakeWarehouse(step_exception=RuntimeError("boom")))
    assert code == 1


def test_close_error_is_ignored(env: dict[str, str]) -> None:
    wh = FakeWarehouse()

    def bad_close() -> None:
        raise SqlError("already closed")

    wh.close = bad_close  # type: ignore[method-assign]
    code, _ = run_cli(RUN, env, wh)
    assert code == 0


def test_password_not_printed(env: dict[str, str], capsys: pytest.CaptureFixture[str]) -> None:
    code, out = run_cli(["--verbose", *RUN], env, FakeWarehouse())
    captured = capsys.readouterr()
    assert code == 0
    assert "not-a-real-password" not in out + captured.out + captured.err
