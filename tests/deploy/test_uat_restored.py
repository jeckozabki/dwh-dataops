"""A shared UAT database restored from a production backup (ADR 0008): scripts/uat-restored.sh.

With a real BACKUP / RESTORE between two scratch databases of the test instance. UAT holds
develop + feature/a + feature/b; feature/b is then merged. Production runs the "release" (the
project as built), with its own data, history and users, and a backup taken during an ETL load.
The scenario: restore -> ordinary deployments are refused -> a copy that differs from the release
is refused -> adopted, but the composition conflicts: it stays pending -> rerun: feature/a is
back on production's data -> ETL and sign-off -> rollback to the release keeps it pending.
"""

from __future__ import annotations

import json
import os
import secrets
import subprocess
from collections.abc import Iterator
from pathlib import Path
from typing import Any

import pytest

from dwh_etl.config import Settings
from support import compose_repo, fixture_db
from support.db import Db, snapshot

pytestmark = pytest.mark.deploy

REPO = Path(__file__).resolve().parents[2]
RELEASE = REPO / "artifacts/dacpac/DwhDemo.dacpac"
UAT = "DwhDemoRestoreTest"
PROD = "DwhDemoProductionTest"
SAVED: dict[str, Any] = {}  # kept between the ordered steps


def _run(env: dict[str, str], script: str, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - fixed repository scripts
        [str(REPO / "scripts" / script), *args],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
        timeout=900,
        check=False,
    )


