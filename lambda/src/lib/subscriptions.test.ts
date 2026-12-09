import { describe, expect, it } from "vitest";
import { parseSubscription, renderEvent } from "./subscriptions.js";

const event = {
  type: "CREATED" as const,
  task: { id: "7", title: "Ship it", done: false, createdAt: "2026-12-08T00:00:00.000Z" },
};

describe("parseSubscription", () => {
  it("accepts a valid subscription", () => {
    expect(() => parseSubscription("subscription { taskChanged { type task { id } } }")).not.toThrow();
  });

  it("rejects queries and mutations on the socket", () => {
    expect(() => parseSubscription("{ tasks { id } }")).toThrow(/Only subscription/);
  });

  it("rejects documents that do not match the schema", () => {
    expect(() => parseSubscription("subscription { nope }")).toThrow(/Cannot query field/);
  });
});

describe("renderEvent", () => {
  it("returns only the fields the client selected", async () => {
    const result = await renderEvent("subscription { taskChanged { type task { title } } }", event);
    expect(result).toEqual({ data: { taskChanged: { type: "CREATED", task: { title: "Ship it" } } } });
  });
});
