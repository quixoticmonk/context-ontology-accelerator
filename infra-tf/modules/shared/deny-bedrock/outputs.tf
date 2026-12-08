# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

output "normal_policy_arn" {
  description = "ARN of the normal deny-bedrock policy (every role but bedrock-role / serve-runtime)."
  value       = aws_iam_policy.normal.arn
}

output "bedrock_role_policy_arn" {
  description = "ARN of the bedrock-role variant policy, or null if the inputs for it are empty."
  value       = length(aws_iam_policy.bedrock_role) > 0 ? aws_iam_policy.bedrock_role[0].arn : null
}

output "serve_runtime_policy_arn" {
  description = "ARN of the serve runtime variant policy."
  value       = aws_iam_policy.serve_runtime.arn
}
