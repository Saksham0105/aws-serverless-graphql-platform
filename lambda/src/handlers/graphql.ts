import { timingSafeEqual } from "node:crypto";
import { ApolloServer } from "@apollo/server";
import {
  handlers,
  startServerAndCreateLambdaHandler,
} from "@as-integrations/aws-lambda";
import type { APIGatewayProxyEventV2, APIGatewayProxyResultV2, Context } from "aws-lambda";
import { typeDefs, type Task, type TaskEvent, type TaskEventType } from "../lib/schema.js";
import { getPool, getReplicaPool, readQuery, replicaEnabled } from "../lib/db.js";
import { callGraphqlServer } from "../lib/internalClient.js";
import { publish } from "../lib/subscriptions.js";
import { getSecret } from "../lib/secrets.js";
import { env, log } from "../lib/env.js";

interface TaskRow {
  id: number;
  title: string;
  done: boolean;
  created_at: Date;
}

const toTask = (r: TaskRow): Task => ({
  id: String(r.id),
  title: r.title,
  done: r.done,
  createdAt: new Date(r.created_at).toISOString(),
});

const TASK_FIELDS = "id title done createdAt";

/** Request context: the Cognito subject verified by the API Gateway JWT authorizer. */
export interface GqlContext {
  userSub: string;
}

/** Mutations go through the private server, which owns validation, writes and ownership; the event is then fanned out. */
async function mutate(
  ctx: GqlContext,
  field: "createTask" | "toggleTask" | "deleteTask",
  signature: string,
  variables: Record<string, unknown>,
  eventType: TaskEventType,
): Promise<Task> {
  const args = Object.keys(variables).map((k) => `${k}: $${k}`).join(", ");
  const data = await callGraphqlServer<Record<string, Task>>(
    `mutation(${signature}) { ${field}(${args}) { ${TASK_FIELDS} } }`,
    variables,
    ctx.userSub,
  );
  const task = data[field];
  const event: TaskEvent = { type: eventType, task };
  // A failed fan-out must never fail the write the user already committed.
  await publish(event, ctx.userSub).catch((err) => log.error("publish failed", { err: String(err) }));
  return task;
}

export const resolvers = {
  Query: {
    // Reads go straight to the database (the low-latency path), scoped to the caller: the read
    // replica when one exists, otherwise the primary through RDS Proxy.
    tasks: async (_: unknown, __: unknown, ctx: GqlContext) => {
      const { rows } = await readQuery<TaskRow>(
        "SELECT id, title, done, created_at FROM tasks WHERE owner_sub = $1 ORDER BY created_at DESC LIMIT 100",
        [ctx.userSub],
      );
      return rows.map(toTask);
    },
    task: async (_: unknown, { id }: { id: string }, ctx: GqlContext) => {
      const { rows } = await readQuery<TaskRow>(
        "SELECT id, title, done, created_at FROM tasks WHERE id = $1 AND owner_sub = $2",
        [id, ctx.userSub],
      );
      return rows[0] ? toTask(rows[0]) : null;
    },
    health: async () => {
      const [database, readReplica, server] = await Promise.all([
        getPool()
          .query("SELECT 1")
          .then(() => "ok")
          .catch((err) => (log.error("db health failed", { err: String(err) }), "unreachable")),
        replicaEnabled()
          ? getReplicaPool()
              .query("SELECT 1")
              .then(() => "ok")
              .catch((err) => (log.error("replica health failed", { err: String(err) }), "unreachable"))
          : Promise.resolve("disabled"),
        callGraphqlServer<{ health: { status: string; version: string } }>(
          "{ health { status version } }",
        )
          .then((d) => d.health)
          .catch((err) => (log.error("server health failed", { err: String(err) }), null)),
      ]);
      return {
        lambda: "ok",
        database,
        readReplica,
        graphqlServer: server?.status ?? "unreachable",
        graphqlServerVersion: server?.version ?? null,
        region: env("AWS_REGION"),
      };
    },
  },
  Mutation: {
    createTask: (_: unknown, v: { title: string }, ctx: GqlContext) =>
      mutate(ctx, "createTask", "$title: String!", v, "CREATED"),
    toggleTask: (_: unknown, v: { id: string }, ctx: GqlContext) => mutate(ctx, "toggleTask", "$id: ID!", v, "UPDATED"),
    deleteTask: (_: unknown, v: { id: string }, ctx: GqlContext) => mutate(ctx, "deleteTask", "$id: ID!", v, "DELETED"),
  },
};

const server = new ApolloServer<GqlContext>({
  typeDefs,
  resolvers,
  introspection: process.env.STAGE !== "prod",
  includeStacktraceInErrorResponses: false,
});

/** The JWT authorizer has already rejected missing, expired or forged tokens, so the claims here are trusted. */
export function userSubFrom(event: APIGatewayProxyEventV2): string | undefined {
  const claims = (event.requestContext as { authorizer?: { jwt?: { claims?: Record<string, unknown> } } }).authorizer
    ?.jwt?.claims;
  return typeof claims?.sub === "string" ? claims.sub : undefined;
}

const apolloHandler = startServerAndCreateLambdaHandler(
  server,
  handlers.createAPIGatewayProxyEventV2RequestHandler(),
  { context: async ({ event }) => ({ userSub: userSubFrom(event)! }) },
);

/**
 * The API is only meant to be reached through CloudFront (which carries WAF and caching).
 * CloudFront injects a secret `x-origin-verify` header; direct calls to the
 * execute-api URL are rejected here. Amplify Hosting cannot add the header, so
 * with that hosting mode the check is off (ORIGIN_VERIFY_REQUIRED=false) and the
 * JWT authorizer plus API throttling are the API's protection.
 */
async function fromCloudFront(event: APIGatewayProxyEventV2): Promise<boolean> {
  if (process.env.ORIGIN_VERIFY_REQUIRED === "false") return true;
  const arn = process.env.ORIGIN_VERIFY_SECRET_ARN;
  if (!arn) return true; // not enforced (e.g. local tests)
  const expected = Buffer.from(await getSecret(arn));
  const given = Buffer.from(event.headers["x-origin-verify"] ?? "");
  return given.length === expected.length && timingSafeEqual(given, expected);
}

export const handler = async (
  event: APIGatewayProxyEventV2,
  context: Context,
): Promise<APIGatewayProxyResultV2> => {
  if (!(await fromCloudFront(event))) {
    log.warn("rejected request without valid origin header", { sourceIp: event.requestContext.http.sourceIp });
    return { statusCode: 403, body: JSON.stringify({ message: "Forbidden" }) };
  }
  // Defence in depth: never run a resolver without a verified user, even if the route were misconfigured.
  if (!userSubFrom(event)) {
    return { statusCode: 401, body: JSON.stringify({ message: "Unauthorized" }) };
  }
  return apolloHandler(event, context, () => {}) as Promise<APIGatewayProxyResultV2>;
};
