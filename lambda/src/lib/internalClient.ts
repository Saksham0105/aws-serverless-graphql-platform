import { GraphQLError } from "graphql";
import { getSecret } from "./secrets.js";
import { env } from "./env.js";

/**
 * Calls the private GraphQL server on ECS Fargate through the *internal* ALB.
 * The ALB has no public IP and its security group only admits the Lambda security group;
 * the shared token (Secrets Manager) is a second, application-level check.
 */
export async function callGraphqlServer<T>(
  query: string,
  variables: Record<string, unknown> = {},
  userSub?: string,
  fetchImpl: typeof fetch = fetch,
): Promise<T> {
  const token = await getSecret(env("INTERNAL_TOKEN_SECRET_ARN"));
  const headers: Record<string, string> = { "content-type": "application/json", "x-internal-token": token };
  // The Cognito subject that API Gateway's JWT authorizer verified for this request.
  if (userSub) headers["x-user-sub"] = userSub;
  const res = await fetchImpl(`${env("GRAPHQL_SERVER_URL")}/graphql`, {
    method: "POST",
    headers,
    body: JSON.stringify({ query, variables }),
    signal: AbortSignal.timeout(5_000),
  });

  const body = (await res.json().catch(() => ({}))) as {
    data?: T;
    errors?: { message: string; extensions?: Record<string, unknown> }[];
  };

  // Surface downstream validation errors (e.g. BAD_USER_INPUT) to the client unchanged.
  if (body.errors?.length) {
    const [first] = body.errors;
    throw new GraphQLError(first.message, { extensions: first.extensions });
  }
  if (!res.ok || !body.data) {
    throw new GraphQLError("GraphQL server unavailable", {
      extensions: { code: "UPSTREAM_ERROR", status: res.status },
    });
  }
  return body.data;
}
