"""scripts/features.py: feature records, change sets, overlaps, release cut check (brief §9.4-9.6).

Each test builds a throwaway Git repository shaped like the SQL project: develop, plus feature
branches that change object files and carry their records.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest

FEATURES = Path(__file__).resolve().parents[2] / "scripts" / "features.py"
ENV = {
    **os.environ,
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@t",
}
P = "src/sql/DwhDemo"
DIM = (
    "CREATE TABLE [dw].[DimProduct] (\n"
    "    [ProductKey] INT NOT NULL,\n    [Name] NVARCHAR (50)\n);\n"
)
FACT = (
    "CREATE TABLE [dw].[Fact] ([ProductKey] INT NOT NULL\n"
    "    CONSTRAINT [FK_Fact_Product] REFERENCES [dw].[DimProduct] ([ProductKey]));\n"
)
VIEW = "-- reads dw.Fact\nCREATE VIEW dw.vSales AS SELECT f.ProductKey FROM dw.Fact AS f;\n"
PROC = "CREATE PROCEDURE [etl].[usp_Load] AS SELECT 1 AS x;\n"
BASE_FILES = {
    f"{P}/Tables/dw/DimProduct.sql": DIM,
    f"{P}/Tables/dw/Fact.sql": FACT,
    f"{P}/Views/dw/vSales.sql": VIEW,
    f"{P}/StoredProcedures/etl/usp_Load.sql": PROC,
    f"{P}/Security/Permissions.sql": "GRANT SELECT ON SCHEMA::[dw] TO [dw_reader];\n",
    "README.md": "demo\n",
}


def git(repo: Path, *args: str) -> str:
    out = subprocess.run(  # noqa: S603 - test helper, fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env=ENV,
    )
    return out.stdout.strip()


def write(repo: Path, files: dict[str, str | None]) -> None:
    for name, content in files.items():
        path = repo / name
        if content is None:
            path.unlink()
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")


def record(branch: str, target: str = "0.4", **extra: str) -> dict[str, str | None]:
    slug = branch.removeprefix("feature/").replace("/", "-")
    lines = [
        f'feature = "{branch}"',
        f'title = "{branch} title"',
        f'target_release = "{target}"',
        f'notes = "{branch} notes"',
    ]
    lines += [f'{k} = "{v}"' for k, v in extra.items()]
    return {f"changes/{slug}.toml": "\n".join(lines) + "\n"}


def feature(repo: Path, name: str, files: dict[str, str | None], rec: bool = True) -> str:
    git(repo, "switch", "-q", "-c", name, "develop")
    write(repo, {**files, **(record(name) if rec else {})})
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", name)
    git(repo, "switch", "-q", "develop")
    return git(repo, "rev-parse", name)


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    r = tmp_path / "repo"
    r.mkdir()
    git(r, "init", "-q", "-b", "develop")
    write(r, dict(BASE_FILES))
    git(r, "add", "-A")
    git(r, "commit", "-q", "-m", "develop")
    return r


def run(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - the script under test
        [sys.executable, str(FEATURES), "--repo", str(repo), *args],
        capture_output=True,
        text=True,
        check=False,
        env=ENV,
    )


def change_set(repo: Path, ref: str) -> dict[str, Any]:
    out = run(repo, "change-set", ref)
    assert out.returncode == 0, out.stderr
    result: dict[str, Any] = json.loads(out.stdout)
    return result


# ------------------------------------------------------------------------------ change sets
def test_change_set_lists_objects_and_dependents(repo: Path) -> None:
    feature(repo, "feature/a", {f"{P}/Tables/dw/DimProduct.sql": DIM.replace("(50)", "(100)")})
    cs = change_set(repo, "feature/a")
    assert cs["objects"] == {"added": [], "changed": ["[dw].[DimProduct]"], "dropped": []}
    # Fact references DimProduct (FK); vSales reads Fact: transitive dependents.
    assert cs["dependents"] == ["[dw].[Fact]", "[dw].[vSales]"]
    assert cs["other_files"] == ["changes/a.toml"]


def test_added_dropped_and_pseudo_objects(repo: Path) -> None:
    feature(
        repo,
        "feature/b",
        {
            f"{P}/Views/dw/vNew.sql": "CREATE VIEW [dw].[vNew] AS SELECT 1 AS x;\n",
            f"{P}/StoredProcedures/etl/usp_Load.sql": None,
            f"{P}/Security/Permissions.sql": "GRANT SELECT ON SCHEMA::[stg] TO [dw_reader];\n",
        },
    )
    objs = change_set(repo, "feature/b")["objects"]
    assert objs == {
        "added": ["[dw].[vNew]"],
        "changed": ["(role permissions)"],
        "dropped": ["[etl].[usp_Load]"],
    }


def test_commented_out_create_is_ignored(repo: Path) -> None:
    feature(
        repo, "feature/c", {f"{P}/Views/dw/vSales.sql": "/* CREATE VIEW [dw].[vOld] */\n" + VIEW}
    )
    assert change_set(repo, "feature/c")["objects"]["changed"] == ["[dw].[vSales]"]


# ------------------------------------------------------------------------------ overlaps
def test_overlap_direct_and_indirect(repo: Path, tmp_path: Path) -> None:
    feature(repo, "feature/a", {f"{P}/Tables/dw/DimProduct.sql": DIM.replace("(50)", "(100)")})
    feature(repo, "feature/d", {f"{P}/Tables/dw/DimProduct.sql": DIM + "-- d\n"})
    feature(repo, "feature/v", {f"{P}/Views/dw/vSales.sql": VIEW + "-- v\n"})
    feature(repo, "feature/x", {f"{P}/Views/dw/vNew.sql": "CREATE VIEW [dw].[vNew] AS SELECT 1;\n"})
    feature(
        repo,
        "feature/r",
        {
            f"{P}/Views/dw/vRead.sql": (
                "CREATE VIEW dw.vRead AS SELECT ProductKey FROM dw.DimProduct;\n"
            )
        },
    )
    md = tmp_path / "overlap.md"
    out = run(repo, "overlap", "feature/a", "--markdown", str(md))
    assert out.returncode == 0, out.stderr
    found = {o["branch"]: (o["direct"], o["indirect"]) for o in json.loads(out.stdout)["overlaps"]}
    assert found == {
        "feature/d": (["[dw].[DimProduct]"], []),
        "feature/v": ([], ["[dw].[vSales]"]),
        "feature/r": ([], ["[dw].[DimProduct]"]),  # r's new view reads what a changes
    }, "feature/x touches nothing feature/a depends on"
    text = md.read_text(encoding="utf-8")
    assert "`feature/d`" in text and "Agree a merge order" in text


def test_merged_branches_are_not_reported(repo: Path) -> None:
    feature(repo, "feature/a", {f"{P}/Tables/dw/DimProduct.sql": DIM + "-- a\n"})
    feature(repo, "feature/d", {f"{P}/Tables/dw/DimProduct.sql": DIM + "-- d\n"})
    git(repo, "merge", "-q", "--no-ff", "-m", "merge d", "feature/d")
    out = run(repo, "overlap", "feature/a")
    assert json.loads(out.stdout)["overlaps"] == []


# ------------------------------------------------------------------------------ records
def test_valid_record(repo: Path) -> None:
    write(repo, record("feature/12-model", "0.4", held_reason="waits for reporting"))
    out = run(repo, "validate", "--require", "feature/12-model")
    assert out.returncode == 0, out.stderr
    assert "1 checked, 0 errors" in out.stdout


@pytest.mark.parametrize(
    ("name", "text", "message"),
    [
        ("a.toml", 'feature = "feature/a"\n', "'title' is required"),
        ("b.toml", 'feature = "feature/a"\ntitle="t"\ntarget_release="0.4"\nnotes="n"\n',
         "must be changes/a.toml"),
        ("c.toml", 'feature = "feature/c"\ntitle="t"\ntarget_release="next"\nnotes="n"\n',
         "'X.Y' or 'unscheduled'"),
        ("d.toml", 'feature = "feature/d"\ntitle="t"\ntarget_release="0.4"\nnotes="n"\nowner="x"\n',
         "unknown key 'owner'"),
        ("e.toml", 'feature = "feature/e"\ntitle="t"\ntarget_release="0.4"\nnotes="n"\n'
         '[[dependencies]]\nkind="vendor"\nname="x"\ndate="soon"\n',
         "'kind' must be 'team' or 'feature'"),
        ("f.toml", 'feature = "feature/f"\ntitle="t"\ntarget_release="0.4"\nnotes="n"\n'
         '[[dependencies]]\nkind="team"\nname="x"\ndate="soon"\n', "must be a TOML date"),
        ("g.toml", "feature = \n", "not valid TOML"),
    ],
)  # fmt: skip
def test_invalid_records(repo: Path, name: str, text: str, message: str) -> None:
    write(repo, {f"changes/{name}": text})
    out = run(repo, "validate")
    assert out.returncode == 1 and message in out.stderr


def test_a_feature_branch_needs_its_record(repo: Path) -> None:
    out = run(repo, "validate", "--require", "feature/99-missing")
    assert out.returncode == 1 and "add changes/99-missing.toml" in out.stderr
    assert run(repo, "validate", "--require", "develop").returncode == 0, "only feature/* need one"


def test_records_of_a_ref(repo: Path) -> None:
    feature(repo, "feature/a", {})
    assert run(repo, "validate", "--ref", "feature/a", "--require", "feature/a").returncode == 0
    assert run(repo, "validate", "--ref", "develop", "--require", "feature/a").returncode == 1


# ------------------------------------------------------------------------------ cut check
def _merge(repo: Path, branch: str) -> None:
    git(repo, "merge", "-q", "--no-ff", "-m", f"merge {branch}", branch)


def test_cut_check(repo: Path) -> None:
    feature(repo, "feature/in", {})  # merged, targets 0.4: in the release
    _merge(repo, "feature/in")
    feature(repo, "feature/late", {})  # targets 0.4, not merged: left out
    git(repo, "switch", "-q", "-c", "feature/held", "develop")  # targets 0.5: held
    write(repo, record("feature/held", "0.5", held_reason="reporting team adopts in February"))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "held")
    git(repo, "switch", "-q", "develop")
    feature(repo, "feature/norecord", {"README.md": "x\n"}, rec=False)
    out = run(repo, "cut-check", "0.4")
    assert out.returncode == 0, out.stdout + out.stderr
    assert (
        "merged, in this release: 1" in out.stdout and "feature/in: feature/in title" in out.stdout
    )
    assert (
        "NOT merged (left out of the cut): 1" in out.stdout and "feature/late -> 0.4" in out.stdout
    )
    assert "feature/held -> 0.5 (reporting team adopts in February)" in out.stdout
    assert "without a record: feature/norecord" in out.stdout
    assert "result: OK" in out.stdout


def test_cut_check_fails_on_a_feature_merged_too_early(repo: Path) -> None:
    git(repo, "switch", "-q", "-c", "feature/early", "develop")
    write(repo, record("feature/early", "0.5"))
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "early")
    git(repo, "switch", "-q", "develop")
    _merge(repo, "feature/early")
    out = run(repo, "cut-check", "0.4")
    assert out.returncode == 1
    assert "feature/early is merged but targets 0.5" in out.stdout
    assert "never revert it on the release branch" in out.stdout and "result: FAILED" in out.stdout


def test_cut_check_rejects_a_bad_release(repo: Path) -> None:
    out = run(repo, "cut-check", "v0.4")
    assert out.returncode == 2 and "must look like X.Y" in out.stderr


def test_version_check(repo: Path) -> None:
    proj = f"{P}/DwhDemo.sqlproj"
    write(repo, {proj: "<Project><DacVersion>0.4.0</DacVersion></Project>\n"})
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "version")
    feature(repo, "feature/ok", {f"{P}/Views/dw/vSales.sql": VIEW + "-- ok\n"})
    feature(repo, "feature/bump", {proj: "<Project><DacVersion>0.4.1</DacVersion></Project>\n"})
    assert run(repo, "version-check", "feature/ok").returncode == 0
    bumped = run(repo, "version-check", "feature/bump")
    assert bumped.returncode == 1 and "changes DacVersion 0.4.0 -> 0.4.1" in bumped.stdout
