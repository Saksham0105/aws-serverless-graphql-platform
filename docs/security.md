# IAM and security configuration

## Identity map

| Principal | Role | Can do | Cannot do |
|---|---|---|---|
| GitHub Actions | `bitcot-prod-gha-deploy` (OIDC) | Read `/bitcot/prod/*` SSM; push to *one* ECR repo; register task definitions and update *one* ECS service; sync *two* buckets; invalidate *one* distribution; deploy the `bitcot-api-prod` CloudFormation stack; invoke `bitcot-api-prod-*` functions; read the *smoke-test user* secret and call `AdminInitiateAuth` on *one* user pool | Create IAM roles, touch other stacks, read any other secret, access the DB, manage Cognito users |
| CloudFormation (on behalf of Serverless) | `bitcot-prod-cfn-exec` | Manage Lambda, API Gateway, DynamoDB, log groups and IAM roles, **only** with the `bitcot-api-prod-*` prefix | Anything outside that name fence |
| `graphql` Lambda | `bitcot-api-prod-graphql` | `rds-db:connect` as `app_user` through the proxy and as `app_reader` (SELECT only) on the read replica; read the internal token and origin secret; scan or query the subscriptions table; post to WebSocket connections | Admin DB access, other secrets |
| `subscriptions` Lambda | `bitcot-api-prod-subscriptions` | Put, query and delete in the subscriptions table; post to its own WebSocket API | VPC, DB, secrets |
| `wsAuthorizer` Lambda | `bitcot-api-prod-wsAuthorizer` | Write its own logs (JWT verification uses the public JWKS) | Everything else |
| `migrate` Lambda | `bitcot-api-prod-migrate` | `rds-db:connect` as admin; read the `app_user` secret (to create the role) | Anything else |
| ECS agent | `bitcot-prod-ecs-execution` | Pull from ECR, write logs, inject the internal token secret | n/a |
| GraphQL server | `bitcot-prod-ecs-task` | `rds-db:connect` as `app_user` | Everything else |
| RDS Proxy | `bitcot-prod-rds-proxy` | Read the two DB credential secrets (KMS decrypt via Secrets Manager only) | n/a |

Policies: [cicd-iam](../infra/modules/cicd-iam/main.tf) ·
[ecs-service](../infra/modules/ecs-service/main.tf) ·
[database](../infra/modules/database/main.tf) ·
[serverless.yml](../lambda/serverless.yml) (function roles).

**Why two CI roles?** The deploy role can only *pass* the CloudFormation execution role. A
compromised workflow therefore cannot run `iam:CreateRole` for an arbitrary admin role; it
can only ask CloudFormation for resources inside the `bitcot-api-prod-*` fence.

**OIDC trust** is pinned to `aud = sts.amazonaws.com` and
`sub ∈ {repo:<owner/repo>:ref:refs/heads/main, repo:<owner/repo>:environment:production}`.
Forks and other branches cannot assume it.

## End-user authentication (Cognito)

| Layer | Control |
|---|---|
| Sign-in | Cognito user pool, hosted UI, **authorization code + PKCE** (no client secret in the SPA, no implicit flow). Email is the username and must be verified. Passwords need 12+ characters with mixed classes. TOTP MFA is optional per user. Self sign-up is a Terraform switch (`allow_self_signup`) |
| Tokens | Access token 60 min, refresh token 7 days, stored in `sessionStorage` (cleared when the tab closes). Sign-out calls Cognito `/logout`. The CSP `connect-src` allows only the app origin and the Cognito domain |
| HTTP API | API Gateway **JWT authorizer** checks issuer, audience (web + CI clients), signature and expiry *before* Lambda runs: unauthenticated calls cost nothing and return 401 |
| WebSocket | Browsers cannot set headers on WebSockets, so the token goes in `?token=`. The `wsAuthorizer` Lambda verifies it with `aws-jwt-verify` (cached JWKS) and passes `sub` to `$connect` |
| Data isolation | Every row has `owner_sub`. Lambda reads filter on it; the Fargate server receives the caller's `sub` (only from the Lambda, behind the internal token) and scopes every update and delete with `AND owner_sub = $2`. Another user's id returns `NOT_FOUND`, so ids cannot be probed. Subscription events fan out only to the owner's connections (DynamoDB GSI `byOwner`) |
| CI smoke user | A dedicated user whose random password lives in Secrets Manager. A separate CI app client allows *only* `ADMIN_USER_PASSWORD_AUTH`, which needs IAM, so the password alone is useless from the internet. CI masks the token in logs |

