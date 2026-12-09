/**
 * Forward-only, additive ("expand / contract") migrations. Because every migration is
 * backwards compatible with the previous app version, rolling back the code never
 * requires rolling back the schema.
 */
export const migrations: { id: string; sql: string }[] = [
  {
    id: "001_create_tasks",
    sql: `
      CREATE TABLE IF NOT EXISTS tasks (
        id          BIGSERIAL PRIMARY KEY,
        title       TEXT        NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
        done        BOOLEAN     NOT NULL DEFAULT false,
        created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
      );
      CREATE INDEX IF NOT EXISTS tasks_created_at_idx ON tasks (created_at DESC);
    `,
  },
  {
    // Expand-only: a nullable column plus an index. Rows created before auth simply belong to nobody.
    id: "002_task_owner",
    sql: `
      ALTER TABLE tasks ADD COLUMN IF NOT EXISTS owner_sub TEXT;
      CREATE INDEX IF NOT EXISTS tasks_owner_created_idx ON tasks (owner_sub, created_at DESC);
    `,
  },
];
