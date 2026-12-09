import { describe, expect, it } from "vitest";
import { apiRejectsAnonymous, applyEvent, type Task } from "./api";

describe("apiRejectsAnonymous", () => {
  const respond = (status: number) => (async () => new Response("{}", { status })) as unknown as typeof fetch;

  it("is true only when the API answers 401 to an anonymous call", async () => {
    expect(await apiRejectsAnonymous(respond(401))).toBe(true);
    expect(await apiRejectsAnonymous(respond(200))).toBe(false);
  });

  it("is null when the API cannot be reached", async () => {
    const fail = (async () => {
      throw new Error("offline");
    }) as unknown as typeof fetch;
    expect(await apiRejectsAnonymous(fail)).toBeNull();
  });
});

const t = (id: string, createdAt: string, done = false): Task => ({ id, title: `t${id}`, done, createdAt });

describe("applyEvent", () => {
  const list = [t("2", "2026-12-02"), t("1", "2026-12-01")];

  it("inserts created tasks newest-first", () => {
    expect(applyEvent(list, { type: "CREATED", task: t("3", "2026-12-03") }).map((x) => x.id)).toEqual(["3", "2", "1"]);
  });

  it("is idempotent when the event repeats an optimistic update", () => {
    const once = applyEvent(list, { type: "CREATED", task: t("3", "2026-12-03") });
    expect(applyEvent(once, { type: "CREATED", task: t("3", "2026-12-03") })).toHaveLength(3);
  });

  it("replaces updated tasks in place", () => {
    const out = applyEvent(list, { type: "UPDATED", task: t("1", "2026-12-01", true) });
    expect(out.find((x) => x.id === "1")?.done).toBe(true);
  });

  it("removes deleted tasks", () => {
    expect(applyEvent(list, { type: "DELETED", task: t("1", "2026-12-01") }).map((x) => x.id)).toEqual(["2"]);
  });
});
