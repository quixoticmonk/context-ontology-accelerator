# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0

variable "name_prefix" {
  description = "Resource name prefix (e.g. `coa-dev`) used in the policy name prefixes."
  type        = string
}

variable "embedding_model_ids" {
  description = "Bedrock embedding model IDs whose `bedrock:InvokeModel` stays open on every role. Defaults match upstream `OPEN_EMBEDDING_MODEL_IDS` (`us.cohere.embed-v4:0`, `amazon.titan-embed-text-v2:0`)."
  type        = list(string)
  default     = ["us.cohere.embed-v4:0", "amazon.titan-embed-text-v2:0"]
}

variable "normal_role_names" {
  description = "Names of every IAM role in the stack that gets the normal deny variant (every COA role except the bedrock role and the serve AgentCore runtime role)."
  type        = list(string)
  default     = []
}

variable "bedrock_role_names" {
  description = "Names of the serve stack's bedrock role(s). Usually a single-element list; empty when the stack does not own one."
  type        = list(string)
  default     = []
}

variable "bedrock_role_query_model_ids" {
  description = "Bedrock query model IDs (BEDROCK_MODEL_ID and the induction/chat model when distinct) the bedrock role is permitted to invoke. Empty disables the bedrock-role variant."
  type        = list(string)
  default     = []
}

variable "bedrock_role_memory_arn" {
  description = "ARN of the serve stack's SessionMemory; the bedrock role gets the six memory actions on this ARN only. Empty disables the bedrock-role variant."
  type        = string
  default     = ""
}

variable "serve_runtime_role_names" {
  description = "Names of the serve AgentCore runtime role(s). Usually a single-element list."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Tags applied to the policies."
  type        = map(string)
  default     = {}
}
