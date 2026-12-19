SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help bootstrap check-tools lint-py test-unit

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

test-unit: ## Run Python unit tests
	uv run pytest tests/unit
