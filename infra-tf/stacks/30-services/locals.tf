# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

locals {
  name_prefix = "${var.resource_prefix}-${var.env}"
  ssm_prefix  = "/${var.resource_prefix}"

  common_tags = {
    Environment = var.env
    ManagedBy   = "Terraform"
    Project     = var.project_tag
  }

  custom_domain_fields = {
    ui_domain_name      = var.ui_domain_name
    ui_certificate_arn  = var.ui_certificate_arn
    api_domain_name     = var.api_domain_name
    api_certificate_arn = var.api_certificate_arn
    hosted_zone_id      = var.hosted_zone_id
  }
  custom_domain_enabled = length([for v in values(local.custom_domain_fields) : v if v != null]) == length(local.custom_domain_fields)
  allowed_origin        = local.custom_domain_enabled ? "https://${var.ui_domain_name}" : "*"

  event_source_prefix = coalesce(
    var.event_source_prefix != "" ? var.event_source_prefix : null,
    var.resource_prefix,
  )

  # Brand env: shared with stack 50-agentcore's serve wiring. Emitted
  # here so the metric-service (writer) and serve (reader in
  # 50-agentcore) resolve to the same named-graph base URI — CDK's
  # DEFAULT_GRAPH_URI_BASE consolidation.
  brand_env = {
    GRAPH_BASE_URI      = var.graph_base_uri
    EVENT_SOURCE_PREFIX = local.event_source_prefix
  }

  # sources table name is derived by convention — sources stack has not
  # applied at this point in the sequence, so we cannot read from SSM.
  sources_table_name_by_convention = "${local.name_prefix}-sources"

  # Network handoff
  vpc_id                   = data.aws_ssm_parameter.vpc_id.value
  private_subnet_ids       = nonsensitive(split(",", data.aws_ssm_parameter.private_subnet_ids.value))
  lambda_security_group_id = data.aws_ssm_parameter.lambda_security_group_id.value
  ecs_security_group_id    = data.aws_ssm_parameter.ecs_security_group_id.value
  aoss_security_group_id   = data.aws_ssm_parameter.aoss_security_group_id.value
  service_namespace_id     = data.aws_ssm_parameter.service_namespace_id.value
  service_namespace_name   = data.aws_ssm_parameter.service_namespace_name.value

  # Storage handoff
  ontology_bucket_name       = data.aws_ssm_parameter.ontology_bucket_name.value
  ontology_bucket_arn        = data.aws_ssm_parameter.ontology_bucket_arn.value
  opensearch_collection_name = data.aws_ssm_parameter.opensearch_collection_name.value
  opensearch_collection_arn  = data.aws_ssm_parameter.opensearch_collection_arn.value
  opensearch_endpoint        = data.aws_ssm_parameter.opensearch_endpoint.value
  neptune_endpoint           = data.aws_ssm_parameter.neptune_endpoint.value
  neptune_cluster_arn        = data.aws_ssm_parameter.neptune_cluster_arn.value

  # Idempotency handoff (10-foundation authnz)
  idempotency_table_arn  = data.aws_ssm_parameter.idempotency_table_arn.value
  idempotency_table_name = data.aws_ssm_parameter.idempotency_table_name.value

  # Namespace handoff
  namespaces_table_name        = data.aws_ssm_parameter.namespaces_table_name.value
  smus_domain_id               = data.aws_ssm_parameter.smus_domain_id.value
  smus_project_access_role_arn = data.aws_ssm_parameter.smus_project_access_role_arn.value

  # AuthNZ handoff (published by 10-foundation). Threaded into metric-service
  # for the v0.4.0 metric-grant check (ROLES + RRM reads on every request).
  roles_table_arn                   = data.aws_ssm_parameter.roles_table_arn.value
  roles_table_name                  = data.aws_ssm_parameter.roles_table_name.value
  resource_role_mappings_table_arn  = data.aws_ssm_parameter.resource_role_mappings_table_arn.value
  resource_role_mappings_table_name = data.aws_ssm_parameter.resource_role_mappings_table_name.value

  # ECR handoff (from stack 25-ecr)
  ontology_ecr_repository_url = data.aws_ssm_parameter.ontology_ecr_url.value
  vkg_ecr_repository_url      = data.aws_ssm_parameter.vkg_ecr_url.value

  # KMS handoff (from foundation stack)
  logs_kms_key_arn = data.aws_ssm_parameter.logs_kms_key_arn.value
}

