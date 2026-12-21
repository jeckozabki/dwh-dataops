"""Deployment helper for scripts/deploy.sh and scripts/rollback.sh.

Connects with the DWH_* environment variables (same as the ETL runner); no credentials in code.

Commands:
  server-name                         print the target server's machine name
  db-exists                           exit 0 if the warehouse database exists, else 1
  state <env>                         JSON of the current version of <env> (latest row with
                                      SchemaApplied = 1), {} if the database does not exist
  dacinfo <dacpac>                    JSON {name, version, sha256} of a dacpac
  classify <report.xml>               JSON {irreversible, reasons, operations}; exit 0
  discards <report.xml>               JSON list of data the (rollback) report would discard
  record <manifest.json>              insert a deploy.DeploymentHistory row; prints its id
  apply <script.sql> [VAR=value ...]  run a SQLCMD-mode script (setvar, on error exit, GO)
  role-revokes <script.sql>           print the REVOKE statements of a script whose grantee is a
                                      database role of the warehouse (one per line); exit 0
  same-composition <state.json> <composition.json>
                                      exit 0 if the composition equals the one deployed (same
                                      base commit and the same features at the same commits)
  signoff-evidence <env> <feature/BRANCH> <sha>
                                      is BRANCH@SHA in the latest applied (succeeded)
                                      deployment, with a successful ETL batch since? JSON;
                                      exit 1 with the reasons if not
"""

from __future__ import annotations

import dataclasses
import hashlib
import json
import re
import sys
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path
from typing import Any

import mssql_python

from dwh_etl.config import Settings

_GO = re.compile(r"^\s*GO\s*$", re.IGNORECASE)
_SETVAR = re.compile(r'^\s*:setvar\s+(\w+)\s+(?:"(.*)"|(\S+))\s*$', re.IGNORECASE)
_VAR = re.compile(r"\$\((\w+)\)")
_REVOKE = re.compile(
    r"\bREVOKE\s+([^;]+?)\s+TO\s+\[?([^\]\s;]+)\]?(?:\s+CASCADE)?\s*;", re.IGNORECASE
)


def _connect(database: str = "master") -> Any:
    settings = Settings.from_env()
    cs = dataclasses.replace(settings, database=database).connection_string()
    return mssql_python.connect(cs, autocommit=True, timeout=settings.login_timeout)


def _rows(
    sql: str, params: tuple[Any, ...] = (), database: str = "master"
) -> list[tuple[Any, ...]]:
    conn = _connect(database)
    try:
        cur = conn.cursor()
        cur.execute(sql, params)
        rows = [tuple(r) for r in cur.fetchall()]
        cur.close()
        return rows
    finally:
        conn.close()


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _warehouse() -> str:
    return Settings.from_env().database


def server_name() -> str:
    return str(_rows("SELECT CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128))")[0][0])


def db_exists() -> bool:
    return bool(_rows("SELECT COUNT(*) FROM sys.databases WHERE name = ?", (_warehouse(),))[0][0])


def state(env: str) -> dict[str, Any]:
    """Latest successful action: what version the environment is at, and where its dacpac is."""
    if not db_exists():
        return {}
    has_table = _rows("SELECT OBJECT_ID('deploy.DeploymentHistory')", database=_warehouse())[0][0]
    if has_table is None:
        return {"database_exists": True, "history": False}
    rows = _rows(
        # The interpolated part is one of two fixed column expressions, never input.
        "SELECT TOP (1) DeploymentId, Action, DeploymentRef, DacVersion, DacpacSha256, "  # noqa: S608
        f"PreviousDacVersion, ArchivePath, {_composition_column()} FROM deploy.DeploymentHistory "
        "WHERE Environment = ? AND SchemaApplied = 1 ORDER BY DeploymentId DESC",
        (env,),
        database=_warehouse(),
    )
    if not rows:
        return {"database_exists": True, "history": False}
    r = rows[0]
    keys = ["deployment_id", "action", "ref", "version", "sha256", "previous_version", "archive"]
    out: dict[str, Any] = {"database_exists": True, "history": True}
    out.update(zip(keys, r[:-1], strict=True))
    out["composition"] = json.loads(r[-1]) if r[-1] else None
    return out


def _has_composition() -> bool:
    """Versions before 0.4.0 have no Composition column (a deployment may start from one)."""
    found = _rows(
        "SELECT COL_LENGTH('deploy.DeploymentHistory', 'Composition')", database=_warehouse()
    )
    return found[0][0] is not None


def _composition_column() -> str:
    return "Composition" if _has_composition() else "CAST(NULL AS NVARCHAR(MAX))"


def dacinfo(path: Path) -> dict[str, str]:
    with zipfile.ZipFile(path) as z:
        root = ET.fromstring(z.read("DacMetadata.xml"))  # noqa: S314 - our own build output
    ns = {"d": root.tag.split("}")[0].strip("{")} if root.tag.startswith("{") else {}
    find = (lambda t: root.findtext(f"d:{t}", namespaces=ns)) if ns else root.findtext
    return {"name": find("Name") or "", "version": find("Version") or "", "sha256": sha256(path)}


