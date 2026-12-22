"""Compositions of a shared UAT database (brief §9.3, ADR 0007).

A shared UAT database holds develop plus every feature under test in it, each at a recorded
commit. A UAT deployment always deploys the whole composition, built as one dacpac: deploying a
single feature's dacpac would remove or revert the other features (a dacpac describes the whole
database). This tool does the Git part. It needs no database: scripts/compose-uat.sh reads the
current composition from the deployment history, calls this tool, builds and deploys.

Commands:
  plan  --env ENV --base REF [--current FILE] [--feature BRANCH[@SHA]] [--remove BRANCH]
        Print the next composition as JSON:
        - start from the current composition (FILE; missing or empty means none);
        - add or update one feature (keeps its place in the order; new ones are appended), or
          remove one;
        - drop features whose recorded commit is already in the base (merged into develop).
        Exit 2 on invalid input.
  merge --composition FILE --worktree DIR
        In DIR (a scratch worktree at the base commit) merge every feature commit in order.
        Print the composed commit. Exit 5 on a conflict, naming the features in conflict.

The composed commit exists only in the scratch worktree. It is never pushed or merged anywhere.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

FEATURE_BRANCH = re.compile(r"^feature/[A-Za-z0-9][A-Za-z0-9._/-]*$")
EXIT_INVALID = 2
EXIT_CONFLICT = 5
_IDENTITY = ["-c", "user.name=dwh-compose", "-c", "user.email=dwh-compose@localhost"]


class ComposeError(Exception):
    def __init__(self, message: str, code: int = EXIT_INVALID) -> None:
        super().__init__(message)
        self.code = code


def git(repo: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(  # noqa: S603 - fixed git subcommands, validated arguments
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=False,
    )
    if check and result.returncode != 0:
        raise ComposeError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result


def _now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def resolve_commit(repo: Path, rev: str) -> str:
    """Full SHA of a revision; fetch a bare SHA from origin if it is not available locally."""
    found = git(repo, "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}", check=False)
    if found.returncode == 0:
        return found.stdout.strip()
    fetchable = re.fullmatch(r"[0-9a-f]{40}", rev) is not None
    if fetchable and git(repo, "fetch", "--quiet", "origin", rev, check=False).returncode == 0:
        return resolve_commit(repo, rev)
    raise ComposeError(
        f"commit {rev} is not available (deleted or rewritten branch?). "
        "Redeploy that feature at its current commit, or remove it from the composition."
    )


def resolve_branch(repo: Path, branch: str) -> str:
    for rev in (f"origin/{branch}", branch):
        found = git(repo, "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}", check=False)
        if found.returncode == 0:
            return found.stdout.strip()
    raise ComposeError(f"branch {branch} not found (fetch it first)")


def is_ancestor(repo: Path, commit: str, of: str) -> bool:
    return git(repo, "merge-base", "--is-ancestor", commit, of, check=False).returncode == 0


def _feature_arg(value: str) -> tuple[str, str | None]:
    branch, _, sha = value.partition("@")
    if not FEATURE_BRANCH.match(branch):
        raise ComposeError(f"not a feature branch: {branch!r} (UAT composes feature/* only)")
    return branch, sha or None


def load(path: Path | None) -> dict[str, Any]:
    if path is None or not path.exists() or not path.read_text(encoding="utf-8").strip():
        return {}
    data: dict[str, Any] = json.loads(path.read_text(encoding="utf-8"))
    return data


def plan(
    repo: Path,
    env: str,
    base: str,
    current: dict[str, Any],
    feature: str | None = None,
    remove: str | None = None,
) -> dict[str, Any]:
    base_sha = resolve_commit(repo, base)
    features: list[dict[str, Any]] = [dict(f) for f in current.get("features", [])]
    dropped: list[dict[str, Any]] = []
    action = "refresh"

    if remove is not None:
        branch, _ = _feature_arg(remove)
        kept = [f for f in features if f["branch"] != branch]
        if len(kept) == len(features):
            raise ComposeError(f"{branch} is not in the composition of {env}")
        gone = next(f for f in features if f["branch"] == branch)
        dropped.append({"branch": branch, "sha": gone["sha"], "reason": "removed"})
        features, action = kept, f"remove {branch}"

    if feature is not None:
        branch, sha = _feature_arg(feature)
        tip = resolve_branch(repo, branch)
        sha = resolve_commit(repo, sha) if sha else tip
        if sha != tip:
            # Only the branch's newest commit may enter UAT: an older pipeline (before a fix or a
            # rebase) would deploy an outdated commit. This replaces GitLab's "prevent outdated
            # deployment jobs", which compares pipelines across all branches of an environment
            # and so also blocks develop's refresh and rollback jobs.
            raise ComposeError(
                f"{branch}@{sha[:8]} is not the branch's current commit ({tip[:8]}): "
                "deploy from the branch's newest pipeline"
            )
        if is_ancestor(repo, sha, base_sha):
            raise ComposeError(f"{branch}@{sha[:8]} is already in {base}: nothing to test in UAT")
        for f in features:
            if f["branch"] == branch:
                f["sha"], f["updated_at"] = sha, _now()
                break
        else:
            features.append({"branch": branch, "sha": sha, "since": _now(), "updated_at": _now()})
        action = f"deploy {branch}@{sha[:8]}"

    still: list[dict[str, Any]] = []
    for f in features:
        sha = resolve_commit(repo, f["sha"])
        if is_ancestor(repo, sha, base_sha):
            dropped.append({"branch": f["branch"], "sha": sha, "reason": f"merged into {base}"})
        else:
            still.append(f)

    return {
        "environment": env,
        "action": action,
        "base": {"ref": base, "sha": base_sha},
        "features": still,
        "dropped": dropped,
        "planned_at": _now(),
    }


def _conflicts(repo: Path, ours: str, theirs: str) -> bool:
    """True if merging theirs into ours conflicts (git merge-tree, no worktree needed)."""
    return git(repo, "merge-tree", "--write-tree", ours, theirs, check=False).returncode == 1


def merge(composition: dict[str, Any], worktree: Path) -> str:
    base_sha = composition["base"]["sha"]
    merged: list[dict[str, Any]] = []
    for f in composition["features"]:
        result = git(
            worktree, *_IDENTITY, "merge", "--no-ff", "--no-edit",
            "-m", f"compose {composition['environment']}: {f['branch']}", f["sha"],
            check=False,
        )  # fmt: skip
        if result.returncode != 0:
            git(worktree, "merge", "--abort", check=False)
            if _conflicts(worktree, base_sha, f["sha"]):
                culprits = ["develop (rebase the feature onto develop)"]
            else:
                culprits = [m["branch"] for m in merged if _conflicts(worktree, m["sha"], f["sha"])]
                culprits = culprits or [
                    "the combination of " + ", ".join(m["branch"] for m in merged)
                ]
            raise ComposeError(
                f"{f['branch']}@{f['sha'][:8]} conflicts with: {'; '.join(culprits)}. "
                "Coordinate the features: rebase one onto the other, or move one to the "
                "other UAT database.",
                EXIT_CONFLICT,
            )
        merged.append(f)
    return git(worktree, "rev-parse", "HEAD").stdout.strip()


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="compose.py", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--env", required=True)
    p.add_argument("--base", required=True)
    p.add_argument("--current", type=Path)
    p.add_argument("--repo", type=Path, default=Path.cwd())
    group = p.add_mutually_exclusive_group()
    group.add_argument("--feature")
    group.add_argument("--remove")
    m = sub.add_parser("merge")
    m.add_argument("--composition", type=Path, required=True)
    m.add_argument("--worktree", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "plan":
            current = load(args.current)
            out = plan(args.repo, args.env, args.base, current, args.feature, args.remove)
            print(json.dumps(out, indent=2))
        else:
            print(merge(load(args.composition), args.worktree))
    except ComposeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return exc.code
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
