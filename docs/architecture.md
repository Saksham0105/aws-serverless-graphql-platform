# Architecture

![Architecture](architecture.png)

Source: [architecture.mmd](architecture.mmd) (Mermaid; re-render with
`docker run --rm -v "$PWD/docs:/data" minlag/mermaid-cli -i /data/architecture.mmd -o /data/architecture.png --scale 2`).

## Components

| Component | Service | Why |
|---|---|---|
| Frontend | S3 + CloudFront, or Amplify Hosting (`frontend_hosting`) | Lowest-cost way to serve a SPA globally. No servers, so you pay per request. Amplify is the switch-in when CloudFront is not enabled on the account |
| Authentication | Amazon Cognito user pool + hosted UI | Managed sign-up, email verification, password policy, MFA and token issuance; no user table or password hashing to own |
| Edge security | AWS WAF on CloudFront / the Amplify app | Rate limiting per IP plus AWS managed rule groups (common exploits, known bad inputs, IP reputation) |
| Public API | API Gateway **HTTP API** | About 70% cheaper than a REST API, and Lambda proxy integration is all we need |
| GraphQL Lambda | Node.js 22, arm64, in VPC | Handles queries directly (fast path) and proxies mutations to the private server |
| Subscriptions | API Gateway WebSocket API + Lambda + DynamoDB | Lambda cannot hold long-lived connections, so API Gateway owns the socket and DynamoDB stores subscriptions |
| Private GraphQL server | Apollo Server on ECS Fargate behind an **internal** ALB | Owns write-side business logic and validation. Not reachable from the internet |
| Database | RDS PostgreSQL 16 + RDS Proxy | Managed backups and patching. The proxy pools connections so Lambda bursts cannot exhaust `max_connections` |
| Config contract | SSM Parameter Store | Terraform publishes IDs and ARNs. Serverless and CI read them, so nothing is hard-coded twice |
| Secrets | Secrets Manager | DB credentials (rotated by RDS), internal service token, CloudFront origin secret |
| Observability | CloudWatch Logs, Metrics, Alarms, Dashboard + SNS | One place for every tier |

## Key design decisions

**1. Everything public goes through one CloudFront distribution.**
AWS WAF cannot attach to an API Gateway HTTP API directly. Routing `/graphql` through
CloudFront gives WAF coverage, one TLS certificate, and same-origin calls (so no CORS
configuration at all). CloudFront adds a secret `x-origin-verify` header and the Lambda
rejects requests without it, so the raw `execute-api` URL cannot bypass WAF.

*Hosting switch (`frontend_hosting = "cloudfront" | "amplify"`).* New AWS accounts can be
blocked from creating CloudFront distributions until AWS Support verifies them. The edge
module can then serve the SPA from **Amplify Hosting** instead, with the same contract:
`/graphql` is a reverse-proxy rewrite to the HTTP API (still same-origin, no CORS), SPA
routes rewrite to `index.html`, security and cache headers are Amplify custom headers, and
the same CLOUDFRONT-scope WAF web ACL is associated with the Amplify app. CI publishes the
build as an Amplify manual deployment instead of an S3 sync. The one gap: Amplify cannot add
the secret origin header, so that check is off (SSM `origin_verify_required = false`) and
a direct `execute-api` call is still stopped by the JWT authorizer and API throttling,
just not by WAF. Switching back is a one-line tfvars change plus `terraform apply`.

**2. Authenticate at the edge, authorize at the data.**
The SPA signs in with Cognito (authorization code + PKCE) and sends the access token as a
Bearer header. The HTTP API's **JWT authorizer** rejects missing or invalid tokens before
any Lambda runs, so anonymous traffic costs nothing. WebSockets cannot carry headers, so
`$connect` takes `?token=` and a small `wsAuthorizer` Lambda verifies it. Authorization is
enforced in the data layer: every task row carries `owner_sub`, every query and write is
scoped to the caller's `sub`, and a mutation on someone else's task returns `NOT_FOUND`
(indistinguishable from a missing id). The private Fargate server takes the caller's
identity from the Lambda, which is the only client able to reach it with the internal token.

**3. Queries and mutations take different paths on purpose.**
Reads go straight from Lambda to RDS Proxy (one hop, lowest latency). Writes go to the
private Fargate server, which owns validation and business rules. That keeps the
write model in one long-running service (easy to extend with background work, caches or
transactions) and demonstrates Lambda ↔ GraphQL server ↔ RDS integration.

**4. No application holds a database password.**
Lambda and ECS authenticate to RDS Proxy with **IAM tokens** (15-minute lifetime, signed
from the role). The proxy holds the real credentials from Secrets Manager. The
application connects as `app_user` (DML only). The RDS-managed admin password (rotated
every 7 days) is used only by the migration function.

**5. Terraform owns the platform and Serverless owns the functions.**
Terraform creates the long-lived resources (VPC, RDS, ECS, CloudFront, HTTP API, IAM) and
writes their identifiers to SSM. Serverless attaches routes to the Terraform-owned HTTP API
and reads VPC, subnet and secret IDs from SSM. Each tool does what it does best, and the
SSM namespace is the contract between them.

**6. Each tier rolls back on its own.**
Lambda (Serverless deployment timestamps), ECS (task definition revisions, circuit
breaker, alarms) and the frontend (versioned releases in S3) can each be rolled back
without touching the others. Migrations are additive (expand/contract), so code rollbacks
never need schema rollbacks.

## Network

| Subnet tier | Contents | Internet |
|---|---|---|
| Public (2 AZ) | NAT gateway only | IGW |
| Private (2 AZ) | Lambda ENIs, ECS tasks, internal ALB, RDS Proxy, RDS | Egress only, via NAT |

Security groups form a strict chain (every rule is explicit, see
[infra/modules/network/security_groups.tf](../infra/modules/network/security_groups.tf)):

```
lambda ──80──► internal ALB ──4000──► ecs tasks
lambda ──5432──► rds proxy ◄──5432── ecs tasks
rds proxy ──5432──► rds          (RDS accepts traffic from the proxy and nothing else)
lambda ──5432──► rds replica     (optional; read-only role, its own SG)
lambda, ecs ──443──► AWS APIs     (Secrets Manager, ECR, logs; via NAT or endpoints)
```

S3 and DynamoDB traffic uses free **gateway endpoints**, so it never crosses the NAT.
Interface endpoints (Secrets Manager, ECR, Logs) are one variable away
(`enable_interface_endpoints`) for fully egress-free subnets. VPC flow logs capture
rejected traffic.

## Cost profile (ap-south-1, idle)

| Item | Approx. monthly |
|---|---|
| NAT gateway (single) | $33 + data |
| RDS db.t4g.micro + 20 GB gp3 | $15 |
| RDS Proxy (2-vCPU minimum) | $22 |
| Fargate 2 × 0.25 vCPU / 0.5 GB | $18 |
| Internal ALB | $18 |
| WAF (ACL + 4 rules) | $9 |
| Lambda PC (1 × 512 MB arm64) | $5 |
| CloudFront, S3, API GW, Lambda, DynamoDB | ~$0 at demo traffic |

The knobs for a cheaper non-prod environment (no Proxy, 1 task, no WAF) and for a hardened
prod (Multi-AZ RDS, NAT per AZ, interface endpoints) are all Terraform variables.
