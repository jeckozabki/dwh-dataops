"""Feature records, change sets, overlaps and the release cut check (brief §9.4, §9.5, §9.6).

Every feature branch carries one record, changes/<slug>.toml, where <slug> is the branch name
without "feature/" ("/" becomes "-"). It holds the target release and the dependencies on other
features or teams. One file per feature, so parallel features never conflict on it. Records
travel with their branch: the records on develop are the merged features; at a release cut they
are collected into the release notes and removed (M15).

Commands (exit 0 unless stated; --repo defaults to the current directory):
  validate [--ref REF] [--require BRANCH]
        Check every record of REF (default: the working tree) against the format below.
        --require: BRANCH must have its own record. Exit 1 on errors.
  change-set REF [--base REV]
        Database objects REF adds, changes or drops compared with its merge base with the base
        (default origin/develop, else develop), and the objects that depend on them. JSON.
  overlap REF [--base REV] [--markdown FILE]
        The change set of REF against every other open branch (origin/feature/*, hotfix/*,
        release/*): objects both change ("direct"), and objects one changes that the other's
        changes read or are read by ("indirect"). Informational: never fails. JSON, and
        Markdown to FILE.
  version-check REF [--base REV]
        Features do not change DacVersion (it is set at the release cut, brief §9.1): exit 1 if
        REF changes it compared with its merge base with the base.
  notes X.Y --out FILE [--base REV]
        Release notes (Markdown) from the same data as cut-check; refuses if the check fails.
  cut-check X.Y [--base REV]
        Release cut check for release X.Y: features targeted at X.Y that are not merged, merged
        features targeted elsewhere (an error), and held features. Exit 1 on errors.

Record format (TOML):
  feature        = "feature/123-product-model"      # the branch
  title          = "Product model name on DimProduct and vInternetSales"
  target_release = "0.4"                            # "X.Y", or "unscheduled"
  notes          = "One line for the release notes."
  held_reason    = "Waits for the reporting team"   # optional
  [[dependencies]]                                  # optional, repeatable
  kind = "team"            # "team" or "feature"
  name = "Reporting team"  # or a feature branch
  date = 2027-01-15        # optional: the agreed date
  note = "Adopts the new view columns"              # optional
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

PROJECT = "src/sql/DwhDemo"
CHANGES = "changes"
RELEASE = re.compile(r"^\d+\.\d+$")
FEATURE = re.compile(r"^feature/[A-Za-z0-9][A-Za-z0-9._/-]*$")
REQUIRED = {"feature": str, "title": str, "target_release": str, "notes": str}
OPTIONAL = {"held_reason": str, "dependencies": list}
DEP_KEYS = {"kind", "name", "date", "note"}
_CREATE = re.compile(
    r"\bCREATE\s+(?:OR\s+ALTER\s+)?(TABLE|VIEW|PROC(?:EDURE)?|FUNCTION|SCHEMA|ROLE|TYPE|SEQUENCE)"
    r"\s+((?:\[[^\]]+\]|\w+)(?:\s*\.\s*(?:\[[^\]]+\]|\w+))?)",
    re.IGNORECASE,
)
_COMMENTS = re.compile(r"--[^\n]*|/\*.*?\*/", re.DOTALL)
# Files that hold no CREATE but still matter to the database: named pseudo-objects.
PSEUDO = {
    f"{PROJECT}/Security/Permissions.sql": "(role permissions)",
    f"{PROJECT}/PostDeployment/Script.PostDeployment.sql": "(post-deployment script)",
    f"{PROJECT}/DwhDemo.sqlproj": "(project settings)",
}


class GitError(Exception):
    pass


def git(repo: Path, *args: str, check: bool = True) -> str:
    out = subprocess.run(  # noqa: S603 - fixed git subcommands
        ["git", "-C", str(repo), *args],  # noqa: S607
        capture_output=True,
        text=True,
        check=False,
    )
    if check and out.returncode != 0:
        raise GitError(f"git {' '.join(args)}: {out.stderr.strip()}")
    return out.stdout


def rev_exists(repo: Path, rev: str) -> bool:
    return (
        subprocess.run(  # noqa: S603 - fixed git subcommand
            ["git", "-C", str(repo), "rev-parse", "--verify", "--quiet", f"{rev}^{{commit}}"],  # noqa: S607
            capture_output=True,
            check=False,
        ).returncode
        == 0
    )


def default_base(repo: Path) -> str:
    return "origin/develop" if rev_exists(repo, "origin/develop") else "develop"


def slug(branch: str) -> str:
    return branch.removeprefix("feature/").replace("/", "-")


def record_path(branch: str) -> str:
    return f"{CHANGES}/{slug(branch)}.toml"


# ------------------------------------------------------------------------------ records
def validate_record(path: str, text: str) -> tuple[dict[str, Any] | None, list[str]]:
    errors: list[str] = []
    try:
        data = tomllib.loads(text)
    except tomllib.TOMLDecodeError as exc:
        return None, [f"{path}: not valid TOML: {exc}"]
    for key, kind in REQUIRED.items():
        if not isinstance(data.get(key), kind) or not data.get(key):
            errors.append(f"{path}: '{key}' is required ({kind.__name__})")
    for key in set(data) - set(REQUIRED) - set(OPTIONAL):
        errors.append(f"{path}: unknown key '{key}'")
    feature = data.get("feature", "")
    if isinstance(feature, str) and feature:
        if not FEATURE.match(feature):
            errors.append(f"{path}: 'feature' must be a feature/* branch, not {feature!r}")
        elif path != record_path(feature):
            errors.append(f"{path}: the record of {feature} must be {record_path(feature)}")
    target = data.get("target_release", "")
    if isinstance(target, str) and target and target != "unscheduled" and not RELEASE.match(target):
        errors.append(f"{path}: 'target_release' must be 'X.Y' or 'unscheduled', not {target!r}")
    if "held_reason" in data and not isinstance(data["held_reason"], str):
        errors.append(f"{path}: 'held_reason' must be a string")
    for i, dep in enumerate(
        data.get("dependencies", []) if isinstance(data.get("dependencies"), list) else []
    ):
        where = f"{path}: dependencies[{i}]"
        if not isinstance(dep, dict):
            errors.append(f"{where} must be a table")
            continue
        if dep.get("kind") not in ("team", "feature"):
            errors.append(f"{where}: 'kind' must be 'team' or 'feature'")
        if not isinstance(dep.get("name"), str) or not dep.get("name"):
            errors.append(f"{where}: 'name' is required")
        if dep.get("kind") == "feature" and not FEATURE.match(str(dep.get("name", ""))):
            errors.append(f"{where}: a feature dependency names a feature/* branch")
        if "date" in dep and not isinstance(dep["date"], dt.date):
            errors.append(f"{where}: 'date' must be a TOML date (YYYY-MM-DD)")
        for key in set(dep) - DEP_KEYS:
            errors.append(f"{where}: unknown key '{key}'")
    return (data if not errors else None), errors


def records_at(repo: Path, ref: str | None) -> dict[str, str]:
    """{path: text} of the records in REF, or in the working tree when REF is None."""
    if ref is None:
        folder = repo / CHANGES
        if not folder.is_dir():
            return {}
        return {
            f"{CHANGES}/{p.name}": p.read_text(encoding="utf-8")
            for p in sorted(folder.glob("*.toml"))
        }
    names = git(repo, "ls-tree", "--name-only", f"{ref}:{CHANGES}", check=False).split()
    return {
        f"{CHANGES}/{n}": git(repo, "show", f"{ref}:{CHANGES}/{n}")
        for n in names
        if n.endswith(".toml")
    }


def validate(repo: Path, ref: str | None, require: str | None) -> list[str]:
    errors: list[str] = []
    found = records_at(repo, ref)
    for path, text in found.items():
        errors += validate_record(path, text)[1]
    if require:
        if not FEATURE.match(require):
            return errors  # only feature branches carry records (develop, release, hotfix: none)
        if record_path(require) not in found:
            errors.append(
                f"{require} has no feature record: add {record_path(require)} "
                "(changes/README.md describes the format)"
            )
    return errors


# ------------------------------------------------------------------------------ change sets
def norm(name: str) -> str:
    parts = [p.strip().strip("[]") for p in name.split(".")]
    return ".".join(f"[{p}]" for p in parts)


def objects_in(text: str) -> list[str]:
    return sorted({norm(m.group(2)) for m in _CREATE.finditer(_COMMENTS.sub(" ", text))})


def _ref_pattern(obj: str) -> re.Pattern[str]:
    parts = [p.strip("[]") for p in obj.split(".")]
    alt = [rf"(?:\[{re.escape(p)}\]|\b{re.escape(p)}\b)" for p in parts]
    return re.compile(r"\s*\.\s*".join(alt), re.IGNORECASE)


@dataclass
class ChangeSet:
    ref: str
    sha: str
    base_sha: str
    added: set[str] = field(default_factory=set)
    changed: set[str] = field(default_factory=set)
    dropped: set[str] = field(default_factory=set)
    dependents: set[str] = field(default_factory=set)
    reads: set[str] = field(default_factory=set)
    other_files: list[str] = field(default_factory=list)

    @property
    def touched(self) -> set[str]:
        return self.added | self.changed | self.dropped

    def to_json(self) -> dict[str, Any]:
        return {
            "ref": self.ref,
            "sha": self.sha,
            "base_sha": self.base_sha,
            "objects": {
                "added": sorted(self.added),
                "changed": sorted(self.changed),
                "dropped": sorted(self.dropped),
            },
            "dependents": sorted(self.dependents),
            "reads": sorted(self.reads),
            "other_files": self.other_files,
        }


def sql_tree(repo: Path, ref: str) -> dict[str, str]:
    files = git(repo, "ls-tree", "-r", "--name-only", ref, "--", PROJECT).split()
    return {f: git(repo, "show", f"{ref}:{f}") for f in files if f.endswith(".sql")}


def change_set(repo: Path, ref: str, base: str) -> ChangeSet:
    sha = git(repo, "rev-parse", ref).strip()
    base_sha = git(repo, "merge-base", base, ref).strip()
    cs = ChangeSet(ref, sha, base_sha)
    diff = git(repo, "diff", "--name-status", "--no-renames", base_sha, sha).splitlines()
    for line in diff:
        status, path = line.split("\t", 1)
        if not path.startswith(PROJECT + "/"):
            cs.other_files.append(path)
            continue
        if path in PSEUDO:
            target = cs.added if status == "A" else cs.dropped if status == "D" else cs.changed
            target.add(PSEUDO[path])
            continue
        if not path.endswith(".sql"):
            cs.other_files.append(path)
            continue
        new = set(objects_in(git(repo, "show", f"{sha}:{path}"))) if status != "D" else set()
        old = set(objects_in(git(repo, "show", f"{base_sha}:{path}"))) if status != "A" else set()
        cs.added |= new - old
        cs.dropped |= old - new
        cs.changed |= new & old
    # Dependents: objects of REF whose definition references a touched object, transitively.
    tree = sql_tree(repo, sha)
    defined = {path: objects_in(text) for path, text in tree.items()}
    # Only schema-qualified objects propagate: a changed schema or role would otherwise make
    # every object in it a "dependent", which hides the real overlaps.
    frontier = {o for o in cs.touched if "." in o}
    seen = set(frontier)
    while frontier:
        patterns = [_ref_pattern(o) for o in frontier]
        frontier = set()
        for path, text in tree.items():
            body = _COMMENTS.sub(" ", text)
            for obj in defined[path]:
                if obj not in seen and any(p.search(body) for p in patterns):
                    seen.add(obj)
                    frontier.add(obj)
    cs.dependents = seen - cs.touched
    # Reads: objects that the changed objects' definitions reference (a view this branch adds
    # that reads a table another branch changes is an overlap, too).
    known = {o for objs in defined.values() for o in objs if "." in o}
    for path, text in tree.items():
        if set(defined[path]) & cs.touched:
            body = _COMMENTS.sub(" ", text)
            cs.reads |= {o for o in known - set(defined[path]) if _ref_pattern(o).search(body)}
    cs.reads -= cs.touched
    return cs


# ------------------------------------------------------------------------------ overlaps
def open_branches(repo: Path, base: str) -> list[str]:
    refs = git(
        repo, "for-each-ref", "--format=%(refname:short)",
        "refs/remotes/origin/feature", "refs/remotes/origin/hotfix", "refs/remotes/origin/release",
    ).split()  # fmt: skip
    if not refs:  # no remote: local branches (tests, offline work)
        refs = git(
            repo, "for-each-ref", "--format=%(refname:short)",
            "refs/heads/feature", "refs/heads/hotfix", "refs/heads/release",
        ).split()  # fmt: skip
    base_sha = git(repo, "rev-parse", base).strip()
    out = []
    for r in refs:
        sha = git(repo, "rev-parse", r).strip()
        merged = (
            subprocess.run(  # noqa: S603 - fixed git subcommand
                ["git", "-C", str(repo), "merge-base", "--is-ancestor", sha, base_sha],  # noqa: S607
                check=False,
            ).returncode
            == 0
        )
        if not merged:
            out.append(r)
    return out


def overlap(repo: Path, ref: str, base: str) -> dict[str, Any]:
    mine = change_set(repo, ref, base)
    report: dict[str, Any] = {"change_set": mine.to_json(), "overlaps": []}
    for other in open_branches(repo, base):
        if git(repo, "rev-parse", other).strip() == mine.sha or other.endswith("/" + ref):
            continue
        theirs = change_set(repo, other, base)
        direct = mine.touched & theirs.touched
        indirect = (
            (mine.touched & theirs.dependents)
            | (theirs.touched & mine.dependents)
            | (mine.touched & theirs.reads)
            | (theirs.touched & mine.reads)
        )
        if direct or indirect:
            report["overlaps"].append(
                {
                    "branch": other.removeprefix("origin/"),
                    "sha": theirs.sha,
                    "direct": sorted(direct),
                    "indirect": sorted(indirect - direct),
                }
            )
    return report


def overlap_markdown(report: dict[str, Any]) -> str:
    cs = report["change_set"]
    lines = [f"## Overlap report: `{cs['ref']}` @ `{cs['sha'][:8]}`", ""]
    objs = cs["objects"]
    for kind in ("added", "changed", "dropped"):
        if objs[kind]:
            lines.append(f"- **{kind}:** " + ", ".join(f"`{o}`" for o in objs[kind]))
    if cs["dependents"]:
        lines.append("- **depend on them:** " + ", ".join(f"`{o}`" for o in cs["dependents"]))
    if not any(objs.values()):
        lines.append("- no database objects changed")
    lines.append("")
    if not report["overlaps"]:
        lines.append("No overlap with any other open branch.")
    else:
        lines += [
            "| Other branch | Shared objects (direct) | Dependent objects (indirect) |",
            "|---|---|---|",
        ]
        for o in report["overlaps"]:
            direct = ", ".join(f"`{x}`" for x in o["direct"]) or "-"
            indirect = ", ".join(f"`{x}`" for x in o["indirect"]) or "-"
            lines.append(f"| `{o['branch']}` @ `{o['sha'][:8]}` | {direct} | {indirect} |")
        lines += [
            "",
            "An overlap does not block the pipeline. Agree a merge order: the second feature is "
            "rebased after the first one is merged, then redeployed to UAT and accepted again "
            "(brief §9.2, §9.4).",
        ]
    return "\n".join(lines) + "\n"


# ------------------------------------------------------------------------------ version
_DAC_VERSION = re.compile(r"<DacVersion>([^<]*)</DacVersion>")


def dac_version(repo: Path, rev: str) -> str | None:
    text = git(repo, "show", f"{rev}:{PROJECT}/DwhDemo.sqlproj", check=False)
    m = _DAC_VERSION.search(text)
    return m[1] if m else None


def version_change(repo: Path, ref: str, base: str) -> tuple[str | None, str | None]:
    merge_base = git(repo, "merge-base", base, ref).strip()
    return dac_version(repo, merge_base), dac_version(repo, ref)


# ------------------------------------------------------------------------------ release cut
def _version(v: str) -> tuple[int, int]:
    major, minor = v.split(".")
    return int(major), int(minor)


def cut_check(repo: Path, release: str, base: str) -> dict[str, Any]:
    if not RELEASE.match(release):
        raise ValueError(f"release must look like X.Y, not {release!r}")
    errors: list[str] = []
    merged = []
    for path, text in records_at(repo, base).items():
        rec, errs = validate_record(path, text)
        errors += errs
        if rec is None:
            continue
        merged.append(rec)
        if rec["target_release"] != release:
            errors.append(
                f"{rec['feature']} is merged but targets {rec['target_release']}: re-target it to "
                f"{release}, or revert its merge before the cut (never revert it on the release "
                "branch)"
            )
    not_merged, held, no_record = [], [], []
    for b in open_branches(repo, base):
        name = b.removeprefix("origin/")
        if not name.startswith("feature/"):
            continue
        text = git(repo, "show", f"{b}:{record_path(name)}", check=False)
        rec, _ = validate_record(record_path(name), text) if text else (None, [])
        if rec is None:
            no_record.append(name)
        elif rec["target_release"] == release:
            not_merged.append(rec)
        else:
            held.append(rec)
    return {
        "release": release,
        "base": base,
        "ok": not errors,
        "errors": errors,
        "merged": merged,
        "targeted_not_merged": not_merged,
        "held": held,
        "without_record": no_record,
    }


def _deps(rec: dict[str, Any]) -> str:
    deps = rec.get("dependencies", [])
    return "; ".join(
        f"{d['kind']} {d['name']}" + (f" ({d['date']})" if "date" in d else "") for d in deps
    )


def print_cut_check(result: dict[str, Any]) -> None:
    print(f"Release cut check for {result['release']} (base {result['base']})")
    print(f"  merged, in this release: {len(result['merged'])}")
    for r in result["merged"]:
        print(f"    {r['feature']}: {r['title']}")
    for label, key in (
        ("targeted at this release but NOT merged (left out of the cut)", "targeted_not_merged"),
        ("held for a later release", "held"),
    ):
        print(f"  {label}: {len(result[key])}")
        for r in result[key]:
            extra = "; ".join(x for x in (r.get("held_reason", ""), _deps(r)) if x)
            print(f"    {r['feature']} -> {r['target_release']}" + (f" ({extra})" if extra else ""))
    if result["without_record"]:
        print(f"  open feature branches without a record: {', '.join(result['without_record'])}")
    for e in result["errors"]:
        print(f"  ERROR: {e}")
    print("  result: " + ("OK" if result["ok"] else "FAILED"))


def _md(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def release_notes(result: dict[str, Any], sha: str) -> str:
    """Markdown release notes from a cut check result (brief §9.6 step 2)."""
    rel = result["release"]
    lines = [
        f"# DwhDemo {rel}.0 release notes",
        "",
        f"Generated at the release cut from the feature records (`changes/*.toml`) of "
        f"`{result['base']}` @ `{sha[:8]}`.",
        "",
        f"## Features in this release ({len(result['merged'])})",
        "",
    ]
    if result["merged"]:
        lines += ["| Feature | Change | Dependencies |", "|---|---|---|"]
        for r in sorted(result["merged"], key=lambda r: r["feature"]):
            change = f"**{_md(r['title'])}**. {_md(r['notes'])}"
            lines.append(f"| `{r['feature']}` | {change} | {_md(_deps(r)) or '-'} |")
    else:
        lines.append("None.")
    for title, key in (
        ("Held for a later release", "held"),
        (f"Targeted at {rel} but not merged (not in this release)", "targeted_not_merged"),
    ):
        if result[key]:
            lines += ["", f"## {title}", "", "| Feature | Target | Why | Dependencies |"]
            lines.append("|---|---|---|---|")
            for r in sorted(result[key], key=lambda r: r["feature"]):
                why = _md(r.get("held_reason", "")) or "-"
                deps = _md(_deps(r)) or "-"
                lines.append(f"| `{r['feature']}` | {r['target_release']} | {why} | {deps} |")
    return "\n".join(lines) + "\n"


# ------------------------------------------------------------------------------ CLI
def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="features.py", description=__doc__.splitlines()[0])
    parser.add_argument("--repo", type=Path, default=Path.cwd())
    sub = parser.add_subparsers(dest="command", required=True)
    v = sub.add_parser("validate")
    v.add_argument("--ref")
    v.add_argument("--require")
    c = sub.add_parser("change-set")
    c.add_argument("ref")
    c.add_argument("--base")
    o = sub.add_parser("overlap")
    o.add_argument("ref")
    o.add_argument("--base")
    o.add_argument("--markdown", type=Path)
    k = sub.add_parser("cut-check")
    k.add_argument("release")
    k.add_argument("--base")
    vc = sub.add_parser("version-check")
    vc.add_argument("ref")
    vc.add_argument("--base")
    n = sub.add_parser("notes")
    n.add_argument("release")
    n.add_argument("--base")
    n.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)
    repo: Path = args.repo
    base = getattr(args, "base", None) or default_base(repo)
    try:
        if args.command == "validate":
            errors = validate(repo, args.ref, args.require)
            for e in errors:
                print(f"ERROR: {e}", file=sys.stderr)
            print(
                f"feature records: {len(records_at(repo, args.ref))} checked, {len(errors)} errors"
            )
            return 1 if errors else 0
        if args.command == "change-set":
            print(json.dumps(change_set(repo, args.ref, base).to_json(), indent=2))
        elif args.command == "overlap":
            report = overlap(repo, args.ref, base)
            print(json.dumps(report, indent=2))
            if args.markdown:
                args.markdown.write_text(overlap_markdown(report), encoding="utf-8")
        elif args.command == "version-check":
            before, after = version_change(repo, args.ref, base)
            if before != after:
                print(
                    f"WARNING: {args.ref} changes DacVersion {before} -> {after}. Features do not "
                    "set the version: it is set at the release cut (scripts/release-cut.sh)."
                )
                return 1
            print(f"DacVersion unchanged ({after})")
        elif args.command == "notes":
            result = cut_check(repo, args.release, base)
            if not result["ok"]:
                print_cut_check(result)
                return 1
            sha = git(repo, "rev-parse", base).strip()
            args.out.write_text(release_notes(result, sha), encoding="utf-8")
            print(f"release notes: {args.out} ({len(result['merged'])} features)")
        else:
            result = cut_check(repo, args.release, base)
            print_cut_check(result)
            return 0 if result["ok"] else 1
    except (GitError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
