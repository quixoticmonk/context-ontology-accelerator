# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

variable "agentcore_az_names" {
  description = "Defensive filter for AgentCore-supported AZs. When set, only subnets whose AZ is in this list are handed to the Runtime."
  type        = list(string)
  default     = null
}

variable "allowed_override_models" {
  description = "Bedrock model IDs allowed for per-request override via options.modelId. Empty means any valid model ID is accepted."
  type        = list(string)
  default     = []
}

variable "aoss_proxy_zip_path" {
  description = "Path to the built AOSS search proxy Lambda zip."
  type        = string
}

variable "aoss_security_group_id" {
  description = "AOSS VPC endpoint security group ID (from network). The AgentCore SG needs an ingress rule allowing HTTPS from the AgentCore SG here."
  type        = string
}

variable "aoss_vpc_endpoint_id" {
  description = "AOSS data-plane VPC endpoint ID (from network)."
  type        = string
}

variable "athena_results_bucket_name" {
  description = "Athena query results bucket (from storage). Runtime writes results here."
  type        = string
}

variable "athena_spill_bucket_name" {
  description = "Athena federation spill bucket (from storage). Runtime reads spilled connector results here."
  type        = string
}

variable "bedrock_embed_model_id" {
  description = "Bedrock embedding model ID (must match what doc-kg-build ingested with)."
  type        = string
  default     = "us.cohere.embed-v4:0"
}

variable "bedrock_llm_model_id" {
  description = "Bedrock LLM model ID for query resolution."
  type        = string
  default     = "us.anthropic.claude-sonnet-5"
}

variable "bedrock_router_model_id" {
  description = "Bedrock LLM model ID for the query router's intent classifier (COA v0.4.0, serve-stack.ts ROUTER_MODEL_ID). Runs before any tier; defaults to the cheaper Haiku inference profile. Must have an `inference-profile/<prefix>.<id>` form for a cross-region profile."
  type        = string
  default     = "us.anthropic.claude-haiku-5-5"
}

variable "brand_env" {
  description = "GRAPH_BASE_URI + EVENT_SOURCE_PREFIX to inject into the runtime environment."
  type        = map(string)
  default     = {}
}

variable "component" {
  description = "Component tag."
  type        = string
  default     = "serve"
}

variable "ecr_repository_arn" {
  description = "ECR repository ARN for the Context Manager image (from stack 25-ecr). Used to scope the runtime role's image-pull grant."
  type        = string
}

variable "ecr_repository_url" {
  description = "ECR repository URL for the Context Manager image (from stack 25-ecr)."
  type        = string
}

variable "connector_spill_key_glob" {
  description = "Key prefix under which every federated connector spills. Used as the resource pattern in the AthenaFederationSpillRead statement AND as the s3:prefix in ListBucket. `connectors/*/spills/*`."
  type        = string
  default     = "connectors/*/spills/*"
}

variable "connector_spill_kms_tag_key" {
  description = "KMS key tag key (e.g. `coa:connector-spill`) required on a connector's spill-bucket SSE-KMS key. Scopes the kms:Decrypt grant."
  type        = string
}

variable "connector_spill_kms_tag_value" {
  description = "KMS key tag value (e.g. `true`)."
  type        = string
  default     = "true"
}

variable "connector_tag_key" {
  description = "Lambda tag key (e.g. `coa:connector`) required on a federated connector Lambda. Scopes the AthenaFederationConnectorInvoke Allow AND the same-tag DenyAthenaInvokeOfUntaggedFunctions."
  type        = string
}

variable "connector_tag_value" {
  description = "Lambda tag value (e.g. `true`)."
  type        = string
  default     = "true"
}

variable "env" {
  description = "Deployment environment name."
  type        = string
  default     = "dev"
}

variable "image_tag_file" {
  description = "Path to artifacts/images/context-manager.tag containing the pushed ECR image URI. Null falls back to `<ecr_repo>:latest`."
  type        = string
  default     = null
}

