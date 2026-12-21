"""scripts/release.py and scripts/release-cut.sh on throwaway Git repositories (brief §9.6)."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
RELEASE = REPO / "scripts" / "release.py"
ENV = {
    **os.environ,
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@t",
}
PROJ = "src/sql/DwhDemo/DwhDemo.sqlproj"


def git(repo: Path, *args: str) -> str:
    out = subprocess.run(  # noqa: S603 - test helper, fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=True,
        env=ENV,
    )
    return out.stdout.strip()


def commit(repo: Path, name: str, text: str, message: str) -> str:
    path = repo / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", message)
    return git(repo, "rev-parse", "HEAD")


def run(repo: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - the script under test
        [sys.executable, str(RELEASE), "--repo", str(repo), *args],
        capture_output=True,
        text=True,
        check=False,
        env=ENV,
    )


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    r = tmp_path / "repo"
    r.mkdir()
    git(r, "init", "-q", "-b", "develop")
    commit(r, PROJ, "<Project><DacVersion>0.4.0</DacVersion></Project>\n", "develop")
    return r


# ------------------------------------------------------------------------------ versions
def test_previous_release_is_the_highest_final_tag_below(repo: Path) -> None:
    git(repo, "tag", "v0.9.0")
    commit(repo, "a.txt", "a", "a")
    git(repo, "tag", "v0.10.0")  # semver, not text order: 0.10 > 0.9
    git(repo, "tag", "v0.11.0-rc.1")  # candidates are never a previous release
    git(repo, "switch", "-q", "-c", "release/0.10", "v0.10.0")
    commit(repo, "fix.txt", "fix", "hotfix")
    git(repo, "tag", "v0.10.1")  # on the release branch only: still found
    git(repo, "switch", "-q", "develop")
    assert run(repo, "previous-release", "0.11.0").stdout.strip() == "v0.10.1"
    assert run(repo, "previous-release", "0.10.1").stdout.strip() == "v0.10.0"
    assert run(repo, "previous-release", "0.9.0").stdout.strip() == ""
    assert run(repo, "previous-release", "1.0").returncode == 1


@pytest.mark.parametrize(
    ("tag", "version", "ok"),
    [
        ("v0.4.0-rc.1", "0.4.0", True),
        ("v0.4.0", "0.4.0", True),
        ("v0.4.1-rc.1", "0.4.0", False),
        ("0.4.0", "0.4.0", False),
        ("v0.4.0-beta", "0.4.0", False),
    ],
)
def test_check_tag(tmp_path: Path, tag: str, version: str, ok: bool) -> None:
    assert (run(tmp_path, "check-tag", tag, version).returncode == 0) is ok


def test_rc_for_final(repo: Path) -> None:
    git(repo, "tag", "v0.4.0-rc.1")
    commit(repo, "fix.txt", "fix", "fix")
    git(repo, "tag", "v0.4.0-rc.2")
    git(repo, "tag", "v0.4.0-rc.10")
    git(repo, "tag", "v0.4.0")
    assert run(repo, "rc-for-final", "v0.4.0").stdout.strip() == "v0.4.0-rc.10"
    git(repo, "tag", "v0.5.0")
    out = run(repo, "rc-for-final", "v0.5.0")
    assert out.returncode == 1 and "no release candidate" in out.stderr


# ------------------------------------------------------------------------------ packages
def _package(folder: Path, sha: str, version: str = "0.4.0") -> Path:
    (folder / "previous").mkdir(parents=True)
    (folder / "DwhDemo.dacpac").write_bytes(b"dacpac")
    (folder / "previous" / "DwhDemo.dacpac").write_bytes(b"old")
    (folder / "release.json").write_text(
        json.dumps({"version": version, "commit_sha": sha}), encoding="utf-8"
    )
    # The format of release-package.sh's `sha256sum` over `find .`: "<digest>  ./<path>".
    files = sorted(p for p in folder.rglob("*") if p.is_file())
    lines = [
        f"{hashlib.sha256(f.read_bytes()).hexdigest()}  ./{f.relative_to(folder)}" for f in files
    ]
    (folder / "SHA256SUMS").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return folder


def test_verify_package(tmp_path: Path) -> None:
    sha = "a" * 40
    pkg = _package(tmp_path / "pkg", sha)
    assert (
        run(tmp_path, "verify-package", str(pkg), "--commit", sha, "--version", "0.4.0").returncode
        == 0
    )
    wrong_commit = run(tmp_path, "verify-package", str(pkg), "--commit", "b" * 40)
    assert (
        wrong_commit.returncode == 1
        and "tag the accepted candidate's commit" in wrong_commit.stderr
    )
    wrong_version = run(tmp_path, "verify-package", str(pkg), "--commit", sha, "--version", "0.4.1")
    assert wrong_version.returncode == 1


@pytest.mark.parametrize(
    ("tamper", "message"),
    [
        (
            lambda p: (p / "DwhDemo.dacpac").write_bytes(b"other"),
            "checksum differs: DwhDemo.dacpac",
        ),
        (lambda p: (p / "extra.sql").write_text("x"), "not in SHA256SUMS: extra.sql"),
        (
            lambda p: (p / "previous" / "DwhDemo.dacpac").unlink(),
            "missing: previous/DwhDemo.dacpac",
        ),
    ],
)
def test_a_changed_package_is_not_promoted(tmp_path: Path, tamper: object, message: str) -> None:
    sha = "a" * 40
    pkg = _package(tmp_path / "pkg", sha)
    assert callable(tamper)
    tamper(pkg)
    out = run(tmp_path, "verify-package", str(pkg), "--commit", sha)
    assert out.returncode == 1 and message in out.stderr


# ------------------------------------------------------------------------------ merge back
def test_merge_back(repo: Path) -> None:
    git(repo, "switch", "-q", "-c", "release/0.4")
    commit(repo, "notes.md", "notes", "Release cut 0.4\n\nRelease-Cut: 0.4")
    fix = commit(repo, "fix.sql", "fix", "Fix on RC")
    dropped = commit(repo, "feat.sql", "", "Revert feature x\n\nDropped-Feature: feature/x")
    out = run(repo, "merge-back", "release/0.4", "--develop", "develop")
    assert out.returncode == 1
    assert f"{fix[:8]} Fix on RC" in out.stdout and "release-only" in out.stdout

    git(repo, "switch", "-q", "develop")
    git(repo, "merge", "-q", "--no-ff", "-m", "Merge release/0.4", "release/0.4")
    out = run(repo, "merge-back", "release/0.4", "--develop", "develop")
    assert out.returncode == 1 and f"git revert {dropped[:8]}" in out.stdout, (
        "the drop reached develop"
    )

    git(repo, "revert", "--no-edit", dropped)
    out = run(repo, "merge-back", "release/0.4", "--develop", "develop")
    assert out.returncode == 0 and "result: up to date" in out.stdout


# ------------------------------------------------------------------------------ release cut
def _record(feature: str, target: str) -> str:
    return (
        f'feature = "{feature}"\ntitle = "{feature}"\ntarget_release = "{target}"\n'
        f'notes = "{feature} notes"\n'
    )


def _cut(repo: Path, release: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(  # noqa: S603 - the script under test
        [str(REPO / "scripts/release-cut.sh"), release, "--base", "develop"],
        capture_output=True,
        text=True,
        check=False,
        env={**ENV, "RELEASE_REPO": str(repo)},
    )


def test_release_cut(repo: Path) -> None:
    commit(repo, "changes/a.toml", _record("feature/a", "0.4"), "feature a")
    shutil.copy(REPO / "changes/README.md", repo / "changes/README.md")
    commit(repo, "changes/b.toml", _record("feature/b", "0.4"), "feature b")
    out = _cut(repo, "0.4")
    assert out.returncode == 0, out.stdout + out.stderr

    for branch, version in (("release/0.4", "0.4.0"), ("chore/start-0.5", "0.5.0")):
        files = git(repo, "ls-tree", "-r", "--name-only", branch).split()
        assert "docs/releases/v0.4.0.md" in files and "changes/README.md" in files
        assert not [f for f in files if f.endswith(".toml")], "records collected"
        assert f"<DacVersion>{version}</DacVersion>" in git(repo, "show", f"{branch}:{PROJ}")
        assert "Release-Cut: 0.4" in git(repo, "log", "-1", "--format=%B", branch)
    notes = git(repo, "show", "release/0.4:docs/releases/v0.4.0.md")
    assert "## Features in this release (2)" in notes and "feature/b notes" in notes
    assert git(repo, "rev-parse", "--abbrev-ref", "HEAD") == "develop", "checkout untouched"
    assert _cut(repo, "0.4").returncode == 1, "the release branch exists"


def test_release_cut_refuses_a_feature_for_another_release(repo: Path) -> None:
    commit(repo, "changes/a.toml", _record("feature/a", "0.5"), "feature a")
    out = _cut(repo, "0.4")
    assert out.returncode == 1 and "feature/a is merged but targets 0.5" in out.stdout
    assert "release/0.4" not in git(repo, "branch", "--list")


# ------------------------------------------------------------------------------ RC deploy check
def _report(path: Path, ops: dict[str, list[str]]) -> Path:
    body = "".join(
        f'<Operation Name="{op}">'
        + "".join(f'<Item Value="{v}" Type="SqlProcedure" />' for v in values)
        + "</Operation>"
        for op, values in ops.items()
    )
    path.write_text(f"<DeploymentReport><Operations>{body}</Operations></DeploymentReport>")
    return path


@pytest.mark.parametrize(
    ("package", "target", "exit_code", "message"),
    [
        # The offline package re-defines an object that uses $(SourceDatabase): tolerated.
        ({"Create": ["[dw].[v]"], "Alter": ["[etl].[p]"]}, {"Create": ["[dw].[v]"]}, 0,
         "tolerated"),
        # The target would get a change the package does not have: refused.
        ({"Create": ["[dw].[v]"]}, {"Create": ["[dw].[v]"], "Drop": ["[dw].[x]"]}, 1,
         "only against the target: Drop [dw].[x]"),
        # The package creates an object the target already has: refused (not an offline effect).
        ({"Create": ["[dw].[v]", "[dw].[w]"]}, {"Create": ["[dw].[v]"]}, 1,
         "only in the package: Create [dw].[w]"),
    ],
)  # fmt: skip
def test_rc_gets_the_package_changes(
    tmp_path: Path, package: dict[str, list[str]], target: dict[str, list[str]], exit_code: int,
    message: str,
) -> None:  # fmt: skip
    out = subprocess.run(  # noqa: S603 - the tool under test
        [
            sys.executable, str(REPO / "scripts/deploytool.py"), "same-operations",
            str(_report(tmp_path / "package.xml", package)),
            str(_report(tmp_path / "target.xml", target)),
        ],
        capture_output=True, text=True, check=False, env=ENV,
    )  # fmt: skip
    assert out.returncode == exit_code and message in out.stdout
