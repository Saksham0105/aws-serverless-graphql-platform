import { CognitoJwtVerifier } from "aws-jwt-verify";
import type { APIGatewayAuthorizerResult, APIGatewayRequestAuthorizerEvent } from "aws-lambda";
import { env, log } from "../lib/env.js";

// Created once per container. JWKS keys are fetched once and cached.
const verifier = CognitoJwtVerifier.create({
  userPoolId: env("COGNITO_USER_POOL_ID"),
  clientId: env("COGNITO_CLIENT_ID"),
  tokenUse: "access",
});

/**
 * WebSocket $connect authorizer. Browsers cannot set headers on a WebSocket handshake,
 * so the Cognito access token is passed as ?token=... and verified here (signature,
 * issuer, expiry, client id). On failure API Gateway refuses the upgrade with 401.
 */
export const handler = async (event: APIGatewayRequestAuthorizerEvent): Promise<APIGatewayAuthorizerResult> => {
  const token = event.queryStringParameters?.token;
  if (!token) throw new Error("Unauthorized");

  try {
    const claims = await verifier.verify(token);
    return {
      principalId: claims.sub,
      policyDocument: {
        Version: "2012-10-17",
        Statement: [{ Action: "execute-api:Invoke", Effect: "Allow", Resource: event.methodArn }],
      },
      context: { sub: claims.sub },
    };
  } catch (err) {
    log.warn("websocket token rejected", { reason: (err as Error).message });
    throw new Error("Unauthorized"); // the exact message API Gateway maps to 401
  }
};
