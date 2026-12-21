"""Release tooling without a database (brief §9.6): versions, packages, merge back.

Commands (--repo defaults to the current directory):
  previous-release VERSION
        The previous release of VERSION (X.Y.Z): the highest final tag vA.B.C below it, by
        semantic version, on any branch. Prints the tag, or nothing for the first release.
  check-tag TAG DACPAC
        TAG (vX.Y.Z or vX.Y.Z-rc.N) must name the dacpac's version. Exit 1 if not.
  verify-package DIR --commit SHA [--version X.Y.Z]
        A release package is intact (every file listed in SHA256SUMS, and only those, with
        matching checksums), was built from SHA and is version X.Y.Z. Used to promote a release
        candidate's package to the final tag without rebuilding it. Exit 1 if not.
  rc-for-final TAG
        The release candidate a final tag promotes: the highest vX.Y.Z-rc.N on the same commit.
        Exit 1 if there is none (a final tag needs an accepted candidate).
  merge-back RELEASE [--develop REV]
        Commits of the release branch that develop does not have yet, split into fixes to merge
        back and release-only commits (the cut, and feature drops: reverts with a
        "Dropped-Feature:" trailer, which develop must undo after the merge back). Exit 1 if
        fixes are missing from develop, or a feature drop reached develop without being undone.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

FINAL = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)(?:-rc\.(\d+))?$")
VERSION = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")


class ReleaseError(Exception):
    pass


def git(repo: Path, *args: str, check: bool = True) -> str:
    out = subprocess.run(  # noqa: S603 - fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=False,
    )
    if check and out.returncode != 0:
        raise ReleaseError(f"git {' '.join(args)}: {out.stderr.strip()}")
    return out.stdout


def parse_version(version: str) -> tuple[int, int, int]:
    m = VERSION.match(version)
    if not m:
        raise ReleaseError(f"not a version X.Y.Z: {version!r}")
    return int(m[1]), int(m[2]), int(m[3])


def previous_release(repo: Path, version: str) -> str | None:
    this = parse_version(version)
    finals = []
    for tag in git(repo, "tag", "--list", "v*").split():
        m = FINAL.match(tag)
        if m and (v := (int(m[1]), int(m[2]), int(m[3]))) < this:
            finals.append((v, tag))
    return max(finals)[1] if finals else None


def check_tag(tag: str, dac_version: str) -> None:
    m = TAG.match(tag)
    if not m:
        raise ReleaseError(f"{tag} is not a release tag (vX.Y.Z or vX.Y.Z-rc.N)")
    if f"{m[1]}.{m[2]}.{m[3]}" != dac_version:
        raise ReleaseError(
            f"{tag} does not match the dacpac version {dac_version}: set DacVersion on the "
            "release branch (scripts/release-cut.sh does it at the cut)"
        )


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_package(folder: Path, commit: str, version: str | None) -> dict[str, Any]:
    sums = folder / "SHA256SUMS"
    if not sums.is_file():
        raise ReleaseError(f"{folder} has no SHA256SUMS")
    listed: dict[str, str] = {}
    for line in sums.read_text(encoding="utf-8").splitlines():
        digest, name = line.split(maxsplit=1)
        listed[name.removeprefix("./")] = digest
    present = {
        str(p.relative_to(folder))
        for p in folder.rglob("*")
        if p.is_file() and p.name != "SHA256SUMS" and p.name != "promotion.json"
    }
    problems = [f"not in SHA256SUMS: {n}" for n in sorted(present - set(listed))]
    problems += [f"missing: {n}" for n in sorted(set(listed) - present)]
    problems += [
        f"checksum differs: {n}"
        for n in sorted(set(listed) & present)
        if _sha256(folder / n) != listed[n]
    ]
    if problems:
        raise ReleaseError("the package is not intact: " + "; ".join(problems))
    release: dict[str, Any] = json.loads((folder / "release.json").read_text(encoding="utf-8"))
    if release.get("commit_sha") != commit:
        raise ReleaseError(
            f"the package was built from {str(release.get('commit_sha'))[:8]}, "
            f"not {commit[:8]}: tag the accepted candidate's commit"
        )
    if version and release.get("version") != version:
        raise ReleaseError(f"the package is version {release.get('version')}, not {version}")
    return release


def rc_for_final(repo: Path, tag: str) -> str:
    m = FINAL.match(tag)
    if not m:
        raise ReleaseError(f"{tag} is not a final release tag vX.Y.Z")
    candidates = []
    for t in git(repo, "tag", "--points-at", f"{tag}^{{commit}}").split():
        c = TAG.match(t)
        if c and c[4] is not None and (c[1], c[2], c[3]) == (m[1], m[2], m[3]):
            candidates.append((int(c[4]), t))
    if not candidates:
        raise ReleaseError(
            f"no release candidate {tag}-rc.N on the commit of {tag}: a release is the "
            "accepted candidate's commit"
        )
    return max(candidates)[1]


def _commits(repo: Path, rev_range: str) -> list[dict[str, str]]:
    out = git(repo, "log", "--no-merges", "--format=%H%x1f%s%x1f%B%x1e", rev_range)
    commits = []
    for entry in out.split("\x1e"):
        if entry.strip():
            sha, subject, body = entry.strip("\n").split("\x1f", 2)
            commits.append({"sha": sha, "subject": subject, "body": body})
    return commits


def _trailer(body: str, key: str) -> str | None:
    m = re.search(rf"^{re.escape(key)}:\s*(.+)$", body, re.MULTILINE)
    return m[1].strip() if m else None


def merge_back(repo: Path, release: str, develop: str) -> dict[str, Any]:
    missing, release_only = [], []
    for c in _commits(repo, f"{develop}..{release}"):
        if _trailer(c["body"], "Release-Cut") or _trailer(c["body"], "Dropped-Feature"):
            release_only.append(c)
        else:
            missing.append(c)
    # A feature drop that reached develop (through a merge back) must be undone there.
    undone = {
        m[1]
        for c in _commits(repo, develop)
        if (m := re.search(r"This reverts commit ([0-9a-f]{40})", c["body"]))
    }
    drops_merged = [
        c
        for c in _commits(repo, develop)
        if _trailer(c["body"], "Dropped-Feature") and c["sha"] not in undone
    ]
    return {
        "release": release,
        "develop": develop,
        "missing_fixes": [{"sha": c["sha"], "subject": c["subject"]} for c in missing],
        "release_only": [{"sha": c["sha"], "subject": c["subject"]} for c in release_only],
        "drops_not_undone": [
            {
                "sha": c["sha"],
                "subject": c["subject"],
                "feature": _trailer(c["body"], "Dropped-Feature"),
            }
            for c in drops_merged
        ],
    }


def print_merge_back(r: dict[str, Any]) -> None:
    print(f"Merge back {r['release']} -> {r['develop']}")
    print(f"  fixes not yet in develop: {len(r['missing_fixes'])}")
    for c in r["missing_fixes"]:
        print(f"    {c['sha'][:8]} {c['subject']}")
    if r["release_only"]:
        print(
            f"  release-only (cut, feature drops; not needed in develop): {len(r['release_only'])}"
        )
        for c in r["release_only"]:
            print(f"    {c['sha'][:8]} {c['subject']}")
    for c in r["drops_not_undone"]:
        print(
            f"  ERROR: the drop of {c['feature']} ({c['sha'][:8]}) reached develop: undo it there "
            f"with 'git revert {c['sha'][:8]}' so the feature stays in develop"
        )
    if r["missing_fixes"]:
        print("  action: merge the release branch into develop (a merge request)")
    ok = not r["missing_fixes"] and not r["drops_not_undone"]
    print("  result: " + ("up to date" if ok else "ACTION NEEDED"))


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="release.py", description=__doc__.splitlines()[0])
    parser.add_argument("--repo", type=Path, default=Path.cwd())
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("previous-release").add_argument("version")
    t = sub.add_parser("check-tag")
    t.add_argument("tag")
    t.add_argument("dac_version")
    v = sub.add_parser("verify-package")
    v.add_argument("folder", type=Path)
    v.add_argument("--commit", required=True)
    v.add_argument("--version")
    sub.add_parser("rc-for-final").add_argument("tag")
    m = sub.add_parser("merge-back")
    m.add_argument("release")
    m.add_argument("--develop", default="origin/develop")
    args = parser.parse_args(argv)
    try:
        if args.command == "previous-release":
            print(previous_release(args.repo, args.version) or "")
        elif args.command == "check-tag":
            check_tag(args.tag, args.dac_version)
        elif args.command == "verify-package":
            release = verify_package(args.folder, args.commit, args.version)
            print(f"package {release['version']} intact, built from {args.commit[:8]}")
        elif args.command == "rc-for-final":
            print(rc_for_final(args.repo, args.tag))
        else:
            result = merge_back(args.repo, args.release, args.develop)
            print_merge_back(result)
            return 0 if not result["missing_fixes"] and not result["drops_not_undone"] else 1
    except ReleaseError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
