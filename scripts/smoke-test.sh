#!/usr/bin/env bash
# End-to-end smoke test through the real public path:
#   CDN (CloudFront or Amplify) -> WAF -> API Gateway -> Lambda -> (RDS Proxy -> RDS) and (internal ALB -> Fargate)
#
# usage: SMOKE_TOKEN=<cognito access token> smoke-test.sh <base-url> [expected-graphql-server-version]
set -euo pipefail

BASE="${1:?base url required}"
EXPECTED_VERSION="${2:-}"
: "${SMOKE_TOKEN:?SMOKE_TOKEN (Cognito access token) required}"

gql() {
  curl -fsS --retry 5 --retry-delay 3 --retry-all-errors --max-time 15 \
    -X POST "${BASE}/graphql" -H 'content-type: application/json' \
    -H "authorization: Bearer ${SMOKE_TOKEN}" -d "$1"
}

echo "==> unauthenticated requests are rejected at the edge (API Gateway JWT authorizer)"
status=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X POST "${BASE}/graphql" \
  -H 'content-type: application/json' -d '{"query":"{ tasks { id } }"}')
[[ "$status" == "401" ]] || { echo "::error::expected 401 without a token, got ${status}"; exit 1; }

echo "==> health"
health=$(gql '{"query":"{ health { lambda database readReplica graphqlServer graphqlServerVersion region } }"}')
echo "$health"
# readReplica is "disabled" when none is provisioned; when one exists it must be reachable.
jq -e '.data.health | .lambda == "ok" and .database == "ok" and .graphqlServer == "ok"
  and (.readReplica == "ok" or .readReplica == "disabled")' <<<"$health" >/dev/null \
  || { echo "::error::health check failed"; exit 1; }

if [[ -n "$EXPECTED_VERSION" ]]; then
  jq -e --arg v "$EXPECTED_VERSION" '.data.health.graphqlServerVersion == $v' <<<"$health" >/dev/null \
    || { echo "::error::GraphQL server is not running version ${EXPECTED_VERSION}"; exit 1; }
fi

echo "==> write path (create -> toggle -> delete)"
id=$(gql '{"query":"mutation { createTask(title: \"ci-smoke-test\") { id } }"}' | jq -er '.data.createTask.id')
gql "{\"query\":\"mutation { toggleTask(id: \\\"${id}\\\") { done } }\"}" | jq -e '.data.toggleTask.done == true' >/dev/null
gql "{\"query\":\"mutation { deleteTask(id: \\\"${id}\\\") { id } }\"}" | jq -e --arg id "$id" '.data.deleteTask.id == $id' >/dev/null

echo "==> input validation is enforced"
gql '{"query":"mutation { createTask(title: \"   \") { id } }"}' | jq -e '.errors[0].extensions.code == "BAD_USER_INPUT"' >/dev/null

if [[ "${CHECK_FRONTEND:-true}" == "true" ]]; then
  echo "==> frontend is served"
  page=$(curl -fsS --max-time 15 "${BASE}/")
  grep -q '<div id="root">' <<<"$page"
fi

echo "smoke test passed"
