# CI/CD pipeline

Workflows live in [.github/workflows](../.github/workflows).

## `ci.yml`: every pull request, and stage 1 of every deploy

| Job | Steps | Fails the build when |
|---|---|---|
| Test · graphql-server / lambda / frontend (matrix) | `npm ci` → `npm audit --omit=dev --audit-level=high` → typecheck → unit tests (Vitest) → build | Any test, type error or high-severity dependency |
| Integration · Lambda → GraphQL server → PostgreSQL | PostgreSQL 16 service container → build and start the real GraphQL server → run the real Lambda handlers against it ([scripts/integration-test.sh](../scripts/integration-test.sh)). Only the AWS adapters (IAM signer, Secrets Manager, DynamoDB) are stand-ins | Migrations not applied or not idempotent; a role with more privileges than it should have; one user can see or change another user's data; validation not enforced; reads not routed to the read-only role or no fallback to the primary |
| Container build + CVE scan | Buildx (GitHub Actions layer cache) → Trivy | Fixable HIGH/CRITICAL CVEs |
| Terraform | `fmt -check` → `init -backend=false` + `validate` → tflint (AWS ruleset) → Trivy IaC | Formatting, invalid config, lint, unaccepted misconfiguration |
| Shellcheck | Every script in `scripts/` | Shell bugs |

CI needs no AWS credentials, so it is safe to run on fork PRs.

## `deploy.yml`: push to `main`

```
CI ──► backend [approval: production environment] ──► frontend
```

### Backend job

1. **OIDC → AWS**, load `/bitcot/prod/*` from SSM.
2. **Record rollback targets**: the current Serverless deployment timestamp and the current ECS task definition.
3. Build the image → **Trivy scan** → push `ecr:<git-sha>` (immutable).
4. `serverless deploy` (esbuild bundles TS, CloudFormation change set with automatic stack rollback if any resource fails).
5. Invoke the **migrate** Lambda. Migrations run inside the VPC because CI cannot reach RDS (and should not).
6. **ECS rolling deploy** ([scripts/ecs-deploy.sh](../scripts/ecs-deploy.sh)): new revision from the latest Terraform-shaped one, with only the image and `APP_VERSION` swapped. It waits for `rolloutState=COMPLETED` and fails if ECS rolled back.
7. **Smoke test** through CloudFront and WAF ([scripts/smoke-test.sh](../scripts/smoke-test.sh)), including a check that the Fargate server reports the new git SHA. It signs in as the dedicated smoke-test Cognito user ([scripts/get-smoke-token.sh](../scripts/get-smoke-token.sh)), and first asserts that an unauthenticated call gets 401.
8. **Bake**: 3 minutes watching the error/5xx/unhealthy-target alarms ([scripts/check-alarms.sh](../scripts/check-alarms.sh)).
9. **On any failure**: `serverless rollback --timestamp <recorded>` and an ECS update back to the recorded task definition.

### Frontend job

1. Read the WebSocket URL from the Serverless stack outputs and the Cognito domain and web client id from SSM, then build with Vite.
2. Archive the build to `s3://<artifacts>/frontend/releases/<sha>/`.
3. Publish ([scripts/deploy-frontend.sh](../scripts/deploy-frontend.sh)): hashed assets get
   `immutable, max-age=1y`, `index.html` gets `no-cache`, then only `/index.html` and `/` are invalidated.
4. Smoke test. On success, mark `frontend/current = <sha>`. **On failure**, republish the previous release.

### Configuration and secrets in GitHub Actions

| Kind | Where it lives | Example |
|---|---|---|
| Repository **variables** (not secret) | Settings → Variables | `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION` |
| Repository **secret** | Settings → Secrets | `SERVERLESS_ACCESS_KEY` (the only one) |
| Platform config (not secret) | SSM `/bitcot/prod/*`, loaded into `SSM_*` env vars by [load-ssm-env.sh](../scripts/load-ssm-env.sh) | bucket names, ECS cluster, Cognito pool and client ids |
| Runtime secrets | Secrets Manager, read by the workloads | DB credentials, internal token, origin secret |
| Smoke-test token | Fetched per run from Secrets Manager + Cognito, then `::add-mask::` | never stored |

### Guard rails

- `concurrency: deploy-production`: deploys are serialised and never cancelled halfway.
- The `production` environment needs reviewer approval before any AWS change.
- Every job writes a summary (version, rollback targets, URL) to the run page.

## `rollback.yml`: manual, one click

*Actions → Rollback → Run workflow*. Pick `lambda`, `ecs` or `frontend` and optionally a
target (deployment timestamp, task definition revision or release SHA). If you leave the
target empty, it goes back one version. The smoke test runs afterwards.

## Infrastructure changes

Terraform is applied by an operator (`plan` → review → `apply`). CI enforces format,
validity, lint and security of every change. Running `apply` from CI would need a separate,
more privileged role; it is deliberately kept out of the application pipeline's blast radius.
