# DWH DataOps Demonstrator

A working demonstration of DataOps practices for a Microsoft SQL Server 2022 data warehouse:
SQL Database Projects (DACPAC), T-SQL ETL, Python orchestration, automated testing,
GitLab CI/CD with a manually approved UAT deployment, and documented backup/recovery.

See [PROJECT_BRIEF.md](PROJECT_BRIEF.md) for the full requirements.

## Status

Work in progress. Done: M0 (toolchain pins), M1 (SQL Server dev/UAT containers + AdventureWorks restore),
M2 (source mapping + AdventureWorksSource stub), M3 (DwhDemo SQL project skeleton + dev publish).

## Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Docker + Compose | 24+ / v2+ | SQL Server runs in containers |
| .NET SDK | 10.0.4xx (pinned in `global.json`) | Builds the SQL Database Project |
| uv | 0.9+ | Installs Python 3.13 and project dependencies |
| Git | 2.40+ | |

SqlPackage is installed as a pinned .NET local tool (`dotnet-tools.json`); Python, pytest,
ruff, mypy and sqlfluff are installed into `.venv` by uv. Nothing is installed globally.

## Quick start

```bash
make bootstrap   # restore dotnet tools + create the Python venv
make check-tools # print versions of the pinned toolchain
make up          # start SQL Server dev (127.0.0.1,14330) and UAT (127.0.0.1,14331)
make samples     # download, verify and restore AdventureWorks (read-only)
make db-check    # verify sample databases
make publish-dev # build the DACPAC and publish DwhDemo to dev
```

Full instructions: [docs/development-guide.md](docs/development-guide.md).

Further targets (containers, sample databases, build, ETL, tests, deployment) are added
milestone by milestone; run `make help` for the current list.
