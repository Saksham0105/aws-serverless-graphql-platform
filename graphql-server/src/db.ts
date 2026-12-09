import pg from "pg";
import { Signer } from "@aws-sdk/rds-signer";

/**
 * In AWS the server connects to RDS Proxy with IAM authentication: no database
 * password exists in the container. Each new connection gets a fresh token, which is valid for 15 minutes.
 * Locally (docker-compose) it falls back to a plain password.
 */
export function createPool(): pg.Pool {
  const host = required("DB_HOST");
  const port = Number(process.env.DB_PORT ?? 5432);
  const user = required("DB_USER");
  const useIam = process.env.DB_AUTH !== "password";

  const signer = useIam
    ? new Signer({ hostname: host, port, username: user, region: required("AWS_REGION") })
    : undefined;

  const pool = new pg.Pool({
    host,
    port,
    user,
    database: required("DB_NAME"),
    // pg calls this for every new physical connection, so IAM tokens never go stale.
    password: signer ? () => signer.getAuthToken() : required("DB_PASSWORD"),
    // The RDS Proxy certificate is issued by Amazon's public CA, so verification uses the default trust store.
    ssl: process.env.DB_SSL === "false" ? false : { rejectUnauthorized: true },
    max: Number(process.env.DB_POOL_MAX ?? 5),
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 5_000,
  });
  // An idle connection can die (DB restart or failover). Without a listener, pg's 'error'
  // event would crash the server; the pool simply opens a new connection next time.
  pool.on("error", (err) =>
    console.warn(JSON.stringify({ level: "warn", msg: "idle database connection lost", err: String(err) })),
  );
  return pool;
}

function required(name: string): string {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required env var ${name}`);
  return value;
}
