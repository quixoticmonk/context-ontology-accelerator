# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Explicit deny of every Bedrock and Bedrock AgentCore action on every IAM role in
# this stack, except `bedrock:InvokeModel` on the embedding models (Cohere Embed
# v4 and Titan Text Embeddings v2). Mirrors upstream's `DenyBedrock` CDK aspect
# (infra/lib/aspects/deny-bedrock.ts, COA v0.4.0). An explicit Deny wins over
# every Allow, so a grant elsewhere cannot reopen the rest.
#
# Three policy variants are produced and the caller picks which to attach to
# each role:
#   * normal        -- every COA role but the two below
#   * bedrock_role  -- the serve stack's bedrock role; may also invoke the
#                      query models and take memory actions on its own
#                      SessionMemory
#   * serve_runtime -- the serve AgentCore runtime execution role; keeps only
#                      the workload-token actions on the workload identity
#
# Model IDs (bare `cohere.embed-v4:0` vs profile `us.cohere.embed-v4:0`) get
# different ARN shapes, same as `bedrock-utils.ts::bedrockModelArn`.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.0, < 7.0" }
  }
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  partition = data.aws_partition.current.partition
  account   = data.aws_caller_identity.current.account_id
  region    = data.aws_region.current.region

  # A model id with >=3 dot-separated segments is an inference profile
  # (`us.cohere.embed-v4:0`); 2 segments is a foundation model
  # (`cohere.embed-v4:0`). Matches upstream `isInferenceProfileId`.
  embedding_arns = flatten([
    for id in var.embedding_model_ids : (
      length(split(".", id)) >= 3
      # Profile: the profile ARN + the foundation model in any region
      # (slice off the leading geo segment).
      ? [
        "arn:${local.partition}:bedrock:*:${local.account}:inference-profile/${id}",
        "arn:${local.partition}:bedrock:*::foundation-model/${join(".", slice(split(".", id), 1, length(split(".", id))))}"
      ]
      # Foundation model: empty account field (AWS-owned), any region
      : ["arn:${local.partition}:bedrock:*::foundation-model/${id}"]
    )
  ])

  query_model_arns = flatten([
    for id in var.bedrock_role_query_model_ids : (
      length(split(".", id)) >= 3
      ? [
        "arn:${local.partition}:bedrock:*:${local.account}:inference-profile/${id}",
        "arn:${local.partition}:bedrock:*::foundation-model/${join(".", slice(split(".", id), 1, length(split(".", id))))}"
      ]
      : ["arn:${local.partition}:bedrock:*::foundation-model/${id}"]
    )
  ])

  workload_identity_arns = [
    "arn:${local.partition}:bedrock-agentcore:${local.region}:${local.account}:workload-identity-directory/default",
    "arn:${local.partition}:bedrock-agentcore:${local.region}:${local.account}:workload-identity-directory/default/workload-identity/*",
  ]
}

# ─── Normal deny (every COA role but bedrock_role / serve_runtime) ───

data "aws_iam_policy_document" "normal" {
  # Every Bedrock / AgentCore action, on anything but the embedding ARNs.
  statement {
    sid           = "DenyBedrockButEmbeddings"
    effect        = "Deny"
    actions       = ["bedrock:*", "bedrock-agentcore:*"]
    not_resources = local.embedding_arns
  }
  # Every action but InvokeModel on the embedding ARNs.
  statement {
    sid         = "DenyEmbeddingsButInvokeModel"
    effect      = "Deny"
    not_actions = ["bedrock:InvokeModel"]
    resources   = local.embedding_arns
  }
}

resource "aws_iam_policy" "normal" {
  name_prefix = "${var.name_prefix}-deny-bedrock-"
  description = "Deny bedrock / bedrock-agentcore except embedding InvokeModel (COA v0.4.0 deny-bedrock aspect, normal variant)."
  policy      = data.aws_iam_policy_document.normal.json
  tags        = var.tags
}

# ─── Bedrock role variant ─────────────────────────────────────────────
# The one role that may invoke the query models and take memory actions on
# its SessionMemory, plus still read the embeddings.

