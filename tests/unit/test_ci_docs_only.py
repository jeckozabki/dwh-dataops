"""scripts/ci-docs-only.sh: tests are skipped only when every change is documentation."""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path, PurePosixPath

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts/ci-docs-only.sh"
GIT = {
    "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t",
}  # fmt: skip


def git(repo: Path, *args: str) -> str:
    out = subprocess.run(  # noqa: S603 - test helper, fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env={**os.environ, **GIT},
    )
    return out.stdout.strip()


def commit(repo: Path, *files: str) -> None:
    for name in files:
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(path.read_text() + "x\n" if path.exists() else "x\n")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "change")


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """A clone on feature/x, with develop on its origin."""
    origin = tmp_path / "origin"
    origin.mkdir()
    git(origin, "init", "-q", "-b", "develop")
    commit(origin, "README.md", "docs/a.md", "src/a.sql")
    git(tmp_path, "clone", "-q", str(origin), "clone")
    git(tmp_path / "clone", "switch", "-q", "-c", "feature/x")
    return tmp_path / "clone"


def docs_only(repo: Path, **ci: str) -> tuple[bool, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("CI_")}
    env.update(ci or {"CI_COMMIT_BRANCH": "feature/x"})
    out = subprocess.run(  # noqa: S603 - fixed repository script
        [str(SCRIPT)], cwd=repo, env=env, capture_output=True, text=True, check=False
    )
    assert out.returncode in (0, 1), out.stderr
    return out.returncode == 0, out.stdout


def test_documentation_only(repo: Path) -> None:
    commit(repo, "README.md", "docs/adr/1.md", "site/index.html", "changes/x.toml")
    commit(repo, ".claude/skills/run-etl/SKILL.md")
    assert docs_only(repo)[0]


@pytest.mark.parametrize(
    "path",
    [
        "src/a.sql", "scripts/b.sh", ".gitlab-ci.yml", "Makefile", "pyproject.toml",
        "tests/fixtures/README.md", "changes/README.md", "changes/sub/x.toml",
        ".claude/settings.json", "new-directory/file.md",
    ],
)  # fmt: skip
def test_anything_else_runs_the_tests(repo: Path, path: str) -> None:
    commit(repo, "docs/a.md", path)
    skipped, why = docs_only(repo)
    assert not skipped and path in why


def test_code_in_an_earlier_push_still_counts(repo: Path) -> None:
    commit(repo, "src/a.sql")
    commit(repo, "docs/a.md")
    assert not docs_only(repo)[0]


def test_moving_code_into_docs_runs_the_tests(repo: Path) -> None:
    git(repo, "mv", "src/a.sql", "docs/a.sql")
    git(repo, "commit", "-q", "-m", "move")
    assert "src/a.sql" in docs_only(repo)[1]


def test_deleting_documentation_is_documentation(repo: Path) -> None:
    git(repo, "rm", "-q", "docs/a.md")
    git(repo, "commit", "-q", "-m", "delete")
    assert docs_only(repo)[0]


def test_uat_signoff_waits_for_a_person_for_every_code_file() -> None:
    """The paths of uat-signoff in .gitlab-ci.yml and the script agree on every file here."""
    root = SCRIPT.parents[1]
    job = (root / ".gitlab-ci.yml").read_text(encoding="utf-8").split("\nuat-signoff:\n")[1]
    block = job.split("paths:", 1)[1].split("when: manual", 1)[0]
    globs = re.findall(r'- "(.+)"', block)
    for glob_ in [g for g in globs if "{" in g]:  # GitLab expands braces, Python does not
        head, choices, tail = re.fullmatch(r"(.*)\{(.*)\}(.*)", glob_).groups()  # type: ignore[union-attr]
        globs.remove(glob_)
        globs += [head + choice + tail for choice in choices.split(",")]
    tracked = git(root, "ls-files", "--cached", "--others", "--exclude-standard").splitlines()
    out = subprocess.run(  # noqa: S603 - fixed repository script
        [str(SCRIPT), "--code-files"],
        input="\n".join(tracked) + "\n",
        capture_output=True,
        text=True,
        check=True,
    )
    manual = {f for f in tracked if any(PurePosixPath(f).full_match(g) for g in globs)}
    assert manual == set(out.stdout.splitlines()) and "src/sql/DwhDemo/DwhDemo.sqlproj" in manual


def test_no_change_runs_the_tests(repo: Path) -> None:
    assert not docs_only(repo)[0]


def test_develop_moving_on_does_not_count(repo: Path) -> None:
    commit(repo.parent / "origin", "src/b.sql")
    commit(repo, "docs/a.md")
    assert docs_only(repo)[0]


@pytest.mark.parametrize("branch", ["release/0.5", "hotfix/1-x", "main"])
def test_other_branches_always_run_the_tests(repo: Path, branch: str) -> None:
    commit(repo, "docs/a.md")
    assert not docs_only(repo, CI_COMMIT_BRANCH=branch)[0]


def test_tags_always_run_the_tests(repo: Path) -> None:
    commit(repo, "docs/a.md")
    assert not docs_only(repo, CI_COMMIT_TAG="v1.0.0-rc.1")[0]


@pytest.mark.parametrize(("target", "skipped"), [("develop", True), ("release/0.5", False)])
def test_merge_requests(repo: Path, target: str, skipped: bool) -> None:
    commit(repo, "docs/a.md")
    ci = {
        "CI_PIPELINE_SOURCE": "merge_request_event",
        "CI_MERGE_REQUEST_TARGET_BRANCH_NAME": target,
    }
    assert docs_only(repo, **ci)[0] is skipped


@pytest.mark.parametrize(("path", "skipped"), [("docs/a.md", True), ("src/a.sql", False)])
def test_develop_compares_the_merge(repo: Path, path: str, skipped: bool) -> None:
    before = git(repo, "rev-parse", "origin/develop")
    commit(repo, path)
    git(repo, "switch", "-q", "develop")
    git(repo, "merge", "-q", "--no-ff", "-m", "Merge", "feature/x")
    ci = {"CI_COMMIT_BRANCH": "develop", "CI_COMMIT_BEFORE_SHA": before}
    assert docs_only(repo, **ci)[0] is skipped
    # A push that carries more than this merge, or a direct commit, runs them.
    assert not docs_only(repo, **{**ci, "CI_COMMIT_BEFORE_SHA": "0" * 40})[0]
    merged = git(repo, "rev-parse", "HEAD")
    commit(repo, "docs/a.md")
    assert not docs_only(repo, CI_COMMIT_BRANCH="develop", CI_COMMIT_BEFORE_SHA=merged)[0]
