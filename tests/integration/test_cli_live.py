"""The installed CLI returns the documented exit codes against a real database."""

import os
import subprocess
import sys
from typing import Any

import pytest

from dwh_etl.config import Settings
from support.db import Db

pytestmark = pytest.mark.integration


def _cli(*args: str, **env_overrides: str) -> subprocess.CompletedProcess[str]:
    env = {**os.environ, **env_overrides}
    return subprocess.run(  # noqa: S603 - fixed interpreter and arguments
        [sys.executable, "-m", "dwh_etl", *args],
        env=env,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )


def _window(expected: dict[str, Any], name: str) -> list[str]:
    w = expected["windows"][name]
    return ["--from", w["window_from"], "--to", w["window_to"]]


def test_exit_codes(clean_db: Settings, dwh: Db, expected: dict[str, Any]) -> None:
    ok = _cli("run", *_window(expected, "A"), "--json")
    assert ok.returncode == 0, ok.stderr
    assert '"status": "Succeeded"' in ok.stdout

    # 2: data-quality failure (a fact row of the window lost after loading)
    dwh.execute(
        "DELETE TOP (1) FROM dw.FactInternetSales WHERE OrderDateKey BETWEEN 20240101 AND 20240131"
    )
    dq = _cli("dq", *_window(expected, "A"))
    assert dq.returncode == 2, dq.stdout + dq.stderr
    assert "FAILED reconcile_row_count" in dq.stdout

    # 1: another batch is still Running
    dwh.execute(
        "INSERT INTO etl.Batch (WindowFrom, WindowTo, RunnerVersion) VALUES ('2024-01-01', "
        "'2024-01-31', 'cli-test')"
    )
    busy = _cli("run", *_window(expected, "A"))
    assert busy.returncode == 1 and "50002" in busy.stderr
    dwh.execute(
        "UPDATE etl.Batch SET Status = 'Failed', EndedAtUtc = SYSUTCDATETIME() WHERE "
        "RunnerVersion = 'cli-test'"
    )

    # 3: connection failure (wrong password) and usage error
    assert _cli("status", DWH_SQL_PASSWORD="wrong-password").returncode == 3
    assert _cli("run", "--from", "2024-02-30", "--to", "2024-03-01").returncode == 3

    # recovery: rerun succeeds
    assert _cli("run", *_window(expected, "A")).returncode == 0
