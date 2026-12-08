# deny-bedrock

Explicit deny of every Bedrock and Bedrock AgentCore action on every IAM
role in this stack, except `bedrock:InvokeModel` on the embedding models
(Cohere Embed v4 and Titan Text Embeddings v2). Mirrors upstream's
`DenyBedrock` CDK aspect
(`infra/lib/aspects/deny-bedrock.ts`, COA v0.4.0).

An explicit Deny wins over every Allow, so a grant elsewhere cannot
reopen the rest. This is defense-in-depth on top of the per-role scoped
policies already in each service module.

## How to use

Each service stack that owns Bedrock-callable roles instantiates the
module once and passes the names of its roles:

```hcl
module "deny_bedrock" {
  source = "../../modules/shared/deny-bedrock"

  name_prefix = local.name_prefix

  # Every role in the stack not listed below.
  normal_role_names = [
    module.sources.preprocessing_role_name,
    module.sources.kg_build_task_role_name,
    # ...
  ]

  # The serve stack's bedrock role, if this stack owns one.
  bedrock_role_names           = [module.serve.bedrock_role_name]
  bedrock_role_query_model_ids = [var.bedrock_llm_model_id, var.bedrock_chat_model_id]
  bedrock_role_memory_arn      = module.serve.session_memory_arn

  # The serve AgentCore runtime role.
  serve_runtime_role_names = [module.serve.runtime_role_name]
}
```

If the stack has no bedrock role (most stacks don't), leave
`bedrock_role_*` unset: the module skips the bedrock-role variant
entirely.
