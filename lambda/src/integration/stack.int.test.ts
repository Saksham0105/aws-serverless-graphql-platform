/**
 * Integration test: a real PostgreSQL 16, the real GraphQL server (graphql-server/dist), and
 * the real Lambda handlers, migrations, SQL and grants. Run by scripts/integration-test.sh,
 * which starts the server first.
 *
 * Only the AWS adapters are swapped for local ones:
 *   - IAM token signer  -> the role's local password
 *   - Secrets Manager   -> values from the environment
 *   - DynamoDB fan-out  -> a spy, so the test can check who the event was sent to
 */
import pg from "pg";
import type { APIGatewayProxyEventV2, APIGatewayProxyStructuredResultV2, Context } from "aws-lambda";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

const t = vi.hoisted(() => {
  const need = (name: string) => {
    const v = process.env[name];
    if (!v) throw new Error(`${name} must be set (run scripts/integration-test.sh)`);
    return v;
  };
  const cfg = {
    host: process.env.DB_HOST ?? "localhost",
    port: Number(process.env.DB_PORT ?? 5432),
    database: process.env.DB_NAME ?? "bitcot",
    adminUser: process.env.PG_ADMIN_USER ?? "postgres",
    adminPassword: need("PG_ADMIN_PASSWORD"),
    appPassword: need("APP_USER_PASSWORD"),
    readerPassword: "reader-local-only",
    internalToken: need("INTERNAL_API_TOKEN"),
    originSecret: "origin-local-only",
  };
  // What the Lambda functions see in AWS, pointed at the local stack. The "replica" is the
  // same server, reached as the read-only role: routing, grants and fallback are what matter.
  Object.assign(process.env, {
    AWS_REGION: "ap-south-1",
    DB_SSL: "false",
    DB_PROXY_HOST: cfg.host,
    DB_REPLICA_HOST: cfg.host,
    DB_NAME: cfg.database,
    DB_ADMIN_USER: cfg.adminUser,
    DB_APP_USER: "app_user",
    DB_READER_USER: "app_reader",
    APP_USER_SECRET_ARN: "arn:local:app-user",
    INTERNAL_TOKEN_SECRET_ARN: "arn:local:internal-token",
    ORIGIN_VERIFY_SECRET_ARN: "arn:local:origin",
    GRAPHQL_SERVER_URL: need("GRAPHQL_SERVER_URL"),
  });
  const passwords: Record<string, string> = {
    [cfg.adminUser]: cfg.adminPassword,
    app_user: cfg.appPassword,
    app_reader: cfg.readerPassword,
  };
  const secrets: Record<string, string> = {
    "arn:local:app-user": JSON.stringify({ username: "app_user", password: cfg.appPassword }),
    "arn:local:internal-token": cfg.internalToken,
    "arn:local:origin": cfg.originSecret,
  };
  return { cfg, passwords, secrets, publish: vi.fn(async (_event: unknown, _ownerSub: string) => {}) };
});

vi.mock("@aws-sdk/rds-signer", () => ({
  Signer: class {
    constructor(private readonly opts: { username: string }) {}
    getAuthToken() {
      return Promise.resolve(t.passwords[this.opts.username]);
    }
  },
}));
vi.mock("../lib/secrets.js", () => ({
  getSecret: async (arn: string) => t.secrets[arn],
  getJsonSecret: async (arn: string) => JSON.parse(t.secrets[arn]),
}));
vi.mock("../lib/subscriptions.js", () => ({ publish: t.publish }));

import { handler as graphqlHandler } from "../handlers/graphql.js";
import { handler as migrateHandler } from "../handlers/migrate.js";

const ALICE = "sub-alice";
const BOB = "sub-bob";

function connect(user: string, password: string) {
  return new pg.Client({ host: t.cfg.host, port: t.cfg.port, database: t.cfg.database, user, password });
}

const admin = connect(t.cfg.adminUser, t.cfg.adminPassword);

/** Calls the Lambda handler exactly as API Gateway would after the JWT authorizer. */
async function gql(
  sub: string | undefined,
  query: string,
  variables: Record<string, unknown> = {},
  origin = t.cfg.originSecret,
) {
  const event = {
    version: "2.0",
    routeKey: "POST /graphql",
    rawPath: "/graphql",
    rawQueryString: "",
    headers: { "content-type": "application/json", "x-origin-verify": origin },
    requestContext: {
      http: { method: "POST", path: "/graphql", protocol: "HTTP/1.1", sourceIp: "127.0.0.1", userAgent: "vitest" },
      requestId: "it",
      routeKey: "POST /graphql",
      stage: "$default",
      ...(sub ? { authorizer: { jwt: { claims: { sub }, scopes: [] } } } : {}),
    },
    body: JSON.stringify({ query, variables }),
    isBase64Encoded: false,
  } as unknown as APIGatewayProxyEventV2;
  const res = (await graphqlHandler(event, {} as Context)) as APIGatewayProxyStructuredResultV2;
  return { status: res.statusCode, body: JSON.parse(res.body ?? "{}") };
}

const errorCode = (body: { errors?: { extensions?: { code?: string } }[] }) => body.errors?.[0]?.extensions?.code;

beforeAll(async () => {
  await admin.connect();
  // A clean schema on every run, so the migration assertions are deterministic.
  await admin.query("DROP TABLE IF EXISTS tasks, schema_migrations CASCADE");
});

afterAll(async () => {
  await admin.end();
});

describe("migrate Lambda", () => {
  it("applies every migration once, then is a no-op", async () => {
    expect(await migrateHandler()).toEqual({ ok: true, ran: ["001_create_tasks", "002_task_owner"] });
    expect(await migrateHandler()).toEqual({ ok: true, ran: [] });
    // app_reader has no password in AWS (IAM login only); give it one for the local stack.
    await admin.query(`ALTER ROLE app_reader WITH PASSWORD '${t.cfg.readerPassword}'`);
  });
});

