# Database setup and security practices

Module: [infra/modules/database](../infra/modules/database/main.tf)

## Topology

```
Lambda (app_user, IAM token) ─┐
ECS task (app_user, IAM token) ┼──► RDS Proxy (TLS required) ──► RDS PostgreSQL 16 (primary)
migrate Lambda (admin, IAM) ──┘        pools connections            private subnets
                                                                     │ async replication
graphql Lambda reads (app_reader, IAM token, TLS) ─────────────────► RDS read replica (optional)
```

| Setting | Value | Reason |
|---|---|---|
| Engine | PostgreSQL 16, `db.t4g.micro` (Graviton) | Cost-effective; RDS Proxy supports it |
| Placement | DB subnet group across 2 private subnets, `publicly_accessible = false` | No route from the internet |
| Security group | Primary: ingress 5432 **only from the RDS Proxy SG**. Replica: its own SG, ingress only from the Lambda SG | Writes cannot bypass the proxy; the replica is read-only by role and by network |
| Encryption at rest | `storage_encrypted = true` (KMS) | Also covers snapshots and replicas |
| Encryption in transit | `rds.force_ssl = 1`, proxy `require_tls = true`, clients verify certificates | No plaintext connections accepted |
| Storage | gp3, 20 GiB with **storage autoscaling** to 100 GiB | Grows without downtime |
| Backups | 7-day PITR, backup window 01:30–02:30 IST, `copy_tags_to_snapshot` | Restore to any second in the window |
| Maintenance | Sunday window, auto minor upgrades | Patched without manual work |
| Protection | `deletion_protection` and a final snapshot (variable `protect_resources`) | Safe against accidental destroy |
| Logs | `postgresql` and `upgrade` logs exported to CloudWatch; slow queries > 500 ms; connections logged | Troubleshooting and auditing |
| Monitoring | Enhanced Monitoring (60 s OS metrics) and CloudWatch alarms (CPU, connections, storage, memory) | See [operations.md](operations.md) |
| HA | `multi_az` variable (synchronous standby) | Off for the demo (2× cost), on for prod |
| Read scaling | `db_create_read_replica` variable: a replica that the graphql Lambda actually reads from, with automatic fallback to the primary | See [Read replica](#read-replica) |

## Credentials and least privilege

| DB role | Purpose | Password lives in | Who can use it |
|---|---|---|---|
| `dbadmin` | Owner, migrations | Secrets Manager, **managed and rotated by RDS** | migrate Lambda only (IAM `rds-db:connect`) |
| `app_user` | Application | Secrets Manager (Terraform-generated) | graphql Lambda and the ECS task (IAM `rds-db:connect`) |
| `app_reader` | Reads on the replica | **None**: IAM login only (`rds_iam`) | graphql Lambda (IAM `rds-db:connect` on the replica) |

- `app_user` has `CONNECT`, `USAGE` on `public`, and `SELECT/INSERT/UPDATE/DELETE` on the
  application table plus sequence usage. It has no DDL, no superuser and no other databases.
- Applications never see a password. They sign a 15-minute IAM token
  (`@aws-sdk/rds-signer`), and the proxy authenticates them against the IAM policy
  `arn:aws:rds-db:<region>:<acct>:dbuser:<proxy-id>/app_user`.
- Rotating the admin password needs no deploy, because the proxy re-reads the secret.

## RDS Proxy

- Lambda scales out to many concurrent containers, each with its own connection. The proxy
  multiplexes them onto a bounded pool (90% of `max_connections`) and queues bursts
  (`connection_borrow_timeout = 30s`) instead of failing them.
- The Lambda pool size is 1 per container, and connections are reused across warm invocations.
- Failover to a Multi-AZ standby is faster through the proxy, because it keeps client connections open.

## Read replica

Turn it on with `db_create_read_replica = true` and `terraform apply`. Nothing else changes:
Terraform publishes the replica's endpoint and resource id to SSM, and the next Lambda deploy
picks them up (both are `none` while there is no replica).

> **AWS constraint: managed master password vs. replica.** RDS for PostgreSQL rejects
> `CreateDBInstanceReadReplica` when the source instance uses `manage_master_user_password`
> ("Creating read replicas for source instance with engine postgres where
> ManageMasterUserPassword is enabled is not supported"). This platform keeps the
> RDS-managed, auto-rotated master secret, so the replica stays off by default. Enabling it
> means moving the admin credential to a Terraform-owned Secrets Manager secret with a
> rotation Lambda first. That trade is only worth it once read load actually needs it, and at
> that point Aurora PostgreSQL (managed secrets plus replica auto scaling) is the better target.
- **Where reads go.** The `tasks` and `task` queries run on the replica; mutations and
  everything in the Fargate server stay on the primary. RDS Proxy cannot target a non-Aurora
  replica, so the Lambda connects to it directly with a pool of 1 per container.
- **Least privilege.** Reads use `app_reader`: `SELECT` only, no password, IAM login only.
  `app_user` cannot use IAM login on the instance, because RDS Proxy signs it in with a password.
- **Failure handling.** If the replica cannot be reached, reads fall back to the primary and
  a warning is logged. `health.readReplica` reports `unreachable`, which fails the post-deploy smoke test.
- **Replication lag.** Asynchronous, normally under a second. The UI applies the result of each
  mutation locally and does not re-read the list, so users never see their own write disappear.
  The `rds-replica-lag-high` alarm fires above 30 s.
- **Scaling limits.** Classic RDS cannot auto-scale replicas. Capacity is added by resizing
  the replica or adding replicas. Aurora PostgreSQL with replica auto scaling is the upgrade
  path when reads need to scale automatically.

## Migrations

[lambda/src/migrations.ts](../lambda/src/migrations.ts), applied by the `migrate` function:
- Forward-only and additive (expand/contract), so the previous app version always works
  with the new schema and code rollbacks never need schema rollbacks.
- `pg_advisory_lock` stops two deploys from migrating at the same time. Each migration runs
  in its own transaction and is recorded in `schema_migrations`.
- Idempotently creates and refreshes `app_user`, `app_reader` and their grants.
- Runs inside the VPC, invoked by CI, so the database never needs to be reachable from GitHub.

## Data integrity

Parameterised queries only. A table-level `CHECK (char_length(title) BETWEEN 1 AND 200)`
backs up the application validation in the Fargate server.
