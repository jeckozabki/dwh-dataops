"""scripts/deploy.sh and scripts/rollback.sh on a disposable instance (brief §10).

Scenario, on a scratch database of the sqlserver-test container:
  baseline deploy of the current project -> ETL load -> deploy a reversible candidate
  (new column, new view, changed view and procedure) -> roll back: schema equals the base
  again and the loaded data is unchanged. Irreversible changes are blocked (exit 4), drift is
  refused, rollbacks need confirmation, and a baseline rollback drops the database.
Candidates are the current project plus tests/fixtures/rollback/*.patch.
"""

from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import mssql_python
import pytest

from dwh_etl.config import Settings
from support import fixture_db
from support.db import Db, snapshot

pytestmark = pytest.mark.deploy

REPO = Path(__file__).resolve().parents[2]
BASE_DACPAC = REPO / "artifacts" / "dacpac" / "DwhDemo.dacpac"
DB = "DwhDemoDeployTest"
CANDIDATE_VERSIONS = {"reversible": "99.0.1", "irreversible": "99.0.2"}
BASELINE_DB = "DwhDemoBaselineTest"


def _run(
    args: list[str], env: dict[str, str], timeout: int = 600
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - fixed repository scripts
        args, cwd=REPO, env=env, capture_output=True, text=True, timeout=timeout, check=False
    )


@pytest.fixture(scope="module")
def candidates(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Path]:
    out = tmp_path_factory.mktemp("candidates")
    built = {}
    for kind in ("reversible", "irreversible"):
        result = _run(
            [
                "scripts/build-candidate.sh",
                f"tests/fixtures/rollback/{kind}.patch",
                str(out / kind),
                CANDIDATE_VERSIONS[kind],
            ],
            dict(os.environ),
        )
        assert result.returncode == 0, result.stdout + result.stderr
        built[kind] = out / kind / "DwhDemo.dacpac"
    return built


@pytest.fixture(scope="module")
def env(
    test_instance: Settings, tmp_path_factory: pytest.TempPathFactory
) -> Iterator[dict[str, str]]:
    assert BASE_DACPAC.exists(), "run make build first"
    archive = tmp_path_factory.mktemp("deployments")
    values = {**os.environ, "DWH_DATABASE": DB, "DEPLOY_ARCHIVE_DIR": str(archive)}
    for name in fixture_db.SCRATCH_DATABASES:
        fixture_db.drop_scratch_database(test_instance, name)
    yield values
    for name in fixture_db.SCRATCH_DATABASES:
        fixture_db.drop_scratch_database(test_instance, name)


@pytest.fixture(scope="module")
def db(test_instance: Settings) -> Db:
    return Db(test_instance, DB)


@pytest.fixture(scope="module")
def base_version() -> str:
    """DacVersion of the project as built (artifacts/dacpac), read from the dacpac itself."""
    info = _run(
        ["uv", "run", "python", "scripts/deploytool.py", "dacinfo", str(BASE_DACPAC)],
        dict(os.environ),
    )
    assert info.returncode == 0, info.stderr
    version: str = json.loads(info.stdout)["version"]
    assert version
    return version


def _deploy(env: dict[str, str], *extra: str) -> subprocess.CompletedProcess[str]:
    return _run(["scripts/deploy.sh", "test", *extra], env)


def _latest_manifest(env: dict[str, str], action: str = "deploy") -> dict[str, Any]:
    root = Path(env["DEPLOY_ARCHIVE_DIR"]) / "test"
    manifests = sorted(root.glob("*/deployment.json"), key=lambda p: p.stat().st_mtime)
    found: list[dict[str, Any]] = [json.loads(p.read_text()) for p in manifests]
    return [m for m in found if m["action"] == action][-1]


def _reader_schemas(db: Db) -> set[str]:
    """Schemas the dw_reader role may SELECT from (schema-level grants)."""
    rows = db.rows(
        "SELECT s.name FROM sys.database_permissions AS p "
        "JOIN sys.schemas AS s ON s.schema_id = p.major_id "
        "JOIN sys.database_principals AS r ON r.principal_id = p.grantee_principal_id "
        "WHERE p.class = 3 AND p.permission_name = 'SELECT' AND p.state = 'G' "
        "AND r.name = 'dw_reader'"
    )
    return {r[0] for r in rows}


def _history(db: Db) -> list[tuple[Any, ...]]:
    return db.rows(
        "SELECT Action, Status, SchemaApplied, DacVersion, PreviousDacVersion, Reversible "
        "FROM deploy.DeploymentHistory ORDER BY DeploymentId"
    )


