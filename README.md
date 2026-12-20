# DWH DataOps Demonstrator

A working demonstration of DataOps practices for a Microsoft SQL Server 2022 data warehouse:
SQL Database Projects (DACPAC), T-SQL ETL, Python orchestration, automated testing,
GitLab CI/CD with a manually approved UAT deployment, and recovery through generated,
tested rollback scripts.

See [PROJECT_BRIEF.md](PROJECT_BRIEF.md) for the full requirements.

## Status

All milestones M0–M10 are implemented: toolchain, SQL Server containers and samples, source mapping, the SQL project, warehouse and T-SQL ETL, the Python runner, tests, deployment with rollback scripts, GitLab CI, the local UAT runner and logins, and docs, skills and the demo.

## Documentation

| Document | Contents |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Components, environments, model, ETL, testing, CI/CD, deployment, security |
| [docs/adr/](docs/adr/) | Architecture decision records |
| [docs/development-guide.md](docs/development-guide.md) | From clone to a working environment; every `make` target |
| [docs/deployment-runbook.md](docs/deployment-runbook.md) | UAT deployment, rollback vs fix-forward, runner and logins |
| [docs/demo-script.md](docs/demo-script.md) | End-to-end demo: feature → CI → UAT → failure → rollback → fix → release |
| [docs/source-mapping.md](docs/source-mapping.md) | AdventureWorks → warehouse mapping |
| [CLAUDE.md](CLAUDE.md), [.claude/skills/](.claude/skills/) | Working rules and skills for Claude Code (`sql-change`, `run-etl`, `deploy-uat`, `recover-uat`, `release`) |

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
make etl         # run an ETL batch on dev with the Python runner (FROM=/TO= dates)
make etl-status  # recent batches
make test        # lint + unit tests + integration/DQ/smoke/deploy tests on a disposable SQL Server
# UAT is deployed by the manual deploy-uat job of a develop pipeline (docs/deployment-runbook.md)
```

Full instructions: [docs/development-guide.md](docs/development-guide.md).

Run `make help` for all targets.
