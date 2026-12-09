import pg from "pg";
import { getPool } from "../lib/db.js";
import { getJsonSecret } from "../lib/secrets.js";
import { env, log } from "../lib/env.js";
import { migrations } from "../migrations.js";

/**
 * Runs the schema migrations from inside the VPC. RDS sits in private subnets, so the
 * CI runner cannot reach it: the pipeline invokes this function after deploying.
 *
 * It connects as the admin user (IAM auth through RDS Proxy) and:
 *   1. applies pending migrations under an advisory lock, so two deploys cannot race;
 *   2. ensures the least-privilege `app_user` role (DML only) used by Lambda and ECS;
 *   3. ensures the `app_reader` role (SELECT only, IAM login) used on the read replica.
 */
export const handler = async () => {
  const client = await getPool(env("DB_ADMIN_USER")).connect();
  try {
    await client.query("SELECT pg_advisory_lock(727001)");
    await client.query(`CREATE TABLE IF NOT EXISTS schema_migrations (
      id TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now())`);

    const { rows } = await client.query<{ id: string }>("SELECT id FROM schema_migrations");
    const applied = new Set(rows.map((r) => r.id));
    const ran: string[] = [];

    for (const m of migrations) {
      if (applied.has(m.id)) continue;
      await client.query("BEGIN");
      try {
        await client.query(m.sql);
        await client.query("INSERT INTO schema_migrations (id) VALUES ($1)", [m.id]);
        await client.query("COMMIT");
        ran.push(m.id);
      } catch (err) {
        await client.query("ROLLBACK");
        throw err;
      }
    }

    await ensureAppUser(client);
    await ensureReaderUser(client);
    log.info("migrations complete", { ran, total: migrations.length });
    return { ok: true, ran };
  } finally {
    await client.query("SELECT pg_advisory_unlock(727001)").catch(() => {});
    client.release();
  }
};

async function ensureAppUser(client: pg.PoolClient) {
  const { username, password } = await getJsonSecret<{ username: string; password: string }>(
    env("APP_USER_SECRET_ARN"),
  );
  const user = client.escapeIdentifier(username);
  const pass = client.escapeLiteral(password);
  const db = client.escapeIdentifier(env("DB_NAME"));

  const { rowCount } = await client.query("SELECT 1 FROM pg_roles WHERE rolname = $1", [username]);
  await client.query(
    rowCount
      ? `ALTER ROLE ${user} WITH LOGIN PASSWORD ${pass}`
      : `CREATE ROLE ${user} WITH LOGIN PASSWORD ${pass}`,
  );
  // Least privilege: read and write rows only, with no DDL, no other databases and no superuser.
  await client.query(`GRANT CONNECT ON DATABASE ${db} TO ${user}`);
  await client.query(`GRANT USAGE ON SCHEMA public TO ${user}`);
  await client.query(`GRANT SELECT, INSERT, UPDATE, DELETE ON tasks TO ${user}`);
  await client.query(`GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO ${user}`);
}

/**
 * `app_reader`: SELECT only, used by the graphql Lambda on the read replica. Roles and
 * grants replicate from the primary, so creating it here makes it exist on every replica.
 * It has no password: it can log in only with an IAM token (the `rds_iam` role).
 * `app_user` cannot get `rds_iam` because RDS Proxy logs it in with a password.
 */
async function ensureReaderUser(client: pg.PoolClient) {
  const name = env("DB_READER_USER");
  const user = client.escapeIdentifier(name);
  const db = client.escapeIdentifier(env("DB_NAME"));

  const { rowCount } = await client.query("SELECT 1 FROM pg_roles WHERE rolname = $1", [name]);
  if (!rowCount) await client.query(`CREATE ROLE ${user} WITH LOGIN`);
  const iam = await client.query("SELECT 1 FROM pg_roles WHERE rolname = 'rds_iam'");
  if (iam.rowCount) await client.query(`GRANT rds_iam TO ${user}`); // absent outside RDS (CI, local)
  await client.query(`GRANT CONNECT ON DATABASE ${db} TO ${user}`);
  await client.query(`GRANT USAGE ON SCHEMA public TO ${user}`);
  await client.query(`GRANT SELECT ON tasks TO ${user}`);
}