def test_01_baseline_deployment(env: dict[str, str], db: Db, base_version: str) -> None:
    result = _deploy(env)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "baseline deployment" in result.stdout
    m = _latest_manifest(env)
    assert m["baseline"] is True and m["status"] == "Succeeded" and m["reversible"] is True
    archive = Path(m["archive"])
    for name in (
        "DwhDemo.dacpac",
        "deploy-report.xml",
        "deploy.sql",
        "rollback.sql",
        "deployment.json",
    ):
        assert (archive / name).exists(), name
    assert "DROP DATABASE" in (archive / "rollback.sql").read_text()
    assert _history(db) == [("deploy", "Succeeded", True, base_version, None, True)]
    # Load data, as an environment would have before the next deployment.
    load = _run(["uv", "run", "dwh-etl", "run", "--from", "2024-01-01", "--to", "2024-02-29"], env)
    assert load.returncode == 0, load.stderr


def test_02_same_version_is_a_no_op(env: dict[str, str], db: Db) -> None:
    result = _deploy(env)
    assert result.returncode == 0 and "nothing to do" in result.stdout
    assert len(_history(db)) == 1


def test_03_irreversible_change_is_blocked(
    env: dict[str, str], db: Db, candidates: dict[str, Path]
) -> None:
    before = snapshot(db)
    result = _deploy(env, "--dacpac", str(candidates["irreversible"]))
    assert result.returncode == 4, result.stdout + result.stderr
    assert "IRREVERSIBLE" in result.stdout and "Color" in result.stdout
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Color')") == 30  # still NVARCHAR(15)
    assert snapshot(db) == before and len(_history(db)) == 1


def test_04_reversible_deploy_and_rollback(
    env: dict[str, str], db: Db, candidates: dict[str, Path], base_version: str
) -> None:
    before = snapshot(db)
    batches_before = db.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Succeeded'")

    result = _deploy(env, "--dacpac", str(candidates["reversible"]))
    assert result.returncode == 0, result.stdout + result.stderr
    m = _latest_manifest(env)
    cand = CANDIDATE_VERSIONS["reversible"]
    assert (m["version"], m["previous_version"], m["reversible"]) == (cand, base_version, True)
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is not None
    assert db.scalar("SELECT OBJECT_ID('dw.vProductGrade', 'V')") is not None
    # Permissions: the candidate revokes SELECT on dq from dw_reader and grants SELECT on stg.
    assert _reader_schemas(db) == {"dw", "stg"}
    assert "(candidate)" in db.scalar("SELECT OBJECT_DEFINITION(OBJECT_ID('etl.usp_EndBatch'))")
    discards = json.loads((Path(m["archive"]) / "rollback-discards.json").read_text())
    assert any("[dw].[DimProduct].[Grade]" in d for d in discards)
    db.execute("UPDATE dw.DimProduct SET Grade = N'A' WHERE ProductBK = 771")  # lost on rollback

    refused = _run(["scripts/rollback.sh", "test", m["ref"]], env)
    assert refused.returncode != 0 and "--confirm" in refused.stderr
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is not None

    rolled = _run(
        ["scripts/rollback.sh", "test", m["ref"], "--confirm"], {**env, "CONFIRM_DATABASE": DB}
    )
    assert rolled.returncode == 0, rolled.stdout + rolled.stderr
    assert f"target equals version {base_version}" in rolled.stdout
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is None
    assert db.scalar("SELECT OBJECT_ID('dw.vProductGrade', 'V')") is None
    assert _reader_schemas(db) == {"dw", "dq"}, "the rollback must restore the role permissions"
    assert "(candidate)" not in db.scalar("SELECT OBJECT_DEFINITION(OBJECT_ID('etl.usp_EndBatch'))")
    assert snapshot(db) == before, "data loaded before the deployment must survive the rollback"
    assert db.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Succeeded'") >= batches_before
    assert [h[:5] for h in _history(db)] == [
        ("deploy", "Succeeded", True, base_version, None),
        ("deploy", "Succeeded", True, cand, base_version),
        ("rollback", "Succeeded", True, base_version, cand),
    ]
    again = _run(
        ["scripts/rollback.sh", "test", m["ref"], "--confirm"], {**env, "CONFIRM_DATABASE": DB}
    )
    assert again.returncode != 0 and "not the current version" in again.stderr


def test_05_redeploy_after_rollback(
    env: dict[str, str], db: Db, candidates: dict[str, Path], base_version: str
) -> None:
    """After a rollback the environment is at the previous version and can be deployed again."""
    result = _deploy(env, "--dacpac", str(candidates["reversible"]))
    assert result.returncode == 0, result.stdout + result.stderr
    assert _latest_manifest(env)["previous_version"] == base_version


