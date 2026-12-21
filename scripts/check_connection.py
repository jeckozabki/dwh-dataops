"""Verify Python connectivity to the project SQL Server containers using mssql-python.

Reads connection settings from docker/.env (local development only; CI and UAT
pass settings through environment variables). Exits non-zero if any instance fails.
"""

from __future__ import annotations

import sys
from pathlib import Path

import mssql_python

REPO_ROOT = Path(__file__).resolve().parent.parent
INSTANCES = {
    "dev": ("MSSQL_DEV_PORT", "MSSQL_DEV_SA_PASSWORD"),
    "uat": ("MSSQL_UAT_PORT", "MSSQL_UAT_SA_PASSWORD"),
    "rc": ("MSSQL_RC_PORT", "MSSQL_RC_SA_PASSWORD"),
}


def read_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line and not line.startswith("#") and "=" in line:
            key, _, value = line.partition("=")
            values[key.strip()] = value.strip()
    return values


def check(name: str, port: str, password: str) -> bool:
    conn_str = (
        f"Server=127.0.0.1,{port};Database=master;UID=sa;PWD={password};"
        "Encrypt=yes;TrustServerCertificate=yes"
    )
    try:
        with mssql_python.connect(conn_str, timeout=10) as conn:
            cursor = conn.cursor()
            cursor.execute(
                "SELECT @@SERVERNAME, CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(32))"
            )
            row = cursor.fetchone()
    except Exception as exc:  # report any driver/connection failure, then continue
        print(f"[{name}] FAILED: {type(exc).__name__}: {exc}")
        return False
    if row is None:
        print(f"[{name}] FAILED: query returned no row")
        return False
    print(f"[{name}] OK  server={row[0]} version={row[1]} driver=mssql-python")
    return True


def main() -> int:
    env_file = REPO_ROOT / "docker" / ".env"
    if not env_file.exists():
        print("docker/.env not found; run 'make up' first")
        return 3
    env = read_env_file(env_file)
    results = [
        check(name, env.get(port_key, ""), env.get(pw_key, ""))
        for name, (port_key, pw_key) in INSTANCES.items()
    ]
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
