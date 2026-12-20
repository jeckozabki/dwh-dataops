SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help bootstrap check-tools lint-py test-unit env up down restart ps logs samples db-check db-connect source-stub check-source-stub build publish-dev report-dev check-idempotent etl etl-status lint-sql test test-db test-env-down deploy-uat rollback-uat deploy-history uat-logins runner-up runner-register runner-status runner-down uat-archive

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

bootstrap: ## Restore dotnet local tools and create the Python venv
	@./scripts/bootstrap.sh

check-tools: ## Print versions of the pinned toolchain
	@echo "dotnet     $$(dotnet --version)"
	@echo "sqlpackage $$(dotnet sqlpackage /version 2>/dev/null)"
	@echo "python     $$(uv run python --version)"
	@echo "ruff       $$(uv run ruff --version)"
	@echo "mypy       $$(uv run mypy --version)"
	@echo "sqlfluff   $$(uv run sqlfluff --version)"
	@echo "pytest     $$(uv run pytest --version 2>&1)"
	@echo "docker     $$(docker --version)"
	@echo "compose    $$(docker compose version --short)"

lint-py: ## Run ruff and mypy
	uv run ruff check .
	uv run ruff format --check .
	uv run mypy
	MYPYPATH=src/python:tests:tests/unit uv run mypy --strict tests/support tests/*/test_*.py
	MYPYPATH=src/python uv run mypy --strict scripts/deploytool.py

lint-sql: ## Lint SQL with sqlfluff (T-SQL; rules and documented exclusions in .sqlfluff)
	uv run sqlfluff lint

test-unit: ## Run Python unit tests with coverage (fails under 85%)
	uv run pytest tests/unit --cov=dwh_etl --cov-report=term-missing --cov-fail-under=85

# --- Local SQL Server environments (M1) ---
COMPOSE := docker compose -f docker/compose.yaml --env-file docker/.env

env: ## Create docker/.env with generated passwords (never overwrites)
	@./scripts/init-env.sh

up: ## Start dev + UAT SQL Server containers and wait until healthy
	@./scripts/up.sh

down: ## Stop containers (data volumes are kept)
	$(COMPOSE) down

restart: ## Restart both SQL Server containers
	$(COMPOSE) restart sqlserver-dev sqlserver-uat

ps: ## Show container status
	$(COMPOSE) ps

logs: ## Tail SQL Server logs
	$(COMPOSE) logs --tail=100 -f sqlserver-dev sqlserver-uat

samples: up ## Download (checksum-verified) and restore AdventureWorks samples
	@./scripts/restore-samples.sh dev
	@./scripts/restore-samples.sh uat

db-check: ## Print sample database health summary for dev and UAT
	@./scripts/check-db.sh dev
	@./scripts/check-db.sh uat

db-connect: ## Verify Python (mssql-python) connectivity to both instances
	@uv run python scripts/check_connection.py

# --- Source model (M2) ---
source-stub: ## Regenerate the AdventureWorksSource stub project from the live dev database
	uv run python scripts/gen_source_stub.py

check-source-stub: ## Drift check: stub vs restored AdventureWorks2022 (read-only DeployReport)
	@./scripts/check-source-stub.sh

# --- DwhDemo SQL project (M3) ---
build: ## Build SQL projects -> artifacts/dacpac/DwhDemo.dacpac (warnings are errors)
	@./scripts/build.sh

publish-dev: build ## Build and publish DwhDemo to the dev instance (report + script first)
	@./scripts/publish.sh dev

report-dev: build ## DeployReport + script for dev without publishing
	@./scripts/publish.sh dev --report-only

check-idempotent: ## Fail if the dev database differs from the built dacpac
	@./scripts/publish.sh dev --assert-no-changes

# --- ETL (M4/M5) ---
FROM ?= 2013-01-01
TO   ?= 2013-12-31

# --- Python ETL runner (M5) ---
etl: ## Run an ETL batch on dev with the Python runner: make etl FROM=2013-01-01 TO=2013-12-31
	@./scripts/etl.sh dev run --from $(FROM) --to $(TO)

etl-status: ## Show recent ETL batches on dev
	@./scripts/etl.sh dev status

# --- Automated tests (M6) ---
test: lint-py lint-sql test-unit test-db ## Everything: lint, unit tests, DB suites on a fresh test container

test-db: ## Integration, DQ and smoke tests on a disposable SQL Server with fixtures (KEEP=1 keeps it)
	@./scripts/test.sh

test-env-down: ## Remove the disposable test SQL Server (after KEEP=1)
	$(COMPOSE) --profile test rm --stop --force --volumes sqlserver-test

# --- Deployment with rollback scripts (M7) ---
deploy-uat: build ## Break-glass: deploy to UAT from the host (normally the deploy-uat pipeline job)
	@./scripts/deploy.sh uat $(DEPLOY_ARGS)

rollback-uat: ## Break-glass: apply a UAT rollback script from the host (normally the rollback-uat job): REF=<ref>
	@./scripts/rollback.sh uat $(REF) --confirm

deploy-history: ## Show the UAT deployment history
	@./scripts/sql.sh uat "SET NOCOUNT ON; IF DB_ID('DwhDemo') IS NULL SELECT 'DwhDemo not deployed' AS info ELSE SELECT DeploymentId, Action, Status, SchemaApplied AS Applied, DacVersion, PreviousDacVersion AS Prev, Reversible AS Rev, CompletedAtUtc, DeploymentRef FROM DwhDemo.deploy.DeploymentHistory ORDER BY DeploymentId"

# --- Local GitLab runner + UAT logins (M9) ---
uat-logins: ## Create/update the dedicated UAT logins dwh_deployer and dwh_etl (idempotent)
	@./scripts/sql-logins.sh uat

runner-up: ## Start the local GitLab runner container (UAT jobs)
	@./scripts/runner.sh up

runner-register: ## Register the runner with GitLab (project-locked, protected refs, tag uat-local)
	@./scripts/runner.sh register

runner-status: ## Show the runner's container, configuration and GitLab status
	@./scripts/runner.sh status

runner-down: ## Stop the runner container (registration is kept)
	@./scripts/runner.sh down

uat-archive: ## List the UAT deployment archive, or export one: make uat-archive REF=<ref>
	@./scripts/runner.sh archive $(REF)