def _report(path: Path) -> tuple[list[str], dict[str, list[tuple[str, str]]]]:
    root = ET.parse(path).getroot()  # noqa: S314 - SqlPackage report we generated
    alerts: list[str] = []
    ops: dict[str, list[tuple[str, str]]] = {}
    for el in root.iter():
        tag = el.tag.split("}")[-1]
        if tag == "Alert":
            for issue in el:
                alerts.append(f"{el.get('Name')}: {issue.get('Value')}")
        elif tag == "Operation":
            ops[el.get("Name") or "?"] = [(i.get("Value") or "", i.get("Type") or "") for i in el]
    return alerts, ops


# Operations that destroy stored data and that a rollback script cannot undo.
_DATA_DROPS = {"SqlTable", "SqlSimpleColumn", "SqlComputedColumn"}


def classify(path: Path) -> dict[str, Any]:
    alerts, ops = _report(path)
    reasons = [a for a in alerts if a.startswith("DataIssue")]
    reasons += [f"drop {t}: {v}" for v, t in ops.get("Drop", []) if t in _DATA_DROPS]
    return {
        "irreversible": bool(reasons),
        "reasons": reasons,
        "operations": {k: [v for v, _ in items] for k, items in ops.items()},
    }


def discards(path: Path) -> list[str]:
    alerts, ops = _report(path)
    found = [a for a in alerts if a.startswith("DataIssue")]
    found += [f"drop {t}: {v}" for v, t in ops.get("Drop", []) if t in _DATA_DROPS]
    return found


def record(manifest: Path) -> int:
    m = json.loads(manifest.read_text(encoding="utf-8"))
    cols = [
        "Environment", "Action", "DeploymentRef", "DacVersion", "DacpacSha256",
        "PreviousDacVersion",
        "PreviousDacpacSha256", "DeployReportSha256", "RollbackScriptSha256", "Reversible",
        "CommitSha", "PipelineId", "ArchivePath", "Status", "SchemaApplied", "StartedAtUtc",
        "Notes",
    ]  # fmt: skip
    keys = [
        "environment", "action", "ref", "version", "sha256", "previous_version",
        "previous_sha256", "deploy_report_sha256", "rollback_script_sha256", "reversible",
        "commit_sha", "pipeline_id", "archive", "status", "schema_applied", "started_at_utc",
        "notes",
    ]  # fmt: skip
    values: tuple[Any, ...] = tuple(m.get(k) for k in keys)
    if m.get("composition") is not None:
        if not _has_composition():
            raise SystemExit("this database version cannot record a composition (needs 0.4.0+)")
        cols.append("Composition")
        values += (json.dumps(m["composition"], sort_keys=True),)
    sql = (
        f"SET NOCOUNT ON; INSERT INTO deploy.DeploymentHistory ({', '.join(cols)}) "  # noqa: S608
        f"VALUES ({', '.join('?' for _ in cols)}); SELECT CAST(SCOPE_IDENTITY() AS INT);"
    )
    return int(_rows(sql, values, database=_warehouse())[0][0])


def parse_sqlcmd(script: str, variables: dict[str, str]) -> list[str]:
    """Split a SQLCMD-mode script into batches, applying :setvar and $(var) substitution."""
    env = dict(variables)
    batches: list[str] = []
    current: list[str] = []
    for line in script.splitlines():
        m = _SETVAR.match(line)
        if m:
            env.setdefault(m.group(1), m.group(2) if m.group(2) is not None else m.group(3))
            continue
        stripped = line.strip().lower()
        if stripped.startswith(":on error"):
            if stripped != ":on error exit":
                raise ValueError(f"unsupported SQLCMD directive: {line.strip()}")
            continue
        if stripped.startswith(":"):
            raise ValueError(f"unsupported SQLCMD directive: {line.strip()}")
        if _GO.match(line):
            batches.append("\n".join(current))
            current = []
            continue

        def sub(match: re.Match[str]) -> str:
            name = match.group(1)
            if name not in env:
                raise ValueError(f"SQLCMD variable $({name}) is not defined")
            return env[name]

        current.append(_VAR.sub(sub, line))
    batches.append("\n".join(current))
    return [b for b in batches if b.strip()]


def apply(script: Path, variables: dict[str, str]) -> None:
    """Run every batch in order; stop at the first error (like sqlcmd with :on error exit)."""
    # Byte-order marks can appear mid-file when generated scripts are concatenated.
    text = script.read_text(encoding="utf-8-sig").replace("\ufeff", "")
    batches = parse_sqlcmd(text, variables)
    conn = _connect("master")
    try:
        cur = conn.cursor()
        for i, batch in enumerate(batches, 1):
            try:
                cur.execute(batch)
                while cur.nextset():
                    pass
            except mssql_python.Error as exc:
                raise SystemExit(f"batch {i}/{len(batches)} failed: {exc}") from None
        cur.close()
    finally:
        conn.close()
    print(f"applied {len(batches)} batches from {script.name}")