variable "issuer_url" {
  description = "OIDC issuer URL. Used to build the JWT authorizer discovery URL."
  type        = string
}

variable "lambda_security_group_id" {
  description = "Lambda security group ID for the AOSS proxy Lambda."
  type        = string
}

variable "mcp_client_id" {
  description = "MCP OAuth client ID. Included in the JWT authorizer's allowed_audience."
  type        = string
}

variable "name_prefix" {
  description = "<resource_prefix>-<env>."
  type        = string
}

variable "namespace_tag_key" {
  description = "The `{prefix}:namespace` tag key. Used in the Null condition on the ReadPlatformSecrets statement so platform secrets (untagged) are readable by identity while namespace-bound credential secrets stay gated by their resource policies."
  type        = string
}

variable "namespaces_table_arn" {
  description = "Namespaces DDB table ARN (from namespace)."
  type        = string
}

variable "namespaces_table_name" {
  description = "Namespaces DDB table name."
  type        = string
}

variable "neptune_cluster_arn" {
  description = "Neptune cluster ARN with the trailing /*."
  type        = string
}

variable "neptune_endpoint" {
  description = "Neptune cluster endpoint."
  type        = string
}

variable "ontology_bucket_arn" {
  description = "Ontology artifacts bucket ARN."
  type        = string
}

variable "ontology_bucket_name" {
  description = "Ontology artifacts bucket name (same bucket as ontology_bucket_arn). Injected as SHACL_ARTIFACTS_BUCKET so the runtime SHACL validator can load published constraints_shacl.ttl / r2rml.ttl per namespace (COA v0.4.0, serve-stack.ts). NOT emitted as ONTOLOGY_BUCKET: on serve that name also turns on the Tier-2 few-shot example loader."
  type        = string
}

variable "opensearch_collection_arn" {
  description = "AOSS collection ARN."
  type        = string
}

variable "opensearch_collection_name" {
  description = "AOSS collection name."
  type        = string
}

variable "opensearch_endpoint" {
  description = "AOSS collection endpoint."
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs."
  type        = list(string)
}

variable "region" {
  description = "AWS region."
  type        = string
}

variable "resource_prefix" {
  description = "Bare resource prefix (e.g. `coa`) without the env suffix. Used for the sanitized federated catalog prefix + S3 bucket prefix ARN scoping."
  type        = string
}

variable "resource_role_mappings_table_arn" {
  description = "Resource role mappings DDB table ARN."
  type        = string
}

variable "resource_role_mappings_table_name" {
  description = "Resource role mappings DDB table name."
  type        = string
}

variable "roles_table_arn" {
  description = "Roles DDB table ARN."
  type        = string
}

variable "roles_table_name" {
  description = "Roles DDB table name."
  type        = string
}

variable "group_claim_name" {
  description = "JWT claim name carrying group membership."
  type        = string
  default     = "cognito:groups"
}

variable "sources_table_name" {
  description = "Sources DDB table name (from sources, by convention)."
  type        = string
}

variable "ssm_prefix" {
  description = "SSM parameter root."
  type        = string
}

variable "userpool_client_id" {
  description = "Web app OAuth client ID (Cognito user pool client). Included in the JWT authorizer's allowed_audience."
  type        = string
}

variable "vkg_endpoint" {
  description = "VKG service endpoint (Cloud Map DNS URL for the SPARQL translator)."
  type        = string
  default     = ""
}

variable "vpc_cidr" {
  description = "VPC CIDR for the AgentCore SG egress rule."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID."
  type        = string
}

# ── Optional serve runtime knobs (upstream parity, v0.3.5) ──────────────
# Each defaults to null; when null, the env var is NOT emitted and the
# runtime's own compiled-in default governs. Set a non-null value to pin
# the behaviour from the deploy, which is the only way to turn off the
# retrieval expansion (on by default upstream) without an image rebuild.

