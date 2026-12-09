import { beforeAll, describe, expect, it, vi } from "vitest";
import type { APIGatewayProxyEventV2, APIGatewayRequestAuthorizerEvent } from "aws-lambda";

const verify = vi.fn();
vi.mock("aws-jwt-verify", () => ({ CognitoJwtVerifier: { create: () => ({ verify }) } }));

beforeAll(() => {
  process.env.COGNITO_USER_POOL_ID = "ap-south-1_test";
  process.env.COGNITO_CLIENT_ID = "client";
  process.env.CONNECTIONS_TABLE = "table";
});

const authEvent = (token?: string) =>
  ({
    methodArn: "arn:aws:execute-api:ap-south-1:123:api/prod/$connect",
    queryStringParameters: token ? { token } : {},
  }) as unknown as APIGatewayRequestAuthorizerEvent;

describe("wsAuthorizer", () => {
  it("allows a valid token and passes the subject on as context", async () => {
    verify.mockResolvedValueOnce({ sub: "alice-sub" });
    const { handler } = await import("./wsAuthorizer.js");
    const res = await handler(authEvent("good"));
    expect(res.principalId).toBe("alice-sub");
    expect(res.context).toEqual({ sub: "alice-sub" });
    expect(res.policyDocument.Statement[0]).toMatchObject({ Effect: "Allow" });
  });

  it("rejects a missing token without calling the verifier", async () => {
    const { handler } = await import("./wsAuthorizer.js");
    verify.mockClear();
    await expect(handler(authEvent())).rejects.toThrow("Unauthorized");
    expect(verify).not.toHaveBeenCalled();
  });

  it("rejects an invalid or expired token", async () => {
    verify.mockRejectedValueOnce(new Error("Token expired"));
    const { handler } = await import("./wsAuthorizer.js");
    await expect(handler(authEvent("expired"))).rejects.toThrow("Unauthorized");
  });
});

describe("graphql userSubFrom", () => {
  it("reads the subject from the JWT authorizer claims", async () => {
    const { userSubFrom } = await import("./graphql.js");
    const event = { requestContext: { authorizer: { jwt: { claims: { sub: "alice-sub" } } } } };
    expect(userSubFrom(event as unknown as APIGatewayProxyEventV2)).toBe("alice-sub");
  });

  it("returns undefined when there is no authorizer context", async () => {
    const { userSubFrom } = await import("./graphql.js");
    expect(userSubFrom({ requestContext: {} } as unknown as APIGatewayProxyEventV2)).toBeUndefined();
  });
});
