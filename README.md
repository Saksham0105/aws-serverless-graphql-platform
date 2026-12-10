# Serverless GraphQL on AWS: React · Lambda · ECS Fargate · RDS

A production-style GraphQL platform on AWS: a React frontend on CloudFront or Amplify Hosting, TypeScript
Lambda functions for GraphQL queries, mutations and subscriptions, a **private** Apollo
GraphQL server on ECS Fargate, and PostgreSQL on RDS behind RDS Proxy. Terraform provisions it,
Serverless Framework v4 deploys the Lambdas, and GitHub Actions ships it with automated
testing, security scanning, smoke tests and automated rollback.

**Demo video:** [Loom walkthrough of the live deployment](https://www.loom.com/share/2eff1361c33f4eeb89cc400976276452). The AWS resources were deleted after the recording.

![Architecture](docs/architecture.png)

## How a request flows

| Operation | Path |
|---|---|
| Page load | Browser → CloudFront (+WAF) → private S3 bucket (Origin Access Control) |
| **Sign in** | Browser → Cognito hosted UI (OAuth2 authorization code + PKCE) → access token held in `sessionStorage` |
| **Query** | CloudFront → API Gateway HTTP API (**JWT authorizer**) → `graphql` Lambda → RDS Proxy (IAM token) → RDS, filtered by the caller's `sub` |
| **Mutation** | … → `graphql` Lambda → internal ALB → **Fargate GraphQL server** (validation, writes, ownership checks) → RDS Proxy → RDS, then the Lambda fans the event out to the owner's subscribers |
| **Subscription** | Browser ⇄ API Gateway WebSocket (`$connect` checked by the `wsAuthorizer` Lambda) → `subscriptions` Lambda → DynamoDB. Events are pushed by the `graphql` Lambda, only to the same user |
| Migrations | CI → `migrate` Lambda (inside the VPC) → RDS Proxy as admin |

## Repository layout

```
frontend/           React 19 + Vite SPA (Cognito PKCE login, same-origin /graphql, WebSocket live updates)
lambda/             Serverless Framework v4 service: graphql, subscriptions, wsAuthorizer and migrate functions (TypeScript)
graphql-server/     Apollo Server 5 on Express; Dockerfile for ECS Fargate
infra/
  bootstrap/        Remote-state bucket (run once)
  modules/          network · database · ecs-service · edge · auth · monitoring · cicd-iam
  envs/prod/        Composition root: wires the modules and publishes config to SSM
scripts/            Deploy, smoke-test, alarm-bake and rollback helpers used by CI
.github/workflows/  ci.yml · deploy.yml · rollback.yml
docs/               Architecture, deployment, security, CI/CD, database, operations
docker-compose.yml  Local Postgres + GraphQL server
```

## Documentation

| Topic | Document |
|---|---|
| Architecture and design decisions | [docs/architecture.md](docs/architecture.md) |
| **How to deploy and test** | [docs/deployment.md](docs/deployment.md) |
| IAM policies and security configuration | [docs/security.md](docs/security.md) |
| CI/CD pipeline steps and configuration | [docs/cicd.md](docs/cicd.md) |
| Database setup and security practices | [docs/database.md](docs/database.md) |
| Monitoring, scaling and rollback strategy | [docs/operations.md](docs/operations.md) |

## Quick start (local)

```bash
docker compose up --build            # Postgres + private GraphQL server on :4000
curl -s localhost:4000/graphql -H 'content-type: application/json' \
     -H 'x-internal-token: local-dev-token' -H 'x-user-sub: alice' \
     -d '{"query":"{ tasks { id title done } }"}'

cd lambda && npm ci && npm test       # Lambda unit tests
cd frontend && npm ci && npm test     # frontend unit tests

# Integration: Lambda handlers -> GraphQL server -> PostgreSQL (what CI runs)
docker run -d --name it-pg -p 5433:5432 -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=bitcot postgres:16-alpine
DB_PORT=5433 PG_ADMIN_PASSWORD=pw scripts/integration-test.sh
```

## Requirement coverage

| Assessment requirement | Implementation |
|---|---|
| React frontend, cost-optimised, caching, access control, SSL | S3 + CloudFront (PriceClass_200) or Amplify Hosting (one tfvars switch, for accounts without CloudFront access), OAC-only bucket, immutable hashed assets / no-cache `index.html`, ACM or CloudFront TLS, WAF, security headers. **User access control: Cognito login (PKCE, optional TOTP MFA), JWT authorizer on HTTP and WebSocket APIs, per-user data isolation** |
| Multiple TypeScript Lambdas for queries, mutations and subscriptions via SAM/Serverless | `graphql`, `subscriptions`, `wsAuthorizer` and `migrate` functions with Serverless Framework v4, esbuild, arm64, one IAM role per function |
| Private GraphQL server on Fargate with IAM roles | Private subnets, internal ALB, separate execution and task roles, token auth, read-only root filesystem, non-root user |
| RDS in a private subnet, connected to Lambda and Fargate | PostgreSQL 16, private subnets, SG chain `app → proxy → db`, RDS Proxy with IAM auth |
| CI/CD with GitHub Actions, testing before production | Unit tests, typecheck, npm audit, **integration tests on a real PostgreSQL** (Lambda handlers → GraphQL server → DB), Trivy (image + IaC), tflint, shellcheck → optional approval gate → deploy → smoke test → alarm bake |
| CloudWatch logs, metrics and alarms | Structured JSON logs, 20+ alarms (errors, latency, throttles, invocations, DB connections…), dashboard, SNS email |
| IAM access control | GitHub OIDC (no keys), deploy role scoped by resource, CloudFormation execution role fenced to `bitcot-api-*`, least-privilege runtime roles |
| Secrets Manager + GitHub Actions | All secrets read at runtime from Secrets Manager. CI holds no AWS secrets, only non-secret IDs from SSM |
| Auto scaling (Lambda, ECS, RDS) | Lambda provisioned-concurrency target tracking (switched on automatically when the account's concurrency quota allows it; see Challenges), ECS CPU + request-count target tracking with Spot burst, RDS storage autoscaling + an optional read replica that serves the Lambda read path (SELECT-only IAM role, automatic fallback to the primary) |
| Automated rollback | CloudFormation auto-rollback, `serverless rollback` on failed smoke test or alarm, ECS circuit breaker + alarm rollback, versioned frontend releases, manual rollback workflow |

## Challenges and how they were solved

The platform was deployed to a brand-new AWS account, which hit several account-level limits. Each one was solved without dropping a requirement.

| Challenge | What happened | Solution |
|---|---|---|
| **CloudFront not available on the new account** | Creating the CloudFront distribution was blocked until AWS verifies the account | Added a `frontend_hosting` switch (`cloudfront` or `amplify`). The live deployment uses **Amplify Hosting**, with the same WAF, security headers, caching rules and a same-origin `/graphql` proxy. The CloudFront + S3 path stays in the code and can be switched back with one variable |
| **Free plan blocked RDS Proxy and backups** | The account's free plan rejected RDS Proxy and backup retention | Upgraded the account to a paid plan so the database setup matches production practice: RDS Proxy, 7-day automated backups, encryption and forced TLS |
| **Lambda concurrency quota of 10** | New accounts get 10 concurrent executions instead of 1,000, so reserving provisioned concurrency failed the deploy | Terraform reads the account quota and publishes a concurrency profile to SSM. Serverless loads `standard` (provisioned concurrency + autoscaling) or `low-quota` (on-demand only). On a normal account the full autoscaling setup comes back automatically |
| **GitHub OIDC trust failed** | The repository uses GitHub's immutable OIDC subject format (`owner@id/repo@id`), so the standard `repo:owner/repo` trust policy denied access | Made the subject prefix configurable (`github_oidc_subject_prefix`), so the CI role still trusts only this repository's `main` branch and `production` environment |
| **Read replica vs. managed master password** | AWS does not allow a PostgreSQL read replica when the master password is managed by Secrets Manager | Chose security: the password stays managed and rotated in Secrets Manager, and the replica stays off. The replica code is ready (`db_create_read_replica`). See [docs/database.md](docs/database.md) |
| **Frontend deploy permissions on Amplify** | The CI role was denied `amplify:CreateDeployment` | Added least-privilege Amplify permissions scoped to the `main` branch, its jobs and its deployments only |
