import { describe, expect, it } from "vitest";
import { base64Url, codeChallenge, decodeJwt, randomString } from "./auth";

describe("PKCE", () => {
  it("derives the S256 code challenge exactly as RFC 7636 Appendix B specifies", async () => {
    expect(await codeChallenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")).toBe(
      "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
    );
  });

  it("produces URL-safe, unpadded, unique verifiers", () => {
    const a = randomString();
    expect(a).toMatch(/^[A-Za-z0-9_-]{43,128}$/);
    expect(randomString()).not.toBe(a);
  });

  it("base64url-encodes without + / or =", () => {
    expect(base64Url(new Uint8Array([251, 255, 191]))).toBe("-_-_");
  });
});

describe("decodeJwt", () => {
  it("reads claims, including non-ASCII characters", () => {
    const payload = base64Url(new TextEncoder().encode(JSON.stringify({ sub: "abc", email: "zoë@example.com" })));
    expect(decodeJwt(`header.${payload}.sig`)).toEqual({ sub: "abc", email: "zoë@example.com" });
  });
});
