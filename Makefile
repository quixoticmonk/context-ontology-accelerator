.PHONY: setup generate format lint test test-unit test-integ build load-test load-test-slow load-test-teardown deploy-dev deploy-serve deploy-example-connector destroy-dev preflight docs web-dev vkg-dev version version-check

# smithy-generate.sh needs pnpm, and setup-dev.sh needs the members it generates,
# so setup first installs the pnpm version .mise.toml pins when pnpm is missing.
setup:
	./scripts/install-pnpm.sh
	./scripts/smithy-generate.sh
	./scripts/setup-dev.sh

generate:
	./scripts/smithy-generate.sh

format:
	uv run ruff format .
	uv run ruff check --fix .
	pnpm nx run-many -t format

## Propagate the repo-root VERSION into every package manifest. Bump VERSION,
## then run this — never edit a package's version by hand.
version:
	@python3 scripts/sync_version.py

## Fail if any package manifest has drifted from VERSION (runs as part of lint).
version-check:
	@python3 scripts/sync_version.py --check

lint: version-check
	pnpm nx run-many -t lint

## Name each CDK change on this branch (vs origin/main) whose terraform/ root did not change.
tf-sync-check:
	@python3 scripts/ci/tf-sync-check.py

## Compare the Terraform cdk-tf derives from the CDK app with terraform/ (internal-docs/design/terraform-drift-check.md).
## CASE=dev ROOTS=sources narrow the run; CDK_TF names the cdk-tf command.
## Run `make generate` first, with terraform and cdk-tf on PATH (terraform/README.md, Running the drift check locally).
tf-drift-check:
	PYTHONPATH=scripts/terraform python3 -m drift $(foreach c,$(CASE),--case $(c)) $(foreach r,$(ROOTS),--root $(r))

test: test-unit

## Per-package unit tests (Nx) plus the repo-level suite in tests/unit, which
## covers cross-package concerns (version sync, NOTICE generation, doc accuracy)
## and belongs to no single Nx project.
test-unit:
	pnpm nx run-many -t test
	uv run pytest tests/unit -q
	uv run pytest scripts/agents -q

coverage:
	@python3 scripts/coverage-summary.py

## Run integration tests against all packages with deployed stacks.
## Optional env vars (all auto-resolved if not set):
##   AWS_DEFAULT_REGION  — AWS region (default: us-east-1)
##   ENV_NAME            — environment name (default: dev)
##   INTEG_SECRET_ARN    — skip user provisioning, use this Secrets Manager ARN
##   API_ENDPOINT        — skip CloudFormation lookup, use this API Gateway URL
##   INTEG_NAMESPACE_ID  — reuse an existing namespace (skip create)
test-integ:
	@if ls packages/*/tests/integ/ >/dev/null 2>&1; then \
		uv run pytest packages/*/tests/integ/ coa-ai/*/tests/integ/ -m integ -v --tb=short --import-mode=importlib; \
	else echo "⚠ integ tests not available (stripped from public mirror)"; fi

## Load test: validates the pipeline at scale (50 → 50k tables).
## `make load-test` runs the non-billable smoke rung only ('not slow').
## `make load-test-slow RUNG=500` opts into billable 500+ rungs.
## Crash recovery: make load-test-teardown RUN_ID=<id>
load-test:
	@if [ -d tests/integ/load ]; then \
		uv run pytest tests/integ/load/ -q -m "not slow" --rung $(or $(RUNG),50); \
	else echo "⚠ load tests not available (stripped from public mirror)"; fi

load-test-slow:
	@if [ -d tests/integ/load ]; then \
		uv run pytest tests/integ/load/ -q -m slow --rung $(or $(RUNG),500); \
	else echo "⚠ load tests not available (stripped from public mirror)"; fi

load-test-teardown:
	@if [ -f tests/integ/load/teardown_orphan.py ]; then \
		uv run python tests/integ/load/teardown_orphan.py $(RUN_ID); \
	else echo "⚠ load tests not available (stripped from public mirror)"; fi
build: notice
	pnpm nx run-many -t build

## Regenerate the root NOTICE (third-party attribution, ORR PAK-A-3) from the
## resolved environment. Run as part of `make build`; commit the result if it
## changes so the checked-in NOTICE stays current with the dependency set.
notice:
	uv run python -m scripts.supply_chain.cli notice

preflight:
	@echo "'make preflight' is retired. Deployment is Terraform (infra-tf/); use:"
	@echo "  cd infra-tf && make init-all validate"
	@echo "See infra-tf/DEPLOY.md for the full deploy flow."
	@exit 1

deploy-dev:
	@echo "'make deploy-dev' is retired. Use the Terraform stacks under infra-tf/:"
	@echo "  cd infra-tf && make up-all"
	@echo "See infra-tf/DEPLOY.md for step-by-step deploy instructions."
	@exit 1

deploy-serve:
	@echo "'make deploy-serve' is retired. The serve module ships with the main"
	@echo "Terraform deploy; use:"
	@echo "  cd infra-tf && make apply-50-agentcore"
	@echo "See infra-tf/DEPLOY.md for the full deploy flow."
	@exit 1

## Deploy the example Athena federation connector (connectors/) into a dev account,
## giving integration tests a federated source to query. Separate from the platform
## deploy on purpose: it stands in for something a customer deploys in their own
## account, and it must run AFTER the platform Terraform apply — it reads the
## platform's serve and discovery role ARNs from SSM.
## Optional env vars: SCL_PREFIX (default: coa — matches the deployment),
## FUNCTION_NAME_PREFIX (default <prefix>-<env>-), EXAMPLE_BULK_ROWS /
## EXAMPLE_BULK_ROW_BYTES to size the fixture past Athena's 6 MB limit and exercise spill.
deploy-example-connector:
	./scripts/deploy-example-connector.sh dev

destroy-dev:
	@echo "'make destroy-dev' is retired. Use the Terraform teardown under infra-tf/:"
	@echo "  cd infra-tf && make down-all           # reverse-order destroy"
	@echo "  cd infra-tf && ./scripts/nuke-coa-dev.sh   # nuclear reset of a dev deployment"
	@echo "See infra-tf/DEPLOY.md sections 7 and 9."
	@exit 1

docs:
	@if [ -d docs ]; then cd docs && mkdocs serve; \
	else echo "⚠ docs/ not available (stripped from public mirror); see external-docs/"; fi

web-dev:
	cd packages/web-app && pnpm install --frozen-lockfile && pnpm dev

vkg-dev:
	docker build -t vkg-local packages/vkg/
	docker run --rm -p 8080:8080 -e ONTOLOGY_BUCKET=local -e NAMESPACE=default -e VERSION=latest vkg-local
