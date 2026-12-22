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
  current-composition <state.json> <archive dir>
                                      JSON of the composition the next one starts from: the one
                                      deployed, or the one pending after a restore from
                                      production; exit 1 if the database was restored and not
                                      yet registered (scripts/uat-restored.sh)
  last-composition <archive dir>      JSON {ref, composition} of the newest applied deployment in
                                      the archive: what the database held before a restore
  is-owner                            exit 0 if the login is db_owner in the warehouse database
  close-restored-batches              mark Failed the ETL batches that were running when the
                                      backup was taken; exit 1 if a batch is running here
  ensure-users                        create or re-map the dedicated logins' users in the
                                      warehouse database, if those logins exist (after a
                                      baseline or a restore)
  fingerprint                         row count + content checksum of each warehouse table
                                      (batch and load-time columns left out); JSON
  totals                              reconciliation totals of the warehouse; JSON
  compare-totals <a.json> <b.json>    print the differences; exit 1 if any
  same-operations <expected.xml> <actual.xml>
                                      exit 0 if the target gets the package's operations
                                      (package-only Alter/Refresh tolerated, listed)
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


# The environment users of the dedicated logins (scripts/sql-logins.sh). Users are not part of the
# project (PRINCIPAL_EXCLUDES): a new database gets them from ensure_users after its baseline.
_ENV_USERS = (("dwh_deployer", ("db_owner",)), ("dwh_etl", ("etl_executor", "dw_reader")))


def ensure_users() -> list[str]:
    """Create the users of the dedicated logins that exist on this instance, with their roles,
    in the warehouse database (idempotent). A login that owns the database is dbo already."""
    done = []
    for login, roles in _ENV_USERS:
        if _rows("SELECT SUSER_ID(?)", (login,))[0][0] is None:
            continue  # this instance has no such login (dev, test)
        mapped = _rows(
            "SELECT name FROM sys.database_principals WHERE sid = SUSER_SID(?)",
            (login,),
            database=_warehouse(),
        )
        if mapped and mapped[0][0] == "dbo":
            done.append(f"{login}: database owner")
            continue
        statements = []
        if not mapped:
            # A database restored from another instance has the user with that instance's SID.
            orphan = _rows("SELECT USER_ID(?)", (login,), database=_warehouse())[0][0] is not None
            statements = [
                f"ALTER USER [{login}] WITH LOGIN = [{login}];"
                if orphan
                else f"CREATE USER [{login}] FOR LOGIN [{login}];"
            ]
        statements += [f"ALTER ROLE [{role}] ADD MEMBER [{login}];" for role in roles]
        conn = _connect(_warehouse())
        try:
            cur = conn.cursor()
            for stmt in statements:  # fixed names from _ENV_USERS, never input
                cur.execute(stmt)
        finally:
            conn.close()
        done.append(f"{login}: user, {', '.join(roles)}")
    return done


# Shared UAT databases restored from production (docs/deployment-runbook.md, ADR 0008) ----------
def last_composition(archive: Path) -> dict[str, Any]:
    """The newest applied deployment of an environment's archive, and the composition it left
    (or left pending). The restore replaced the history in the database, not the archive."""
    for path in sorted(archive.glob("2*/deployment.json"), reverse=True):  # refs start with a time
        m: dict[str, Any] = json.loads(path.read_text(encoding="utf-8"))
        if m.get("schema_applied"):
            comp = m.get("composition") or m.get("pending_composition")
            return {"ref": m["ref"], "composition": comp}
    return {"ref": None, "composition": None}


def current_composition(current: dict[str, Any], archive: Path) -> dict[str, Any]:
    """The composition the next one starts from ({} for none)."""
    if current.get("composition"):
        found: dict[str, Any] = current["composition"]
        return found
    if current.get("database_exists") and not current.get("history"):
        last = last_composition(archive)
        if last["ref"]:
            raise SystemExit(
                f"ERROR: the database has no deployment history, but the archive's latest "
                f"deployment is {last['ref']}: it was restored. Run restored-uatN "
                "(scripts/uat-restored.sh) first."
            )
    manifest = archive / str(current.get("ref")) / "deployment.json"
    if current.get("history") and manifest.exists():
        pending = json.loads(manifest.read_text(encoding="utf-8")).get("pending_composition")
        return pending or {}
    return {}