def test_06_drift_is_refused(env: dict[str, str], db: Db) -> None:
    # An extra role permission is drift too (SqlPackage alone would not report it).
    db.execute("GRANT SELECT ON SCHEMA::[etl] TO [dw_reader]")
    result = _deploy(env)
    assert result.returncode == 1 and "drift" in result.stderr
    assert (
        "TO [dw_reader]" in result.stderr and "role permissions not in the dacpac" in result.stderr
    )
    db.execute("REVOKE SELECT ON SCHEMA::[etl] TO [dw_reader]")
    # A hand-changed object.
    db.execute("EXEC('ALTER VIEW dw.vProductGrade AS SELECT 1 AS x')")
    result = _deploy(env)
    assert result.returncode == 1 and "drift" in result.stderr
    rolled = _run(
        ["scripts/rollback.sh", "test", _latest_manifest(env)["ref"], "--confirm"],
        {**env, "CONFIRM_DATABASE": DB},
    )
    assert rolled.returncode != 0 and "drift" in rolled.stderr


def test_07_baseline_rollback_drops_the_database(
    env: dict[str, str], test_instance: Settings
) -> None:
    benv = {**env, "DWH_DATABASE": BASELINE_DB}
    deployed = _deploy(benv)
    assert deployed.returncode == 0, deployed.stdout + deployed.stderr
    ref = _latest_manifest(benv)["ref"]
    wrong = _run(
        ["scripts/rollback.sh", "test", ref, "--confirm"], {**benv, "CONFIRM_DATABASE": "DwhDemo"}
    )
    assert wrong.returncode != 0 and fixture_db.database_exists(test_instance, BASELINE_DB)
    rolled = _run(
        ["scripts/rollback.sh", "test", ref, "--confirm"], {**benv, "CONFIRM_DATABASE": BASELINE_DB}
    )
    assert rolled.returncode == 0, rolled.stdout + rolled.stderr
    assert not fixture_db.database_exists(test_instance, BASELINE_DB)


def test_08_wrong_server_is_refused(env: dict[str, str]) -> None:
    result = _deploy({**env, "DEPLOY_EXPECTED_SERVER": "sqlserver-uat"})
    assert result.returncode == 1 and "refusing" in result.stderr


def _server_name(test_instance: Settings) -> str:
    name: str = Db(test_instance, "master").scalar(
        "SELECT CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128))"
    )
    return name


def test_09_wrong_database_is_refused(env: dict[str, str], db: Db, test_instance: Settings) -> None:
    """UAT 1 and UAT 2 share an instance: the server check alone cannot tell them apart."""
    history = _history(db)
    for named_env, wanted in (("uat2", "DwhDemo_UAT2"), ("uat1", "DwhDemo"), ("rc", "DwhDemo")):
        # The server check is satisfied by the override; the database check must refuse.
        result = _run(
            ["scripts/deploy.sh", named_env],
            {**env, "DEPLOY_EXPECTED_SERVER": _server_name(test_instance)},
        )
        assert result.returncode == 1, result.stdout + result.stderr
        assert f"target database is '{DB}', expected '{wanted}'; refusing" in result.stderr
        rolled = _run(
            ["scripts/rollback.sh", named_env, "any-ref", "--confirm"],
            {**env, "CONFIRM_DATABASE": DB},
        )
        assert rolled.returncode != 0
    assert _history(db) == history, "nothing may be recorded or changed"


def test_10_wrong_instance_is_refused(env: dict[str, str]) -> None:
    """Without the override, uat2 and rc expect their own instances (sqlserver-uat / -rc)."""
    # CI sets DEPLOY_EXPECTED_SERVER for its generated service name (run-db-suites.sh): drop it.
    plain = {k: v for k, v in env.items() if k != "DEPLOY_EXPECTED_SERVER"}
    for named_env, server in (("uat2", "sqlserver-uat"), ("rc", "sqlserver-rc")):
        result = _run(["scripts/deploy.sh", named_env], {**plain, "DWH_DATABASE": "DwhDemo"})
        assert result.returncode == 1
        assert f"expected '{server}'; refusing" in result.stderr


def test_11_history_accepts_the_shared_environments(db: Db) -> None:
    """deploy.DeploymentHistory records uat (UAT 1), uat2 and rc, and nothing else."""
    insert = (
        "INSERT INTO deploy.DeploymentHistory (Environment, Action, DeploymentRef, DacVersion, "
        "DacpacSha256, Status, SchemaApplied, StartedAtUtc) "
        "VALUES (?, 'deploy', 'test-11', '0.0.0', REPLICATE('0', 64), 'Failed', 0, "
        "SYSUTCDATETIME())"
    )
    try:
        for name in ("uat", "uat2", "rc"):
            db.execute(insert, name)
        with pytest.raises(mssql_python.Error, match="CK_DeploymentHistory_Environment"):
            db.execute(insert, "prod")
    finally:
        db.execute("DELETE FROM deploy.DeploymentHistory WHERE DeploymentRef = 'test-11'")