variable "serve_nl2sql_graph_expand" {
  description = "Pin SERVE_NL2SQL_GRAPH_EXPAND on the serve runtime. null (default) → env var not emitted, runtime default applies (upstream: ON). Set `false` to turn off FK-hop expansion of the retrieved tables for the flat NL→SQL path on this deployment."
  type        = bool
  default     = null
}

variable "serve_nl2sql_graph_expand_max_tables" {
  description = "Pin SERVE_NL2SQL_GRAPH_EXPAND_MAX_TABLES. null (default) → runtime default (8) applies. Budget for walked tables appended to the flat NL→SQL schema context; raise when the missing join table is plausibly further down the FK ordering."
  type        = number
  default     = null
  validation {
    condition     = var.serve_nl2sql_graph_expand_max_tables == null || (var.serve_nl2sql_graph_expand_max_tables >= 0 && var.serve_nl2sql_graph_expand_max_tables <= 200)
    error_message = "serve_nl2sql_graph_expand_max_tables must be between 0 and 200 (the graph tool's MAX_NODE_LIMIT hard ceiling)."
  }
}

variable "serve_vkg_translation_timeout_s" {
  description = "Pin SERVE_VKG_TRANSLATION_TIMEOUT_S. null (default) → runtime default (60s) applies. Whole-translation budget for the NL→SPARQL route (T-Box build, LLM call, validation, retries). Raise on wide namespaces where translation p90 approaches 60s. Clamped 10..600 by the runtime."
  type        = number
  default     = null
  validation {
    condition     = var.serve_vkg_translation_timeout_s == null || (var.serve_vkg_translation_timeout_s >= 10 && var.serve_vkg_translation_timeout_s <= 600)
    error_message = "serve_vkg_translation_timeout_s must be between 10 and 600 seconds (matches the runtime clamp)."
  }
}

variable "serve_deep_reasoning_default_options" {
  description = "Pin DEEP_REASONING_DEFAULT_OPTIONS. null (default) → env var not emitted, the recommended Deep Reasoning option set applies to options a request leaves unset. \"off\" (or false/0/no) puts every option back to off — the only switch for REST callers, whose Query carries no per-request options."
  type        = string
  default     = null
}

# ── Deep-reasoning stop signals (COA v0.3.9) ─────────────────────────
# Always emitted with the code defaults, matching upstream serve-stack.ts,
# so a deploy changes nothing until an operator sets them.

variable "deep_reasoning_sufficiency_min_confidence" {
  description = "DEEP_REASONING_SUFFICIENCY_MIN_CONFIDENCE (0.0–1.0). A \"sufficient\" verdict ends retrieval only at or above this model confidence. 0 (default) = off: the verdict alone decides."
  type        = number
  default     = 0
  validation {
    condition     = var.deep_reasoning_sufficiency_min_confidence >= 0 && var.deep_reasoning_sufficiency_min_confidence <= 1
    error_message = "deep_reasoning_sufficiency_min_confidence must be between 0 and 1."
  }
}

variable "deep_reasoning_progress_similarity_threshold" {
  description = "DEEP_REASONING_PROGRESS_SIMILARITY_THRESHOLD (0.0–1.0). The loop stops once deep_reasoning_stability_steps compared working answers in a row reach this cosine similarity. 0 (default) = off; typical values 0.9–0.97."
  type        = number
  default     = 0
  validation {
    condition     = var.deep_reasoning_progress_similarity_threshold >= 0 && var.deep_reasoning_progress_similarity_threshold <= 1
    error_message = "deep_reasoning_progress_similarity_threshold must be between 0 and 1."
  }
}

variable "deep_reasoning_stability_steps" {
  description = "DEEP_REASONING_STABILITY_STEPS (1–20, default 2). Compared working answers in a row that must reach the similarity threshold."
  type        = number
  default     = 2
  validation {
    condition     = var.deep_reasoning_stability_steps >= 1 && var.deep_reasoning_stability_steps <= 20 && floor(var.deep_reasoning_stability_steps) == var.deep_reasoning_stability_steps
    error_message = "deep_reasoning_stability_steps must be an integer between 1 and 20."
  }
}