def is_owner() -> bool:
    return bool(_rows("SELECT IS_ROLEMEMBER('db_owner')", database=_warehouse())[0][0])


def close_restored_batches() -> list[int]:
    """A backup taken during a load holds a Running batch that nobody will ever end here, and it
    blocks every new one. create_date (server time) is when the database was restored: only
    batches started before it are closed, never one that is really running on this instance."""
    rows = _rows(
        "SELECT b.BatchId, CASE WHEN b.StartedAtUtc < DATEADD(MINUTE, "
        "DATEDIFF(MINUTE, GETDATE(), GETUTCDATE()), d.create_date) THEN 1 ELSE 0 END "
        "FROM etl.Batch AS b CROSS JOIN sys.databases AS d "
        "WHERE b.Status = 'Running' AND d.name = DB_NAME()",
        database=_warehouse(),
    )
    here = [int(r[0]) for r in rows if not r[1]]
    if here:
        raise SystemExit(f"ERROR: ETL batch {here[0]} is running in {_warehouse()}: wait for it")
    conn = _connect(_warehouse())
    try:
        cur = conn.cursor()
        for r in rows:
            cur.execute(
                "EXEC etl.usp_EndBatch @BatchId = ?, @Status = 'Failed', @ErrorMessage = ?",
                (r[0], "Running when the backup was taken; closed after the restore"),
            )
        cur.close()
    finally:
        conn.close()
    return [int(r[0]) for r in rows]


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


# RC verification (brief §9.6 step 6) --------------------------------------------------------
# Warehouse tables whose content a rerun of the same batch must leave unchanged. Columns that
# record when or by which batch a row was written are left out of the fingerprint.
FINGERPRINT_TABLES = (
    "dw.DimDate",
    "dw.DimProductCategory",
    "dw.DimProduct",
    "dw.FactInternetSales",
)
_AUDIT_COLUMN = re.compile(r"(BatchId|AtUtc)$")


def fingerprint() -> dict[str, dict[str, int]]:
    """Row count and an order-independent checksum of each warehouse table's content."""
    out: dict[str, dict[str, int]] = {}
    for table in FINGERPRINT_TABLES:
        schema, name = table.split(".")
        cols = [
            r[0]
            for r in _rows(
                "SELECT c.name FROM sys.columns AS c "
                "WHERE c.object_id = OBJECT_ID(?) ORDER BY c.column_id",
                (table,),
                database=_warehouse(),
            )
            if not _AUDIT_COLUMN.search(r[0])
        ]
        listed = ", ".join(f"t.[{c}]" for c in cols)
        # Each row as JSON (every column, NULLs included), hashed with SHA-256; the sum of the
        # first 64 bits of each hash is order-independent. Not CHECKSUM_AGG(BINARY_CHECKSUM()):
        # both are XOR-based, so the same change in an even number of rows cancels out (found in
        # M17: 52 product rows getting the same label left the checksum unchanged).
        row = _rows(
            # Names come from sys.columns of a fixed table list, never from input.
            "SELECT COUNT_BIG(*), ISNULL(SUM(CAST(CAST("  # noqa: S608
            "SUBSTRING(HASHBYTES('SHA2_256', j.[doc]), 1, 8) AS BIGINT) AS DECIMAL(38, 0))), 0) "
            f"FROM [{schema}].[{name}] AS t CROSS APPLY (SELECT (SELECT {listed} "
            "FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) AS [doc]) AS j",
            database=_warehouse(),
        )[0]
        out[table] = {"rows": int(row[0]), "checksum": int(row[1])}
    return out


