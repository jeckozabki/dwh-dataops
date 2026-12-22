SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help bootstrap check-tools lint-py test-unit env up down restart ps logs samples db-check db-connect source-stub check-source-stub build publish-dev report-dev check-idempotent etl etl-status lint-sql test test-db test-env-down deploy-uat compose-uat rollback-uat uat-restored feature-records change-set overlap release-cut-check release-cut merge-back-check site demo-preflight demo-status demo-dba-restore deploy-history uat-logins rc-logins runner-up runner-register runner-register-ci runner-status runner-down uat-archive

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
	MYPYPATH=src/python uv run mypy --strict scripts/deploytool.py scripts/compose.py scripts/features.py scripts/release.py
	uv run python scripts/features.py validate

lint-sql: ## Lint SQL with sqlfluff (T-SQL; rules and documented exclusions in .sqlfluff)
	uv run sqlfluff lint

test-unit: ## Run Python unit tests with coverage (fails under 85%)
	uv run pytest tests/unit --cov=dwh_etl --cov-report=term-missing --cov-fail-under=85

# --- Local SQL Server environments (M1) ---
COMPOSE := docker compose -f docker/compose.yaml --env-file docker/.env

env: ## Create docker/.env with generated passwords (never overwrites)
	@./scripts/init-env.sh

up: ## Start dev, UAT and RC SQL Server containers and wait until healthy
	@./scripts/up.sh

down: ## Stop containers (data volumes are kept)
	$(COMPOSE) down

restart: ## Restart the dev, UAT and RC SQL Server containers
	$(COMPOSE) restart sqlserver-dev sqlserver-uat sqlserver-rc

ps: ## Show container status
	$(COMPOSE) ps

logs: ## Tail SQL Server logs
	$(COMPOSE) logs --tail=100 -f sqlserver-dev sqlserver-uat sqlserver-rc

samples: up ## Download (checksum-verified) and restore AdventureWorks samples
	@./scripts/restore-samples.sh dev
	@./scripts/restore-samples.sh uat
	@./scripts/restore-samples.sh rc

db-check: ## Print sample database health summary for dev, UAT and RC
	@./scripts/check-db.sh dev
	@./scripts/check-db.sh uat
	@./scripts/check-db.sh rc

db-connect: ## Verify Python (mssql-python) connectivity to the dev, UAT and RC instances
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

# --- Feature records, change sets, overlaps, release cut check (M13) ---
BRANCH ?= $(shell git rev-parse --abbrev-ref HEAD)
REF    ?= HEAD

feature-records: ## Validate the feature records; the current feature/* branch must have its own
	@uv run python scripts/features.py validate --require $(BRANCH)

change-set: ## Database objects a branch changes vs develop, and their dependents: REF=<ref>
	@uv run python scripts/features.py change-set $(REF)

overlap: ## Overlap of a branch with every other open branch (writes artifacts/overlap.md): REF=<ref>
	@mkdir -p artifacts && uv run python scripts/features.py overlap $(REF) --markdown artifacts/overlap.md >/dev/null && cat artifacts/overlap.md

release-cut-check: ## Release cut check: RELEASE=X.Y
	@uv run python scripts/features.py cut-check $(RELEASE)

demo-preflight: ## Read-only check of everything the live demo needs (docs/demo-script.md)
	@./scripts/demo.sh preflight

demo-status: ## Read-only: UAT 1, UAT 2 and RC versions, compositions, batches; open branches; pipelines
	@./scripts/demo.sh status

demo-dba-restore: ## DEMO ONLY, DESTRUCTIVE: play the DBA team, restore a backup of RC over a UAT database: ENV=uat1|uat2
	@./scripts/demo-dba-restore.sh $(ENV)

site: ## Build the overview site and deck (site/ -> public/, as GitLab Pages publishes it) and check it
	@./scripts/site.sh public

release-cut: ## Cut release/X.Y + chore/start-X.(Y+1) locally (no push): RELEASE=X.Y
	@./scripts/release-cut.sh $(RELEASE)

merge-back-check: ## Release fixes missing from develop: RELEASE_BRANCH=release/X.Y (default: all on origin)
	@for rel in $(or $(RELEASE_BRANCH),$$(git for-each-ref --format='%(refname:short)' refs/remotes/origin/release)); do \
		uv run python scripts/release.py merge-back $$rel --develop origin/develop; done

# --- Deployment with rollback scripts (M7); environments uat1 (alias uat), uat2, rc (M11) ---
ENV ?= uat1

deploy-uat: build ## Break-glass: deploy from the host (normally a pipeline job): ENV=uat1|uat2|rc
	@./scripts/deploy.sh $(ENV) $(DEPLOY_ARGS)

compose-uat: ## Build a shared-UAT composition: ENV=uat1|uat2, FEATURE=feature/x or REMOVE=feature/x (default: refresh); DEPLOY=1 deploys (break-glass)
	@./scripts/compose-uat.sh $(ENV) $(if $(FEATURE),--feature $(FEATURE),$(if $(REMOVE),--remove $(REMOVE),--refresh)) $(if $(DEPLOY),--deploy $(DEPLOY_ARGS))

rollback-uat: ## Break-glass: apply a rollback script from the host (normally a pipeline job): ENV=.. REF=<ref>
	@./scripts/rollback.sh $(ENV) $(REF) --confirm

uat-restored: ## Break-glass: after the DBA team's restore, adopt the production release and redeploy the composition (normally the restored-uatN job): ENV=.. RELEASE=vX.Y.Z
	@./scripts/uat-restored.sh $(ENV) $(if $(RELEASE),--release $(RELEASE)) $(DEPLOY_ARGS)

deploy-history: ## Show the deployment history of an environment: ENV=uat1|uat2|rc (default uat1)
	@./scripts/deploy-history.sh $(ENV)

# --- Local GitLab runner + UAT logins (M9) ---
uat-logins: ## Create/update the dedicated UAT logins dwh_deployer and dwh_etl (idempotent)
	@./scripts/sql-logins.sh uat

rc-logins: ## Create/update the dedicated RC logins dwh_deployer and dwh_etl (idempotent)
	@./scripts/sql-logins.sh rc

runner-up: ## Start the local GitLab runner container (UAT jobs)
	@./scripts/runner.sh up

runner-register: ## Register the runner with GitLab (project-locked, protected refs, tag uat-local)
	@./scripts/runner.sh register

runner-register-ci: ## Register the CI runner (untagged jobs, any ref; no UAT network or archive)
	@./scripts/runner.sh register-ci

runner-status: ## Show the runner's container, configuration and GitLab status
	@./scripts/runner.sh status

runner-down: ## Stop the runner container (registration is kept)
	@./scripts/runner.sh down

uat-archive: ## List the deployment archive (ENV=uat1|uat2|rc), or export one: make uat-archive ENV=.. REF=<ref>
	@./scripts/runner.sh archive $(if $(REF),$(ENV),$(filter-out uat1,$(ENV))) $(REF)