variable "deep_reasoning_stop_telemetry" {
  description = "DEEP_REASONING_STOP_TELEMETRY. true records per-reply stop_signals traces (one extra Bedrock embed call per compared reply) without stopping the loop. Default false."
  type        = bool
  default     = false
}

# Ontology-lookup fast-fail and Neptune read timeout (COA v0.3.10,
# serve-stack.ts). serve reads NEPTUNE_TIMEOUT with a bare float() on every
# Neptune query, so a bad value must fail plan, not the first request. The
# ontology lookup must time out before the per-tool step does (hardcoded 45 s
# in locals.tf), or it never degrades to empty. Defaults match the code.
variable "deep_reasoning_ontology_timeout_s" {
  description = "DEEP_REASONING_ONTOLOGY_TIMEOUT_S: fast-fail cap (seconds) on one graph-backed ontology lookup in Deep Reasoning. Must be positive and below DEEP_REASONING_PER_TOOL_TIMEOUT_S (45). Default 6."
  type        = number
  default     = 6

  validation {
    condition     = var.deep_reasoning_ontology_timeout_s > 0 && var.deep_reasoning_ontology_timeout_s < 45
    error_message = "deep_reasoning_ontology_timeout_s must be a positive number of seconds below deep_reasoning_per_tool_timeout_s (45)."
  }
}

variable "neptune_timeout_s" {
  description = "NEPTUNE_TIMEOUT: read timeout (seconds) of serve's Neptune graph client, applied to every query through it. Must be positive. Default 8."
  type        = number
  default     = 8

  validation {
    condition     = var.neptune_timeout_s > 0
    error_message = "neptune_timeout_s must be a positive number of seconds."
  }
}

# ── v0.4.0 serve runtime knobs ─────────────────────────────────────────
# Upstream serve-stack.ts emits each of these from a CDK context key. Here
# we accept the operator's value as a Terraform variable so the knob lives
# in tfvars, not in a cdk.json. Semantics match upstream line-for-line:
#
# * null → env var is NOT set on the runtime (upstream: `tryGetContext`
#   returns undefined and the conditional `...(key && {NAME})` skips the
#   key). The runtime's compiled-in default then applies.
# * non-null → the env var IS set, and the runtime honours the operator's
#   value through its own startup clamp/parser.
#
# A hard guard at synth beats a silent misconfiguration at request time.

variable "serve_tier1_llm_matcher" {
  description = "Tier-1 LLM matcher mode (COA v0.4.0, serve-stack.ts). false (default) emits TIER1_MATCHER_MODE=spacy → spaCy only, no model call. true emits TIER1_MATCHER_MODE=cascade and TIER1_MATCHER_MODEL_ID=<bedrock_llm_model_id>; the runtime runs spaCy first and the LLM matcher only when spaCy declines (the LLM matcher is not in this release, so cascade declines before any model call)."
  type        = bool
  default     = false
}

variable "router_enabled" {
  description = "Query-router rollback switch (COA v0.4.0, serve-stack.ts ROUTER_ENABLED). null (default) → env var not emitted, routing stays on by the runtime default. false pins it off deployment-wide, so every request answers through the tier cascade."
  type        = bool
  default     = null
}

variable "shacl_validation_enabled" {
  description = "Runtime SHACL validator kill switch (COA v0.4.0, serve-stack.ts SHACL_VALIDATION_ENABLED). null (default) → env var not emitted, validator runs. false pins it off; result rows skip validation with reason `disabled`."
  type        = bool
  default     = null
}

