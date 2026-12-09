import { describe, expect, it, vi } from "vitest";
import { createResolvers, validateTitle, type Db } from "./schema.js";

const row = { id: 1, title: "Write docs", done: false, created_at: new Date("2026-01-01T00:00:00Z") };
const alice = { userSub: "alice-sub" };

function fakeDb(rows: unknown[] = [row]): Db & { query: ReturnType<typeof vi.fn> } {
  return { query: vi.fn().mockResolvedValue({ rows }) };
}

describe("validateTitle", () => {
  it("trims whitespace", () => {
    expect(validateTitle("  hello  ")).toBe("hello");
  });
  it("rejects empty and too-long titles", () => {
    expect(() => validateTitle("   ")).toThrow(/between 1 and 200/);
    expect(() => validateTitle("x".repeat(201))).toThrow(/between 1 and 200/);
  });
});

describe("resolvers", () => {
  it("maps database rows to Task objects", async () => {
    const r = createResolvers(fakeDb());
    expect(await r.Query.tasks(null, {}, alice)).toEqual([
      { id: "1", title: "Write docs", done: false, createdAt: "2026-01-01T00:00:00.000Z" },
    ]);
  });

  it("only lists the caller's own tasks", async () => {
    const db = fakeDb();
    await createResolvers(db).Query.tasks(null, {}, alice);
    expect(db.query).toHaveBeenCalledWith(expect.stringContaining("WHERE owner_sub = $1"), ["alice-sub"]);
  });

  it("stamps the owner on create, using parameterised SQL", async () => {
    const db = fakeDb();
    await createResolvers(db).Mutation.createTask(null, { title: " Write docs " }, alice);
    expect(db.query).toHaveBeenCalledWith(expect.stringContaining("VALUES ($1, $2)"), ["Write docs", "alice-sub"]);
  });

  it("scopes updates to the owner, so another user's task looks NOT_FOUND", async () => {
    const db = fakeDb([]);
    await expect(createResolvers(db).Mutation.toggleTask(null, { id: "42" }, { userSub: "mallory" })).rejects.toThrow(
      /not found/,
    );
    expect(db.query).toHaveBeenCalledWith(expect.stringContaining("AND owner_sub = $2"), ["42", "mallory"]);
  });

  it("rejects data access without an authenticated user", async () => {
    const r = createResolvers(fakeDb());
    await expect(r.Query.tasks(null, {}, {})).rejects.toMatchObject({ extensions: { code: "UNAUTHENTICATED" } });
    await expect(r.Mutation.createTask(null, { title: "x" }, {})).rejects.toMatchObject({
      extensions: { code: "UNAUTHENTICATED" },
    });
  });

  it("reports degraded health when the database is down", async () => {
    const db = { query: vi.fn().mockRejectedValue(new Error("ECONNREFUSED")) };
    expect(await createResolvers(db).Query.health()).toMatchObject({
      status: "degraded",
      database: "unreachable",
    });
  });
});
