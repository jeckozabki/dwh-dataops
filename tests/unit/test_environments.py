"""Environment model of scripts/lib.sh (brief §9.3, ADR 0007).

Several deployment environments share an instance (UAT 1 and UAT 2), so every environment maps
to an instance, a database, the name its history and archive use, and the server it must
report. These mappings guard every deployment and rollback.
"""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

LIB = Path(__file__).resolve().parents[2] / "scripts" / "lib.sh"


def _lib(expr: str, **env: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - fixed repository script
        ["bash", "-c", f'source "{LIB}"; {expr}'],  # noqa: S607
        capture_output=True,
        text=True,
        check=False,
        env={"PATH": os.environ["PATH"], **env},
    )


@pytest.mark.parametrize(
    ("env", "instance", "database", "history", "server"),
    [
        ("uat1", "uat", "DwhDemo", "uat", "sqlserver-uat"),
        ("uat", "uat", "DwhDemo", "uat", "sqlserver-uat"),
        ("uat2", "uat", "DwhDemo_UAT2", "uat2", "sqlserver-uat"),
        ("rc", "rc", "DwhDemo", "rc", "sqlserver-rc"),
        ("test", "test", "DwhDemo", "test", "sqlserver-test"),
    ],
)
def test_environment_mapping(
    env: str, instance: str, database: str, history: str, server: str
) -> None:
    out = _lib(
        f"env_instance {env}; env_database {env}; env_history_name {env}; "
        f"expected_server {env}; container_for {env}"
    )
    assert out.returncode == 0, out.stderr
    assert out.stdout.split() == [instance, database, history, server, f"dwh-sqlserver-{instance}"]


def test_test_environment_uses_the_scratch_database() -> None:
    out = _lib("env_database test", DWH_DATABASE="DwhDemoDeployTest")
    assert out.stdout.strip() == "DwhDemoDeployTest"


def test_named_environments_ignore_dwh_database() -> None:
    """uat2 is always DwhDemo_UAT2: a stray DWH_DATABASE must not redirect a deployment."""
    out = _lib("env_database uat2; env_database rc", DWH_DATABASE="DwhDemoDeployTest")
    assert out.stdout.split() == ["DwhDemo_UAT2", "DwhDemo"]


def test_profiles() -> None:
    out = _lib("for e in uat1 uat2 rc test; do basename $(deploy_profile $e); done")
    assert out.stdout.split() == [
        "uat.publish.xml",
        "uat.publish.xml",
        "rc.publish.xml",
        "ci.publish.xml",
    ]


@pytest.mark.parametrize("expr", ["env_instance prod", "env_database prod", "container_for prod"])
def test_unknown_environment_is_an_error(expr: str) -> None:
    out = _lib(f'x="$({expr})"; echo "not reached"')
    assert out.returncode != 0 and "unknown environment 'prod'" in out.stderr
    assert "not reached" not in out.stdout


def test_dev_has_no_deployments() -> None:
    out = _lib("deploy_profile dev")
    assert out.returncode != 0 and "dev uses scripts/publish.sh" in out.stderr
