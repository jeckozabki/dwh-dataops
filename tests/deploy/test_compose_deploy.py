"""Shared UAT compositions end to end (brief §9.3): scripts/compose-uat.sh + deploy.sh.

On a scratch database of the test instance, with a throwaway Git repository built from the
current project (develop) and three feature branches:
  feature/a  the reversible rollback candidate: new DimProduct.Grade column, a new view, a
             changed view, changed permissions (tests/fixtures/rollback/reversible.patch)
  feature/b  a new, unrelated view
  feature/c  a new DimProduct column on the same line as feature/a: a Git conflict
The scenario: develop only -> A joins -> B joins (A stays) -> removing A is blocked as
irreversible -> B is merged into develop and drops out on refresh -> C conflicts with A.
"""

from __future__ import annotations

import json
import os
import shutil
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
DB = "DwhDemoComposeTest"
GIT_ENV = {
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@t",
}
VIEW_B = """-- Composition test only (tests/deploy/test_compose.py): feature/b.
CREATE VIEW [dw].[vProductCount]
AS
SELECT COUNT_BIG(*) AS [Products]
FROM [dw].[DimProduct] AS p
WHERE p.[IsCurrent] = 1;
"""


def _git(repo: Path, *args: str) -> str:
    out = subprocess.run(  # noqa: S603 - test helper, fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, **GIT_ENV},
    )
    return out.stdout.strip()


def _feature(repo: Path, name: str, change: Any) -> str:
    _git(repo, "switch", "-q", "-c", name, "develop")
    change(repo)
    _git(repo, "add", "-A")
    _git(repo, "commit", "-q", "-m", name)
    _git(repo, "switch", "-q", "develop")
    return _git(repo, "rev-parse", name)


def _add_tier(repo: Path) -> None:
    table = repo / "src/sql/DwhDemo/Tables/dw/DimProduct.sql"
    text = table.read_text(encoding="utf-8")
    anchor = "    [WeightUnitMeasureCode]  NCHAR (3)     NULL,\n"
    assert anchor in text
    table.write_text(text.replace(anchor, anchor + "    [Tier] NVARCHAR (5) NULL,\n"), "utf-8")


@pytest.fixture(scope="module")
def repo(tmp_path_factory: pytest.TempPathFactory) -> dict[str, Any]:
    root = tmp_path_factory.mktemp("compose") / "repo"
    ignore = shutil.ignore_patterns("bin", "obj")
    for project in ("DwhDemo", "AdventureWorksSource"):
        shutil.copytree(REPO / "src/sql" / project, root / "src/sql" / project, ignore=ignore)
    shutil.copy(REPO / "global.json", root / "global.json")
    _git(root, "init", "-q", "-b", "develop")
    _git(root, "add", "-A")
    _git(root, "commit", "-q", "-m", "develop")
    patch = REPO / "tests/fixtures/rollback/reversible.patch"
    shas = {
        "a": _feature(
            root, "feature/a", lambda r: _git(r, "apply", "--directory=src/sql", str(patch))
        ),
        "b": _feature(
            root,
            "feature/b",
            lambda r: (r / "src/sql/DwhDemo/Views/dw/vProductCount.sql").write_text(
                VIEW_B, "utf-8"
            ),
        ),
        "c": _feature(root, "feature/c", _add_tier),
    }
    return {"root": root, **shas}


@pytest.fixture(scope="module")
def env(
    test_instance: Settings, tmp_path_factory: pytest.TempPathFactory, repo: dict[str, Any]
) -> Iterator[dict[str, str]]:
    work = tmp_path_factory.mktemp("compose-run")
    values = {
        **os.environ,
        "DWH_DATABASE": DB,
        "DEPLOY_ARCHIVE_DIR": str(work / "deployments"),
        "COMPOSE_REPO": str(repo["root"]),
        "COMPOSE_OUT": str(work / "out"),
    }
    fixture_db.drop_scratch_database(test_instance, DB)
    yield values
    fixture_db.drop_scratch_database(test_instance, DB)


@pytest.fixture(scope="module")
def db(test_instance: Settings) -> Db:
    return Db(test_instance, DB)


