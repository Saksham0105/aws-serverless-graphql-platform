import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("./secrets.js", () => ({ getSecret: vi.fn().mockResolvedValue("s3cr3t") }));
const { callGraphqlServer } = await import("./internalClient.js");

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

beforeEach(() => {
  process.env.INTERNAL_TOKEN_SECRET_ARN = "arn:aws:secretsmanager:region:acct:secret:token";
  process.env.GRAPHQL_SERVER_URL = "http://internal-alb.local";
});

describe("callGraphqlServer", () => {
  it("sends the internal token and returns data", async () => {
    const fetchMock = vi.fn().mockResolvedValue(json({ data: { ok: true } }));
    await expect(callGraphqlServer("{ ok }", {}, undefined, fetchMock)).resolves.toEqual({ ok: true });

    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("http://internal-alb.local/graphql");
    expect(init.headers["x-internal-token"]).toBe("s3cr3t");
  });

  it("forwards the verified user subject to the private server", async () => {
    const fetchMock = vi.fn().mockResolvedValue(json({ data: { ok: true } }));
    await callGraphqlServer("{ ok }", {}, "alice-sub", fetchMock);
    expect(fetchMock.mock.calls[0][1].headers["x-user-sub"]).toBe("alice-sub");
  });

  it("propagates downstream GraphQL errors with their code", async () => {
    const fetchMock = vi.fn().mockResolvedValue(
      json({ errors: [{ message: "Title too long", extensions: { code: "BAD_USER_INPUT" } }] }),
    );
    await expect(callGraphqlServer("mutation { x }", {}, undefined, fetchMock)).rejects.toMatchObject({
      message: "Title too long",
      extensions: { code: "BAD_USER_INPUT" },
    });
  });

  it("maps HTTP failures to UPSTREAM_ERROR", async () => {
    const fetchMock = vi.fn().mockResolvedValue(json({}, 502));
    await expect(callGraphqlServer("{ ok }", {}, undefined, fetchMock)).rejects.toMatchObject({
      extensions: { code: "UPSTREAM_ERROR", status: 502 },
    });
  });
});