def role_revokes(script: Path) -> list[str]:
    """REVOKEs that a DropPermissionsNotInSource=True script would run against database roles.

    SqlPackage only compares permissions with DropPermissionsNotInSource, which on a live database
    would also revoke the CONNECT of environment users and PUBLIC's default permissions. Roles are
    defined by the project, so their permissions must match the dacpac exactly: these statements
    are the role permissions the target has beyond the dacpac.
    """
    roles = {
        r[0]
        for r in _rows(
            "SELECT name FROM sys.database_principals WHERE type = 'R'", database=_warehouse()
        )
    }
    text = script.read_text(encoding="utf-8-sig")
    found = []
    for m in _REVOKE.finditer(text):
        if m.group(2) in roles:
            found.append(" ".join(m.group(0).split()))
    return found


def composition_key(comp: dict[str, Any] | None) -> tuple[Any, ...]:
    """What identifies a composition: base commit and feature commits, not timestamps."""
    if not comp:
        return ()
    return (comp["base"]["sha"], tuple((f["branch"], f["sha"]) for f in comp["features"]))


def same_composition(state_file: Path, composition_file: Path) -> bool:
    deployed = json.loads(state_file.read_text(encoding="utf-8")).get("composition")
    new = json.loads(composition_file.read_text(encoding="utf-8"))
    return composition_key(deployed) == composition_key(new)


def signoff_evidence(env: str, branch: str, sha: str) -> dict[str, Any]:
    """What a UAT sign-off of BRANCH@SHA rests on (brief §9.2): the latest applied deployment
    of ENV succeeded and its composition holds BRANCH at SHA, and the latest ETL batch started
    after that deployment succeeded. "reasons" lists what is missing; empty means ok."""
    out: dict[str, Any] = {
        "environment": env, "database": _warehouse(), "branch": branch, "sha": sha,
        "deployment": None, "batch": None, "reasons": [],
    }  # fmt: skip
    reasons: list[str] = out["reasons"]
    current = state(env)
    if not current.get("history"):
        reasons.append(f"nothing is deployed to {_warehouse()}")
        return out
    dep = _rows(
        "SELECT DeploymentId, DeploymentRef, Action, Status, CompletedAtUtc "
        "FROM deploy.DeploymentHistory WHERE DeploymentId = ?",
        (current["deployment_id"],),
        database=_warehouse(),
    )[0]
    comp = current.get("composition")
    out["deployment"] = {
        "id": dep[0], "ref": dep[1], "action": dep[2], "status": dep[3],
        "completed_at_utc": dep[4], "composition": comp,
    }  # fmt: skip
    if dep[3] != "Succeeded":
        reasons.append(f"the latest deployment ({dep[1]}) has status {dep[3]}")
    found = next((f for f in (comp or {}).get("features", []) if f["branch"] == branch), None)
    if found is None:
        reasons.append(f"{branch} is not in the composition deployed to {_warehouse()}")
    elif found["sha"] != sha:
        reasons.append(
            f"{_warehouse()} has {branch} at {found['sha'][:8]}, not {sha[:8]}: deploy this "
            "commit, test it, then sign off"
        )
    batch = _rows(
        "SELECT TOP (1) BatchId, Status, WindowFrom, WindowTo, StartedAtUtc, EndedAtUtc "
        "FROM etl.Batch WHERE StartedAtUtc >= ? ORDER BY BatchId DESC",
        (dep[4],),
        database=_warehouse(),
    )
    if not batch:
        reasons.append(f"no ETL batch has run since the deployment ({dep[1]}): run the ETL first")
    else:
        b = batch[0]
        out["batch"] = {
            "id": b[0], "status": b[1], "window_from": b[2], "window_to": b[3],
            "started_at_utc": b[4], "ended_at_utc": b[5],
        }  # fmt: skip
        if b[1] != "Succeeded":
            reasons.append(f"the latest ETL batch since the deployment ({b[0]}) is {b[1]}")
    return out


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 3
    cmd, args = argv[0], argv[1:]
    if cmd == "server-name":
        print(server_name())
    elif cmd == "db-exists":
        return 0 if db_exists() else 1
    elif cmd == "state":
        print(json.dumps(state(args[0]), default=str))
    elif cmd == "dacinfo":
        print(json.dumps(dacinfo(Path(args[0]))))
    elif cmd == "classify":
        print(json.dumps(classify(Path(args[0])), indent=2))
    elif cmd == "discards":
        print(json.dumps(discards(Path(args[0])), indent=2))
    elif cmd == "record":
        print(record(Path(args[0])))
    elif cmd == "role-revokes":
        for stmt in role_revokes(Path(args[0])):
            print(stmt)
    elif cmd == "signoff-evidence":
        evidence = signoff_evidence(args[0], args[1], args[2])
        print(json.dumps(evidence, default=str, indent=2))
        return 1 if evidence["reasons"] else 0
    elif cmd == "same-composition":
        return 0 if same_composition(Path(args[0]), Path(args[1])) else 1
    elif cmd == "apply":
        apply(Path(args[0]), dict(a.split("=", 1) for a in args[1:]))
    else:
        print(__doc__, file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
