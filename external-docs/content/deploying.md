# Deploying Context Ontology Accelerator

This guide walks you through deploying Context Ontology Accelerator into your AWS account.

The infrastructure is defined in [Terraform](https://developer.hashicorp.com/terraform)
under `infra-tf/`, split into 10 sequential stacks under `infra-tf/stacks/`
with local state per stack. Cross-stack values flow through SSM Parameter
Store under `/coa/*`. The `Makefile` in `infra-tf/` sequences the apply
end-to-end.

## Prerequisites

| Requirement | Version | Purpose |
|-------------|---------|---------|
| AWS Account | — | Target deployment account |
| AWS CLI v2 | 2.x | Credential management |
| Terraform | 1.14+ | Infrastructure provisioning (`40-sources` uses lifecycle action blocks — 1.14 required) |
| Node.js | 22.23.4+ | Web-app build |
| Python | 3.12 | Backend services |
| pnpm | 10+ | TypeScript package management (workspace-aware; npm/yarn will not work) |
| uv | 0.13.4+ | Python package management (`pyproject.toml` sets `required-version`: older uv embeds roots that trust the compromised emSign intermediates) |
| Java | 17–24 (21 recommended) | Smithy code generation, Databricks connector build |
| Maven | 3.6.3+ (`.mise.toml` pins 3.9.16) | Databricks connector build only (`mvn package` in `connectors/databricks/`, the JAR that `infra-tf/modules/connectors/databricks/` takes as `jar_path`) |
| Docker | — | Container image builds |
| jq | — | Deploy helper scripts |

Maven is only needed to build a connector. JDK 25+ is not supported yet: the
Athena Federation SDK the connector bundles fails on it. Maven runs on
`JAVA_HOME`, which can differ from the `java` on your `PATH`, and
`brew install maven` runs it on the newest OpenJDK: check `mvn -v`, and if it
shows Java 25+, point `JAVA_HOME` at JDK 21. `mise install` provides a supported
JDK and Maven from `.mise.toml`; if another `mvn` comes first on your `PATH`, run
the build through mise (`mise exec -- mvn package`).

## AWS Account Setup

Context Ontology Accelerator deploys into a single AWS account and region. Ensure the deploying principal has `AdministratorAccess` or equivalent permissions for the initial deployment.

### Service Quotas

Four account service quotas can block a deploy. On a fresh or sandbox
account it is worth confirming them up front:

| Quota | Code | Requirement | If too low |
|-------|------|-------------|------------|
| **VPC** (VPCs per Region) | `L-F678F1CE` | Room for one more VPC in the target region (skip when using `vpc_id` to import an existing VPC) | Delete an unused VPC or request an increase — or set `vpc_id` in `shared.tfvars` |
| **Internet gateways** (per Region) | `L-A4707A72` | Room for one more, for the new VPC's public subnets. Detached gateways count too. Only needed when the deploy creates a VPC | Delete an unused Internet gateway or request an increase |
| **Elastic IPs** (EC2-VPC Elastic IPs) | `L-0263D0A3` | Room for one more, for the new VPC's NAT gateway. Shared with every other Elastic IP in the region, so it can run out before VPCs do. Only needed when the deploy creates a VPC | Release an unused Elastic IP or request an increase |
| **Lambda** (Concurrent executions) | `L-B99A9384` | Enough unreserved headroom to reserve the deployment's Lambda concurrency (default 5 × 2 functions = 10) above Lambda's account-wide minimum of 10 | Request an increase, **or** deploy with `lambda_reserved_concurrency = 0` (see [Lambda reserved concurrency](#lambda-reserved-concurrency)) |

Check them with:

```bash
aws ec2 describe-vpcs --query 'length(Vpcs)' --output text
aws ec2 describe-internet-gateways --query 'length(InternetGateways)' --output text
aws ec2 describe-addresses --query 'length(Addresses)' --output text
aws lambda get-account-settings \
  --query 'AccountLimit.[ConcurrentExecutions,UnreservedConcurrentExecutions]'
```

New accounts sometimes have the Lambda concurrent-executions quota at the
reduced default of `10`, on which reserving *any* concurrency is rejected.
Raising it (`L-B99A9384`) opens an AWS Support case rather than being granted
immediately, so if you are on a reduced-quota account and want to deploy now,
disable the reservations by setting `lambda_reserved_concurrency = 0` in
`infra-tf/shared.tfvars`.

Several other quotas — OpenSearch Serverless OCUs, Bedrock per-model
invocation limits, Fargate vCPU, ENIs, S3 buckets — can still block a
deploy on a new or sandbox account. See
[Appendix A: Quotas to check](#a3-quotas-to-check-before-deploying) for the
fuller list and why each one matters here.

### Region Selection

Context Ontology Accelerator defaults to `us-east-1`. To deploy to a
different region, set `region` (and `azs`) in `infra-tf/shared.tfvars`:

```hcl
region = "us-west-2"
azs    = ["us-west-2a", "us-west-2b"]
```

Also export `AWS_DEFAULT_REGION` so the AWS CLI and any helper scripts
target the same region as the Terraform stacks:

```bash
export AWS_DEFAULT_REGION=us-west-2
```

### Region Prerequisites

Context Ontology Accelerator **cannot be deployed to every AWS region**. It depends on several
services that are not available everywhere, so the deployable set is the intersection of the regions
where all of them exist.

Regional availability changes continuously as AWS launches services in new regions, so this guide
does not list specific regions — **check each dependency below in your target region before you
deploy**. The fastest way to check all of them at once is the
[AWS Regional Services List](https://aws.amazon.com/about-aws/global-infrastructure/regional-product-services/),
filtered to your region.

#### Services to verify

Every service in this table must be available in your target region. The first two are the narrowest
constraints in practice — if either is missing, the region is not usable.

| Service | Used for | Check |
|---------|----------|-------|
| **Amazon Bedrock AgentCore Runtime** | Hosts the Serve (query) and MCP server runtimes | [Supported regions](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/agentcore-regions.html) — note this page lists availability per AgentCore *feature*; you need **AgentCore Runtime microVMs**, the default compute type. COA does not use **AgentCore Runtime Instances** (EC2 capacity providers), so a region without Instances is still usable |
| **Amazon DataZone** / SageMaker Unified Studio | Namespace domain, data-asset catalog | [Endpoints and quotas](https://docs.aws.amazon.com/general/latest/gr/datazone.html) |
| **Amazon Neptune** | Knowledge-graph store | [Endpoints and quotas](https://docs.aws.amazon.com/general/latest/gr/neptune.html) |
| **Amazon OpenSearch Serverless** | Vector search for retrieval | [Endpoints and quotas](https://docs.aws.amazon.com/general/latest/gr/opensearch-service.html) — Serverless is available in fewer regions than managed OpenSearch |
| **Amazon Bedrock** + Guardrails | All LLM and embedding calls; content filtering | [Endpoints and quotas](https://docs.aws.amazon.com/general/latest/gr/bedrock.html) — also check the models themselves (see below) |
| **Amazon Athena** (incl. federated query) | SQL over mapped data sources | [Endpoints and quotas](https://docs.aws.amazon.com/general/latest/gr/athena.html) |

The remaining services the solution uses — Lambda, API Gateway, ECS on Fargate, S3, DynamoDB,
Cognito, CloudFront, WAF, Glue, Step Functions, SSM, CloudWatch — are available in effectively all
commercial regions and are not usually the limiting factor. That list is not exhaustive; for the
complete inventory, including the services that are only called at run time rather than provisioned
by the deploy, see [Appendix A: AWS Service Inventory](#appendix-a-aws-service-inventory-quotas-and-considerations).

!!! warning "GovCloud and China regions are not supported"
    These partitions lack several required dependencies, and the modules assume the `aws` partition in
    ARN construction. Deploying there would need code changes beyond region configuration.

#### Bedrock model availability

Availability of the *service* is not enough — the specific **foundation models must also be
enabled in your region**, and the solution's default model IDs are **US cross-region inference
profiles** (`us.anthropic.…`, `us.cohere.embed-v4:0`) that cannot be invoked from a non-US source
region.

If you deploy outside the US, look each model up in
[Regional availability by models](https://docs.aws.amazon.com/bedrock/latest/userguide/models-region-compatibility.html)
(it shows In-Region / Geo / Global support per region), then replace the default IDs with a profile
that is invocable from your region — a geographic profile (`eu.`, `jp.`, `au.`), a `global.` profile,
or the bare in-region model ID. The models to check:

| Model | Used for |
|-------|----------|
| Claude Sonnet 4.6 | Induction |
| Claude Haiku 4.5 | Grounding rerank, enrichment, document ingestion |
| Claude Sonnet 5 | Serve query resolution (NL-to-SPARQL, synthesis) |
| Cohere Embed v4 | All embeddings |

Not every model offers every profile type in every region — Cohere Embed v4, for example, publishes
only `us.` and `eu.` geographic profiles. Also
[request model access](https://docs.aws.amazon.com/bedrock/latest/userguide/model-access.html) for
each model in the deploy region, and note that `global.` profiles require
[additional IAM/SCP permissions](https://docs.aws.amazon.com/bedrock/latest/userguide/global-cross-region-inference.html)
beyond what the modules grant by default.

##### Where the model IDs live

Every model ID is a Terraform variable in `infra-tf/variables.tf`, exposed
under `infra-tf/shared.tfvars`. No source edits are required to deploy
outside the US. Set the variables you need before deploying; each falls
back to the built-in default when omitted, so a deployment that configures
none of them behaves exactly as it does today.

| Variable | Sets the model for | Default |
|----------|--------------------|---------|
| `bedrock_llm_model_id` | Serve query LLM (NL-to-SPARQL, synthesis) | `us.anthropic.claude-sonnet-5` |
| `bedrock_embed_model_id` | **All** embeddings — induction, doc-KG-build, metric matching, serve retrieval | `us.cohere.embed-v4:0` |
| `bedrock_embed_dimensions` | Vector dimension for the embedding model above | `1024` |
| `bedrock_induction_llm_model_id` | Ontology induction, description generation | `us.anthropic.claude-sonnet-5` |
| `bedrock_grounding_llm_model_id` | Ontology-engine grounding reranker (`GROUNDING_LLM_MODEL_ID`) | *follows `bedrock_chat_model_id`* |
| `bedrock_chat_model_id` | Source enrichment, constraint inference, document-ingestion extraction | `us.anthropic.claude-haiku-4-5-20251001-v1:0` |

Both **geographic inference profiles** (`us.`, `eu.`, `apac.`, `jp.`, `global.`) and **bare in-region model
IDs** (e.g. `cohere.embed-v4:0`) are accepted — bare IDs matter because some models publish geo
profiles for only a subset of regions. The same resolved values also drive the Bedrock IAM grants and
the CloudWatch dashboards' `ModelId` dimensions, so permissions and cost widgets follow your
configuration automatically.

Grounding rerank is a cheap, high-volume call, so `bedrock_grounding_llm_model_id` defaults to
whatever `bedrock_chat_model_id` resolves to (a Haiku-class model) rather than the heavier
induction model. Set it to a region-valid profile id (e.g. a `jp.`/`global.` Haiku) when
deploying outside the US so the rerank call does not reject the default `us.` profile.
It feeds the ontology-engine `GROUNDING_LLM_MODEL_ID` environment variable; the
grounding region follows `LLM_REGION` (the deploy region). Like the other model keys it is
geography-validated when the ontology ECS task starts.

GraphRAG lexical retrieval calls the model through llama-index's `BedrockConverse`, which accepts only
the models in its own table (in the 0.15.x releases serve installs: the Claude 4.5, 4.6, 4.7, 4.8, 5 and
5.5 models, among others). If `bedrock_llm_model_id` names another model, the Tier 3 lexical retrieval
strategies fail when they start, while the rest of serve keeps working.
Example `infra-tf/shared.tfvars` for an `ap-northeast-1` deployment (a bare
in-region ID for the embedding model because Cohere Embed v4 publishes no
`jp.` profile):

```hcl
initial_admin_email             = "admin@example.com"
bedrock_llm_model_id            = "global.anthropic.claude-sonnet-5"
bedrock_embed_model_id          = "cohere.embed-v4:0"
bedrock_embed_dimensions        = 1024
bedrock_induction_llm_model_id  = "global.anthropic.claude-sonnet-5"
bedrock_chat_model_id           = "jp.anthropic.claude-haiku-4-5-20251001-v1:0"
```

Not every model publishes a profile for every geography, so check what your region offers before
setting these: `aws bedrock list-inference-profiles` and `aws bedrock list-foundation-models`.

!!! warning "`us.` profiles cannot be invoked outside the US"
    Bedrock rejects a cross-geography inference profile with
    `ValidationException: The provided model identifier is invalid.` The
    defaults in the table above are all `us.` profiles, so **a non-US
    deployment must set every model key** — a deploy that configures none
    of them only "behaves as it does today" inside the US.

    Nothing in the Terraform apply flow validates model IDs against the
    deploy region: an apply with unusable IDs still reaches
    `apply-complete` and every Bedrock call fails at the first invocation.
    Verify each model in your target region **before** deploying, using
    the AWS CLI checks documented in "Bedrock model availability" above
    (`aws bedrock list-inference-profiles` and
    `aws bedrock list-foundation-models`). A geographic-prefix check on
    resolved model IDs at plan time is on the roadmap; for now it is a
    manual step. Neither the CLI list nor a plan judges whether your
    account has been *granted access* to a model — check that in the
    Bedrock console.

!!! warning "Changing the embedding model is a data migration"
    All embeddings must use the same model — existing indexes were written with the previous one and
    must be re-ingested, or retrieval degrades silently. `bedrock_embed_dimensions` is baked into the
    OpenSearch index at creation and cannot be changed afterwards. Set both at **initial** deploy.

!!! warning "Only `us-east-1` has been tested"
    `us-east-1` is the default and the only region this solution has been deployed and validated in.
    Other regions that pass the checks above are expected to work, but are unverified — budget time
    for troubleshooting on a first deploy elsewhere.

#### Cross-region and AZ constraints

These apply **no matter which region you deploy to**:

- **`us-east-1` is always involved.** CloudFront-scope WAF WebACLs and CloudFront ACM certificates
  exist only in `us-east-1`, so the edge-WAF resources always use the `aws.us_east_1` provider alias
  in `infra-tf/providers.tf` and `ui_certificate_arn` must be a `us-east-1` certificate. Amazon ECR
  Public is likewise `us-east-1`-only (build-time).
- **Availability Zones can be restricted within a region.** A service being present in a region does
  not mean it is present in every AZ of that region. In `us-east-1`, AgentCore Runtime supports only
  3 of 6 AZs and the OpenSearch Serverless VPC endpoint is offered in a different subset, so
  `infra-tf/stacks/00-network/locals.tf` resolves the intersection at plan time and pins
  the VPC to it. If your region turns out to have similar AZ restrictions, extend
  `agentcore_supported_zone_ids` in that file — otherwise the AgentCore Runtime or the AOSS endpoint
  can fail to create on an unsupported zone.
- **One region per `resource_prefix`.** See the multi-region warning under Configuration below.

## Installation

```bash
git clone <repo-url> && cd ontology-accelerator

# Install pinned tool versions (Python 3.12, Java 17, Maven, Node 22, pnpm 10.27.0)
curl https://mise.run | sh
mise install

# make setup installs the pinned pnpm if it is missing, then runs smithy-generate.sh + setup-dev.sh
# (uv sync --all-packages, pnpm install --frozen-lockfile, pre-commit hooks)
make setup
```

`make setup` regenerates Smithy artifacts (`smithy-generated/`) and syncs
Python + Node dependencies. Re-run it after pulling changes that touch
`.smithy` files or `pyproject.toml` / `package.json`.

### Terraform plugin cache (recommended)

Each stack has its own `.terraform/` directory. Without a shared cache,
`terraform init` re-downloads the aws/awscc/time/external providers into
every stack — ~1 GB of duplicated binaries and slow first-inits. Point
Terraform at a shared cache once:

```bash
mkdir -p ~/.terraform.d/plugin-cache

cat >> ~/.terraformrc <<'EOF'
plugin_cache_dir   = "$HOME/.terraform.d/plugin-cache"
disable_checkpoint = true
EOF
```

Or, per-session:

```bash
export TF_PLUGIN_CACHE_DIR="$HOME/.terraform.d/plugin-cache"
```

`make init-all` will now populate the cache on the first stack and hard-link
subsequent stacks' providers from it.

## Deploy

The Terraform Makefile (`infra-tf/Makefile`) sequences the full deploy
end-to-end:

```bash
cd infra-tf

# One-time: copy the example tfvars and edit
cp shared.tfvars.example shared.tfvars
$EDITOR shared.tfvars       # at minimum, set initial_admin_email

# Initialize every stack
make init-all

# Deploy everything: foundation → ECR → build → services → observability
make up-all
```

`make up-all` sequences (see `infra-tf/DEPLOY.md` §3d for the full flow):

```
apply-00-network
  → apply-10-foundation
  → build-lambdas                    # 20-namespace needs control-plane.zip
  → apply-20-namespace
  → apply-25-ecr
  → build-images                     # ECR repos now exist for pushes
  → apply-30-services                # metric-service, vkg, ontology
  → apply-40-sources                 # sources ingestion, discovery, KG build
  → apply-50-agentcore               # serve + mcp AgentCore Runtimes
  → apply-55-data-layer              # data-layer Lambda (needs serve ARN)
  → build-web                        # Vite build → packages/web-app/dist
  → apply-60-api-edge                # API Gateway + CloudFront + uploads dist/ to S3
  → apply-70-observability           # CloudWatch alarms
```

Each `apply-*` target is safe to run individually, in order.

### Stacks Deployed

The 10 stacks under `infra-tf/stacks/`:

| Stack | Purpose |
|-------|---------|
| `00-network` | VPC, subnets, security groups, Cloud Map namespace, VPC endpoints |
| `10-foundation` | S3, DynamoDB, OpenSearch Serverless, Neptune, Cognito, Guardrails, WAF, [ENI pre-warm](#eni-pre-warm) |
| `20-namespace` | DataZone + namespace-deletion pipeline |
| `25-ecr` | ECR repositories for all container images |
| `30-services` | Metric service, VKG, ontology engine |
| `40-sources` | Data source ingestion (Glue, JDBC, documents) |
| `50-agentcore` | Serve + MCP AgentCore Runtimes |
| `55-data-layer` | Data Layer Lambda + IAM |
| `60-api-edge` | API Gateway, CloudFront, WAF WebACL, web-app upload |
| `70-observability` | CloudWatch alarms |

Total fresh deploy: **~1.5 hours** for full provisioning of all 10 stacks,
once dependencies are installed and Smithy artifacts are generated.
Neptune and OpenSearch Serverless provisioning, AgentCore Runtime setup,
and cross-stack SSM dependency waits account for most of that time —
individual stacks vary widely and several sub-resources run in parallel,
so a per-stack breakdown understates the real end-to-end wall-clock time.

#### ENI pre-warm

Inside `10-foundation`, a dedicated `eni-warm` module creates four
never-invoked Lambda functions, one per (subnet, security-group-set)
combination the platform uses (`lambda`, `lambdaocsp`, `ecs`, `authorizer`).
A Lambda function in a VPC reaches it through a
[Hyperplane ENI](https://docs.aws.amazon.com/lambda/latest/dg/configuration-vpc.html#configuration-vpc-enis),
which Lambda shares between all functions with the same subnets and
security groups. The first function to use a new combination waits
about four minutes for that interface to be created; later ones take
seconds. The warm-up runs in parallel with the storage sub-module
(Neptune provisioning) during `apply-10-foundation`, so by the time
service stacks (`20-namespace` onward) create their first VPC Lambda,
the Hyperplane ENI already exists and the function creates in ~10
seconds instead of ~228. The pre-warm Lambdas themselves raise
`RuntimeError` if invoked by mistake — they are only alive to hold
the ENI. Service stacks data-source `/{prefix}/network/eni-warm-ready-marker`
(an SSM parameter the foundation stack publishes) so Terraform refuses
to plan them until the warmer has applied, enforcing the ordering
without an explicit `depends_on` across stacks.

!!! warning "First-time setup adds significant time"
    The ~1.5 hour figure above is Terraform provisioning time only. On a fresh machine or first-time deploy, budget additional time on top of that for: installing `mise`-managed toolchains, `uv sync`/`pnpm install`, Smithy/Gradle codegen (`make generate` — first run downloads Gradle wrappers, openapi-generator, and builds TypeScript clients from scratch), and Docker image builds. Subsequent deploys after initial setup are faster since dependencies and generated artifacts are cached, though provisioning time for a fresh set of resources remains similar.

### Configuration

`infra-tf/shared.tfvars` (gitignored — copied from `shared.tfvars.example`)
carries every configurable value. Common overrides:

```hcl
# Custom resource prefix (default: coa)
resource_prefix = "myproject"

# Import an existing VPC instead of creating one (BYOVPC).
# Set the Name tag of the VPC — the network module resolves it via
# tag:Name = vpc_name, then reads private subnets whose tag:Name
# matches private_subnet_name_pattern (default: *private*).
vpc_name = "my-shared-vpc"

# Custom domain for the web app and API — all-or-nothing group
ui_domain_name      = "ontology.example.com"
ui_certificate_arn  = "arn:aws:acm:us-east-1:123456789012:certificate/ui-cert-id"
api_domain_name     = "api.ontology.example.com"
api_certificate_arn = "arn:aws:acm:<region>:123456789012:certificate/api-cert-id"
hosted_zone_id      = "Z0123456789ABCDEFGHIJ"
```

!!! note "Custom domain certificate regions"
    `ui_certificate_arn` must be an ACM certificate in `us-east-1` (CloudFront requirement) regardless of your deploy region. `api_certificate_arn` must be in the same region you're deploying to (API Gateway requirement). The variables are validated at plan time and Terraform fails with a clear error if either is in the wrong region.

!!! note "VPC CIDR is not a stack-level setting yet"
    A created VPC uses `10.0.0.0/16`. The network module has a `vpc_cidr`
    variable (`infra-tf/modules/foundation/network/variables.tf`), but the
    `infra-tf/stacks/00-network` stack does not pass it through, so there is no
    `shared.tfvars` entry for it (upstream's CDK deployment exposes it as
    `vpc_cidr` context). Changing the CIDR of an existing deployment's VPC would
    **replace the VPC** and everything in it — Neptune, the OpenSearch
    endpoints, Lambdas and the AgentCore runtime — a full rebuild with data loss,
    so only ever set a different CIDR on a new deployment.

!!! warning "Multi-region deployments"
    S3 buckets and IAM roles are globally scoped, not region-isolated. Deploying the same `resource_prefix` + `env` to a second region **will collide** with an existing deployment. Use a distinct `resource_prefix` per region (e.g., `coa-w2` for `us-west-2`) — do not rely on region alone to disambiguate.

#### OoPS! ontology pitfall scan (opt-in, Tier-3 validation)

The ontology-engine's Tier-3 validation can run the OoPS!
([Ontology Pitfall Scanner](https://oops.linkeddata.es/)). To do so it
POSTs the whole serialised ontology to a configured endpoint — class
and property names, labels, comments, and sampled literal values. It
is therefore **off by default** — with no endpoint configured,
validation makes no outbound request and reports one `info` finding,
`OOPS_NOT_CONFIGURED`, while the rest of Tier 3 runs as usual.

To enable it, set `oops_endpoint` in `shared.tfvars`; the ontology
module writes it to the `OOPS_ENDPOINT` environment variable on the
ontology-engine container. The variable has a `validation` block that
requires an `https://` URL — `terraform plan` fails otherwise.

```hcl
# infra-tf/shared.tfvars — opt in
oops_endpoint = "https://oops.example.internal/rest"
```

!!! warning "Point this at a self-hosted OoPS! instance"
    The scanner receives the full serialised ontology (schema plus
    sampled literals), so unless you are content for your schema to
    leave your network, point it at a self-hosted OoPS! deployment.
    Releases before this one defaulted to the public OoPS! service;
    deployments that relied on that must now set the endpoint
    explicitly or opt back in to the public service with eyes open.

#### Tier-1 metric execution timeout

Tier 1 executes the curated SQL attached to a matched metric. Each statement has an
explicit **35-second** timeout by default, rather than inheriting a database
client's shorter method default. Increase it when valid metric queries over a
large warehouse consistently time out.

The serve container's `TIER1_METRIC_TIMEOUT_S` env var is set in
`infra-tf/modules/services/serve/locals.tf` (see the `RESOLVE_TIMEOUT_S` neighbour
for the same pattern). The Terraform equivalent of the CDK context knob is to
override it directly:

```hcl
# infra-tf/shared.tfvars — raise the Tier-1 metric budget to 75 seconds
tier1_metric_timeout_s = "75"
```

…and thread it through the serve module as an optional input if you need it
per-deployment. The value must be an integer from **1 through 300 seconds**;
values outside that range fall back to the default rather than erroring, and any
increase materially above ~60 s is worth reviewing against Neptune / warehouse
read budgets that the resolver runs against downstream.

#### Database scan enrichment timeout

A database source scan runs an enrichment step (an ECS Fargate task that calls Bedrock once per discovered table). It is bounded by a deadline; when the deadline is hit the scan fails cleanly to `SCAN_FAILED` so the source can be deleted or re-scanned, rather than being stranded mid-scan. The default deadline is **120 minutes**, sized to comfortably cover a large source (roughly 2,000 tables at ~30–35 s per table with ten tables enriched in parallel).

Raise it only if you are onboarding a source large enough to exceed that — a scan that fails on the deadline reports `SCAN_FAILED`, and this is the knob to give it more time. In `infra-tf/shared.tfvars`:

```hcl
db_scan_enrichment_timeout_minutes = 180
```

The value is minutes and must be a positive number; Terraform fails plan otherwise. The Step Functions state-machine ceiling is derived automatically as this value plus two minutes, so the per-task deadline always trips first and routes the source to `SCAN_FAILED`.

#### Lambda reserved concurrency

Two Lambdas — the VKG reloader and the document preprocessor — reserve concurrent executions (default **5** each) to bound their blast radius. On an account whose **Lambda concurrent-executions quota** (`L-B99A9384`) is at the reduced default of **10** — which AWS applies to some new accounts — reserving *any* concurrency is rejected, because it would drop unreserved capacity below Lambda's account-wide minimum of 10. The deploy runs and then fails on `30-services` (and `40-sources` after it) with:

```
Specified ReservedConcurrentExecutions for function decreases account's
UnreservedConcurrentExecution below its minimum value of [10].
```

Raising the quota via `request-service-quota-increase` on `L-B99A9384` opens an AWS Support case rather than being granted immediately, so the fast unblock is to deploy without the reservations. In `infra-tf/shared.tfvars`:

```hcl
lambda_reserved_concurrency = 0
```

The value must be a non-negative integer. `0` omits the reservation entirely — the functions then draw from the shared unreserved pool with no dedicated guarantee or cap, which is fine for a single-tenant evaluation.

#### IPv4 preference in the service images

The Python images that run in the VPC (Serve, MCP, ontology engine, database scan enrichment and
document KG build) prefer IPv4 when an endpoint resolves to both IPv4 and IPv6 addresses. It is **on by
default** because it changes nothing where IPv4 works, and it fixes dual-stack subnets without IPv6 egress
to AWS, where each IPv6 connect stalls for minutes and signed OpenSearch Serverless requests expire with
`403 Forbidden`. Turn it off only if your subnets route IPv6 to AWS and you want IPv6 tried first.

```bash
# Keep glibc's IPv6-first address order (default: prefer IPv4)
make up-all PREFER_IPV4=false
```

The value must be `true` or `false`; the image build stops otherwise. It is a Docker build argument
(`--build-arg PREFER_IPV4`), set by the `image/Makefile` of each of those five images, so changing it
builds new images. ECR tags are immutable and follow the commit, so commit before you rebuild, or the push
of the unchanged tag is refused. The VKG and document preprocessing images do not use it.

#### VKG task sizing

Each namespace's Virtual Knowledge Graph runs as a Fargate task hosting Ontop.
The task's CPU, memory, and JVM heap are configurable on the `services/vkg`
module, and **the same values are propagated to the per-namespace reload
Lambda** so a task created at deploy time and one re-created by a later reload
are provisioned identically (a mismatch here is what caused permanently-
`UNHEALTHY` VKGs — a reloaded task ran under-provisioned and the OWL2QL
translation pass never finished).

| Terraform variable | Default | Controls |
|--------------------|---------|----------|
| `cpu` | `1024` (1 vCPU) | Fargate task CPU units. |
| `memoryLimitMiB` (module var `memory_limit_mib`) | `2048` (2 GB) | Fargate task memory. |
| `ontop_java_args` | derived from `memory_limit_mib` (see below) | JVM args passed to the Ontop launcher via `ONTOP_JAVA_ARGS`. A blank value counts as unset. The module appends `-Dserver.address=127.0.0.1` after this value, so Ontop listens on loopback only; translate-server, in the same task, is its only caller. |

**When to override the defaults:** raise CPU/memory (and heap in step) when a
namespace's VKG reports `DEGRADED` health, when large-ontology reformulation
times out, or for ontologies with many classes/properties where OWL2QL rewriting
is expensive. As a rule of thumb for sizing by ontology complexity (measured by
the class + property count of the induced ontology, which is what drives OWL2QL
rewriting cost):

| Ontology size | Classes + properties | Suggested `cpu` / `memory_limit_mib` |
|---------------|----------------------|--------------------------------------|
| Small         | up to ~200           | `1024` / `2048` (the default)        |
| Medium        | ~200–1000            | `2048` / `4096`                      |
| Large         | ~1000–5000           | `4096` / `8192`                      |
| Very large    | more than ~5000      | `8192` / `16384` (and profile)       |

The `1024` / `2048` default is sized for small-to-medium ontologies (up to
~1000 classes + properties). Treat these as starting points — if a namespace
still reports `DEGRADED` after a reload, step up to the next row. When
`ontop_java_args` is left unset the heap is derived automatically from
`memory_limit_mib` (max heap ~= 75%, initial ~= 25%, with floors of 512 MiB /
256 MiB), so bumping memory alone scales the heap in step.

**Heap sizing guidance:** set the Ontop max heap (`-Xmx`) to roughly **60–75%
of the task memory**, leaving headroom for the JVM's own overhead and the OS.
For example, a `memory_limit_mib = 4096` task pairs with
`ontop_java_args = "-Xmx3072m -Xms1024m"`. The heap **must** be passed via
`ONTOP_JAVA_ARGS` — the Ontop launcher does not read `JAVA_OPTS`, so a heap
set there is silently ignored and the container falls back to its small
built-in default.

Overrides live where the `services/vkg` module is instantiated (stack
`30-services/main.tf`). Passing an override end-to-end from `shared.tfvars` is
a two-step surfacing today — add a variable to stack `30-services` and pipe it
through the module block:

```hcl
# infra-tf/stacks/30-services/variables.tf
variable "vkg_cpu"             { type = number, default = 1024 }
variable "vkg_memory_limit_mib" { type = number, default = 2048 }
variable "vkg_ontop_java_args"  { type = string, default = null }

# infra-tf/stacks/30-services/main.tf — inside module "vkg" {
module "vkg" {
  source = "../../modules/services/vkg"
  # ...existing args...
  cpu              = var.vkg_cpu
  memory_limit_mib = var.vkg_memory_limit_mib
  ontop_java_args  = var.vkg_ontop_java_args
}
```

Then in `infra-tf/shared.tfvars`:

```hcl
vkg_cpu              = 2048
vkg_memory_limit_mib = 4096
vkg_ontop_java_args  = "-Xmx3072m -Xms1024m"
```

After changing these, re-run `terraform -chdir=stacks/30-services apply` and
trigger a reload for existing namespaces (publish their ontologies again) so
the reload Lambda re-registers their task definitions at the new sizing.

#### Neptune instance class

The Neptune primary writer defaults to `db.r8g.large` (2 vCPU → 4 query
threads). On a benchmark environment where SPARQL under concurrent
deep-reasoning + metric-resolver load has OOM'd with
`MemoryLimitExceededException`, raise it per-environment rather than in code:

```hcl
# shared.tfvars
neptune_instance_class = "db.r8g.xlarge"
```

**Never downgrade below `db.r8g.large`.** The default is a safety floor that
the sync SOP (NG.9) protects explicitly.

#### Tier-2 NL→SQL ontology foreign-key expansion

The Tier-2 flat NL→SQL path (`strategy="nl_to_sql_first"`) appends the tables
one induced foreign-key hop out from the retrieved classes to its schema
context. On the evidence of three repeats across three benchmark cells
(Spider 2.0 pooled, per-DB, BIRD) upstream flipped this **on by default** —
retrieval full-hit up in 8 of 9 repeats (+6 to +20.8pp), execution accuracy
up in all 6 Spider 2.0 arm×seed contrasts (+2.2 to +7.4pp; 67 win / 35 loss;
clustered paired-bootstrap mean +3.95pp with CI excluding zero). BIRD is a
wash on execution accuracy — the honest claim is "a real gain on Spider 2.0,
neutral on BIRD".

The TF variable is `null` by default, which means "defer to the runtime's
compiled-in default (ON)". Pin either direction with:

```hcl
# shared.tfvars
serve_nl2sql_graph_expand            = false  # turn it OFF on this deploy
serve_nl2sql_graph_expand_max_tables = 8      # or raise if the missing join
                                              # table is further down the FK ordering
```

Per-request override: `options.flatGraphExpand` on the `/query` call — with
the walk on by default, an A/B's control arm must pass `flatGraphExpand:
false` rather than omit the option. Requires Neptune wired (serve already
depends on it).

#### NL→SPARQL translation budget

`serve_vkg_translation_timeout_s` pins the whole-translation budget (T-Box
assembly, LLM call, SPARQL validation, every validate-and-retry attempt) for
the Tier-2 Ontop route. Unset leaves the runtime's 60s. **Raise it** when
`translation_timed_out` appears in the trace, or when the namespace is wide
enough that a complete T-Box makes a long prompt — over 727 benchmark
translations on a 175-class namespace, p50 was **29.1s** / p90 **44.7s**,
with **6.9%** already timing out at the 60s default:

```hcl
# shared.tfvars
serve_vkg_translation_timeout_s = 120
```

**Bounded by**, and this budget cannot raise, each of: the whole-request
budget (`RESOLVE_TIMEOUT_S`, 170s), half of that when the request retries
translation (`OntopStrategy._retry_vkg` re-enters translation with a fresh
budget, so ~85s available for the first attempt), 90s under
`strategy="best"`, and ~29s over REST (the data-layer REST path's own
timeout severs the socket first). A median translation on a wide namespace
does not fit over REST at any value and callers should use the streaming
endpoint there.

#### Deep-reasoning ontology-lookup fast-fail

`DEEP_REASONING_ONTOLOGY_TIMEOUT_S` (default **6** s) caps a single
graph-backed ontology lookup in the Deep Reasoning gather loop, so a slow
Neptune cannot swallow a large slice of the gather budget. A namespace with
many published ontologies (tens of ontologies, over a thousand classes) can
exceed both this cap and the graph client's own read timeout,
`NEPTUNE_TIMEOUT` (default **8** s). The trace then shows
`ontology_lookup failed: TimeoutError`, or `RetryError` once only the cap is
raised. Raise both, keeping the lookup cap below
`DEEP_REASONING_PER_TOOL_TIMEOUT_S` (45 s). `terraform plan` fails if it
isn't, or if either value is not a positive number:

```hcl
module "serve" {
  # ...
  deep_reasoning_ontology_timeout_s = 20
  neptune_timeout_s                 = 25
}
```

These are `services/serve` module variables (emitted as
`DEEP_REASONING_ONTOLOGY_TIMEOUT_S` and `NEPTUNE_TIMEOUT`); surface them
through stack `50-agentcore` the same way as the stop-signal settings below.
`NEPTUNE_TIMEOUT` applies to every query through serve's Neptune client, not
only this lookup.

#### Deep-reasoning stop signals

Four optional settings let the gather loop stop on two extra signals: how sure
the model is that it has enough, and whether its working answer has stopped
changing. All four are off by default, so a deploy that leaves them unset
behaves as before. [Deep-reasoning stop signals](serve.md#deep-reasoning-stop-signals)
in the Serve guide describes what each one does to the loop.

| Runtime variable | Serve module variable | Default | Range |
| --- | --- | --- | --- |
| `DEEP_REASONING_SUFFICIENCY_MIN_CONFIDENCE` | `deep_reasoning_sufficiency_min_confidence` | `0` (off) | float 0.0–1.0 |
| `DEEP_REASONING_PROGRESS_SIMILARITY_THRESHOLD` | `deep_reasoning_progress_similarity_threshold` | `0` (off) | float 0.0–1.0 |
| `DEEP_REASONING_STABILITY_STEPS` | `deep_reasoning_stability_steps` | `2` | int 1–20 |
| `DEEP_REASONING_STOP_TELEMETRY` | `deep_reasoning_stop_telemetry` | `false` | `true/1/yes/on` or `false/0/no/off` |

- **Minimum confidence.** The loop accepts a "sufficient" verdict only when the
  model's confidence (0.0–1.0) is at least this value. A missing or malformed
  confidence counts as below the threshold, so the fail-safe is more retrieval,
  never an early stop. At `0` the verdict alone decides.
- **Similarity threshold and stability steps.** When the threshold is above
  `0`, each working answer is embedded with the request's existing embedding
  backend and compared by cosine to the previous compared one. The loop stops
  once `STABILITY_STEPS` compared answers in a row reach the threshold. With
  `singleCallSteps`, an answer is compared only when the gathered context has
  grown since the last comparison. Typical thresholds are 0.9–0.97.
- **Telemetry.** Records a `stop_signals` trace step (and a
  `deep_reasoning_stop_signals` log line) for each model reply that carries the
  signals and for the prefetch decision, so you can pick thresholds from real
  traffic before turning them on. It is also recorded whenever either threshold
  is above `0`. Telemetry never stops or holds back the loop, but it does
  embed working answers so it can record their cosine: one extra Bedrock embed
  call per compared reply, whose time counts against the loop's time budget.

Setting either threshold above `0`, or turning telemetry on, also asks the
model for a confidence with each reply, which changes the prompt. Compare
accuracy and latency before and after.

Set them on the `serve` module call in `infra-tf/stacks/50-agentcore/main.tf`
(the variables are declared in `infra-tf/modules/services/serve/variables.tf`):

```hcl
module "serve" {
  # ...
  deep_reasoning_sufficiency_min_confidence = 0.7  # require >=0.7 before an early stop
  deep_reasoning_stop_telemetry             = true # record the signals only
}
```

These four are read only under their `DEEP_REASONING_*` names; there is no
`AGENTIC_*` alias for them. Serve reads the values once, when the runtime
starts. A malformed or out-of-range value logs a warning and falls back to the
default. Changing a value is an AgentCore runtime update: re-apply
`50-agentcore`, after which new sessions start with the new values. An MCP
client keeps its Context Manager session for as long as its MCP session is
active, so reconnect it to pick them up.

#### PII masking in questions

The user-query guardrail (`coa-dev-guardrail`) anonymizes names, email addresses, phone numbers, US Social Security numbers and card numbers on both the question and the answer, so personal data is masked in what the model reads and returns. The retrieval guardrail does not, because named entities are what ingested documents are about.

The trade-off is answer quality: the guardrail cannot tell a person's name from a title, a customer or a product, and in a text-to-SQL question those values are the filter. The NL-to-SQL strategy refuses to run SQL that filters on a masked placeholder (see [Tier 2](serve.md#tier-2--structured-query-nl-to-sql)), so it does not return a confident wrong number for such a question, but the question is not answered from the tables. The VKG (Ontop) strategy and Deep Reasoning do not yet apply this check.

Upstream's CDK deployment has a benchmarking-only switch that makes serve ignore both guardrails (`serve_guardrails_disabled`). The Terraform deployment does not expose it. There is no per-request or per-entity switch.

A separate, off-by-default lever votes across several SQL candidates: a request with `options.flatSqlVoteK` set to 2–5 (or a Serve runtime with `SERVE_NL2SQL_VOTE_K` set) generates that many statements from the same schema context, runs each distinct one, and returns the result most of them agree on, at up to that many times the model and warehouse cost. It has no Terraform variable; the vote is skipped when the request deadline cannot fit it. See the `SERVE_NL2SQL_VOTE_K` row in `packages/context-manager/README.md`.

#### Deep Reasoning default options

A Deep Reasoning request that leaves an option unset gets the recommended value
(see [Deep Reasoning request options](serve.md#deep-reasoning-request-options)).
A request on the streaming endpoint can turn any option off itself; a REST
`Query` carries no per-request options, so for REST callers the deployment
setting is the only switch. To put every option back to off for the whole
deployment, set it on the `serve` module call in
`infra-tf/stacks/50-agentcore/main.tf`:

```hcl
module "serve" {
  # ...
  serve_deep_reasoning_default_options = "off"
}
```

The module then sets `DEEP_REASONING_DEFAULT_OPTIONS` on the Serve runtime;
`off`, `false`, `0` and `no` all switch the defaults off. Left at `null` (the
default), the variable is not set and the recommended options apply. Changing
it is a runtime update, not an image rebuild.

#### Graph sources

Graph sources (`RDF_SPARQL`, an Amazon Neptune cluster registered as a source;
see the [Sources Guide](sources.md)) ship **off by default** upstream, behind a
CDK deploy switch. **The switch is not yet available in the Terraform
deployment**: `infra-tf` does not deploy the graph-verify pipeline, the SPARQL
egress rules or the Neptune read grants for source clusters, so a Terraform
deployment always behaves as upstream's switch-off deployment:

- The Sources API refuses to register or re-verify a graph source with a 400 that names the switch.
- An ontology import that binds a class to a graph source (`coa_import:dataSourceName`) is refused with a 422.
- An R2RML import first reads Neptune to check that no class it maps is bound to a graph source. If that read fails, the import fails (a 502 on a direct upload, a failed job for `ingest-from-s3`; logged as `ontology_backend_lookup_failed`) instead of risking a class with two backends; retry it.
- The console does not offer graph sources.
- The REST `/query` API rejects `strategy=nl_to_sparql` with a 400; streaming and MCP requests run the default chain.

The API model always lists the `RDF_SPARQL` sub-type and the `nl_to_sparql`
strategy. The deployment decides whether it accepts them.

### Internal Environment Variables

These are wired by the Terraform modules or carry in-code defaults. They are
not part of the normal deployment interface — most deployments never touch
them — but the ones marked as an *in-code default* below can be overridden on
the relevant Lambda when tuning a large or pathological source.

| Variable | Set By | Purpose |
|----------|--------|---------|
| `SCL_CM_SESSION_SCOPE` | MCP server `config.py` default | How MCP tool calls map onto Context Manager runtime sessions. `mcp_session` (default): one per (caller, MCP session). `caller`: one per (caller, namespace), shared across that caller's MCP sessions, for clients that open a new MCP session per tool call. Not set by `modules/services/mcp/locals.tf`; to change it, add it to the MCP runtime's environment there. |
| `SCL_MCP_MODE` | `modules/services/mcp/main.tf` | Switches the container entrypoint between Context Manager (default) and MCP Server. When set to `"true"`, the container starts in MCP mode. |
| `BULK_REVIEW_PAGE_BUDGET` | `worker.py` default | Per-invocation table budget for the bulk-review worker (default `1000`); when a source has more tables, the worker processes one page, re-enqueues a continuation, and resumes across chained invocations rather than silently capping. |
| `BULK_REVIEW_WALL_CLOCK_BUDGET_S` | `worker.py` default | Per-invocation wall-clock budget in seconds (default `240`), a second guard under the 5-minute Lambda timeout that stops the worker after the current search page and continues in a fresh invocation when neared. |
| `REVIEW_QUEUE_URL` | `modules/services/sources/sqs.tf` | SQS review-queue URL the bulk-review worker re-enqueues page continuations to, wiring its own self-continuation. |
| `DATAZONE_CLEANUP_BUDGET_S` | `sources_handler.py` default | **Upper clamp** (not an absolute deadline) on DataZone asset cleanup during source delete, in seconds (default `240`). The effective deadline is `min(this value, remaining Lambda time − 2s safety margin)`, so it can shorten the window but never extend past the real timeout. On expiry the delete returns partial-completion counts and the namespace-deletion sweep finishes the remainder, instead of the Lambda being killed mid-request. A malformed value falls back to `240`. |
| `PROBE_TIMEOUT_MS` | `dialects.py` default | Session-level `statement_timeout` (milliseconds, default `30000`) applied on Postgres/Redshift connections before the column-cardinality probe used for enum detection. Bounds the `COUNT(*) / COUNT(DISTINCT …)` probe and the sampling query that follows it, so one wide or high-cardinality column cannot consume the whole 15-minute `sources-db-connector` budget. Must be a positive integer; a malformed or non-positive value logs a warning and falls back to the default rather than removing the bound. Set it **lower** to fail faster on pathological columns, **higher** only if legitimately large tables are being skipped — too high defeats the protection, and a timed-out column is simply treated as "not an enum" (logged as `distinct_probe_timeout`). |
| `SERVE_TIER1_LOOKUP_TTL_S` | `metric_resolver.py` default | Seconds (default `300`, accepted range 1–3600) a query-serving instance uses a namespace's cached metrics before reading them again, so a created, updated or deleted metric reaches queries within this time of the instance's last read of that namespace. Besides the hourly full refresh, each instance reads a namespace on its own at most once per interval, including after a failed read (so a metric created during a failed read can take up to two intervals to appear); concurrent questions share one read, and a question waits at most 2 seconds for a namespace read. That limit doesn't cover the first full load on a newly started instance, which a question waits for in full. Each namespace read is scoped to that namespace's metric graph. Not set by the serve module; a malformed or out-of-range value logs `tier1_setting_ignored` and falls back to the default. |

**Migration note for `DATAZONE_CLEANUP_BUDGET_S`.** Before the GH-137 fix this
was an absolute wall-clock deadline that bounded only the delete loop, and its
`240` default was 8× the `sources-api` Lambda's real 30-second timeout — so the
graceful early-exit could never fire and deleting a several-hundred-table
source always timed out. It is now derived from the Lambda's actual remaining
time and bounds the DataZone search/pagination phase as well. **No action is
required:** the new behaviour is self-correcting and strictly safer, and it
stays correct if the Lambda timeout is ever changed. If you previously raised
this value to work around delete timeouts, that override is now redundant and
can be removed — it cannot extend the deadline past the real remaining time.

### API Request Limits and Rate Limiting

Context Ontology Accelerator throttles inbound API traffic at three layers. All limits are **soft** —
they ship with conservative defaults and can be tuned per deployment. Defaults
live in the module variables under `infra-tf/modules/services/api/` and
`infra-tf/modules/foundation/edge-waf/`.

| Layer | Default | Applies to |
|-------|---------|------------|
| WAF per-IP rate limit | **2000 requests / 5 min per source IP** (block) | Every request, at the edge (CloudFront) and API (before auth) |
| API Gateway stage-wide throttle | **50 rps / 100 burst** | All API methods |
| API Gateway per-operation throttle | **5 rps / 10 burst** | Expensive, job-launching operations only |

**Expensive operations** (the routes that receive the tighter 5 rps / 10 burst
throttle, because each request launches a long-running job or a heavy graph
write):

- `POST /namespaces/{namespaceId}/induce` — ontology induction
- `POST /namespaces/{namespaceId}/sources/{sourceId}/rescan` — source rescan
- `POST /namespaces/{namespaceId}/import-osi` — metric OSI import
- `POST /namespaces/{namespaceId}/proposals/{proposalId}/infer-constraints`
- `POST /namespaces/{namespaceId}/proposals/{proposalId}/validate`
- `POST /namespaces/{namespaceId}/proposals/{proposalId}/compile-constraints`
- `POST /namespaces/{namespaceId}/proposals/{proposalId}/accept`

**Overriding the limits.** All three are Terraform variables — set them in
`shared.tfvars` and re-apply the affected stack:

```hcl
# stack 60-api-edge
api_throttle_rate_limit             = 100
api_throttle_burst_limit            = 200
api_expensive_throttle_rate_limit   = 10
api_expensive_throttle_burst_limit  = 20

# stack 10-foundation (edge WAF) and 60-api-edge (regional WAF)
waf_rate_limit_per_5min = 5000
```

To bring an entirely pre-built WebACL instead of the auto-created one, set
`api_web_acl_arn` (REGIONAL, API stage) or `cloudfront_web_acl_arn`
(CloudFront edge) to the ARN of your existing WebACL; the built-in WebACL
and its rate rule are then skipped entirely for that surface.

**When to tune for production.** The defaults suit a modest authenticated-user
population. Raise the stage-wide and per-operation throttles if legitimate
concurrent usage triggers 429s; raise the WAF limit if a shared-egress client
(corporate NAT, VPN) legitimately exceeds 2000 req/5min from one IP.

**Monitoring.** Throttling is visible in CloudWatch:

- API Gateway `4XXError` metric — includes HTTP **429 Too Many Requests**
  returned when a caller exceeds a throttle (the burst bucket is empty).
- WAF `BlockedRequests` metric, rule `{prefix}-{env}-{api|cloudfront}-waf-rate-limit-per-ip`
  — counts IPs blocked by the rate-based rule (the API stage WebACL uses the
  `api` prefix, the CloudFront edge WebACL uses `cloudfront`).

A client receiving **HTTP 429** should back off and retry with jitter; the limit
is per-second steady-state with a short burst allowance, so a brief pause clears
it.

## Post-Deployment

### 1. Create Your First User

By default (`idp_type = "COGNITO"`, no `oidc_settings` configured), the deployment
creates a Cognito User Pool. Add users via the AWS Console or CLI:

```bash
aws cognito-idp admin-create-user \
  --user-pool-id <POOL_ID> \
  --username user@example.com \
  --user-attributes Name=email,Value=user@example.com Name=email_verified,Value=true
```

The User Pool ID is in `stacks/10-foundation`'s outputs and at SSM
`/<prefix>/userpool-id`.

!!! note "Using your own identity provider instead"
    Context Ontology Accelerator can use an external OIDC-compliant IdP (Okta, Azure AD,
    Auth0, Keycloak, etc.) instead of Cognito — set `idp_type = "OIDC"` with
    `oidc_settings` in `infra-tf/shared.tfvars` **before** running
    `make up-all` (this must be configured pre-deploy; switching IdP types
    afterward requires a re-apply of `10-foundation` and `60-api-edge`). See the
    [Authentication Setup Guide](authentication-setup.md) for the full config
    reference and a step-by-step Okta walkthrough. In OIDC mode, the
    `auth-idp` module does **not** create a Cognito User Pool at all — the
    commands above won't apply. Instead, create/manage users directly in your
    IdP; access is controlled entirely by [grants](role-permission-management.md)
    against the user's email or IdP group.

### 2. Access the Web App

The web app URL is in `stacks/60-api-edge`'s outputs (`cloudfront_distribution_domain_name`):

```bash
cd infra-tf/stacks/60-api-edge && terraform output -raw cloudfront_distribution_domain_name
```

Sign in with the Cognito user you created (or your external IdP's credentials, if using OIDC mode).

### 3. Grant Platform Admin

To give a user full access, grant the `platform-admin` role via the API or web app Permissions page.

## Guardrail Observability

Every Bedrock call routed through a guardrail — the kg-build content screener,
the enrichment and ontology-shape inference tasks, and the serve NL→SPARQL and
retrieval paths — emits a CloudWatch metric and a structured log line on **both**
the allow and the block outcome. This lets operators watch the block rate and
the latency the guardrail adds without any content or PII leaving the request.

### CloudWatch Metrics

All three metrics live in the **`COA/Guardrails`** namespace:

| Metric | Unit | Dimensions | Meaning |
|--------|------|------------|---------|
| `GuardrailInvocations` | Count | `Component`, `Decision` | One per guarded call. `Decision` is `ALLOW` or `BLOCK`. |
| `GuardrailBlocked` | Count | `Component` | Emitted (value `1`) only when the guardrail intervened with a block. |
| `GuardrailLatency` | Milliseconds | `Component` | Wall-clock time the guarded Bedrock call took. |

`Component` is one of `kg-build`, `enrichment`, `ontology-shapes`,
`nl-to-sparql`, or `serve-retrieval`.

**Block rate is not a stored metric** — compute it in a CloudWatch math
expression so there is a single source of truth:

```
100 * (GuardrailBlocked / GuardrailInvocations)
```

(Sum `GuardrailInvocations` across both `Decision` values, or drop the
`Decision` dimension in the metric selector, before dividing.)

### Viewing the metrics

List the metrics and read the last hour of a component's invocations:

```bash
# What's being published
aws cloudwatch list-metrics --namespace COA/Guardrails

# ALLOW+BLOCK invocations for the NL→SPARQL path, 5-min buckets
aws cloudwatch get-metric-statistics \
  --namespace COA/Guardrails --metric-name GuardrailInvocations \
  --dimensions Name=Component,Value=nl-to-sparql \
  --start-time "$(date -u -d '1 hour ago' +%FT%TZ)" \
  --end-time "$(date -u +%FT%TZ)" \
  --period 300 --statistics Sum
```

### Dashboard block-rate widget

A metric-math widget that graphs the per-component block-rate percentage:

```json
{
  "type": "metric",
  "properties": {
    "title": "Guardrail block rate (%)",
    "region": "us-west-2",
    "metrics": [
      [ "COA/Guardrails", "GuardrailBlocked", "Component", "nl-to-sparql", { "id": "b", "visible": false } ],
      [ "COA/Guardrails", "GuardrailInvocations", "Component", "nl-to-sparql", { "id": "i", "visible": false } ],
      [ { "expression": "100 * b / i", "label": "nl-to-sparql", "id": "rate" } ]
    ],
    "stat": "Sum",
    "period": 300
  }
}
```

### Recommended alarm

Guardrails are a security control, so a sustained spike in the block rate is
worth paging on — it signals either an attack (prompt injection, PII probing) or
a misconfigured upstream. Alarm on the block-rate math expression:

```bash
aws cloudwatch put-metric-alarm \
  --alarm-name coa-guardrail-block-rate-high \
  --alarm-description "Guardrail block rate exceeded 20% for 15 minutes" \
  --comparison-operator GreaterThanThreshold --threshold 20 \
  --evaluation-periods 3 --datapoints-to-alarm 3 \
  --metrics '[
    {"Id":"rate","Expression":"100 * b / i","Label":"block-rate","ReturnData":true},
    {"Id":"b","MetricStat":{"Metric":{"Namespace":"COA/Guardrails","MetricName":"GuardrailBlocked"},"Period":300,"Stat":"Sum"},"ReturnData":false},
    {"Id":"i","MetricStat":{"Metric":{"Namespace":"COA/Guardrails","MetricName":"GuardrailInvocations"},"Period":300,"Stat":"Sum"},"ReturnData":false}
  ]'
```

A high `GuardrailLatency` p90/p99 (e.g. above a few hundred ms) is also worth an
alarm — it surfaces guardrail evaluation slowing down the request path.

### Structured decision logs

Alongside the metrics, each decision writes one JSON log line
(`event: "guardrail_decision"`) to the component's CloudWatch Logs group:

| Field | Example | Meaning |
|-------|---------|---------|
| `component` | `nl-to-sparql` | Which decision site emitted the line. |
| `decision` | `ALLOW` / `BLOCK` | The guardrail outcome. |
| `filter_type` | `CONTENT` / `PII` / `TOPIC` / `NONE` | Which policy family fired (most-severe wins; `NONE` on an allow). |
| `latency_ms` | `142.3` | Wall-clock of the guarded call. |

The log **never** carries the matched content or the PII value — only the
policy *category* — so these lines are safe to retain and query. Find recent
blocks across a log group with CloudWatch Logs Insights:

```
fields @timestamp, component, filter_type, latency_ms
| filter event = "guardrail_decision" and decision = "BLOCK"
| sort @timestamp desc
```

> **Note on the region.** Metrics are published in the deployed region (the ECS
> tasks resolve it from `BEDROCK_REGION`/`LLM_REGION`, not `AWS_REGION`). If a
> dashboard is empty, confirm you are looking at the region the stack deployed
> to, not `us-east-1`.

## Updating

To deploy updates after pulling new code:

```bash
git pull
cd infra-tf
make up-all      # rebuilds artifacts, re-applies affected stacks
```

Terraform's plan/apply is incremental — only the resources that actually
changed are updated. To re-apply a single stack in isolation:

```bash
cd infra-tf
make apply-30-services
```

### Release notes — v0.4.0

Upstream v0.4.0 (`main` commit `9318d98a`) adds operator-facing behaviour
changes. The Terraform surface for each is listed inline.

**Tier-1 LLM matcher (serve)**: when `serve_tier1_llm_matcher=true`, the
runtime runs spaCy first and the LLM matcher only when spaCy declines.
Emits `TIER1_MATCHER_MODE=cascade` and pins `TIER1_MATCHER_MODEL_ID` to
the query model (`bedrock_llm_model_id`). Default is off (`spacy`), so a
fresh deploy still makes zero model calls on Tier-1 matching.

**Query router**: an intent-classifier model runs before any tier.
`bedrock_router_model_id` picks the router model (default
`us.anthropic.claude-haiku-5-5`); set `router_enabled=false` as a
rollback switch to force every request through the full tier cascade.

**Runtime SHACL validation (serve)**: the runtime now loads published
`constraints_shacl.ttl` / `r2rml.ttl` per namespace from the ontology
bucket (threaded through as `SHACL_ARTIFACTS_BUCKET`) and validates
result rows. Four switches, each off by default (runtime default
applies):

| Variable | Env var | Effect when set |
|----------|---------|-----------------|
| `shacl_validation_enabled` | `SHACL_VALIDATION_ENABLED` | `false` skips validation with reason `disabled` |
| `shacl_blocking` | `SHACL_BLOCKING` | `true` withholds failing rows from the response |
| `shacl_graph_validation_enabled` | `SHACL_GRAPH_VALIDATION_ENABLED` | `false` disables the namespace-graph check on Tier-3 answers |
| `shacl_dr_validation_enabled` | `SHACL_DR_VALIDATION_ENABLED` | `false` disables the row check on Deep Reasoning tool results |

**Metric grants (metric-service)**: a dependent-source grant check gates
metric reads. `metric_grant_mode` controls the mode:

- `strict` (default) — blocks a caller when any dependent source grant is
  missing, with a `metric.grant.missing` EMF metric for observability.
- `report` — logs and ships the EMF metric but still returns the result.
  Combine with `metric_grant_report_until` (ISO-8601 UTC) to auto-close
  the report window without a redeploy.

A one-shot import-drain Lambda (`<prefix>-<env>-import-drain`) runs once
on apply after the v0.4.0 grant check lands, to backfill the owner
format on existing OSI imports. It is wired via `aws_lambda_invocation`
with a `terraform_data` dependency; the apply blocks until the drain
reports done.

**Document-signal thresholds (serve)**: `doc_signal_min_score` (default
`0.41`) and `doc_signal_standout_margin` (default `0.02`) now appear
explicitly on the serve runtime, so the effective threshold is visible
in the template and overridable per deploy.

**Graph Tier 1 (serve)**: ships dark — `serve_graph_tier1=true` opts the
deployment in deployment-wide. `serve_tier1_refresh_interval_s` overrides
the hourly refresh cadence.

**Bedrock Guardrails opt-out (serve)**: `serve_guardrails_disabled=false`
makes it explicit in tfvars; a `true` value fails plan (variable
validation rejects it) and must be set via a separate per-deploy
override. Upstream hard-rejects it in prod.

**Deny-Bedrock aspect (IAM)**: a new shared module
`infra-tf/modules/shared/deny-bedrock/` renders three explicit-deny
policies (normal, bedrock_role, serve_runtime) that match upstream's
`DenyBedrock` CDK aspect. Every services stack instantiates the module,
but with empty role lists on first apply — policies are created, no
attachments. **Activation is deferred**: several roles here hold
`bedrock:InvokeModel` on `inference-profile/*` + `foundation-model/*`
directly, and attaching the normal deny would break metric matching,
ontology induction, document ingestion, SQL generation, and query
answering. See `infra-tf/modules/shared/deny-bedrock/README.md` and the
in-stack comments for the activation plan.

**Preprocessing (sources)**: upstream v0.4.0 switches document
preprocessing from a Lambda function to an ECS Fargate task (8 vCPU /
16 GiB tier). Our downstream still runs preprocessing as
`aws_lambda_function.preprocessing` under the Lambda base image; the
ECS migration is listed in Appendix C of `COA_sync_releases_TF.md` as a
follow-up. Operationally this means the preprocessing container has the
Lambda runtime surface (~10 GiB disk, 15-minute timeout) rather than
Fargate's larger budget until that port lands.

## Tearing Down

The reverse-order teardown mirrors the deploy sequence. `make down-all`
runs the full sequence:

```bash
cd infra-tf
make down-all
```

Or invoke stacks individually in reverse:

```bash
cd infra-tf
make destroy-70-observability
make destroy-60-api-edge
make destroy-55-data-layer
make destroy-50-agentcore
make destroy-40-sources
make destroy-30-services
make destroy-25-ecr
# then clean DataZone manually via the console (see below), then:
make destroy-20-namespace
make destroy-10-foundation
make destroy-00-network
```

!!! warning "DataZone requires manual cleanup"
    The namespace module marks DataZone resources `lifecycle { prevent_destroy = true }` because DataZone requires specific pre-delete state (FormType DISABLED, project ownership cascades) that Terraform cannot reproduce reliably. Delete the domain and its projects manually via the AWS console (or `datazone delete-domain --skip-deletion-check`) before running `destroy-20-namespace`.

!!! warning
    This deletes all resources including databases and stored data. Neptune and OpenSearch data is not recoverable after deletion.

### Full reset for dev

For a nuclear reset that clears every `coa-dev-*` resource plus every
stack's local state, use `infra-tf/scripts/nuke-coa-dev.sh` — see
`infra-tf/DEPLOY.md` §9 for details.

## Troubleshooting

### Terraform plan/apply hangs on provider download

The stacks each carry their own `.terraform/` cache, so a fresh clone
downloads providers per-stack (~1 GB each). Set up the Terraform plugin
cache once — see [Terraform plugin cache](#terraform-plugin-cache-recommended)
above.

### `Domain name already exists under this account (DataZone, 409)`

**Symptom:** `20-namespace` fails to apply the DataZone domain because a
prior apply left one behind after a failed rollback, or a manual `terraform
destroy` didn't reach it.

**Cause:** DataZone resources are `prevent_destroy = true`, so Terraform
cannot clear them itself. A partial teardown or CFN-migration remnant can
leave an orphaned domain that a fresh apply cannot recreate under the same
name.

**Fix:** force-delete the leftover domain and retry:

```bash
DOMAIN_ID=$(aws datazone list-domains \
  --query "items[?name=='<PREFIX>-<ENV>-smus-catalog'].id" --output text)
aws datazone delete-domain --identifier "$DOMAIN_ID" --skip-deletion-check
# wait for status DELETED, then retry
cd infra-tf && make apply-20-namespace
```

### AgentCore ENI wait can take hours after runtime deletion

**Symptom:** the `50-agentcore` stack fails to delete a security group with
`has a dependent object` (`DependencyViolation`) even after the runtime is
gone.

**Cause:** AgentCore Runtime provisions VPC network interfaces (ENIs)
directly, outside Terraform. Runtime deletion doesn't synchronously release
them: AWS documents that the ENIs may persist for **up to 8 hours** after
the runtime is deleted, and they are shared across runtimes that use the
same subnets and security group. Terraform has no
visibility into these ENIs and tries to delete the security group
immediately, before they're gone.

**Fix:** there isn't a fast one. Re-run the destroy later:

```bash
cd infra-tf && make destroy-50-agentcore
```

Do not attempt to manually detach or delete the ENIs yourself — they're
AWS-managed and manual intervention doesn't speed up the release.

### Provider transient error on macOS (`failed to read plugin stdout`)

```bash
xattr -c ~/.terraform.d/plugin-cache/**/*.so 2>/dev/null || true
find infra-tf/stacks -name .terraform -type d -exec rm -rf {} +
cd infra-tf && make init-all
```

### UI shows stale API endpoint after `60-api-edge` changes

The web-app upload is done, but CloudFront caches `runtime-config.json` and
`index.html` for up to 24h. Force a cache invalidation:

```bash
CF_ID=$(cd infra-tf/stacks/60-api-edge && terraform output -raw cloudfront_distribution_id)
aws cloudfront create-invalidation --distribution-id "$CF_ID" --paths '/*'
```

### API Gateway has zero authorizers / every route returns 401

The OpenAPI import silently drops a custom-authorizer securityScheme when
`x-amazon-apigateway-authtype: custom` is missing.
`infra-tf/modules/services/api/locals.tf` preserves it in the
`enriched_spec` transformation; if you touch that transformation, verify:

```bash
aws apigateway get-authorizers \
  --rest-api-id $(cd infra-tf/stacks/60-api-edge && terraform output -raw api_id) \
  --region us-east-1
```

### A database source's Glue connection keeps the VPC

**Symptom:** `terraform destroy` on `00-network` fails on the connector
security group (`<prefix>-connector-sg`, `has a dependent object`) and a
private subnet, and the VPC stays. The ENI left in the VPC looks like an
orphaned Lambda ENI, but is not: `InterfaceType` `lambda`, an `ela-attach-…`
attachment owned by `amazon-aws`, and a description of 12 hex characters and
the database engine, such as `d1c612eeec23-POSTGRESQL`.

**Cause:** every registered database (JDBC) source has a federated Glue
connection, `<prefix><env>ds_<hash>` (lowercased, dashes dropped), with a Lake
Formation registration and a federated catalog of the same name. The sources
service creates them when it scans the source, in the connector security group
and a private subnet; Terraform has no record of them. Glue refuses to delete a
connection while its federated catalog exists, dropping the catalog takes Lake
Formation `DROP` on it (given only to its creator, COA's federation provisioner
role), and Glue deletes the ENI about 19 minutes after the connection is
deleted. If the provisioner role (destroyed with `40-sources`) goes first, Glue
detaches the ENI but leaves it `available`.

**Fix:** before destroying `40-sources`, delete your database sources through
the API (`DELETE /namespaces/{namespaceId}/sources/{sourceId}`), which drops the
catalogs with COA's own administrator role; then wait out the ENIs (about 19
minutes) before destroying `00-network`. After the fact, a Lake Formation data
lake administrator finishes it per catalog:

```bash
aws lakeformation grant-permissions --region <REGION> --permissions DROP \
  --principal DataLakePrincipalIdentifier=<your-principal-arn> \
  --resource '{"Catalog":{"Id":"<ACCOUNT>:<prefix><env>ds_<hash>"}}'
aws glue delete-catalog --region <REGION> --catalog-id <prefix><env>ds_<hash>
aws glue delete-connection --region <REGION> --connection-name <prefix><env>ds_<hash>
```

To check what holds the group, and delete a Glue ENI only once it is
`available` (never an attached one):

```bash
aws ec2 describe-network-interfaces --region <REGION> \
  --filters "Name=group-id,Values=<connector-security-group-id>" \
  --query "NetworkInterfaces[].{Id:NetworkInterfaceId,Type:InterfaceType,Status:Status,Description:Description}"
aws glue get-connections --region <REGION> --query "ConnectionList[?starts_with(Name, '<prefix><env>ds_')].Name"
```

Prefixes alias once dashes are dropped (`coa`/`dev-1` and `coa`/`dev1` both
give `coadev1ds_…`), so check a connection's role and security group are this
deployment's before deleting it.

### GuardDuty Runtime Monitoring endpoint blocks the VPC

**Symptom:** `terraform destroy` on `00-network` fails with
`The subnet 'subnet-…' has dependencies and cannot be deleted`.

**Cause:** with Runtime Monitoring's automated agent configuration on (for ECS
Fargate, EC2 or EKS), GuardDuty adds an interface VPC endpoint for
`com.amazonaws.<region>.guardduty-data` and a security group named
`GuardDutyManagedSecurityGroup-<vpc-id>` to each VPC that runs a monitored
workload, both tagged `GuardDutyManaged: true`. COA's ontology service and VKG
tasks run on Fargate in the VPC. Terraform does not know either resource, and
GuardDuty deletes them only when Runtime Monitoring itself is disabled ([Using
Infrastructure as Code with GuardDuty automated security
agents](https://docs.aws.amazon.com/guardduty/latest/ug/using-iac-with-gdu-automated-agents-runtime-monitoring.html)).

**Fix:** both belong to GuardDuty, which your security team may run, so check
with them first. Then delete the endpoint, wait until it is gone (about 2
minutes; EC2 has no waiter for endpoints), delete the security group, and
re-run the destroy:

```bash
aws ec2 delete-vpc-endpoints --region <REGION> --vpc-endpoint-ids <vpce-id>
while aws ec2 describe-vpc-endpoints --region <REGION> --vpc-endpoint-ids <vpce-id> --query 'VpcEndpoints[].State' --output text 2>/dev/null | grep -qv deleted; do sleep 15; done
aws ec2 delete-security-group --region <REGION> --group-id <sg-id>
```

With an imported VPC (`vpc_name`), COA does not delete the VPC, so these
cannot block the teardown.

### A database source is stuck in `DELETING`

**Cause:** the `sources-delete-worker` message ran out of attempts
(`maxReceiveCount=3`) and moved to `sources-delete-dlq`, which raises the
DLQ alarm. Repeated cleanup failures cause this, and so does account-level
Lambda throttling: throttled deliveries still count as attempts. While a
source reads `DELETING`, a repeat `DELETE` on it returns `409`.

**Fix:** check the worker's logs for `source_delete_worker_failed` /
`source_delete_incomplete`. If throttling caused it, raise the account's
Lambda concurrency quota. Then redrive the DLQ; every deletion step is
idempotent:

```bash
QUEUE_URL=$(aws sqs get-queue-url \
  --queue-name "$(cd infra-tf/stacks/40-sources && terraform output -raw name_prefix)-sources-delete-queue" \
  --query QueueUrl --output text)
DLQ_URL=$(aws sqs get-queue-url \
  --queue-name "$(cd infra-tf/stacks/40-sources && terraform output -raw name_prefix)-sources-delete-dlq" \
  --query QueueUrl --output text)
aws sqs start-message-move-task --source-arn "$(aws sqs get-queue-attributes \
  --queue-url "$DLQ_URL" --attribute-names QueueArn --query Attributes.QueueArn --output text)"
```

The row flips to `DELETE_FAILED` once the worker's reserved retries are
exhausted; a client can then issue a fresh `DELETE` to re-enqueue, or wait
for the namespace-deletion sweep to pick it up.

## Connector Parameter Integrity — CloudTrail Prerequisite

The sources module writes per-source Databricks configuration under
`${ssm_prefix}/${env}/connectors/databricks/sources/{sourceId}` and reads
each source's `functionArn`, `credentialSecretArn`, and `namespaceId` back
when the Databricks catalog resolves. Because a repoint (PutParameter
overwriting one source's config with another source's secret ARN + namespace)
resolves **successfully**, no runtime check can see it after the fact — the
catalog does its lookup and the query answers from the wrong workspace. The
Terraform sources module ships a tripwire for exactly this.

### Why no other signal can see a repoint

A cross-source credential repoint is deliberate: the IAM permissions on the
sources-API role already deny PutParameter outside this prefix, so the
realistic attack surface is a compromised or misused sources-API role, or
a sibling pipeline writing under the prefix. The sources-API role is
scoped (see `DatabricksSourceConfig` in `infra-tf/modules/services/sources/
sources_api.tf`), but Terraform itself cannot distinguish a legitimate
re-registration from a repoint — both are PutParameter calls.

### The prerequisite: a CloudTrail trail logging management events

The audit uses CloudTrail → EventBridge → CloudWatch Logs. **Without a
CloudTrail trail logging management events** in this account+region, the
EventBridge rules below receive nothing and the alarm never fires. This
module does **not** create the trail — it is an account-wide concern. If
you don't have one:

```bash
aws cloudtrail create-trail \
  --name coa-mgmt-events \
  --s3-bucket-name <existing-trail-bucket> \
  --is-multi-region-trail \
  --include-global-service-events
aws cloudtrail put-event-selectors \
  --trail-name coa-mgmt-events \
  --event-selectors '[{"ReadWriteType":"WriteOnly","IncludeManagementEvents":true}]'
aws cloudtrail start-logging --name coa-mgmt-events
```

If the account has an org-level trail, the sources module needs no action
and the alarm works out of the box.

### What the deployment creates

`infra-tf/modules/services/sources/databricks_param_audit.tf`:

- An `aws_cloudwatch_log_group` under
  `/aws/events/${name_prefix}-databricks-parameter-writes` with one-year
  retention and KMS encryption. The `/aws/events/` prefix is EventBridge's
  conventional target path and keeps the delivery resource policy narrow.
- Two `aws_cloudwatch_event_rule`s matching CloudTrail `PutParameter` /
  `DeleteParameter` (single form) and `DeleteParameters` (batch form)
  events whose `requestParameters.name` or `names` is under the per-source
  prefix. **Every write under the path is logged, legitimate ones
  included** — the allowlist is applied by the metric filter below, not
  by the rules (an EventBridge `anything-but` pattern does NOT match an
  ABSENT key, so a sessionContext-less principal would be silently
  exempted by a pattern-level allowlist).
- A `aws_cloudwatch_log_metric_filter`
  `UnexpectedConnectorParameterWrite` under namespace `COA/Sources` with
  a `NOT EXISTS`-first allowlist clause (so an IAM user or root call,
  neither of which carries `sessionContext.sessionIssuer.userName`, is
  caught — not exempted — because a comparison against an absent field
  is false).
- A `aws_cloudwatch_metric_alarm` with threshold 1,
  `GreaterThanOrEqualToThreshold`, 5-minute period, `notBreaching` for
  missing data (a write is a discrete event — "no data" is the normal
  state and must not read as a breach).

### When the alarm fires

A principal **outside the allowlist** writes or deletes a parameter under
`${ssm_prefix}/${env}/connectors/databricks/sources/`. Treat as a
potential cross-source credential repoint: compare the parameter's
`credentialSecretArn` and `namespaceId` against the source record (SOURCES
table) **before dismissing**. A repoint resolves successfully, so no other
metric can see it — this one alarm is the only control.

The allowlist by default covers only `aws_iam_role.sources_api.name` (the
sources-API role, which writes here in normal operation). Set
`cdk_cfn_exec_role_name = "..."` on the module call if a CloudFormation
execution role in this account legitimately writes under the prefix too.

## Appendix A — AWS Service Inventory, Quotas, and Considerations

This appendix consolidates every AWS service the solution touches, the account
quotas worth checking before a deploy, and the non-obvious considerations behind
specific resource choices. It is scoped to the **single-account, single-region
evaluation deployment** this guide describes.

It complements rather than repeats the sections above — see
[Service Quotas](#service-quotas) for the two quotas worth confirming, [Region
Prerequisites](#region-prerequisites) for regional availability, and [API
Request Limits](#api-request-limits-and-rate-limiting) for inbound throttling.

### A.1 Services provisioned by Terraform

Every service below is created by `make up-all`. "Owning module" points at
the Terraform module under `infra-tf/modules/`. Substitute your own
`resource_prefix` for `coa` in resource names.

| Service | Used for | Owning module(s) |
|---------|----------|-----------------|
| **Amazon VPC** (EC2) | Private networking for all compute; Lambdas and tasks are VPC-bound | `foundation/network` (+ every service module) |
| **AWS Lambda** | API handlers, workers, custom resources, ontology reload | `services/api`, `services/data-layer`, `services/sources`, `services/ontology`, `services/vkg`, `services/namespace`, `services/metric-service`, `services/serve` |
| **Amazon ECS on Fargate** | Long-running containers: enrichment, doc ingestion, Ontop VKG | `services/sources`, `services/ontology`, `services/vkg` |
| **Amazon Neptune** | Knowledge-graph store (RDF/SPARQL) | `foundation/storage` |
| **Amazon OpenSearch Serverless** | Vector search for retrieval and grounding | `foundation/storage` (collection); every service module (access policies) |
| **Amazon DynamoDB** | Job/proposal state, roles, grants, Cedar policies, sessions, `clientToken` retry records (`foundation/authnz` idempotency table: on-demand, 24-hour TTL; if it is unreachable, creates that carry a `clientToken` return `503`) | `foundation/authnz`, `services/api`, `services/sources`, `services/ontology`, `services/namespace`, `services/metric-service`, `services/serve`, `services/mcp` |
| **Amazon S3** | Ontology artifacts, staged documents, web assets, access logs | `foundation/storage`, `services/sources`, `services/ontology`, `services/vkg`, `services/metric-service`, `foundation/web` |
| **Amazon Bedrock** | All LLM and embedding inference | Called by `services/ontology`, `services/sources`, `services/serve`, `services/mcp` |
| **Bedrock Guardrails** | Content/PII filtering on guarded calls | `foundation/guardrail` |
| **Bedrock AgentCore Runtime** | Hosts the Serve and MCP runtimes | `services/serve`, `services/mcp` |
| **Amazon DataZone** / SageMaker Unified Studio | Namespace domain, projects, data-asset catalog | `services/namespace` |
| **Amazon API Gateway** | REST API surface, authorizer, per-route throttles | `services/api` |
| **Amazon Cognito** | Default identity provider (skipped in OIDC mode) | `foundation/auth-idp` |
| **AWS WAF** (WAFv2) | Per-IP rate limiting at the edge and API stage | `services/api`, `foundation/edge-waf` |
| **Amazon CloudFront** | Web-app CDN and TLS termination | `foundation/web` |
| **AWS Step Functions** | Source-scan orchestration, namespace-deletion pipeline | `services/sources`, `services/namespace` |
| **Amazon SQS** | Review queue, bulk-review worker continuations, async work | `services/api`, `services/sources`, `services/metric-service` |
| **Amazon EventBridge** | Scan/ingest event routing and scheduled rules | `services/sources`, `services/ontology`, `services/vkg` |
| **AWS Cloud Map** (servicediscovery) | Per-namespace VKG service discovery | `foundation/network`, `services/ontology`, `services/vkg` |
| **Amazon ECR** | Container images for Fargate tasks and AgentCore | `services/sources`; image consumers in `services/serve`, `services/mcp` |
| **AWS Systems Manager** (SSM) | Cross-stack parameters and deploy config | Every stack |
| **Amazon CloudWatch** + Logs | Metrics, log groups, dashboards | `services/api`, `services/ontology`, `services/vkg`, `services/sources`, `observability` |
| **AWS IAM** | Task/function roles, least-privilege grants | Every module |
| **AWS Certificate Manager** | TLS certs for custom API/UI domains (optional) | `services/api`, `foundation/web` |
| **Amazon Route 53** | DNS records for custom domains (optional) | `services/api`, `foundation/web` |

### A.2 Services called at runtime but not provisioned

These are invoked by application code via the AWS SDK. They are **not created by
the deploy**, so they either already exist in your account, are created
per-source when you onboard data, or must be provisioned separately. This is the
group most easily missed when scoping IAM permissions or regional availability.

| Service | Used for | Called from |
|---------|----------|-------------|
| **Amazon Athena** | SQL over mapped data sources; table sampling; namespace cleanup | `packages/context-manager/.../clients/athena.py`, `packages/sources/.../database/connectors/athena_sampler.py`, `packages/control-plane/.../namespace/` |
| **AWS Glue** | Data Catalog reads; JDBC connection provisioning for scans | `packages/sources/.../database/connectors/glue_catalog.py`, `glue_connection_provisioner.py` |
| **AWS Lake Formation** | Permission grants when provisioning Glue connections | `packages/sources/.../database/connectors/glue_connection_provisioner.py` |
| **Amazon Textract** | OCR for scanned/PDF documents during preprocessing | `packages/sources/.../documents/preprocessing/handler.py` |
| **Amazon Redshift Data API** | Querying Redshift-backed sources | `packages/context-manager/.../clients/redshift_data.py` |
| **AWS Secrets Manager** | Data-source credentials (e.g. JDBC) | `packages/sources`, `packages/context-manager` |
| **AWS STS** | Role assumption and caller identity across services | Widely used (~10 modules) |

### A.3 Quotas to check before deploying

Confirm the two quotas from [Service Quotas](#service-quotas) up front. The
rest are listed because they are plausible blockers on a **new or sandbox
account**, where reduced default quotas are common. Confirm the ones
relevant to your usage rather than requesting increases for all of them.

Quota codes and the AWS defaults below were read from
`service-quotas list-aws-default-service-quotas`. Defaults change over time and
your account may already differ — treat them as a starting point and check your
own applied values with the commands that follow.

| Service | Quota (code) | AWS default | Why it matters here |
|---------|--------------|-------------|---------------------|
| **VPC** | VPCs per Region (`L-F678F1CE`) | 5 | Deploy creates one VPC unless `vpc_id` is set. See [Service Quotas](#service-quotas) |
| **Lambda** | Concurrent executions (`L-B99A9384`) | 1,000 (10 on some new accounts) | Two functions reserve concurrency (default 5 each). See [Lambda reserved concurrency](#lambda-reserved-concurrency) |
| **ECS / Fargate** | Fargate On-Demand vCPU resource count (`L-3032A538`) | **6** | **The tightest fit here.** Tasks are 2 vCPU / 8 GB and 4 vCPU / 16 GB, and VKG runs one service **per namespace** — so a single enrichment task plus two namespaces' VKG services can exhaust the default |
| **OpenSearch Serverless** | Indexing max OCU (`L-50FA809B`), search max OCU (`L-4E98D4EB`) | 10 each | The collection runs with standby replicas enabled, which roughly doubles OCU consumption — see [A.4](#a4-considerations) |
| **Amazon Bedrock** | Per-model invocation TPM / RPM — one quota per model **per inference profile** (e.g. `L-CCA5DF70`, cross-region RPM for Claude Haiku 4.5) | Varies widely by model (hundreds of thousands to hundreds of millions of tokens/min) | Induction throughput is bounded by model tokens-per-minute far more often than by compute; a large scan can hit it. Look up the four models in [Bedrock model availability](#bedrock-model-availability) for the profile you actually invoke |
| **Amazon Athena** | Active DML queries (`L-FC5F6546`) | 200 | Concurrent structured queries at serve time share this pool |
| **Amazon Neptune** | DB instances (`L-368A3E00`) | 40 | Deploy creates one instance. The more likely constraint is not the count but whether the `db.r8g.large` Graviton class is offered in your region and AZ |
| **Amazon Textract** | `DetectDocumentText` TPS (`L-75788A8B`) | 25 | Only relevant if ingesting scanned documents at volume |

Quotas that are **not** worth checking, having confirmed the headroom: the deploy
creates ~10 layered stacks against Terraform's own limits, about 11 S3 buckets
against a far higher bucket limit, and consumes ENIs against a default of
5,000 per Region (`L-DF5E4CA3`). A single NAT gateway means one Elastic IP.
AgentCore's slow ENI release after teardown is a real problem, but it is a
*timing* issue rather than a quota one — see
[AgentCore ENI wait](#agentcore-eni-wait-can-take-hours-after-runtime-deletion).

Check a specific quota's default and your account's applied value with:

```bash
# Find the code for a quota (search by name within a service)
aws service-quotas list-aws-default-service-quotas --service-code fargate \
  --query "Quotas[?contains(QuotaName, 'vCPU')].[QuotaCode,QuotaName,Value]" --output table

# Your account's applied value, which includes any increases already granted
aws service-quotas get-service-quota --service-code fargate --quota-code L-3032A538 \
  --query 'Quota.[QuotaName,Value]' --output text
```

!!! warning "Quota increases are not always immediate"
    Some increases are auto-approved; others (notably Lambda concurrent
    executions, `L-B99A9384`) open an AWS Support case. If you are on a
    reduced-quota account and need to deploy today, prefer the documented
    workarounds — e.g. `lambda_reserved_concurrency = 0` — over waiting on
    an increase.

### A.4 Considerations

Non-obvious choices and consequences worth knowing before you deploy. Ordered
roughly by how likely each is to surprise you.

**Bedrock model quotas are the real throughput ceiling.** Induction and
enrichment are LLM-bound, not CPU-bound. A database scan calls Bedrock once per
discovered table, which is why the enrichment step has a 120-minute deadline
(see [Database scan enrichment timeout](#database-scan-enrichment-timeout)). If
scans fail on that deadline against a large source, check per-model TPM
throttling before raising the timeout — more time does not help if you are being
throttled.

**OpenSearch Serverless has a cost and OCU floor.** The collection is
`VECTORSEARCH` type inside a `NEXTGEN` collection group, which requires
`standbyReplicas: ENABLED` (see `infra-tf/modules/foundation/storage/opensearch.tf`).
Standby replicas roughly double OCU consumption versus a single-AZ
configuration, and Serverless bills a minimum OCU allocation whether or not you
are querying — so an idle evaluation deployment still accrues cost here. This is
a durability/availability requirement of the collection group type, not a tunable
knob.

**Neptune runs a single provisioned instance, not Serverless.** One
`db.r8g.large` primary with no read replica, IAM (SigV4) auth, encryption at
rest, and 7-day backups. Deletion protection is enabled **only** when
`env = "prod"`. Two consequences for a `dev` deploy: there is no availability
guarantee from a second instance, and the cluster is deletable — so
`make destroy-00-network` (via `make down-all`) will remove the graph and its
data irreversibly.

**Neptune and OpenSearch dominate deploy time.** They, plus AgentCore Runtime
setup and cross-stack SSM waits, are why a fresh deploy takes ~1.5 hours. A
deploy that looks stuck is usually waiting on one of them — check
`aws cloudformation list-stacks` or the applicable module's log output before
intervening.

**Teardown is not symmetric with deploy.** AgentCore Runtime provisions ENIs
outside Terraform and holds them for up to 8 hours after runtime deletion,
blocking security-group deletion. VKG creates ECS services outside Terraform
(one per namespace, via the ontology-reload Lambda), and DataZone domains
need a force-delete. Budget for teardown taking longer than deploy, and see
[Tearing Down](#tearing-down).

**Per-namespace resources scale with tenant count.** VKG runs one ECS service
per namespace, created by the ontology-reload Lambda rather than Terraform.
Fargate task count, ENIs, and Cloud Map registrations therefore grow as
namespaces are added — relevant to the Fargate vCPU and ENI quotas in
[A.3](#a3-quotas-to-check-before-deploying), and the reason those quotas are
worth checking against your expected namespace count rather than against a
single-namespace evaluation.

Each of those services also has its own task-definition family,
`<prefix>-<env>-vkg-<namespaceId>`, registered by the reload Lambda. When it
starts an update or a provision, the Lambda deregisters the family's older
revisions, but keeps every revision a PRIMARY or ACTIVE deployment still uses
(the ECS circuit breaker rolls back to the last completed one) and any newer
revision a concurrent reload registered. So during a rollout a family can have
more than one ACTIVE revision. When the invocation runs low on time, the
Lambda stops the cleanup and leaves the rest for the next reload (log event
`task_defs_deregister_deferred`). Deleting a namespace deletes its service, its
revisions and its log groups. If the service delete fails, the revisions and log
groups are kept: the namespace delete ends in `DELETE_FAILED` and deletes them
when you retry it. `make down-all` does not deregister them: delete every namespace
first (the deletion pipeline cleans up each one), or deregister the
`<prefix>-<env>-vkg-*` families by hand after the destroy.

**VKG log groups.** Each service logs to `/ecs/<prefix>-<env>-vkg-<namespaceId>`.
The reload Lambda creates the group with 30-day retention before it registers a
revision, and ECS recreates it if it is missing when a task starts. A recreated
group has no retention until the next revision is registered. A service still on a
revision registered before log groups carried the deployment prefix logs to
`/ecs/vkg-<namespaceId>`, with no retention, until a reload with a new VKG image
registers a new revision. That reload also sets 30-day retention on the old
group, so its history, including logs older than 30 days, then expires.
Deleting a namespace deletes both groups, and their logs
are gone for good. `make down-all` deletes neither: the prefixed groups expire,
and you delete legacy groups that never got retention by hand.

A service at zero tasks stays there until something sets its desired count
again: a forced deployment keeps the count, and the CPU target-tracking policy
cannot scale out from zero. So when a reload or a sweep finds a service at zero,
the Lambda registers the service's auto scaling again with the settings it gets
at provision time (MinCapacity 1, MaxCapacity 3 and the CPU target-tracking
policy), which replaces any change made to them by hand, and then sets the
desired count to 1. That brings back a service someone scaled to zero by hand,
and one that a newer release scaled down before it was rolled back. The
`reload_triggered` log event then has `"scaled_up_from_zero": true` and
`"min_capacity_restored"`. If registering the auto scaling fails, the service
still gets its task, but MinCapacity stays 0, so the Lambda also emits
`ReloadFailed` and the reload alarm fires; the `autoscaling_failed` log event has
the error.

**Runtime-only services expand the IAM and regional surface.** The services in
[A.2](#a2-services-called-at-runtime-but-not-provisioned) — Athena, Glue, Lake
Formation, Textract, Redshift Data API, Secrets Manager — are not created by the
deploy but are called by it. Athena and Glue are exercised by any structured
source; Textract only by scanned-document ingestion; Redshift Data API only by
Redshift-backed sources. If you deploy to a region missing one of the services
you actually use, the failure appears at feature-use time rather than at deploy
time.

**`us-east-1` is always in the picture.** Even for a non-`us-east-1`
deployment: the CloudFront-scope WAF WebACL and the UI ACM certificate must
live in `us-east-1`, and ECR Public (build-time image pulls) is
`us-east-1`-only. See
[Cross-region and AZ constraints](#cross-region-and-az-constraints).

**Availability Zones matter, not just regions.** AgentCore Runtime and the
OpenSearch Serverless VPC endpoint support different AZ subsets within
`us-east-1`, so `stacks/00-network/locals.tf` pins the VPC to their
intersection. A service being listed as available in your region does not mean
it is available in every AZ of it.
