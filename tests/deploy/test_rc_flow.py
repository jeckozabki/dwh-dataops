"""Release candidate on RC end to end (brief §9.6 steps 3-8): scripts/rc.sh with a release package.

On a scratch database of the test instance, standing in for RC: a release package of this
commit against v0.3.1 (scripts/release-package.sh), RC put at the production version v0.3.1,
then deploy -> verify (ETL, DQ, rerun, reconciliation) -> sign-off refused before the rehearsal
-> rollback rehearsal -> sign-off -> reconciliation against a previous report.
"""

from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import pytest

from dwh_etl.config import Settings
from support import fixture_db
from support.db import Db

pytestmark = pytest.mark.deploy

REPO = Path(__file__).resolve().parents[2]
DB = "DwhDemoRcTest"
PREVIOUS = "v0.3.1"


def _run(
    args: list[str], env: dict[str, str], timeout: int = 900
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - fixed repository scripts
        args, cwd=REPO, env=env, capture_output=True, text=True, timeout=timeout, check=False
    )


@pytest.fixture(scope="module")
def package(tmp_path_factory: pytest.TempPathFactory) -> Path:
    if subprocess.run(  # noqa: S603
        ["git", "-C", str(REPO), "rev-parse", "--verify", "-q", f"{PREVIOUS}^{{commit}}"],  # noqa: S607
        capture_output=True,
        check=False,
    ).returncode:
        pytest.skip(f"the previous release tag {PREVIOUS} is not available")
    out = tmp_path_factory.mktemp("rc") / "package"
    env = {k: v for k, v in os.environ.items() if k != "CI_COMMIT_TAG"}
    result = _run([str(REPO / "scripts/release-package.sh"), str(out), "--previous", PREVIOUS], env)
    assert result.returncode == 0, result.stdout + result.stderr
    return out


@pytest.fixture(scope="module")
def env(
    test_instance: Settings, tmp_path_factory: pytest.TempPathFactory
) -> Iterator[dict[str, str]]:
    work = tmp_path_factory.mktemp("rc-run")
    values = {
        **os.environ,
        "RC_ENV": "test",
        "DWH_DATABASE": DB,
        "DEPLOY_ARCHIVE_DIR": str(work / "deployments"),
        "RC_OUT": str(work / "out"),
        "RC_ETL_FROM": "2024-01-01",
        "RC_ETL_TO": "2024-02-29",
        "GITLAB_USER_LOGIN": "release-manager",
    }
    fixture_db.drop_scratch_database(test_instance, DB)
    yield values
    fixture_db.drop_scratch_database(test_instance, DB)


@pytest.fixture(scope="module")
def db(test_instance: Settings) -> Db:
    return Db(test_instance, DB)


def _rc(
    env: dict[str, str], command: str, package: Path, **extra: str
) -> subprocess.CompletedProcess[str]:
    return _run([str(REPO / "scripts/rc.sh"), command, str(package)], {**env, **extra})


