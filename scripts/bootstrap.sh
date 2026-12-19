#!/usr/bin/env bash
# Restore the pinned project toolchain. Installs nothing globally.
set -euo pipefail

cd "$(dirname "$0")/.."

need() {
    command -v "$1" >/dev/null 2>&1 || { echo "ERROR: '$1' is required but not installed." >&2; exit 1; }
}

need docker
need dotnet
need uv
need git

echo "==> .NET SDK (pinned by global.json): $(dotnet --version)"

echo "==> Restoring .NET local tools (SqlPackage)"
dotnet tool restore

echo "==> Creating Python environment (.venv) with uv"
uv sync

echo "==> Bootstrap complete. Run 'make check-tools' to verify."
