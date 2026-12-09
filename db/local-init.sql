-- Local-only schema bootstrap for docker-compose.
-- In AWS the migrate Lambda applies lambda/src/migrations.ts. Keep the two in sync.
CREATE TABLE IF NOT EXISTS tasks (
  id          BIGSERIAL PRIMARY KEY,
  title       TEXT        NOT NULL CHECK (char_length(title) BETWEEN 1 AND 200),
  done        BOOLEAN     NOT NULL DEFAULT false,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS tasks_created_at_idx ON tasks (created_at DESC);

ALTER TABLE tasks ADD COLUMN IF NOT EXISTS owner_sub TEXT;
CREATE INDEX IF NOT EXISTS tasks_owner_created_idx ON tasks (owner_sub, created_at DESC);
