import pg from "pg";
import { Signer } from "@aws-sdk/rds-signer";
import { env, log } from "./env.js";

const pools = new Map<string, pg.Pool>();

function iamPool(host: string, user: string): pg.Pool {
  const key = `${host}/${user}`;
  let pool = pools.get(key);
  if (pool) return pool;

  const port = Number(process.env.DB_PORT ?? 5432);
  const signer = new Signer({ hostname: host, port, username: user, region: env("AWS_REGION") });
  pool = new pg.Pool({
    host,
    port,
    user,
    database: env("DB_NAME"),
    // A fresh 15-minute IAM token for every new physical connection.
    password: () => signer.getAuthToken(),
    // Proxy: Amazon public CA. Replica: RDS CA, trusted through NODE_EXTRA_CA_CERTS (see serverless.yml).
    ssl: process.env.DB_SSL === "false" ? false : { rejectUnauthorized: true }, // false only in CI/local
    max: 1, // one container handles one request at a time
    idleTimeoutMillis: 60_000,
    connectionTimeoutMillis: 5_000,
  });
  // An idle connection can die (DB restart, failover, replica recreated). Without a listener
  // pg's 'error' event would crash the process; the pool simply opens a new connection next time.
  pool.on("error", (err) => log.warn("idle database connection lost", { host, user, err: String(err) }));
  pools.set(key, pool);
  return pool;
}

/**
 * Primary database, through RDS **Proxy** with IAM authentication:
 *  - The proxy multiplexes thousands of short-lived Lambda connections onto a small
 *    pool of DB connections, so a traffic spike cannot exhaust max_connections.
 *  - No DB password exists in Lambda: rds-db:connect in the IAM role allows a
 *    15-minute token to be signed instead.
 * The pool is created outside the handler so warm invocations reuse the connection.
 */
export function getPool(user = env("DB_APP_USER")): pg.Pool {
  return iamPool(env("DB_PROXY_HOST"), user);
}

/** True when Terraform created a read replica (`db_create_read_replica = true`). */
export function replicaEnabled(): boolean {
  const host = process.env.DB_REPLICA_HOST;
  return !!host && host !== "none";
}

/**
 * Read replica, connected directly (RDS Proxy cannot target a non-Aurora replica) as
 * `app_reader`, a SELECT-only role that can log in with IAM tokens and nothing else.
 */
export function getReplicaPool(): pg.Pool {
  return iamPool(env("DB_REPLICA_HOST"), env("DB_READER_USER"));
}

/**
 * Runs a read-only query on the replica when one exists, so read traffic scales out
 * without loading the primary. If the replica is unavailable (failure, maintenance,
 * being recreated), the read falls back to the primary: replicas add capacity, never
 * a new way to fail.
 */
export async function readQuery<R extends pg.QueryResultRow>(
  text: string,
  values: unknown[] = [],
): Promise<pg.QueryResult<R>> {
  if (replicaEnabled()) {
    try {
      return await getReplicaPool().query<R>(text, values);
    } catch (err) {
      log.warn("replica read failed, falling back to primary", { err: String(err) });
    }
  }
  return getPool().query<R>(text, values);
}