def _json(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def test_01_package_against_the_previous_release(package: Path) -> None:
    release = _json(package / "release.json")
    assert release["previous_release"] == PREVIOUS and release["previous_version"] == "0.3.1"
    assert (package / "forward.sql").is_file() and (package / "rollback.sql").is_file()


def test_02_an_empty_rc_needs_an_explicit_baseline(env: dict[str, str], package: Path) -> None:
    result = _rc(env, "deploy", package)
    assert result.returncode == 1 and "Set RC_ALLOW_BASELINE=true" in result.stderr


def test_03_rc_at_the_production_version(env: dict[str, str], package: Path, db: Db) -> None:
    result = _run(
        [
            str(REPO / "scripts/deploy.sh"),
            "test",
            "--dacpac",
            str(package / "previous/DwhDemo.dacpac"),
        ],
        env,
    )
    assert "baseline" in result.stdout, result.stdout + result.stderr
    assert db.scalar("SELECT TOP (1) DacVersion FROM deploy.DeploymentHistory") == "0.3.1"


def test_04_deploy_runs_the_package_forward_script(
    env: dict[str, str], package: Path, db: Db
) -> None:
    result = _rc(env, "deploy", package)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "the target's changes equal the release package's forward script" in result.stdout
    # The offline package re-defines the objects that read $(SourceDatabase); shown, tolerated.
    assert "Alter [etl].[usp_StageSource] (offline re-definition" in result.stdout
    version = _json(package / "release.json")["version"]
    assert (
        db.scalar(
            "SELECT TOP (1) DacVersion FROM deploy.DeploymentHistory ORDER BY DeploymentId DESC"
        )
        == version
    )


def test_05_verify(env: dict[str, str], package: Path) -> None:
    result = _rc(env, "verify", package)
    assert result.returncode == 0, result.stdout + result.stderr
    report = _json(Path(env["RC_OUT"]) / "rc-report.json")
    assert report["ok"] and all(c["passed"] for c in report["checks"])
    assert {c["check"] for c in report["checks"]} >= {
        "all data-quality checks passed",
        "rerun leaves the warehouse unchanged",
    }
    # Fixture windows A + B (tests/fixtures/expected_totals.json, worked out by hand).
    expected = _json(REPO / "tests/fixtures/expected_totals.json")["windows"]
    assert (
        report["totals"]["order_lines"]
        == expected["A"]["order_lines"] + expected["B"]["order_lines"]
    )
    assert "no previous RC report" in report["checks"][-1]["detail"]


def test_06_signoff_needs_a_rehearsal(env: dict[str, str], package: Path) -> None:
    result = _rc(env, "signoff", package)
    assert result.returncode == 1 and "no rollback rehearsal" in result.stderr


def test_07_rollback_rehearsal(env: dict[str, str], package: Path, db: Db) -> None:
    refused = _rc(env, "rehearse", package)
    assert refused.returncode == 1, "the rollback needs the typed database name"
    result = _rc(env, "rehearse", package, CONFIRM_DATABASE=DB)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "rolled back to the production version 0.3.1" in result.stdout
    actions = [
        r[0] for r in db.rows("SELECT Action FROM deploy.DeploymentHistory ORDER BY DeploymentId")
    ]
    assert actions[-3:] == ["deploy", "rollback", "deploy"]


def test_08_signoff(env: dict[str, str], package: Path) -> None:
    result = _rc(env, "signoff", package)
    assert result.returncode == 0, result.stdout + result.stderr
    version = _json(package / "release.json")["version"]
    root = Path(env["DEPLOY_ARCHIVE_DIR"]) / "test"
    signoff = _json(root / f"signoffs/v{version}.json")
    assert signoff["signed_off_by"] == "release-manager"
    assert (root / f"reports/v{version}.json").is_file(), "the baseline of the next release"


def test_09_totals_are_reconciled_with_the_previous_release(
    env: dict[str, str], package: Path
) -> None:
    """Pretend the previous release's RC report had other totals: verify fails until explained."""
    root = Path(env["DEPLOY_ARCHIVE_DIR"]) / "test"
    version = _json(package / "release.json")["version"]
    previous = _json(root / f"reports/v{version}.json")
    previous["tag"] = PREVIOUS
    previous["totals"]["orders"] += 1
    (root / "reports/v0.3.1.json").write_text(json.dumps(previous), encoding="utf-8")

    differs = _rc(env, "verify", package)
    assert differs.returncode == 1, differs.stdout + differs.stderr
    assert "1 differences: set RC_RECONCILIATION_NOTE" in differs.stdout
    explained = _rc(env, "verify", package, RC_RECONCILIATION_NOTE="test: one order expected")
    assert explained.returncode == 0, explained.stdout + explained.stderr
    report = _json(Path(env["RC_OUT"]) / "rc-report.json")
    assert report["reconciliation"]["differences"][0].startswith("orders:")