def _compose(env: dict[str, str], *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - fixed repository script
        [str(REPO / "scripts/compose-uat.sh"), "test", *args],
        cwd=REPO,
        env=env,
        capture_output=True,
        text=True,
        timeout=900,
        check=False,
    )


def _deployed(db: Db) -> dict[str, Any]:
    """The composition recorded by the latest applied deployment."""
    raw = db.scalar(
        "SELECT TOP (1) Composition FROM deploy.DeploymentHistory "
        "WHERE SchemaApplied = 1 ORDER BY DeploymentId DESC"
    )
    result: dict[str, Any] = json.loads(raw)
    return result


def _branches(comp: dict[str, Any]) -> list[tuple[str, str]]:
    return [(f["branch"], f["sha"]) for f in comp["features"]]


def _has(db: Db, sql: str) -> bool:
    return db.scalar(sql) is not None


def test_01_develop_only(env: dict[str, str], db: Db, repo: dict[str, Any]) -> None:
    result = _compose(env, "--refresh", "--deploy")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "no features under test" in result.stdout and "baseline deployment" in result.stdout
    comp = _deployed(db)
    assert comp["features"] == [] and comp["base"]["sha"] == _git(
        repo["root"], "rev-parse", "develop"
    )


def test_02_first_feature_joins(env: dict[str, str], db: Db, repo: dict[str, Any]) -> None:
    result = _compose(env, "--feature", "feature/a", "--deploy")
    assert result.returncode == 0, result.stdout + result.stderr
    assert _branches(_deployed(db)) == [("feature/a", repo["a"])]
    assert _has(db, "SELECT COL_LENGTH('dw.DimProduct', 'Grade')")
    assert _has(db, "SELECT OBJECT_ID('dw.vProductGrade', 'V')")


def test_03_second_feature_keeps_the_first(
    env: dict[str, str], db: Db, repo: dict[str, Any]
) -> None:
    """The core property: deploying B must not remove or revert A."""
    result = _compose(env, "--feature", "feature/b", "--deploy")
    assert result.returncode == 0, result.stdout + result.stderr
    # feature/b's new view reads DimProduct, which feature/a changes: reported, not blocking.
    assert "overlap: feature/b shares objects with feature/a in this database" in result.stdout
    assert _branches(_deployed(db)) == [("feature/a", repo["a"]), ("feature/b", repo["b"])]
    assert _has(db, "SELECT COL_LENGTH('dw.DimProduct', 'Grade')"), "feature/a is still there"
    assert _has(db, "SELECT OBJECT_ID('dw.vProductCount', 'V')")


def test_04_removing_a_feature_with_data_is_blocked(env: dict[str, str], db: Db) -> None:
    db.execute("UPDATE dw.DimProduct SET Grade = N'A' WHERE ProductKey = -1")
    before = _deployed(db)
    result = _compose(env, "--remove", "feature/a", "--deploy")
    assert result.returncode == 4, result.stdout + result.stderr
    assert "IRREVERSIBLE" in result.stdout and "Grade" in result.stdout
    assert _has(db, "SELECT COL_LENGTH('dw.DimProduct', 'Grade')")
    assert _deployed(db) == before, "a blocked deployment records nothing"


def test_05_merged_feature_drops_out(env: dict[str, str], db: Db, repo: dict[str, Any]) -> None:
    root = repo["root"]
    _git(root, "merge", "-q", "--no-ff", "-m", "Merge feature/b", "feature/b")
    result = _compose(env, "--refresh", "--deploy")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "feature/b" in result.stdout and "merged into develop" in result.stdout
    comp = _deployed(db)
    assert _branches(comp) == [("feature/a", repo["a"])]
    assert comp["base"]["sha"] == _git(root, "rev-parse", "develop")
    assert _has(db, "SELECT OBJECT_ID('dw.vProductCount', 'V')"), "b now arrives through develop"


def test_06_conflicting_feature_is_refused(env: dict[str, str], db: Db) -> None:
    before = _deployed(db)
    result = _compose(env, "--feature", "feature/c", "--deploy")
    assert result.returncode == 5, result.stdout + result.stderr
    assert "feature/c@" in result.stderr and "conflicts with: feature/a." in result.stderr
    assert not _has(db, "SELECT COL_LENGTH('dw.DimProduct', 'Tier')")
    assert _deployed(db) == before