describe("database least privilege", () => {
  it("app_user can change rows but not the schema", async () => {
    const c = connect("app_user", t.cfg.appPassword);
    await c.connect();
    try {
      await expect(c.query("CREATE TABLE intruder (id int)")).rejects.toThrow(/permission denied/);
      await expect(c.query("DROP TABLE tasks")).rejects.toThrow(/must be owner/);
      // The CHECK constraint backs up the application's validation.
      await expect(
        c.query("INSERT INTO tasks (title, owner_sub) VALUES ($1, $2)", ["x".repeat(201), ALICE]),
      ).rejects.toThrow(/check constraint/);
    } finally {
      await c.end();
    }
  });

  it("app_reader can only read", async () => {
    const c = connect("app_reader", t.cfg.readerPassword);
    await c.connect();
    try {
      await expect(c.query("SELECT count(*) FROM tasks")).resolves.toBeTruthy();
      await expect(
        c.query("INSERT INTO tasks (title, owner_sub) VALUES ('x', $1)", [ALICE]),
      ).rejects.toThrow(/permission denied/);
      await expect(c.query("DELETE FROM tasks")).rejects.toThrow(/permission denied/);
    } finally {
      await c.end();
    }
  });
});

describe("graphql Lambda -> Fargate GraphQL server -> PostgreSQL", () => {
  it("rejects requests that bypass CloudFront or carry no verified user", async () => {
    expect((await gql(ALICE, "{ tasks { id } }", {}, "wrong-origin-secret")).status).toBe(403);
    expect((await gql(undefined, "{ tasks { id } }")).status).toBe(401);
  });

  it("Amplify hosting mode skips the origin header but still requires a user", async () => {
    process.env.ORIGIN_VERIFY_REQUIRED = "false";
    try {
      expect((await gql(ALICE, "{ tasks { id } }", {}, "")).status).toBe(200);
      expect((await gql(undefined, "{ tasks { id } }", {}, "")).status).toBe(401);
    } finally {
      delete process.env.ORIGIN_VERIFY_REQUIRED;
    }
  });

  it("reports every hop healthy", async () => {
    const { body } = await gql(ALICE, "{ health { lambda database readReplica graphqlServer } }");
    expect(body.data.health).toEqual({ lambda: "ok", database: "ok", readReplica: "ok", graphqlServer: "ok" });
  });

  it("creates, reads, toggles and deletes a task, isolated per user", async () => {
    const created = await gql(ALICE, 'mutation { createTask(title: "integration task") { id title done } }');
    expect(created.body.errors).toBeUndefined();
    const task = created.body.data.createTask;
    expect(task).toMatchObject({ title: "integration task", done: false });

    // The event goes only to the owner's subscribers.
    expect(t.publish).toHaveBeenCalledWith({ type: "CREATED", task: expect.objectContaining({ id: task.id }) }, ALICE);

    // Reads (on the replica role) see the write; another user sees nothing.
    const aliceList = await gql(ALICE, "{ tasks { id } }");
    expect(aliceList.body.data.tasks.map((x: { id: string }) => x.id)).toContain(task.id);
    expect((await gql(BOB, "{ tasks { id } }")).body.data.tasks).toEqual([]);
    expect((await gql(BOB, "query($id: ID!) { task(id: $id) { id } }", { id: task.id })).body.data.task).toBeNull();

    // Another user cannot change or delete it, and cannot even tell that it exists.
    expect(errorCode((await gql(BOB, "mutation($id: ID!) { toggleTask(id: $id) { id } }", { id: task.id })).body)).toBe(
      "NOT_FOUND",
    );
    expect(errorCode((await gql(BOB, "mutation($id: ID!) { deleteTask(id: $id) { id } }", { id: task.id })).body)).toBe(
      "NOT_FOUND",
    );

    const toggled = await gql(ALICE, "mutation($id: ID!) { toggleTask(id: $id) { done } }", { id: task.id });
    expect(toggled.body.data.toggleTask.done).toBe(true);
    const deleted = await gql(ALICE, "mutation($id: ID!) { deleteTask(id: $id) { id } }", { id: task.id });
    expect(deleted.body.data.deleteTask.id).toBe(task.id);
    expect((await gql(ALICE, "{ tasks { id } }")).body.data.tasks).toEqual([]);
  });

  it("rejects invalid input at the GraphQL server", async () => {
    const { body } = await gql(ALICE, 'mutation { createTask(title: "   ") { id } }');
    expect(errorCode(body)).toBe("BAD_USER_INPUT");
  });

  it("sends reads to the read-only role", async () => {
    await gql(ALICE, "{ tasks { id } }");
    const { rows } = await admin.query("SELECT count(*)::int AS n FROM pg_stat_activity WHERE usename = 'app_reader'");
    expect(rows[0].n).toBeGreaterThan(0);
  });

  it("falls back to the primary when the replica is unavailable", async () => {
    await admin.query("ALTER ROLE app_reader NOLOGIN");
    await admin.query("SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = 'app_reader'");
    try {
      await gql(ALICE, 'mutation { createTask(title: "during replica outage") { id } }');
      const list = await gql(ALICE, "{ tasks { title } }");
      expect(list.body.errors).toBeUndefined();
      expect(list.body.data.tasks).toEqual([{ title: "during replica outage" }]);
      const health = await gql(ALICE, "{ health { database readReplica } }");
      expect(health.body.data.health).toEqual({ database: "ok", readReplica: "unreachable" });
    } finally {
      await admin.query("ALTER ROLE app_reader LOGIN");
    }
  });
});
