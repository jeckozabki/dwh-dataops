"""A throwaway Git repository for the shared-UAT tests: the current project as develop, plus
three feature branches (tests/deploy/test_compose_deploy.py describes them)."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parents[2]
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


def git(repo: Path, *args: str) -> str:
    out = subprocess.run(  # noqa: S603 - test helper, fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, **GIT_ENV},
    )
    return out.stdout.strip()


def _feature(repo: Path, name: str, change: Any) -> str:
    git(repo, "switch", "-q", "-c", name, "develop")
    change(repo)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", name)
    git(repo, "switch", "-q", "develop")
    return git(repo, "rev-parse", name)


def _add_tier(repo: Path) -> None:
    table = repo / "src/sql/DwhDemo/Tables/dw/DimProduct.sql"
    text = table.read_text(encoding="utf-8")
    anchor = "    [WeightUnitMeasureCode]  NCHAR (3)     NULL,\n"
    assert anchor in text
    table.write_text(text.replace(anchor, anchor + "    [Tier] NVARCHAR (5) NULL,\n"), "utf-8")


def build(root: Path) -> dict[str, Any]:
    """The repository in root: its path and the commit of each feature."""
    ignore = shutil.ignore_patterns("bin", "obj")
    for project in ("DwhDemo", "AdventureWorksSource"):
        shutil.copytree(REPO / "src/sql" / project, root / "src/sql" / project, ignore=ignore)
    shutil.copy(REPO / "global.json", root / "global.json")
    git(root, "init", "-q", "-b", "develop")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "develop")
    patch = REPO / "tests/fixtures/rollback/reversible.patch"
    shas = {
        "a": _feature(
            root, "feature/a", lambda r: git(r, "apply", "--directory=src/sql", str(patch))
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
