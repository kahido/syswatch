.PHONY: help validate rules config alertmanager compose shellcheck yaml lint all

PROMTOOL      ?= promtool
AMTOOL        ?= amtool
SHELLCHECK    ?= shellcheck
YAMLLINT      ?= yamllint

PROM_CONFIG   := prometheus/prometheus.yml
PROM_RULES    := $(wildcard prometheus/rules/*.yml)
AM_CONFIG     := prometheus/alertmanager.example.yml
COMPOSE_FILES := $(wildcard docker/*/docker-compose.yml)
# snapraid-sync.sh is upstream snapraid-aio-script with local changes: only errors fail the lint,
# so its style warnings don't have to be fixed in code that is merged from upstream.
UPSTREAM_SCRIPTS := scripts/snapraid-sync.sh
SHELL_SCRIPTS := $(filter-out $(UPSTREAM_SCRIPTS),$(wildcard scripts/*.sh))
YAML_FILES    := $(PROM_RULES) $(PROM_CONFIG) $(AM_CONFIG)

help: ## Show available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

rules: ## Validate Prometheus alerting rules
	@echo ">> checking Prometheus rules"
	$(PROMTOOL) check rules $(PROM_RULES)

config: ## Validate Prometheus configuration
	@echo ">> checking Prometheus config"
	$(PROMTOOL) check config $(PROM_CONFIG)

alertmanager: ## Validate Alertmanager configuration
	@echo ">> checking Alertmanager config"
	$(AMTOOL) check-config $(AM_CONFIG)

compose: ## Validate Docker Compose files
	@echo ">> checking Docker Compose files"
	@for f in $(COMPOSE_FILES); do \
		[ -e "$$f" ] || continue; \
		echo ">> $$f"; \
		docker compose -f $$f config --quiet || exit 1; \
	done

shellcheck: ## Lint shell scripts
	@echo ">> running shellcheck"
	$(SHELLCHECK) $(SHELL_SCRIPTS)
	$(SHELLCHECK) --severity=error $(UPSTREAM_SCRIPTS)

yaml: ## Lint YAML files
	@echo ">> running yamllint"
	$(YAMLLINT) -d "{extends: relaxed, rules: {line-length: {max: 200}}}" $(YAML_FILES)

lint: shellcheck yaml ## Run all linters

validate: rules config alertmanager ## Run all validation checks

all: validate lint ## Run everything
