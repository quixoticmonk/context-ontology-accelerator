# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# Optionally filter subnets by AgentCore-supported AZs.
data "aws_subnet" "private" {
  for_each = toset(var.private_subnet_ids)
  id       = each.value
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  tags       = { Component = var.component }

  runtime_name    = replace("${var.name_prefix}-context-manager", "-", "_")
  aoss_proxy_name = "${var.name_prefix}-aoss-search-proxy"

  # AgentCore rejects hyphens in runtime names.
  runtime_subnet_ids = (
    var.agentcore_az_names != null
    ? [for id, s in data.aws_subnet.private : id if contains(var.agentcore_az_names, s.availability_zone)]
    : var.private_subnet_ids
  )

  # Federated Glue catalog prefix (matches CDK `${prefix}-${env}` sanitized).
  federated_catalog_prefix = "${lower(replace(var.name_prefix, "/[^a-z0-9]/", ""))}ds_"

  image_uri = (
    var.image_tag_file != null
    ? trimspace(file(var.image_tag_file))
    : "${var.ecr_repository_url}:latest"
  )

  aoss_proxy_zip_hash = try(filebase64sha256(var.aoss_proxy_zip_path), null)

  # ── v0.4.0 Tier-1 matcher mode (always emitted) ──────────────────────
  # spacy → spaCy only, no model call; cascade → spaCy first, LLM matcher
  # only when spaCy declines. Matches upstream serve-stack.ts.
  tier1_matcher_mode = var.serve_tier1_llm_matcher ? "cascade" : "spacy"

  # ── Optional serve env knobs (presence-checked merge) ────────────────
  # Retrieval / timeout / SHACL / routing levers from upstream serve-stack.
  # Unset → the Python runtime's own compiled-in default applies, and the
  # env var is not emitted at all (keeps the code the single source of
  # truth for "default"). Set → the operator-chosen value lands, clamped
  # by the runtime (not here).
  serve_optional_env = merge(
    var.serve_nl2sql_graph_expand != null ? {
      SERVE_NL2SQL_GRAPH_EXPAND = tostring(var.serve_nl2sql_graph_expand)
    } : {},
    var.serve_nl2sql_graph_expand_max_tables != null ? {
      SERVE_NL2SQL_GRAPH_EXPAND_MAX_TABLES = tostring(var.serve_nl2sql_graph_expand_max_tables)
    } : {},
    var.serve_vkg_translation_timeout_s != null ? {
      SERVE_VKG_TRANSLATION_TIMEOUT_S = tostring(var.serve_vkg_translation_timeout_s)
    } : {},
    # Deployment-wide switch for the recommended Deep Reasoning options a
    # request leaves unset; "off" puts every option back to off (REST callers
    # cannot send per-request options). Unset → recommended set (COA v0.3.9).
    var.serve_deep_reasoning_default_options != null ? {
      DEEP_REASONING_DEFAULT_OPTIONS = var.serve_deep_reasoning_default_options
    } : {},
    # v0.4.0: cascade mode pins the Tier-1 LLM matcher model to the query
    # model, matching upstream's `queryModel` reuse. Only emitted in
    # cascade; spacy mode leaves it unset.
    var.serve_tier1_llm_matcher ? {
      TIER1_MATCHER_MODEL_ID = var.bedrock_llm_model_id
    } : {},
    # v0.4.0: router rollback switch (false pins the tier cascade on).
    var.router_enabled != null ? {
      ROUTER_ENABLED = tostring(var.router_enabled)
    } : {},
    # v0.4.0: runtime SHACL switches. Each absent → runtime's own default.
    var.shacl_validation_enabled != null ? {
      SHACL_VALIDATION_ENABLED = tostring(var.shacl_validation_enabled)
    } : {},
    var.shacl_blocking != null ? {
      SHACL_BLOCKING = tostring(var.shacl_blocking)
    } : {},
    var.shacl_graph_validation_enabled != null ? {
      SHACL_GRAPH_VALIDATION_ENABLED = tostring(var.shacl_graph_validation_enabled)
    } : {},
    var.shacl_dr_validation_enabled != null ? {
      SHACL_DR_VALIDATION_ENABLED = tostring(var.shacl_dr_validation_enabled)
    } : {},
    # v0.4.0: graph Tier-1 opt-in (runtime treats absent as OFF).
    var.serve_graph_tier1 != null ? {
      SERVE_GRAPH_TIER1 = tostring(var.serve_graph_tier1)
    } : {},
    # v0.4.0: Tier-1 refresh cadence override.
    var.serve_tier1_refresh_interval_s != null ? {
      SERVE_TIER1_REFRESH_INTERVAL_S = tostring(var.serve_tier1_refresh_interval_s)
    } : {},
    # v0.4.0: guardrails disable (hard-rejected in prod via variable validation).
    var.serve_guardrails_disabled != null ? {
      SERVE_GUARDRAILS_DISABLED = tostring(var.serve_guardrails_disabled)
    } : {},
  )

  # Environment variables for the AgentCore Runtime container.
  runtime_env = merge(var.brand_env, local.serve_optional_env, {
    ENVIRONMENT                        = var.env
    SSM_PREFIX                         = var.ssm_prefix
    LOG_LEVEL                          = "INFO"
    AWS_REGION                         = var.region
    NEPTUNE_ENDPOINT                   = var.neptune_endpoint
    VKG_ENDPOINT                       = var.vkg_endpoint
    OPENSEARCH_ENDPOINT                = var.opensearch_endpoint
    OPENSEARCH_PROXY_LAMBDA_ARN        = aws_lambda_function.aoss_proxy.arn
    ATHENA_OUTPUT_S3                   = "s3://${var.athena_results_bucket_name}/"
    ATHENA_WORKGROUP_PREFIX            = "${var.name_prefix}-"
    REDSHIFT_SERVE_DATABASE            = "dev"
    OSS_ONTOLOGY_INDEX                 = var.opensearch_collection_name
    TIER3_STRATEGY                     = "lexical-baseline"
    LEXICAL_RETRIEVER_STRATEGY         = "topic_beam"
    DEEP_REASONING_TIME_BUDGET_S       = "110"
    DEEP_REASONING_PER_TOOL_TIMEOUT_S  = "45"
    DEEP_REASONING_SYNTHESIS_RESERVE_S = "25"
    # Deep-reasoning stop signals (COA v0.3.9). serve parses all four once at
    # startup (config.py load_config); a malformed or out-of-range value logs a
    # warning and falls back to the code default. The defaults match the code
    # defaults, so a deploy changes nothing until an operator sets them.
    DEEP_REASONING_SUFFICIENCY_MIN_CONFIDENCE    = tostring(var.deep_reasoning_sufficiency_min_confidence)
    DEEP_REASONING_PROGRESS_SIMILARITY_THRESHOLD = tostring(var.deep_reasoning_progress_similarity_threshold)
    DEEP_REASONING_STABILITY_STEPS               = tostring(var.deep_reasoning_stability_steps)
    DEEP_REASONING_STOP_TELEMETRY                = tostring(var.deep_reasoning_stop_telemetry)
    # Ontology-lookup fast-fail + Neptune read timeout (COA v0.3.10). Validated
    # in variables.tf (positive; ontology cap below the 45 s per-tool timeout).
    DEEP_REASONING_ONTOLOGY_TIMEOUT_S = tostring(var.deep_reasoning_ontology_timeout_s)
    NEPTUNE_TIMEOUT                   = tostring(var.neptune_timeout_s)
    # Platform bucket holding UPLOADED documents (<namespaceId>/raw/<uploadId>/...).
    # Upload sources carry no bucket of their own, so Deep Reasoning's document
    # reads resolve them here. Derived by name like the sources module's
    # local.sources_bucket_name (no cross-stack read); S3PrefixedDataBuckets in
    # iam.tf already grants the read (COA v0.3.9, serve-stack.ts).
    SOURCES_DATA_BUCKET = "${var.name_prefix}-sources-data-${data.aws_caller_identity.current.account_id}"
    RESOLVE_TIMEOUT_S   = "170"
    # Tier-1 curated metrics execute synchronously. Keep their SQL budget
    # explicit and operator-configurable instead of inheriting the
    # CompositeQueryExecutor's 10-second method default.
    TIER1_METRIC_TIMEOUT_S = "35"
    ALLOW_NO_GUARDRAIL     = var.env != "prod" ? "true" : "false"
    # Reader path: matches the writers (metric-service NDB_GRAPH_URI_BASE,
    # ontology-engine neptune_db_graph). Serve reads these graphs, so a
    # reader-only override would match nothing — always derive from the
    # brand base URI the writers use (via local.brand_env at the root).
    GRAPH_URI_TEMPLATE           = "${var.brand_env.GRAPH_BASE_URI}/{namespace}"
    DATA_SOURCES_TABLE           = var.sources_table_name
    NAMESPACES_TABLE             = var.namespaces_table_name
    ROLES_TABLE_NAME             = var.roles_table_name
    RRM_TABLE_NAME               = var.resource_role_mappings_table_name
    GROUP_CLAIM_NAME             = var.group_claim_name
    MEMORY_ID                    = aws_bedrockagentcore_memory.session.id
    SESSION_METADATA_TABLE       = aws_dynamodb_table.session_metadata.name
    SCL_CEDAR_FAIL_OPEN_NO_ROLES = "false"
    BEDROCK_MODEL_ID             = var.bedrock_llm_model_id
    BEDROCK_EMBED_MODEL_ID       = var.bedrock_embed_model_id
    ALLOWED_OVERRIDE_MODELS      = join(",", var.allowed_override_models)
    # v0.4.0: query-router intent-classifier model, run before any tier.
    # Always emitted so the effective router model is visible in the template.
    ROUTER_MODEL_ID = var.bedrock_router_model_id
    # v0.4.0: Tier-1 matcher mode. Always emitted so the effective mode is
    # visible in the template.
    TIER1_MATCHER_MODE = local.tier1_matcher_mode
    # v0.4.0: ontology-artifacts bucket for runtime SHACL validation. When
    # set, the runtime loads published constraints_shacl.ttl / r2rml.ttl per
    # namespace and validates result rows. NOT ONTOLOGY_BUCKET: on serve
    # that name also turns on the Tier-2 few-shot example loader.
    SHACL_ARTIFACTS_BUCKET = var.ontology_bucket_name
    # v0.4.0: document-signal thresholds. Always emitted so the effective
    # values are visible in the template.
    DOC_SIGNAL_MIN_SCORE       = tostring(var.doc_signal_min_score)
    DOC_SIGNAL_STANDOUT_MARGIN = tostring(var.doc_signal_standout_margin)
  })
}
