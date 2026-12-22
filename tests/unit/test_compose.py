"""scripts/compose.py: compositions of a shared UAT database (brief §9.3, ADR 0007).

Each test builds a throwaway Git repository: develop, plus feature branches that change files.
No database and no dacpac build are involved; scripts/compose-uat.sh adds those (tests/deploy).
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path
from typing import Any

import pytest

COMPOSE = Path(__file__).resolve().parents[2] / "scripts" / "compose.py"
ENV = {
    **os.environ,
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@t",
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


def commit(repo: Path, files: dict[str, str], message: str) -> str:
    for name, content in files.items():
        (repo / name).write_text(content, encoding="utf-8")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


def branch(repo: Path, name: str, files: dict[str, str], start: str = "develop") -> str:
    git(repo, "switch", "-q", "-c", name, start)
    sha = commit(repo, files, name)
    git(repo, "switch", "-q", "develop")
    return sha


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    r = tmp_path / "repo"
    r.mkdir()
    git(r, "init", "-q", "-b", "develop")
    commit(r, {"dim.sql": "a\nb\nc\n", "view.sql": "x\n"}, "develop")
    return r


def compose(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - the script under test
        [sys.executable, str(COMPOSE), *args],
        capture_output=True,
        text=True,
        check=False,
        cwd=repo,
        env=ENV,
    )


def plan(repo: Path, current: dict[str, Any] | None, *args: str) -> dict[str, Any]:
    cur = repo.parent / "current.json"
    cur.write_text(json.dumps(current or {}), encoding="utf-8")
    out = compose(
        repo, "plan", "--repo", str(repo), "--env", "uat1", "--base", "develop",
        "--current", str(cur), *args,
    )  # fmt: skip
    assert out.returncode == 0, out.stderr
    result: dict[str, Any] = json.loads(out.stdout)
    return result


def features(c: dict[str, Any]) -> list[tuple[str, str]]:
    return [(f["branch"], f["sha"]) for f in c["features"]]


def test_first_feature_starts_a_composition(repo: Path) -> None:
    a = branch(repo, "feature/a", {"new_a.sql": "a\n"})
    c = plan(repo, None, "--feature", "feature/a")
    assert features(c) == [("feature/a", a)]
    assert c["base"]["sha"] == git(repo, "rev-parse", "develop")
    assert c["action"] == f"deploy feature/a@{a[:8]}" and c["dropped"] == []


def test_redeploying_one_feature_keeps_the_others(repo: Path) -> None:
    a1 = branch(repo, "feature/a", {"new_a.sql": "a1\n"})
    b = branch(repo, "feature/b", {"new_b.sql": "b\n"})
    c = plan(repo, None, "--feature", "feature/a")
    c = plan(repo, c, "--feature", "feature/b")
    assert features(c) == [("feature/a", a1), ("feature/b", b)]
    since = c["features"][0]["since"]

    # Both branches move on; only feature/a is redeployed.
    git(repo, "switch", "-q", "feature/a")
    a2 = commit(repo, {"new_a.sql": "a2\n"}, "a2")
    git(repo, "switch", "-q", "feature/b")
    commit(repo, {"new_b.sql": "b2\n"}, "b2")
    git(repo, "switch", "-q", "develop")

    c = plan(repo, c, "--feature", f"feature/a@{a2}")
    assert features(c) == [("feature/a", a2), ("feature/b", b)], "b stays at its deployed commit"
    assert c["features"][0]["since"] == since, "a keeps its place and join time"


def test_an_outdated_commit_of_a_feature_is_refused(repo: Path) -> None:
    a = branch(repo, "feature/a", {"new_a.sql": "a\n"})
    git(repo, "switch", "-q", "feature/a")
    commit(repo, {"new_a.sql": "a2\n"}, "a2")
    git(repo, "switch", "-q", "develop")
    out = compose(
        repo, "plan", "--repo", str(repo), "--env", "uat1", "--base", "develop",
        "--feature", f"feature/a@{a}",
    )  # fmt: skip
    assert out.returncode == 2 and "not the branch's current commit" in out.stderr


def test_a_merged_feature_drops_out(repo: Path) -> None:
    a = branch(repo, "feature/a", {"new_a.sql": "a\n"})
    b = branch(repo, "feature/b", {"new_b.sql": "b\n"})
    c = plan(repo, plan(repo, None, "--feature", "feature/a"), "--feature", "feature/b")
    git(repo, "merge", "-q", "--no-ff", "-m", "merge a", "feature/a")
    c = plan(repo, c)  # refresh
    assert c["action"] == "refresh"
    assert features(c) == [("feature/b", b)]
    assert c["dropped"] == [{"branch": "feature/a", "sha": a, "reason": "merged into develop"}]


def test_remove_a_feature(repo: Path) -> None:
    a = branch(repo, "feature/a", {"new_a.sql": "a\n"})
    c = plan(repo, plan(repo, None, "--feature", "feature/a"), "--remove", "feature/a")
    assert features(c) == [] and c["dropped"][0] == {
        "branch": "feature/a",
        "sha": a,
        "reason": "removed",
    }


@pytest.mark.parametrize(
    ("args", "message"),
    [
        (["--feature", "release/0.4"], "not a feature branch"),
        (["--feature", "feature/missing"], "branch feature/missing not found"),
        (["--remove", "feature/a"], "feature/a is not in the composition"),
        (["--feature", "feature/a@" + "0" * 40], "is not available"),
    ],
)
def test_invalid_requests(repo: Path, args: list[str], message: str) -> None:
    branch(repo, "feature/a", {"new_a.sql": "a\n"})
    out = compose(repo, "plan", "--repo", str(repo), "--env", "uat1", "--base", "develop", *args)
    assert out.returncode == 2 and message in out.stderr


def test_a_feature_already_in_develop_is_refused(repo: Path) -> None:
    branch(repo, "feature/a", {"new_a.sql": "a\n"})
    git(repo, "merge", "-q", "--no-ff", "-m", "merge a", "feature/a")
    out = compose(
        repo, "plan", "--repo", str(repo), "--env", "uat1", "--base", "develop",
        "--feature", "feature/a",
    )  # fmt: skip
    assert out.returncode == 2 and "already in develop" in out.stderr


def _merge(repo: Path, c: dict[str, Any], tmp: Path) -> subprocess.CompletedProcess[str]:
    wt = tmp / "wt"
    git(repo, "worktree", "add", "-q", "--detach", str(wt), c["base"]["sha"])
    comp = tmp / "composition.json"
    comp.write_text(json.dumps(c), encoding="utf-8")
    return compose(repo, "merge", "--composition", str(comp), "--worktree", str(wt))


def test_merge_builds_the_composed_tree(repo: Path, tmp_path: Path) -> None:
    branch(repo, "feature/a", {"dim.sql": "a\nb-from-a\nc\n"})
    branch(repo, "feature/b", {"view.sql": "x-from-b\n"})
    c = plan(repo, plan(repo, None, "--feature", "feature/a"), "--feature", "feature/b")
    out = _merge(repo, c, tmp_path)
    assert out.returncode == 0, out.stderr
    composed = out.stdout.strip()
    assert git(repo, "show", f"{composed}:dim.sql") == "a\nb-from-a\nc"
    assert git(repo, "show", f"{composed}:view.sql") == "x-from-b"
    assert git(repo, "rev-parse", "develop") != composed, "develop itself is never changed"


def test_conflicting_features_are_named(repo: Path, tmp_path: Path) -> None:
    branch(repo, "feature/a", {"dim.sql": "a\nfrom-a\nc\n"})
    branch(repo, "feature/b", {"view.sql": "x-from-b\n"})
    branch(repo, "feature/c", {"dim.sql": "a\nfrom-c\nc\n"})
    c = plan(repo, None, "--feature", "feature/a")
    c = plan(repo, plan(repo, c, "--feature", "feature/b"), "--feature", "feature/c")
    out = _merge(repo, c, tmp_path)
    assert out.returncode == 5
    assert "feature/c@" in out.stderr and "conflicts with: feature/a." in out.stderr
    assert "feature/b" not in out.stderr.split("conflicts with:")[1]


def test_conflict_with_develop_asks_for_a_rebase(repo: Path, tmp_path: Path) -> None:
    branch(repo, "feature/a", {"dim.sql": "a\nfrom-a\nc\n"})
    c = plan(repo, None, "--feature", "feature/a")
    commit(repo, {"dim.sql": "a\nfrom-develop\nc\n"}, "develop moves")
    c = plan(repo, c)
    out = _merge(repo, c, tmp_path)
    assert out.returncode == 5 and "conflicts with: develop (rebase the feature" in out.stderr