def _etl(env: dict[str, str]) -> None:
    result = subprocess.run(
        ["uv", "run", "dwh-etl", "run", "--from", "2024-01-01", "--to", "2024-02-29"],  # noqa: S607
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr


@pytest.fixture(scope="module")
def repo(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Any]:
    return compose_repo.build(tmp_path_factory.mktemp("restored") / "repo")


@pytest.fixture(scope="module")
def env(
    test_instance: Settings, tmp_path_factory: pytest.TempPathFactory, repo: dict[str, Any]
) -> Iterator[dict[str, str]]:
    work = tmp_path_factory.mktemp("restored-run")
    values = {
        **os.environ,
        "DWH_DATABASE": UAT,
        "DEPLOY_ARCHIVE_DIR": str(work / "deployments"),
        "COMPOSE_REPO": str(repo["root"]),
        "COMPOSE_OUT": str(work / "out"),
    }
    for name in (UAT, PROD):
        fixture_db.drop_scratch_database(test_instance, name)
    yield values
    for name in (UAT, PROD):
        fixture_db.drop_scratch_database(test_instance, name)


@pytest.fixture(scope="module")
def logins(test_instance: Settings, env: dict[str, str]) -> Iterator[Any]:
    """The dedicated logins (scripts/sql-logins.sh). Re-creating them gives them new SIDs, so the
    users inside the production backup are orphaned, as after a real cross-instance restore."""
    master = Db(test_instance, "master")
    names = ("dwh_deployer", "dwh_etl")
    if any(master.scalar("SELECT SUSER_ID(?)", n) is not None for n in names):
        pytest.fail("the test instance already has the dedicated logins")

    def recreate() -> None:
        for n in names:
            password = secrets.token_urlsafe(24) + "aA1!"
            master.execute(
                f"IF SUSER_ID(N'{n}') IS NOT NULL DROP LOGIN [{n}]; "
                f"CREATE LOGIN [{n}] WITH PASSWORD = N'{password}', CHECK_POLICY = OFF; "
                f"GRANT CONNECT ANY DATABASE TO [{n}]; GRANT SELECT ALL USER SECURABLES TO [{n}]"
            )
            env[f"TEST_{n}"] = password
        master.execute("GRANT VIEW ANY DEFINITION TO [dwh_deployer]")

    recreate()
    yield recreate
    for n in names:
        master.execute(f"DROP LOGIN [{n}]")


def _pipeline(env: dict[str, str]) -> dict[str, str]:
    """The restored-uatN job connects as dwh_deployer, never as SA."""
    return {**env, "DWH_SQL_USER": "dwh_deployer", "DWH_SQL_PASSWORD": env["TEST_dwh_deployer"]}


def _dba_script(env: dict[str, str], server: str) -> subprocess.CompletedProcess[str]:
    args = ["uv", "run", "python", "scripts/deploytool.py", "apply"]
    args += ["deploy/dba/uat-post-restore.sql", f"DatabaseName={UAT}", f"UatServer={server}"]
    return subprocess.run(  # noqa: S603 - fixed repository script
        args, cwd=REPO, env=env, capture_output=True, text=True, timeout=300, check=False
    )


@pytest.fixture(scope="module")
def db(test_instance: Settings) -> Db:
    return Db(test_instance, UAT)


def _state(db: Db) -> tuple[str, str, dict[str, Any] | None]:
    row = db.rows(
        "SELECT TOP (1) Action, DeploymentRef, Composition FROM deploy.DeploymentHistory "
        "WHERE Environment = 'test' AND SchemaApplied = 1 ORDER BY DeploymentId DESC"
    )[0]
    return row[0], row[1], json.loads(row[2]) if row[2] else None


def _features(comp: dict[str, Any] | None) -> list[tuple[str, str]]:
    return [(f["branch"], f["sha"]) for f in (comp or {}).get("features", [])]


def test_01_uat_restored_from_production(
    env: dict[str, str], db: Db, repo: dict[str, Any], test_instance: Settings, logins: Any
) -> None:
    for branch in ("feature/a", "feature/b"):
        result = _run(env, "compose-uat.sh", "test", "--feature", branch, "--deploy")
        assert result.returncode == 0, result.stdout + result.stderr
    SAVED["ref_before"] = _state(db)[1]
    compose_repo.git(repo["root"], "merge", "-q", "--no-ff", "-m", "Merge b", "feature/b")

    # Production: the release, its own history, data that this source does not reconcile with
    # (one order line less), and a backup taken while a batch was running.
    prod_env = {**env, "DWH_DATABASE": PROD, "DEPLOY_ARCHIVE_DIR": env["COMPOSE_OUT"] + "-prod"}
    result = _run(prod_env, "deploy.sh", "test", "--dacpac", str(RELEASE))
    assert result.returncode == 0, result.stdout + result.stderr
    _etl(prod_env)
    prod = Db(test_instance, PROD)
    prod.execute("UPDATE deploy.DeploymentHistory SET Environment = 'ci'")
    prod.execute("DELETE TOP (1) FROM dw.FactInternetSales")
    prod.execute("INSERT INTO etl.Batch (WindowFrom, WindowTo) VALUES ('2024-03-01', '2024-03-31')")
    SAVED["production"] = snapshot(prod)
    logins()  # from here on, the users in the backup are orphaned

    master = Db(test_instance, "master")
    folder = master.scalar(
        "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(400))"
    )
    files = prod.rows("SELECT name, type_desc FROM sys.database_files")
    moves = ", ".join(
        f"MOVE N'{name}' TO N'{folder}{UAT}_restored.{'ldf' if kind == 'LOG' else 'mdf'}'"
        for name, kind in files
    )
    bak = f"{folder}{PROD}.bak"
    master.execute(f"BACKUP DATABASE [{PROD}] TO DISK = N'{bak}' WITH COPY_ONLY, INIT")
    master.execute(f"ALTER DATABASE [{UAT}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE")
    master.execute(f"RESTORE DATABASE [{UAT}] FROM DISK = N'{bak}' WITH REPLACE, {moves}")
    master.execute(f"ALTER DATABASE [{UAT}] SET MULTI_USER")
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is None, "feature/a is gone"


def test_02_ordinary_deployments_are_refused(env: dict[str, str], db: Db) -> None:
    """Otherwise the next feature's job would deploy only itself: feature/a would be lost."""
    for action in (["--feature", "feature/c"], ["--refresh"]):
        result = _run(env, "compose-uat.sh", "test", *action, "--deploy")
        assert result.returncode == 1, result.stdout + result.stderr
        assert "it was restored" in result.stderr and "uat-restored.sh" in result.stderr


def test_03_the_pipeline_needs_the_dba_script(
    env: dict[str, str], db: Db, test_instance: Settings
) -> None:
    result = _run(_pipeline(env), "uat-restored.sh", "test", "--dacpac", str(RELEASE))
    assert result.returncode == 1, result.stdout + result.stderr
    assert "deploy/dba/uat-post-restore.sql" in result.stderr
    wrong = _dba_script(env, "another-server")
    assert wrong.returncode != 0 and "not the UAT server" in wrong.stdout + wrong.stderr
    server = Db(test_instance, "master").scalar(
        "SELECT CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128))"
    )
    for _ in range(2):  # it can be run again
        result = _dba_script(env, server)
        assert result.returncode == 0, result.stdout + result.stderr
    assert (
        db.scalar(
            "SELECT COUNT(*) FROM sys.database_principals WHERE sid = SUSER_SID(name) "
            "AND name IN (N'dwh_deployer', N'dwh_etl')"
        )
        == 2
    ), "the orphaned users are mapped to this instance's logins"


def test_04_a_copy_that_differs_from_the_release_is_refused(env: dict[str, str], db: Db) -> None:
    db.execute("CREATE INDEX [IX_ByHand] ON [dw].[DimProduct] ([Color])")
    result = _run(_pipeline(env), "uat-restored.sh", "test", "--dacpac", str(RELEASE))
    assert result.returncode == 1, result.stdout + result.stderr
    assert "IX_ByHand" in result.stdout and "Nothing was registered" in result.stderr
    assert not db.scalar("SELECT COUNT(*) FROM deploy.DeploymentHistory WHERE Environment = 'test'")
    db.execute("DROP INDEX [IX_ByHand] ON [dw].[DimProduct]")


def test_05_a_failed_recomposition_stays_pending(
    env: dict[str, str], db: Db, repo: dict[str, Any], tmp_path: Path
) -> None:
    """develop now conflicts with feature/a: adopted at the release, nothing else deployed."""
    root = repo["root"]
    compose_repo.git(root, "switch", "-q", "-c", "conflicting", "develop")
    compose_repo.git(root, "merge", "-q", "--no-ff", "-m", "Merge c", "feature/c")
    compose_repo.git(root, "switch", "-q", "develop")
    args = ["test", "--dacpac", str(RELEASE), "--base", "conflicting"]
    result = _run(_pipeline(env), "uat-restored.sh", *args)
    assert result.returncode == 5, result.stdout + result.stderr
    action, _, comp = _state(db)
    assert (action, comp) == ("adopt", None), "the composition is not recorded as deployed"
    assert db.scalar("SELECT COUNT(*) FROM etl.Batch WHERE Status = 'Running'") == 0
    # So a sign-off cannot rest on it.
    signoff = _run(
        {**env, "SIGNOFF_OUT": str(tmp_path)}, "uat-signoff.sh", "feature/a", repo["a"], "test"
    )
    assert signoff.returncode == 1 and "is not in the composition" in signoff.stdout


def test_06_the_composition_comes_back_on_production_data(
    env: dict[str, str], db: Db, repo: dict[str, Any], test_instance: Settings
) -> None:
    result = _run(_pipeline(env), "uat-restored.sh", "test", "--dacpac", str(RELEASE))
    assert result.returncode == 0, result.stdout + result.stderr
    assert "already registered" in result.stdout
    action, _, comp = _state(db)
    assert action == "deploy" and _features(comp) == [("feature/a", repo["a"])]
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is not None
    assert db.scalar("SELECT OBJECT_ID('dw.vProductCount', 'V')") is not None, "b, from develop"
    assert snapshot(db) == SAVED["production"], "production's data is kept"
    assert db.scalar("SELECT COUNT(*) FROM deploy.DeploymentHistory WHERE Environment = 'ci'"), (
        "production's own history is kept"
    )
    # Once only: the database is back in the ordinary process.
    again = _run(_pipeline(env), "uat-restored.sh", "test", "--dacpac", str(RELEASE))
    assert again.returncode == 1 and "was not restored" in again.stderr


def test_07_signoff_needs_a_batch_after_the_restore(
    env: dict[str, str], repo: dict[str, Any], tmp_path: Path
) -> None:
    signoff_env = {**env, "SIGNOFF_OUT": str(tmp_path)}
    before = _run(signoff_env, "uat-signoff.sh", "feature/a", repo["a"], "test")
    assert before.returncode == 1, "production's batches do not count"
    assert "no ETL batch has run since the deployment" in before.stdout
    _etl(env)
    after = _run(signoff_env, "uat-signoff.sh", "feature/a", repo["a"], "test")
    assert after.returncode == 0, after.stdout + after.stderr


def test_08_rollbacks_after_a_restore(env: dict[str, str], db: Db, repo: dict[str, Any]) -> None:
    confirm = {**env, "CONFIRM_DATABASE": UAT}
    old = _run(confirm, "rollback.sh", "test", SAVED["ref_before"], "--confirm")
    assert old.returncode == 1 and "is not the current version" in old.stderr

    # Rolling back the redeployment returns to the release; the composition is pending again,
    # so the next deployment still brings feature/a back.
    result = _run(confirm, "rollback.sh", "test", _state(db)[1], "--confirm")
    assert result.returncode == 0, result.stdout + result.stderr
    assert _state(db)[0] == "rollback" and _state(db)[2] is None
    assert db.scalar("SELECT COL_LENGTH('dw.DimProduct', 'Grade')") is None
    result = _run(env, "compose-uat.sh", "test", "--refresh", "--deploy")
    assert result.returncode == 0, result.stdout + result.stderr
    assert _features(_state(db)[2]) == [("feature/a", repo["a"])]
