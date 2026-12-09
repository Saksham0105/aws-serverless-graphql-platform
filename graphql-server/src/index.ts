import { timingSafeEqual } from "node:crypto";
import express, { type NextFunction, type Request, type Response } from "express";
import { ApolloServer } from "@apollo/server";
import { expressMiddleware } from "@as-integrations/express5";
import { createPool } from "./db.js";
import { createResolvers, typeDefs, type Context } from "./schema.js";

const PORT = Number(process.env.PORT ?? 4000);
const INTERNAL_TOKEN = process.env.INTERNAL_API_TOKEN ?? "";
const isProd = process.env.NODE_ENV === "production";

if (!INTERNAL_TOKEN) throw new Error("INTERNAL_API_TOKEN must be set");

const pool = createPool();

// Defence in depth: the server sits in private subnets behind an internal ALB whose
// security group only admits the Lambda security group. A shared token from
// Secrets Manager additionally proves the caller is our backend.
function requireInternalToken(req: Request, res: Response, next: NextFunction) {
  const given = Buffer.from(req.header("x-internal-token") ?? "");
  const expected = Buffer.from(INTERNAL_TOKEN);
  if (given.length !== expected.length || !timingSafeEqual(given, expected)) {
    res.status(401).json({ errors: [{ message: "Unauthorized" }] });
    return;
  }
  next();
}

const server = new ApolloServer<Context>({
  typeDefs,
  resolvers: createResolvers(pool),
  introspection: !isProd,
  // Do not leak stack traces to callers in production.
  includeStacktraceInErrorResponses: !isProd,
});
await server.start();

const app = express();
app.disable("x-powered-by");

// ALB target-group health check. It does not need the token and does not touch the DB,
// so a slow database does not make ECS kill healthy tasks.
app.get("/healthz", (_req, res) => {
  res.json({ status: "ok" });
});

app.use(
  "/graphql",
  requireInternalToken,
  express.json({ limit: "100kb" }),
  expressMiddleware(server, {
    // Trusted only because requireInternalToken already proved the caller is our Lambda.
    context: async ({ req }) => ({ userSub: req.header("x-user-sub") || undefined }),
  }),
);

const httpServer = app.listen(PORT, () => {
  console.log(JSON.stringify({ level: "info", msg: "graphql-server listening", port: PORT }));
});

// ECS sends SIGTERM before stopping a task (deployments, scale-in): drain cleanly.
process.on("SIGTERM", async () => {
  console.log(JSON.stringify({ level: "info", msg: "SIGTERM received, draining" }));
  httpServer.close();
  await server.stop();
  await pool.end();
  process.exit(0);
});
