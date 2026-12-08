# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Zip builder for the one-shot import-drain Lambda (v0.4.0).
# Follows the same layout as the other lambdas/*/Makefile files in this tree.

SHELL       := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))../../../../../..)
ARTIFACTS := $(REPO_ROOT)/infra-tf/artifacts/lambdas
ZIP       := $(ARTIFACTS)/import-drain.zip

.PHONY: build clean help
.DEFAULT_GOAL := help

help: ## Show help
	@awk 'BEGIN {FS = ":.*##"; printf "\nTargets:\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  %-10s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

build: ## Build the import-drain Lambda zip
	@mkdir -p $(ARTIFACTS)
	@cd $(dir $(lastword $(MAKEFILE_LIST))) && zip -q -r $(ZIP) index.py
	@echo "==> Built $(ZIP) ($$(stat -f %z $(ZIP) 2>/dev/null || stat -c %s $(ZIP)) bytes)"

clean: ## Remove the import-drain zip
	rm -f $(ZIP)