data "aws_ssm_parameter" "vpc_id" { name = "${local.ssm_prefix}/network/vpc-id" }
data "aws_ssm_parameter" "private_subnet_ids" { name = "${local.ssm_prefix}/network/private-subnet-ids" }
data "aws_ssm_parameter" "lambda_security_group_id" { name = "${local.ssm_prefix}/network/lambda-security-group-id" }
data "aws_ssm_parameter" "ecs_security_group_id" { name = "${local.ssm_prefix}/network/ecs-security-group-id" }
data "aws_ssm_parameter" "aoss_security_group_id" { name = "${local.ssm_prefix}/network/aoss-security-group-id" }
data "aws_ssm_parameter" "service_namespace_id" { name = "${local.ssm_prefix}/network/service-namespace-id" }
data "aws_ssm_parameter" "service_namespace_name" { name = "${local.ssm_prefix}/network/service-namespace-name" }

data "aws_ssm_parameter" "ontology_bucket_name" { name = "${local.ssm_prefix}/storage/ontology-bucket-name" }
data "aws_ssm_parameter" "ontology_bucket_arn" { name = "${local.ssm_prefix}/storage/ontology-bucket-arn" }
data "aws_ssm_parameter" "opensearch_collection_name" { name = "${local.ssm_prefix}/opensearch/collection-name" }
data "aws_ssm_parameter" "opensearch_collection_arn" { name = "${local.ssm_prefix}/opensearch/collection-arn" }
data "aws_ssm_parameter" "opensearch_endpoint" { name = "${local.ssm_prefix}/opensearch/endpoint" }
data "aws_ssm_parameter" "neptune_endpoint" { name = "${local.ssm_prefix}/storage/neptune-endpoint" }
data "aws_ssm_parameter" "neptune_cluster_arn" { name = "${local.ssm_prefix}/storage/neptune-cluster-arn-full" }

data "aws_ssm_parameter" "namespaces_table_name" { name = "${local.ssm_prefix}/namespace/namespaces-table-name" }

# AuthNZ tables (published by 10-foundation). Read here for metric-service's
# v0.4.0 grant check; stack 50-agentcore already reads the same four params.
data "aws_ssm_parameter" "roles_table_arn" { name = "${local.ssm_prefix}/authnz/roles-table-arn" }
data "aws_ssm_parameter" "roles_table_name" { name = "${local.ssm_prefix}/authnz/roles-table-name" }
data "aws_ssm_parameter" "resource_role_mappings_table_arn" { name = "${local.ssm_prefix}/authnz/resource-role-mappings-table-arn" }
data "aws_ssm_parameter" "resource_role_mappings_table_name" { name = "${local.ssm_prefix}/authnz/resource-role-mappings-table-name" }

# Idempotency-record table (10-foundation authnz) — clientToken retry records
# for the create operations this stack's Lambdas serve.
data "aws_ssm_parameter" "idempotency_table_arn" { name = "${local.ssm_prefix}/authnz/idempotency-table-arn" }
data "aws_ssm_parameter" "idempotency_table_name" { name = "${local.ssm_prefix}/authnz/idempotency-table-name" }
data "aws_ssm_parameter" "smus_domain_id" { name = "${local.ssm_prefix}/smus/domain-id" }
data "aws_ssm_parameter" "smus_project_access_role_arn" { name = "${local.ssm_prefix}/smus/dz-project-access-role-arn" }

data "aws_ssm_parameter" "ontology_ecr_url" { name = "${local.ssm_prefix}/ecr/ontology-engine/url" }
data "aws_ssm_parameter" "vkg_ecr_url" { name = "${local.ssm_prefix}/ecr/vkg/url" }

data "aws_ssm_parameter" "logs_kms_key_arn" { name = "${local.ssm_prefix}/kms/logs-key-arn" }

# ── ENI pre-warm gate ────────────────────────────────────────────────
# Reading this parameter blocks `plan` until 10-foundation has published
# it (the eni-warm module runs there, in parallel with storage, and
# pre-creates the Hyperplane ENIs for every (subnet, SG-set) combination
# this stack's VPC Lambdas use). Without this, the first VPC Lambda in
# this stack pays the full ~228 s ENI create on initial deploy.
data "aws_ssm_parameter" "eni_warm_ready_marker" {
  name = "${local.ssm_prefix}/network/eni-warm-ready-marker"
}