data "aws_iam_policy_document" "bedrock_role" {
  statement {
    sid           = "DenyBedrockButEmbeddingsAndServeModels"
    effect        = "Deny"
    actions       = ["bedrock:*"]
    not_resources = concat(local.embedding_arns, local.query_model_arns)
  }
  statement {
    sid         = "DenyEmbeddingsButInvokeModel"
    effect      = "Deny"
    not_actions = ["bedrock:InvokeModel"]
    resources   = local.embedding_arns
  }
  statement {
    sid         = "DenyServeModelsButInvoke"
    effect      = "Deny"
    not_actions = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources   = local.query_model_arns
  }
  statement {
    sid           = "DenyAgentCoreButServeMemory"
    effect        = "Deny"
    actions       = ["bedrock-agentcore:*"]
    not_resources = [var.bedrock_role_memory_arn]
  }
  statement {
    sid    = "DenyServeMemoryButMemoryActions"
    effect = "Deny"
    not_actions = [
      "bedrock-agentcore:CreateEvent",
      "bedrock-agentcore:DeleteEvent",
      "bedrock-agentcore:ListEvents",
      "bedrock-agentcore:GetEvent",
      "bedrock-agentcore:ListSessions",
      "bedrock-agentcore:ListActors",
    ]
    resources = [var.bedrock_role_memory_arn]
  }
}

resource "aws_iam_policy" "bedrock_role" {
  count       = var.bedrock_role_memory_arn != "" && length(var.bedrock_role_query_model_ids) > 0 ? 1 : 0
  name_prefix = "${var.name_prefix}-deny-bedrock-serve-"
  description = "Deny variant for the serve stack bedrock role; opens query-model InvokeModel + SessionMemory actions (COA v0.4.0)."
  policy      = data.aws_iam_policy_document.bedrock_role.json
  tags        = var.tags
}

# ─── Serve runtime variant ────────────────────────────────────────────
# The serve AgentCore runtime role: embeddings + workload-token actions only.

data "aws_iam_policy_document" "serve_runtime" {
  statement {
    sid           = "DenyBedrockButEmbeddings"
    effect        = "Deny"
    actions       = ["bedrock:*"]
    not_resources = local.embedding_arns
  }
  statement {
    sid         = "DenyEmbeddingsButInvokeModel"
    effect      = "Deny"
    not_actions = ["bedrock:InvokeModel"]
    resources   = local.embedding_arns
  }
  statement {
    sid           = "DenyAgentCoreButWorkloadIdentity"
    effect        = "Deny"
    actions       = ["bedrock-agentcore:*"]
    not_resources = local.workload_identity_arns
  }
  statement {
    sid    = "DenyWorkloadIdentityButTokenActions"
    effect = "Deny"
    not_actions = [
      "bedrock-agentcore:GetWorkloadAccessToken",
      "bedrock-agentcore:GetWorkloadAccessTokenForJWT",
      "bedrock-agentcore:GetWorkloadAccessTokenForUserId",
    ]
    resources = local.workload_identity_arns
  }
}

resource "aws_iam_policy" "serve_runtime" {
  name_prefix = "${var.name_prefix}-deny-bedrock-runtime-"
  description = "Deny variant for the serve AgentCore runtime role; opens embeddings + workload-token actions (COA v0.4.0)."
  policy      = data.aws_iam_policy_document.serve_runtime.json
  tags        = var.tags
}

# ─── Attach `normal` to every listed role ─────────────────────────────

resource "aws_iam_role_policy_attachment" "normal" {
  for_each   = toset(var.normal_role_names)
  role       = each.value
  policy_arn = aws_iam_policy.normal.arn
}

resource "aws_iam_role_policy_attachment" "bedrock_role" {
  for_each = toset(
    var.bedrock_role_memory_arn != "" && length(var.bedrock_role_query_model_ids) > 0
    ? var.bedrock_role_names
    : []
  )
  role       = each.value
  policy_arn = aws_iam_policy.bedrock_role[0].arn
}

resource "aws_iam_role_policy_attachment" "serve_runtime" {
  for_each   = toset(var.serve_runtime_role_names)
  role       = each.value
  policy_arn = aws_iam_policy.serve_runtime.arn
}
