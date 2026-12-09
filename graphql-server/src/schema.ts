import { GraphQLError } from "graphql";

export const typeDefs = /* GraphQL */ `
  type Task {
    id: ID!
    title: String!
    done: Boolean!
    createdAt: String!
  }

  type ServerHealth {
    status: String!
    database: String!
    version: String!
  }

  type Query {
    tasks: [Task!]!
    task(id: ID!): Task
    health: ServerHealth!
  }

  type Mutation {
    createTask(title: String!): Task!
    toggleTask(id: ID!): Task!
    deleteTask(id: ID!): Task!
  }
`;

// Minimal interface so resolvers can be unit-tested with a fake database.
export interface Db {
  query<T = any>(text: string, params?: unknown[]): Promise<{ rows: T[] }>;
}

/**
 * Per-request context. `userSub` is the Cognito subject of the signed-in user. The public
 * GraphQL Lambda verified the JWT and forwards the subject over the private network
 * together with the internal token.
 */
export interface Context {
  userSub?: string;
}

interface TaskRow {
  id: number;
  title: string;
  done: boolean;
  created_at: Date;
}

const COLUMNS = "id, title, done, created_at";

const toTask = (r: TaskRow) => ({
  id: String(r.id),
  title: r.title,
  done: r.done,
  createdAt: new Date(r.created_at).toISOString(),
});

// "Not found" also covers "belongs to someone else", so we never reveal that another user's task exists.
const notFound = (id: string) =>
  new GraphQLError(`Task ${id} not found`, { extensions: { code: "NOT_FOUND" } });

export function requireUser(ctx: Context): string {
  if (!ctx.userSub) {
    throw new GraphQLError("Authentication required", { extensions: { code: "UNAUTHENTICATED" } });
  }
  return ctx.userSub;
}

export function validateTitle(raw: string): string {
  const title = raw.trim();
  if (title.length === 0 || title.length > 200) {
    throw new GraphQLError("Title must be between 1 and 200 characters", {
      extensions: { code: "BAD_USER_INPUT" },
    });
  }
  return title;
}

export function createResolvers(db: Db) {
  return {
    Query: {
      tasks: async (_: unknown, __: unknown, ctx: Context) => {
        const { rows } = await db.query<TaskRow>(
          `SELECT ${COLUMNS} FROM tasks WHERE owner_sub = $1 ORDER BY created_at DESC LIMIT 100`,
          [requireUser(ctx)],
        );
        return rows.map(toTask);
      },
      task: async (_: unknown, { id }: { id: string }, ctx: Context) => {
        const { rows } = await db.query<TaskRow>(
          `SELECT ${COLUMNS} FROM tasks WHERE id = $1 AND owner_sub = $2`,
          [id, requireUser(ctx)],
        );
        return rows[0] ? toTask(rows[0]) : null;
      },
      // Health is user-independent, so the platform can probe it without a user.
      health: async () => {
        let database = "ok";
        try {
          await db.query("SELECT 1");
        } catch {
          database = "unreachable";
        }
        return {
          status: database === "ok" ? "ok" : "degraded",
          database,
          version: process.env.APP_VERSION ?? "dev",
        };
      },
    },
    Mutation: {
      // The private server owns all writes: validation, business rules and ownership.
      createTask: async (_: unknown, { title }: { title: string }, ctx: Context) => {
        const { rows } = await db.query<TaskRow>(
          `INSERT INTO tasks (title, owner_sub) VALUES ($1, $2) RETURNING ${COLUMNS}`,
          [validateTitle(title), requireUser(ctx)],
        );
        return toTask(rows[0]);
      },
      toggleTask: async (_: unknown, { id }: { id: string }, ctx: Context) => {
        const { rows } = await db.query<TaskRow>(
          `UPDATE tasks SET done = NOT done WHERE id = $1 AND owner_sub = $2 RETURNING ${COLUMNS}`,
          [id, requireUser(ctx)],
        );
        if (!rows[0]) throw notFound(id);
        return toTask(rows[0]);
      },
      deleteTask: async (_: unknown, { id }: { id: string }, ctx: Context) => {
        const { rows } = await db.query<TaskRow>(
          `DELETE FROM tasks WHERE id = $1 AND owner_sub = $2 RETURNING ${COLUMNS}`,
          [id, requireUser(ctx)],
        );
        if (!rows[0]) throw notFound(id);
        return toTask(rows[0]);
      },
    },
  };
}
