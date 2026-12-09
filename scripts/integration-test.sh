#!/usr/bin/env bash
# Integration test of the whole application path, without AWS:
#   Lambda handlers -> GraphQL server (built from graphql-server/) -> PostgreSQL 16
# with the real migrations, grants, SQL and per-user isolation. Only the AWS adapters
# (IAM token signer, Secrets Manager, DynamoDB fan-out) are replaced in the test itself.
#
# needs: npm ci done in lambda/ and graphql-server/, and an empty PostgreSQL 16 reachable at
#        DB_HOST:DB_PORT (default localhost:5432) with superuser PG_ADMIN_USER / PG_ADMIN_PASSWORD.
# local: docker run -d --name it-pg -p 5433:5432 -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=bitcot postgres:16-alpine
#        DB_PORT=5433 PG_ADMIN_PASSWORD=pw scripts/integration-test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

random() { node -e 'process.stdout.write(require("crypto").randomBytes(16).toString("hex"))'; }

export DB_HOST="${DB_HOST:-localhost}"
export DB_PORT="${DB_PORT:-5432}"
export DB_NAME="${DB_NAME:-bitcot}"
export PG_ADMIN_USER="${PG_ADMIN_USER:-postgres}"
: "${PG_ADMIN_PASSWORD:?PG_ADMIN_PASSWORD required}"
export PG_ADMIN_PASSWORD
# Fresh throw-away credentials for every run.
APP_USER_PASSWORD="it-$(random)"
INTERNAL_API_TOKEN="it-$(random)"
export APP_USER_PASSWORD INTERNAL_API_TOKEN
SERVER_PORT="${SERVER_PORT:-4100}"
export GRAPHQL_SERVER_URL="http://127.0.0.1:${SERVER_PORT}"

echo "==> build the GraphQL server"
(cd graphql-server && npm run build --silent)

echo "==> start it as app_user (password auth and no TLS: the local stand-ins for IAM auth and the proxy)"
server_log=$(mktemp)
DB_USER=app_user DB_PASSWORD="$APP_USER_PASSWORD" DB_AUTH=password DB_SSL=false \
  PORT="$SERVER_PORT" NODE_ENV=test APP_VERSION=integration \
  node graphql-server/dist/index.js >"$server_log" 2>&1 &
server_pid=$!
cleanup() {
  status=$?
  kill "$server_pid" 2>/dev/null || true
  if [[ $status -ne 0 ]]; then echo "---- GraphQL server log ----"; cat "$server_log"; fi
  rm -f "$server_log"
}
trap cleanup EXIT

curl -fsS --retry 30 --retry-connrefused --retry-delay 1 "${GRAPHQL_SERVER_URL}/healthz" >/dev/null

echo "==> run the integration tests"
cd lambda
npx vitest run --config vitest.integration.config.mts