def totals() -> dict[str, Any]:
    """Business totals to reconcile with the previous release (same source, same windows)."""
    row = _rows(
        "SELECT COUNT_BIG(*), COUNT(DISTINCT SalesOrderID), "
        "CAST(ISNULL(SUM(SalesAmount), 0) AS DECIMAL(19, 6)), "
        "MIN(OrderDateKey), MAX(OrderDateKey) FROM dw.FactInternetSales",
        database=_warehouse(),
    )[0]
    by_category = _rows(
        "SELECT c.ProductCategoryName, COUNT_BIG(*), CAST(SUM(f.SalesAmount) AS DECIMAL(19, 6)) "
        "FROM dw.FactInternetSales AS f "
        "JOIN dw.DimProduct AS p ON p.ProductKey = f.ProductKey "
        "JOIN dw.DimProductCategory AS c ON c.ProductCategoryKey = p.ProductCategoryKey "
        "GROUP BY c.ProductCategoryName ORDER BY c.ProductCategoryName",
        database=_warehouse(),
    )
    current_products = _rows(
        "SELECT COUNT_BIG(*) FROM dw.DimProduct WHERE IsCurrent = 1", database=_warehouse()
    )[0][0]
    return {
        "order_lines": int(row[0]),
        "orders": int(row[1]),
        "sales_amount": str(row[2]),
        "first_order_date_key": row[3],
        "last_order_date_key": row[4],
        "current_products": int(current_products),
        "by_category": {r[0]: {"lines": int(r[1]), "sales_amount": str(r[2])} for r in by_category},
    }


def compare_totals(previous: dict[str, Any], current: dict[str, Any]) -> list[str]:
    """Differences between two totals, one line each; empty when they reconcile."""
    diffs = []
    for key in sorted(set(previous) | set(current)):
        if key == "by_category":
            continue
        if previous.get(key) != current.get(key):
            diffs.append(f"{key}: {previous.get(key)} -> {current.get(key)}")
    prev_cat, cur_cat = previous.get("by_category", {}), current.get("by_category", {})
    for cat in sorted(set(prev_cat) | set(cur_cat)):
        if prev_cat.get(cat) != cur_cat.get(cat):
            diffs.append(f"by_category[{cat}]: {prev_cat.get(cat)} -> {cur_cat.get(cat)}")
    return diffs


def operations(report: Path) -> list[tuple[str, str, str]]:
    """The operations of a deploy report, sorted: (operation, object, type)."""
    _, ops = _report(report)
    return sorted((op, value, kind) for op, items in ops.items() for value, kind in items)


# An offline comparison (package: dacpac vs dacpac) re-alters objects that use a SQLCMD variable
# such as $(SourceDatabase), and refreshes what depends on them, although nothing changed; against
# a live database the variable is resolved and those operations do not appear. They are harmless
# (the same definition again). The drift check has just shown the target equals the previous
# release, so a package-only Alter or Refresh cannot mean the target already has a change.
_OFFLINE_ONLY = {"Alter", "Refresh"}


def same_operations(expected: Path, actual: Path) -> tuple[list[str], list[str]]:
    """Compare a package's deploy report with the target's: (blocking differences, tolerated).
    Blocking: operations the target would get that the package does not list, and package-only
    operations other than Alter/Refresh."""
    exp, act = set(operations(expected)), set(operations(actual))
    blocking = [f"only against the target: {o[0]} {o[1]}" for o in sorted(act - exp)]
    tolerated: list[str] = []
    for o in sorted(exp - act):
        line = f"only in the package: {o[0]} {o[1]}"
        (tolerated if o[0] in _OFFLINE_ONLY else blocking).append(line)
    return blocking, tolerated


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
    elif cmd == "current-composition":
        current = json.loads(Path(args[0]).read_text(encoding="utf-8"))
        print(json.dumps(current_composition(current, Path(args[1])), indent=2))
    elif cmd == "last-composition":
        print(json.dumps(last_composition(Path(args[0])), indent=2))
    elif cmd == "is-owner":
        return 0 if is_owner() else 1
    elif cmd == "close-restored-batches":
        for batch in close_restored_batches():
            print(f"batch {batch}: was running when the backup was taken; marked Failed")
    elif cmd == "ensure-users":
        for line in ensure_users():
            print(line)
    elif cmd == "fingerprint":
        print(json.dumps(fingerprint(), indent=2))
    elif cmd == "totals":
        print(json.dumps(totals(), indent=2, default=str))
    elif cmd == "compare-totals":
        diffs = compare_totals(
            json.loads(Path(args[0]).read_text(encoding="utf-8")),
            json.loads(Path(args[1]).read_text(encoding="utf-8")),
        )
        for d in diffs:
            print(d)
        return 1 if diffs else 0
    elif cmd == "same-operations":
        blocking, tolerated = same_operations(Path(args[0]), Path(args[1]))
        for d in blocking:
            print(d)
        for d in tolerated:
            print(f"{d} (offline re-definition, same object; tolerated)")
        return 1 if blocking else 0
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