## Secrets

| Secret | Created by | Consumed by | How |
|---|---|---|---|
| RDS admin credentials | RDS (`manage_master_user_password`) and **rotated automatically** | RDS Proxy | Proxy auth config |
| `app_user` credentials | Terraform (`random_password`) | RDS Proxy; migrate Lambda (to set the role password) | Proxy auth / SDK at runtime |
| Internal service token | Terraform | ECS (task definition `secrets`), graphql Lambda (SDK, cached 5 min) | Never in env files or images |
| CloudFront origin secret | Terraform | CloudFront custom header, graphql Lambda | Compared in constant time |
| Smoke-test user credentials | Terraform (`random_password`) | `scripts/get-smoke-token.sh` in CI | Exchanged for a 15-minute access token; the token is masked |

**GitHub holds no AWS secrets.** The only repository secret is the Serverless Framework
licence key. Everything the pipeline needs (bucket names, ARNs, IDs) is non-secret and read
from SSM at run time. Secret *values* are resolved by the workloads themselves. The one
exception is the smoke-test user, which CI reads to obtain a token for the post-deploy test.

Terraform state contains generated secrets. It lives in a private, encrypted, versioned,
TLS-only bucket.

## Network and edge

- Workloads, the ALB, RDS Proxy and RDS are all in **private subnets**. Only the NAT is public.
- An explicit security-group chain (see [architecture.md](architecture.md#network)). The default SG is locked to no rules.
- The internal ALB drops invalid headers, and only the Lambda SG can reach it.
- CloudFront: HTTPS-only (HTTP→HTTPS redirect), TLS 1.2+ with a custom certificate, HSTS (preload),
  CSP, `X-Frame-Options: DENY`, `nosniff` and referrer policy.
- WAF: per-IP rate limit (1000 requests / 5 min), AWS managed rules (Common, Known Bad Inputs, IP reputation).
- API Gateway throttling (100 rps steady, burst 200) protects Lambda, RDS Proxy and account concurrency.
- The S3 bucket is readable only by this CloudFront distribution (OAC + `AWS:SourceArn`).
- Amplify hosting mode: the same headers come from Amplify custom headers and the WAF web ACL is
  associated with the Amplify app. The origin-verify header check is off because Amplify cannot
  add it, so the API's own controls (JWT authorizer, throttling) cover direct `execute-api` calls.
  The CI role then gets `amplify:CreateDeployment/StartDeployment/GetJob` on that branch only,
  instead of S3 and CloudFront permissions.
- WebSocket `$connect` checks the `Origin` header against the frontend URL.

## Workload hardening

- Container: multi-stage build, non-root `node` user, read-only root filesystem, no
  npm/npx/yarn in the runtime image, `apk upgrade` at build, healthcheck.
- ECR: immutable tags (git SHA), scan-on-push, lifecycle policy.
- Apollo: introspection and stack traces disabled in production, 100 KB body limit.
- SQL: parameterised queries everywhere, and a DB-level `CHECK` constraint mirrors app validation.

## Supply chain (CI)

`npm audit` (production deps, high+) · Trivy image scan (fixable HIGH/CRITICAL fail the
build, **before** push) · Trivy IaC scan · tflint (AWS ruleset) · shellcheck · actionlint-clean workflows.

### Accepted risks ([.trivyignore](../.trivyignore))

| Finding | Decision |
|---|---|
| S3 buckets use SSE-S3, not a CMK | Contents are build artifacts or public site files; CMKs add cost and OAC key-policy coupling for no real confidentiality gain |
| Internal ALB listener is HTTP | VPC-internal, private subnets, SG-restricted, token-authenticated. Internal TLS needs ACM Private CA (~$400/month). It is the first upgrade if compliance requires encryption in transit inside the VPC |
