# DWH DataOps Demonstrator

A working demonstration of DataOps practices for a Microsoft SQL Server 2022 data warehouse:
SQL Database Projects (DACPAC), T-SQL ETL, Python orchestration, automated testing,
GitLab CI/CD with shared UAT databases and a release-candidate database, release branches
with a package built once and promoted, and recovery through generated, tested rollback scripts.

See [PROJECT_BRIEF.md](PROJECT_BRIEF.md) for the full requirements.

## Status

Phase 1 (M0–M10, release v0.3.1): toolchain, SQL Server containers and samples, source mapping, the SQL project, warehouse and T-SQL ETL, the Python runner, tests, deployment with rollback scripts, GitLab CI, the local UAT runner and logins, docs, skills and a recorded demo.

Phase 2 (M11–M17, the team's release process, [ADR 0007](docs/adr/0007-release-branches-and-shared-uat.md)): UAT 1, UAT 2 and RC environments; shared UAT compositions; feature records, change sets and overlap reports; feature pipelines with a UAT sign-off gate; release branches, release candidates on RC and package promotion; documentation and the overview site. The live demo (M17) follows.

After phase 2: a shared UAT database that the DBA team restores from production rejoins the process without losing the features under test ([ADR 0008](docs/adr/0008-uat-restored-from-production.md)).

## Documentation

| Document | Contents |
|---|---|
| [docs/architecture.md](docs/architecture.md) | Components, environments, model, ETL, testing, CI/CD, deployment, security |
| [docs/adr/](docs/adr/) | Architecture decision records |
| [docs/development-guide.md](docs/development-guide.md) | From clone to a working environment; every `make` target |
| [docs/ways-of-working.md](docs/ways-of-working.md) | Definitions of done, recommendations, pitfalls and the checks that prevent them |
| [docs/release-process.md](docs/release-process.md) | Release cut, candidates on RC, release, merge back, hotfix |
| [docs/deployment-runbook.md](docs/deployment-runbook.md) | Shared UAT compositions, RC, rollback vs fix-forward, UAT restored from production, runner and logins |
| [docs/demo-script.md](docs/demo-script.md) | The phase 2 demo: parallel features, shared UAT, release candidate, hotfix |
| [docs/demo-v0.3.1.md](docs/demo-v0.3.1.md) | The phase 1 demo and its evidence (v0.3.1) |
| [site/](site/) | GitLab Pages: the operating guide for the dev team (`index.html`) and the proposal deck for management and architects (`deck.html`) |
| [docs/source-mapping.md](docs/source-mapping.md) | AdventureWorks → warehouse mapping |
| [CLAUDE.md](CLAUDE.md), [.claude/skills/](.claude/skills/) | Working rules and skills for Claude Code (`sql-change`, `run-etl`, `deploy-uat`, `deploy-rc`, `recover-uat`, `release`) |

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
make up          # start SQL Server dev (127.0.0.1,14330), UAT (14331) and RC (14333)
make samples     # download, verify and restore AdventureWorks (read-only)
make db-check    # verify sample databases
make publish-dev # build the DACPAC and publish DwhDemo to dev
make etl         # run an ETL batch on dev with the Python runner (FROM=/TO= dates)
make etl-status  # recent batches
make test        # lint + unit tests + integration/DQ/smoke/deploy tests on a disposable SQL Server
# UAT and RC are deployed by manual pipeline jobs (docs/ways-of-working.md, docs/release-process.md)
```

Full instructions: [docs/development-guide.md](docs/development-guide.md).

Run `make help` for all targets.
