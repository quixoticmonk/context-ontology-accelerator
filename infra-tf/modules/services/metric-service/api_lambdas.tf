# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Two Lambdas: metric_api (synchronous CRUD + async import trigger) and
# import_worker (SQS-driven async import). Both share the same
# metric-service zip (produced by the module's Makefile) and run in the
# platform VPC.
#
# Every Lambda gets its own execution role — matches CDK's per-function
# role model. The AWSLambdaVPCAccessExecutionRole managed policy grants
# ENI create/describe/delete + CloudWatch Logs; per-Lambda inline
# policies add the specific grants each handler needs.

# ═════════════════════════════════════════════════════════════════════
#  Shared trust + managed VPC-access policy
# ═════════════════════════════════════════════════════════════════════

data "aws_iam_policy" "vpc_access" {
  arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# ═════════════════════════════════════════════════════════════════════
#  1. Metric API Lambda
# ═════════════════════════════════════════════════════════════════════

resource "aws_iam_role" "metric_api" {
  name               = "${local.fn_metric_api}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "metric_api_vpc" {
  role       = aws_iam_role.metric_api.name
  policy_arn = data.aws_iam_policy.vpc_access.arn
}

data "aws_iam_policy_document" "metric_api_policy" {
  # S3 (OSI import/export)
  statement {
    sid       = "OsiObjectRW"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.osi.arn}/*"]
  }

  # Neptune (SPARQL read/write/delete)
  statement {
    sid = "NeptuneData"
    actions = [
      "neptune-db:ReadDataViaQuery",
      "neptune-db:WriteDataViaQuery",
      "neptune-db:DeleteDataViaQuery",
    ]
    resources = [var.neptune_cluster_arn]
  }

  # OpenSearch Serverless
  statement {
    sid       = "AossApiAccess"
    actions   = ["aoss:APIAccessAll"]
    resources = [var.opensearch_collection_arn]
  }

  # Bedrock (embedding generation) — inference profile + underlying
  # foundation models the profile fans out to.
  statement {
    sid       = "BedrockInvoke"
    actions   = ["bedrock:InvokeModel"]
    resources = local.bedrock_invoke_resources
  }

  # EventBridge (lifecycle events)
  statement {
    sid       = "EventBridgePutEvents"
    actions   = ["events:PutEvents"]
    resources = ["arn:${data.aws_partition.current.partition}:events:${var.region}:${data.aws_caller_identity.current.account_id}:event-bus/${var.event_bus_name}"]
  }

  # SMUS catalog: read-only on sources + namespaces tables
  statement {
    sid = "SmusCatalogRead"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
      "dynamodb:Scan",
    ]
    resources = [
      local.sources_table_arn,
      "${local.sources_table_arn}/index/*",
      local.namespaces_table_arn,
      "${local.namespaces_table_arn}/index/*",
    ]
  }

  # v0.4.0: metric-grant check reads Cedar policies from the Roles table
  # (`coa_metrics.metric_grant.evaluate_for_principal`) and principal-to-role
  # mappings from the RRM table (`coa_common.metric_grant_read.principal_keys`).
  # Read-only; both Lambdas need it.
  statement {
    sid = "MetricGrantRead"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
    ]
    resources = [
      var.roles_table_arn,
      "${var.roles_table_arn}/index/*",
      var.resource_role_mappings_table_arn,
      "${var.resource_role_mappings_table_arn}/index/*",
    ]
  }

  # DynamoDB: import-jobs R/W (API enqueues + tracks async imports)
  statement {
    sid = "ImportJobsRW"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "dynamodb:BatchGetItem",
      "dynamodb:BatchWriteItem",
    ]
    resources = [
      aws_dynamodb_table.import_jobs.arn,
      "${aws_dynamodb_table.import_jobs.arn}/index/*",
    ]
  }

  # SQS: send messages to the import queue
  statement {
    sid       = "ImportQueueSend"
    actions   = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
    resources = [aws_sqs_queue.import.arn]
  }

  # SMUS: assume the shared DataZone project access role
  dynamic "statement" {
    for_each = var.smus_project_access_role_arn != null ? [1] : []
    content {
      sid       = "SmusAssumeProjectRole"
      actions   = ["sts:AssumeRole"]
      resources = [var.smus_project_access_role_arn]
    }
  }
}

resource "aws_iam_policy" "metric_api" {
  name   = "${local.fn_metric_api}-policy"
  policy = data.aws_iam_policy_document.metric_api_policy.json
  tags   = local.tags
}

resource "aws_iam_role_policy_attachment" "metric_api" {
  role       = aws_iam_role.metric_api.name
  policy_arn = aws_iam_policy.metric_api.arn
}

resource "aws_lambda_function" "metric_api" {
  function_name    = local.fn_metric_api
  role             = aws_iam_role.metric_api.arn
  runtime          = "python3.12"
  handler          = "coa_metrics.api.metric_api_handler.handler"
  filename         = var.metric_service_zip_path
  source_code_hash = local.lambda_zip_hash
  timeout          = 30
  memory_size      = 512

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [var.lambda_security_group_id]
  }

  environment {
    variables = local.metric_api_env
  }

  tags = local.tags
}

# ═════════════════════════════════════════════════════════════════════
#  2. Import Worker Lambda
# ═════════════════════════════════════════════════════════════════════

resource "aws_iam_role" "import_worker" {
  name               = "${local.fn_import_worker}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "import_worker_vpc" {
  role       = aws_iam_role.import_worker.name
  policy_arn = data.aws_iam_policy.vpc_access.arn
}

data "aws_iam_policy_document" "import_worker_policy" {
  # Neptune (SPARQL read/write/delete + connect)
  statement {
    sid = "NeptuneData"
    actions = [
      "neptune-db:ReadDataViaQuery",
      "neptune-db:WriteDataViaQuery",
      "neptune-db:DeleteDataViaQuery",
      "neptune-db:connect",
    ]
    resources = [var.neptune_cluster_arn]
  }

  # OpenSearch Serverless
  statement {
    sid       = "AossApiAccess"
    actions   = ["aoss:APIAccessAll"]
    resources = [var.opensearch_collection_arn]
  }

  # Bedrock (embedding generation)
  statement {
    sid       = "BedrockInvoke"
    actions   = ["bedrock:InvokeModel"]
    resources = local.bedrock_invoke_resources
  }

  # S3: scoped access to namespace-scoped import sources and checkpoints.
  # The prior grant was bucket-wide read; that was tightened when the
  # DLQ recovery Lambda landed (CDK metric-service-stack.ts). The
  # /imports/* prefix is retained for in-flight legacy jobs whose source
  # keys predate the dedicated imports/jobs sub-prefix.
  statement {
    sid       = "OsiImportSourceRead"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.osi.arn}/*/imports/*"]
  }

  statement {
    sid       = "OsiImportCheckpointWrite"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.osi.arn}/*/imports/checkpoints/*"]
  }

  # SMUS catalog: read-only on sources + namespaces tables
  statement {
    sid = "SmusCatalogRead"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
      "dynamodb:Scan",
    ]
    resources = [
      local.sources_table_arn,
      "${local.sources_table_arn}/index/*",
      local.namespaces_table_arn,
      "${local.namespaces_table_arn}/index/*",
    ]
  }

  # v0.4.0: metric-grant check. Same grant pattern as the metric_api
  # Lambda: `coa_metrics.metric_grant` wraps the import-worker's
  # ingestion path too, so it needs the same Roles + RRM read grants.
  statement {
    sid = "MetricGrantRead"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
    ]
    resources = [
      var.roles_table_arn,
      "${var.roles_table_arn}/index/*",
      var.resource_role_mappings_table_arn,
      "${var.resource_role_mappings_table_arn}/index/*",
    ]
  }

  # DynamoDB: import-jobs R/W (worker updates job status)
  statement {
    sid = "ImportJobsRW"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "dynamodb:BatchGetItem",
      "dynamodb:BatchWriteItem",
    ]
    resources = [
      aws_dynamodb_table.import_jobs.arn,
      "${aws_dynamodb_table.import_jobs.arn}/index/*",
    ]
  }

  # SQS: send messages (re-enqueue) + consume from the import queue.
  # Consume actions match the event source mapping's poller needs.
  statement {
    sid = "ImportQueueConsume"
    actions = [
      "sqs:SendMessage",
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl",
    ]
    resources = [aws_sqs_queue.import.arn]
  }

  # SMUS: assume the shared DataZone project access role
  dynamic "statement" {
    for_each = var.smus_project_access_role_arn != null ? [1] : []
    content {
      sid       = "SmusAssumeProjectRole"
      actions   = ["sts:AssumeRole"]
      resources = [var.smus_project_access_role_arn]
    }
  }
}

resource "aws_iam_policy" "import_worker" {
  name   = "${local.fn_import_worker}-policy"
  policy = data.aws_iam_policy_document.import_worker_policy.json
  tags   = local.tags
}

resource "aws_iam_role_policy_attachment" "import_worker" {
  role       = aws_iam_role.import_worker.name
  policy_arn = aws_iam_policy.import_worker.arn
}

resource "aws_lambda_function" "import_worker" {
  function_name    = local.fn_import_worker
  role             = aws_iam_role.import_worker.arn
  runtime          = "python3.12"
  handler          = "coa_metrics.api.import_worker.handler"
  filename         = var.metric_service_zip_path
  source_code_hash = local.lambda_zip_hash
  timeout          = 900
  memory_size      = 512

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [var.lambda_security_group_id]
  }

  environment {
    variables = local.import_worker_env
  }

  tags = local.tags
}

# Worker triggered by SQS (batch size 1 — each message is one chunk).
resource "aws_lambda_event_source_mapping" "import_worker" {
  event_source_arn = aws_sqs_queue.import.arn
  function_name    = aws_lambda_function.import_worker.arn
  batch_size       = 1
}

# ═════════════════════════════════════════════════════════════════════
#  3. Import DLQ Recovery Lambda
# ═════════════════════════════════════════════════════════════════════
#
# Triggered off the metric-import DLQ (batch size 1). Reads the failed
# job's state from the ImportJobs table, decides whether to redrive
# (re-enqueue on the import queue after a delay) or leave it terminal,
# and updates the job accordingly.
#
# DELIBERATELY OUT OF VPC — matches CDK ImportDlqRecoveryFn. This Lambda
# only calls SQS + DynamoDB, and it must NOT share the import worker's
# ENI cold-start failure mode (that failure is exactly the class of
# events the DLQ collects). Placing recovery in the same VPC as the
# worker would tie the recovery path's availability to the worker's,
# which defeats the recovery path.

resource "aws_iam_role" "import_dlq_recovery" {
  name               = "${local.fn_import_dlq_recovery}-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
  tags               = local.tags
}

# Basic execution role only — no AWSLambdaVPCAccessExecutionRole, since
# this Lambda has no vpc_config. Logs still go to CloudWatch via the
# AWSLambdaBasicExecutionRole managed policy.
data "aws_iam_policy" "lambda_basic" {
  arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "import_dlq_recovery_basic" {
  role       = aws_iam_role.import_dlq_recovery.name
  policy_arn = data.aws_iam_policy.lambda_basic.arn
}

data "aws_iam_policy_document" "import_dlq_recovery_policy" {
  # Read the failed job's row and update its status (no GSI reads).
  statement {
    sid       = "ImportJobsUpdate"
    actions   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.import_jobs.arn]
  }

  # Redrive: put the message back on the primary import queue with a
  # delay (IMPORT_REDRIVE_DELAY_SECONDS).
  statement {
    sid       = "ImportQueueRedrive"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.import.arn]
  }

  # Consume actions on the DLQ event source (poller-side).
  statement {
    sid = "ImportDlqConsume"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl",
    ]
    resources = [aws_sqs_queue.import_dlq.arn]
  }
}

resource "aws_iam_policy" "import_dlq_recovery" {
  name   = "${local.fn_import_dlq_recovery}-policy"
  policy = data.aws_iam_policy_document.import_dlq_recovery_policy.json
  tags   = local.tags
}

resource "aws_iam_role_policy_attachment" "import_dlq_recovery" {
  role       = aws_iam_role.import_dlq_recovery.name
  policy_arn = aws_iam_policy.import_dlq_recovery.arn
}

resource "aws_lambda_function" "import_dlq_recovery" {
  function_name    = local.fn_import_dlq_recovery
  role             = aws_iam_role.import_dlq_recovery.arn
  runtime          = "python3.12"
  handler          = "coa_metrics.api.import_dlq_handler.handler"
  filename         = var.metric_service_zip_path
  source_code_hash = local.lambda_zip_hash
  timeout          = 30
  memory_size      = 256

  # No vpc_config — see the section header above for why.

  environment {
    variables = {
      IMPORT_QUEUE_URL             = aws_sqs_queue.import.url
      IMPORT_JOBS_TABLE            = aws_dynamodb_table.import_jobs.name
      IMPORT_REDRIVE_DELAY_SECONDS = "60"
    }
  }

  tags = local.tags
}

resource "aws_lambda_event_source_mapping" "import_dlq_recovery" {
  event_source_arn = aws_sqs_queue.import_dlq.arn
  function_name    = aws_lambda_function.import_dlq_recovery.arn
  batch_size       = 1
}

# ═════════════════════════════════════════════════════════════════════
#  Import drain guard (v0.4.0)
# ═════════════════════════════════════════════════════════════════════
# One-shot Terraform precondition for the OSI import owner-format upgrade.
# Upstream runs this check as a CloudFormation custom resource
# (`infra/lib/utils/metric-grant-upgrade.ts` -> `infra/lib/lambdas/import-drain/`);
# this fork runs it via `aws_lambda_invocation`, with the metric-api and
# import-worker depending on it so `terraform apply` fails before switching
# the admission writer when any `IMPORT#` row on `import_jobs` is still
# `IN_PROGRESS`. The handler is intentionally tiny; a successful scan with
# Count=0 is a no-op.

resource "aws_iam_role" "import_drain" {
  name               = "${var.name_prefix}-metric-import-drain-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "import_drain_basic" {
  role       = aws_iam_role.import_drain.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "import_drain_policy" {
  statement {
    actions   = ["dynamodb:Scan"]
    resources = [aws_dynamodb_table.import_jobs.arn]
  }
}

resource "aws_iam_policy" "import_drain" {
  name   = "${var.name_prefix}-metric-import-drain-policy"
  policy = data.aws_iam_policy_document.import_drain_policy.json
  tags   = local.tags
}

resource "aws_iam_role_policy_attachment" "import_drain" {
  role       = aws_iam_role.import_drain.name
  policy_arn = aws_iam_policy.import_drain.arn
}

resource "aws_lambda_function" "import_drain" {
  function_name    = "${var.name_prefix}-metric-import-drain"
  role             = aws_iam_role.import_drain.arn
  runtime          = "python3.12"
  handler          = "index.handler"
  filename         = var.import_drain_zip_path
  source_code_hash = filebase64sha256(var.import_drain_zip_path)
  timeout          = 900
  memory_size      = 256

  tags = local.tags
}

# aws_lambda_invocation runs the function at every `terraform apply`. The
# handler's scan is read-only and idempotent: Count=0 is "nothing to drain"
# and the invocation succeeds; Count>0 raises and the apply fails.
resource "aws_lambda_invocation" "import_drain" {
  function_name = aws_lambda_function.import_drain.function_name
  input         = jsonencode({ Table = aws_dynamodb_table.import_jobs.name })

  triggers = {
    # Re-run on handler updates so a drain-check bug can be fixed and
    # re-applied without an in-flight job becoming invisible.
    handler = aws_lambda_function.import_drain.source_code_hash
  }
}

# Both the metric-api (which admits new imports) and the import-worker (which
# runs them) depend on the drain so neither can rotate past an in-flight job.
# Attach the dependency via a terraform_data resource rather than a hidden
# module ordering, so `terraform graph` names the gate explicitly.
resource "terraform_data" "metric_grant_upgrade_drain" {
  triggers_replace = [aws_lambda_invocation.import_drain.result]
}