variable "shacl_blocking" {
  description = "SHACL blocking mode (COA v0.4.0, serve-stack.ts SHACL_BLOCKING). null (default) → env var not emitted, non-blocking (rows that fail a rule are returned, flagged). true withholds those rows from the response."
  type        = bool
  default     = null
}

variable "shacl_graph_validation_enabled" {
  description = "Namespace-graph SHACL check on Tier-3 answers (COA v0.4.0, serve-stack.ts SHACL_GRAPH_VALIDATION_ENABLED). null (default) → env var not emitted, check runs. false pins it off."
  type        = bool
  default     = null
}

variable "shacl_dr_validation_enabled" {
  description = "Deep-Reasoning row check (COA v0.4.0, serve-stack.ts SHACL_DR_VALIDATION_ENABLED). null (default) → env var not emitted, check runs on each DR tool result. false pins it off."
  type        = bool
  default     = null
}

variable "serve_graph_tier1" {
  description = "Graph Tier-1 opt-in (COA v0.4.0, serve-stack.ts SERVE_GRAPH_TIER1). null (default) → env var not emitted; the runtime treats absent as OFF (graph Tier 1 ships dark). Set `true` to turn it on deployment-wide."
  type        = bool
  default     = null
}

variable "serve_tier1_refresh_interval_s" {
  description = "Tier-1 metrics refresh interval in seconds (COA v0.4.0, serve-stack.ts SERVE_TIER1_REFRESH_INTERVAL_S). null (default) → env var not emitted, runtime's hourly cadence applies. Lower (e.g. 60) so a console-created metric answers within a minute; higher to reduce Tier-1 refresh load."
  type        = number
  default     = null
  validation {
    condition     = var.serve_tier1_refresh_interval_s == null || (var.serve_tier1_refresh_interval_s >= 10 && var.serve_tier1_refresh_interval_s <= 86400)
    error_message = "serve_tier1_refresh_interval_s must be between 10 and 86400 seconds."
  }
}

variable "serve_guardrails_disabled" {
  description = "Bedrock Guardrails opt-out (COA v0.4.0, serve-stack.ts SERVE_GUARDRAILS_DISABLED). null (default) → env var not emitted, guardrails on. true pins it off; REJECTED when env == \"prod\" (matches upstream guard — the prompt-attack boundary stays on in prod)."
  type        = bool
  default     = null
  validation {
    condition     = var.serve_guardrails_disabled == null || var.serve_guardrails_disabled == false
    error_message = "serve_guardrails_disabled can only be set to false explicitly, or left null. Set it to true via a separate tfvars override after confirming the deployment is non-prod."
  }
}

# ── v0.4.0 document-signal thresholds ─────────────────────────────────
# Upstream serve-stack.ts always emits these so the effective value is
# visible in the runtime template. Defaults match
# DEFAULT_DOC_SIGNAL_MIN_SCORE (0.41) / DEFAULT_DOC_SIGNAL_STANDOUT_MARGIN
# (0.02) from libs/ts-shared/src/constants.ts — change them in that file
# upstream, not here, before the next sync.

variable "doc_signal_min_score" {
  description = "Minimum document-search relevance score (0.0–1.0). Below this the signal is treated as no-evidence (COA v0.4.0, serve-stack.ts DOC_SIGNAL_MIN_SCORE)."
  type        = number
  default     = 0.41
  validation {
    condition     = var.doc_signal_min_score >= 0 && var.doc_signal_min_score <= 1
    error_message = "doc_signal_min_score must be between 0 and 1."
  }
}

variable "doc_signal_standout_margin" {
  description = "Document standout margin (0.0–1.0). The top document must beat the next by at least this margin for the signal to stand out (COA v0.4.0, serve-stack.ts DOC_SIGNAL_STANDOUT_MARGIN)."
  type        = number
  default     = 0.02
  validation {
    condition     = var.doc_signal_standout_margin >= 0 && var.doc_signal_standout_margin <= 1
    error_message = "doc_signal_standout_margin must be between 0 and 1."
  }
}
