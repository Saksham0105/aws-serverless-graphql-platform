# Deploying and testing

## Prerequisites

- AWS account and an admin identity for the **one-time** platform setup (`aws configure` or SSO)
- Terraform ≥ 1.10, AWS CLI v2, Node.js 22, Docker
- A GitHub repository (this code) and a free Serverless Framework account
  (v4 needs an access key: `serverless login`, then *Settings → Access Keys*)

## 1. Bootstrap remote state (once per account)

```bash
cd infra/bootstrap
terraform init && terraform apply        # creates bitcot-tfstate-<account-id>
```

The state bucket is versioned, encrypted, TLS-only and private. Locking uses S3 native
lock files (`use_lockfile`), so no DynamoDB table is needed.

## 2. Provision the platform

```bash
cd infra/envs/prod
cp backend.hcl.example backend.hcl                 # set the bucket name from step 1
cp terraform.tfvars.example terraform.tfvars       # set github_repository and alert_emails
terraform init -backend-config=backend.hcl
terraform plan -out tfplan && terraform apply tfplan
```

Outputs to note: `github_actions_role_arn`, `frontend_url`, `dashboard_url`, `cognito_hosted_ui_url`.
Confirm the SNS subscription email that AWS sends to `alert_emails`.

### Users

Terraform creates the Cognito user pool, the hosted UI domain, the web app client (callback
`<frontend_url>/`) and a CI-only smoke-test user. Pick how real users get accounts:

- **Self sign-up** (default for the demo): `allow_self_signup = true`. *Create account* on the
  sign-in page goes to the hosted UI and verifies the email with a code.
- **Invite only**: `allow_self_signup = false`, then
  `aws cognito-idp admin-create-user --user-pool-id <id> --username user@example.com --user-attributes Name=email,Value=user@example.com Name=email_verified,Value=true`.
  Cognito emails a temporary password, and the user sets a new one at first sign-in.

To sign in from a local dev server, add `http://localhost:5173/` to `extra_auth_callback_urls`.

> ECS tasks fail to start until the first pipeline run pushes an image (Terraform
> references a `bootstrap` tag that does not exist yet). This is expected.

### Frontend hosting: CloudFront (default) or Amplify Hosting

If `terraform apply` fails with *"Your account must be verified before you can add new
CloudFront resources"*, set `frontend_hosting = "amplify"` in `terraform.tfvars` and apply
again. The site is then served at `https://main.<app-id>.amplifyapp.com` (the `frontend_url`
output) and the pipeline deploys to Amplify automatically (it reads the mode from SSM). After
AWS Support enables CloudFront, set it back to `cloudfront` and apply.

### Optional: custom domain on an external DNS provider (e.g. Netlify)

CloudFront hosting only.


1. Set `domain_name = "app.example.com"` in `terraform.tfvars`.
2. `terraform apply -target=module.edge.aws_acm_certificate.this`
3. `terraform output acm_validation_records`: add that CNAME in Netlify DNS.
4. `terraform apply`. It waits for validation, then attaches the certificate and alias to CloudFront.
5. In Netlify DNS add `CNAME app → <cloudfront_domain_name>`.

The apex and any other records of the domain are not touched.

## 3. Configure GitHub

| Where | Name | Value |
|---|---|---|
| Settings → Environments | `production` | Optional: add yourself as a **required reviewer** to get a manual deploy approval gate |
| Settings → Variables | `AWS_DEPLOY_ROLE_ARN` | `terraform output github_actions_role_arn` |
| Settings → Variables | `AWS_REGION` | `ap-south-1` |
| Settings → Secrets | `SERVERLESS_ACCESS_KEY` | Serverless Framework access key |

No AWS access keys are stored anywhere: GitHub exchanges its OIDC token for short-lived
credentials, and the role trust only allows this repository's `main` branch and `production`
environment.

**Lambda concurrency quota:** new AWS accounts can have a Lambda concurrency limit of 10,
which leaves no room for provisioned concurrency. Check it with
`aws lambda get-account-settings --query AccountLimit.ConcurrentExecutions`. If it is 10,
either request an increase (Service Quotas → Lambda → Concurrent executions) or set
`graphqlProvisionedConcurrency: 0` and `graphqlPcAutoscaling: none` in `lambda/serverless.yml`.

## 4. Deploy

Push to `main` (or run **Deploy** manually). The pipeline runs CI, waits for approval, then
deploys the backend and the frontend. See [cicd.md](cicd.md). The run summary shows the
deployed version and the rollback targets it recorded.

## 5. Test

**Automated**: `SMOKE_TOKEN=$(scripts/get-smoke-token.sh) scripts/smoke-test.sh https://<frontend-url>`
(the pipeline runs it on every deploy; `scripts/load-ssm-env.sh` must be sourced first) checks:
- that a request **without a token is rejected (401)** by the JWT authorizer
- the health of every hop (Lambda, RDS via Proxy, Fargate server, and the deployed version)
- create, toggle and delete through the real public path
- that input validation is enforced
- that the SPA is served

**Manual**:
1. Open the frontend URL, choose *Create account* (or sign in with an invited user).
2. Open it in a **second window** as the same user. Add, toggle and delete tasks in one, and
   watch them appear live in the other (the subscription feed).
3. Sign in as a **different user** in a private window: the list is empty, and the first
   user's live events do not appear (per-user isolation).
4. The health bar shows each tier. *Re-check* re-runs the end-to-end health query.
5. Security checks:
   ```bash
   # No token: rejected by the API Gateway JWT authorizer before any Lambda runs
   curl -s -o /dev/null -w '%{http_code}\n' -X POST https://<frontend-url>/graphql \
        -H 'content-type: application/json' -d '{"query":"{ tasks { id } }"}'      # 401
   # Direct API Gateway access with a valid token is still blocked (no CloudFront origin secret)
   curl -s -X POST https://<api-id>.execute-api.ap-south-1.amazonaws.com/graphql \
        -H "authorization: Bearer $TOKEN" \
        -H 'content-type: application/json' -d '{"query":"{ tasks { id } }"}'      # 403
   # The GraphQL server is not reachable from the internet. Its ALB DNS resolves to private IPs only
   ```
6. Observe: CloudWatch dashboard `bitcot-prod`, log groups `/aws/lambda/bitcot-api-prod-*`
   and `/ecs/bitcot-prod/graphql-server`.

## Local development

```bash
docker compose up --build        # Postgres + GraphQL server (same Dockerfile as prod)
cd frontend && DEV_API_TARGET=https://<frontend-url> \
  VITE_COGNITO_DOMAIN=<cognito_hosted_ui_url> VITE_COGNITO_CLIENT_ID=<web client id> \
  npm run dev                    # UI against a deployed API (needs the localhost callback URL above)
```

Without the `VITE_COGNITO_*` variables, the UI shows "Cognito is not configured" on the sign-in screen.
The local GraphQL server trusts the `x-user-sub` header (in production only the Lambda can
reach it), so curl it as any user, as shown in the README.

## Teardown

```bash
cd lambda && npx serverless remove --stage prod
cd infra/envs/prod
terraform apply -var protect_resources=false     # lifts deletion protection
terraform destroy
```

Remove the Serverless stack first: it attaches routes to the Terraform-owned HTTP API.
Its VPC-attached Lambdas also leave ENIs that AWS releases asynchronously (this can take
up to ~20 minutes), and security group deletion waits for them.
