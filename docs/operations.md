# Monitoring, scaling and rollback

## Monitoring

Module: [infra/modules/monitoring](../infra/modules/monitoring/main.tf). Every alarm notifies
the SNS topic `bitcot-prod-alerts` (encrypted with a CMK) on **ALARM and on recovery (OK)**.
Email subscribers are set with `alert_emails`.

### Alarms

| Tier | Alarm | Threshold |
|---|---|---|
| Lambda (each function: graphql, subscriptions, wsAuthorizer, migrate) | Errors | ≥ 1 in 5 min (a *rejected* token is not an error; the alarm means the authorizer itself is broken) |
| Lambda (graphql, subscriptions) | Throttles | ≥ 1 in 5 min |
| Lambda graphql | Duration p95 | > 3 s for 10 min |
| Lambda graphql | Invocations (traffic spike) | > 5000 in 5 min |
| API Gateway | 5xx | ≥ 5 in 5 min |
| API Gateway | Latency p95 | > 3 s for 10 min |
| ECS | CPU / memory | > 85% for 10 min |
| ALB → ECS | Unhealthy targets | ≥ 1 for 3 min |
| ALB → ECS | Target response time p95 | > 1 s for 10 min |
| ALB → ECS | Target 5xx (**also drives ECS auto-rollback**) | ≥ 5/min for 2 min |
| RDS | CPU | > 80% for 10 min |
| RDS | **DatabaseConnections** | > 60 (t4g.micro max ≈ 80) |
| RDS | Free storage / freeable memory | < 2 GiB / < 100 MiB |
| RDS Proxy | Client connections | > 500 |
| Cost | AWS Budget | 80% actual, 100% forecast of $50/month |

### Logs

| Source | Log group | Retention |
|---|---|---|
| Lambda (structured JSON) | `/aws/lambda/bitcot-api-prod-*` | 30 days |
| GraphQL server | `/ecs/bitcot-prod/graphql-server` | 30 days |
| API Gateway access logs (JSON) | `/aws/apigateway/bitcot-prod-http` | 30 days |
| PostgreSQL (slow queries, connections) | `/aws/rds/instance/bitcot-prod-postgres/postgresql` | RDS default |
| VPC flow logs (REJECT) | `/vpc/bitcot-prod/flow-logs` | 14 days |

Example Logs Insights query (Lambda errors):
```
fields @timestamp, msg, err | filter level = "error" | sort @timestamp desc | limit 50
```

Also enabled: X-Ray tracing on Lambda, Container Insights on the ECS cluster, Enhanced
Monitoring on RDS, and WAF metrics per rule. The **dashboard** `bitcot-prod` shows all tiers on one screen.

## Scaling strategy

| Tier | Mechanism | Configuration |
|---|---|---|
| Lambda | On-demand concurrency, plus **provisioned concurrency managed by Application Auto Scaling** (target tracking at 70% utilization) | min 1, max 5 warm instances. Traffic above that scales on demand ([pc-autoscaling.yml](../lambda/resources/pc-autoscaling.yml)) |
| API Gateway | Throttling as back-pressure | 100 rps steady, 200 burst |
| ECS Fargate | Target tracking on **CPU 60%** and **500 requests/task/min** | 2–6 tasks; scale-out 60 s, scale-in 180 s cooldown |
| ECS cost | Capacity providers | `base` on FARGATE (on-demand), scale-out weighted 3:1 to FARGATE_SPOT |
| RDS connections | RDS Proxy pooling | Bounded pool, so Lambda bursts queue instead of exhausting the DB |
| RDS storage | Storage autoscaling | 20 → 100 GiB |
| RDS reads | Read replica (`db_create_read_replica`). The graphql Lambda sends its queries there and falls back to the primary | Off by default. Turn on if CPU or read latency alarms trend up. Alarms: replica lag > 30 s, replica CPU > 80% |
| RDS compute | Vertical (instance class variable) | Change `db_instance_class`, applied in the maintenance window |

Design notes: classic RDS read replicas cannot be auto-scaled; Aurora Serverless v2 would be the
migration path for automatic compute scaling. The ECS minimum of 2 keeps one task per AZ.

## Rollback strategy

| Layer | Automatic | Manual |
|---|---|---|
| CloudFormation (Serverless) | Failed stack update → CloudFormation restores the previous stack | n/a |
| Lambda | Smoke test or alarm bake fails → `serverless rollback --timestamp <previous>` | Rollback workflow, `component=lambda` |
| ECS | **Deployment circuit breaker** (tasks fail to start or become healthy) and **CloudWatch alarm rollback** (5xx after deploy). The pipeline also reverts to the recorded task definition if verification fails | Rollback workflow, `component=ecs` |
| Frontend | Smoke test fails → previous release republished from `releases/<sha>/` | Rollback workflow, `component=frontend` |
| Database | Migrations are additive, so no schema rollback is needed for a code rollback | PITR restore (7 days) for data incidents |

### Runbook: an alarm fires after a deploy

1. Open the dashboard and check which tier is red.
2. If the deploy pipeline is still running, the automated rollback is already in progress (see the run summary).
3. If the release passed verification but is wrong: *Actions → Rollback* for the affected tier.
4. Use Logs Insights on the tier's log group to find the cause. Fix forward through a PR.
