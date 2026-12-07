import { env, exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { issueSession } from "../src/auth";
import { clock } from "../src/clock";
import { accountBytes } from "../src/files";
import { recount } from "../src/index";
import { budgets, meter, type UsageMeter } from "../src/meter";

// The cap that keeps Etch free: R2 has no spending limit, so the Worker stops short of the free tier itself.

type TestEnv = typeof env & { SESSION_SECRET: string; APPLE_AUDIENCES: string; METER: DurableObjectNamespace<UsageMeter> };
const testEnv = env as TestEnv;
const fresh = () => testEnv.METER.get(testEnv.METER.idFromName(`test-${crypto.randomUUID()}`));
const gib = 1024 ** 3;

describe("the usage meter", () => {
  it("refuses a write that would pass 9 GB, and lets reads through", async () => {
    const counter = fresh();
    await counter.record({ bytes: budgets.storedBytes - 1000 });
    const write = await counter.admit({ classA: 1, classB: 1, addedBytes: 4096 });
    expect(write.allowed).toBe(false);
    expect(write.reason).toContain("storage is full");
    expect((await counter.admit({ classA: 0, classB: 1, addedBytes: 0 })).allowed).toBe(true);
    expect((await counter.admit({ classA: 1, classB: 1, addedBytes: 500 })).allowed).toBe(true);
  });

  it("refuses saves past this month's Class A budget, and starts over next month", async () => {
    const counter = fresh();
    const november = Date.UTC(2026, 10, 18);
    await counter.record({ bytes: 0, classA: budgets.classA - 1 }, november);
    expect((await counter.admit({ classA: 1, classB: 0, addedBytes: 10 }, november)).allowed).toBe(true);
    const over = await counter.admit({ classA: 1, classB: 0, addedBytes: 10 }, november);
    expect(over.allowed).toBe(false);
    expect(over.reason).toContain("saving resumes on the 1st");
    expect((await counter.admit({ classA: 0, classB: 1, addedBytes: 0 }, november)).allowed).toBe(true);
    expect((await counter.admit({ classA: 1, classB: 0, addedBytes: 10 }, Date.UTC(2026, 11, 1))).allowed).toBe(true);
  });

  it("refuses reads only past their own budget", async () => {
    const counter = fresh();
    await counter.record({ bytes: 0, classB: budgets.classB });
    expect((await counter.admit({ classA: 0, classB: 1, addedBytes: 0 })).reason).toContain("free reads");
  });

  it("keeps storage across months but never below zero", async () => {
    const counter = fresh();
    await counter.record({ bytes: 2 * gib }, Date.UTC(2026, 10, 30));
    expect((await counter.current(Date.UTC(2026, 11, 2))).storedBytes).toBe(2 * gib);
    await counter.record({ bytes: -5 * gib });
    expect((await counter.current()).storedBytes).toBe(0);
  });
});

describe("the guard on the API", () => {
  it("counts what a writer stores, and the hourly recount corrects drift", async () => {
    const token = await issueSession(`apple.meter-${crypto.randomUUID()}`, testEnv);
    const before = (await meter(testEnv).current()).storedBytes;
    const put = await exports.default.fetch(new Request("https://sync.etch.test/v1/files/folders/F.json", {
      method: "PUT", body: "x".repeat(5000), headers: { authorization: `Bearer ${token}` },
    }));
    expect(put.status).toBe(200);
    expect((await meter(testEnv).current()).storedBytes - before).toBe(5000);

    await meter(testEnv).record({ bytes: 123_456_789 });
    await recount(testEnv as never);
    const listed = await testEnv.FILES.list();
    const usage = await meter(testEnv).current();
    expect(usage.storedBytes).toBe(listed.objects.reduce((sum, object) => sum + object.size, 0));
    expect(usage.reconciledAt).not.toBeNull();
  });

  it("answers a write past the cap with why, and saves nothing", async () => {
    const token = await issueSession(`apple.full-${crypto.randomUUID()}`, testEnv);
    const usage = await meter(testEnv).current();
    await meter(testEnv).record({ bytes: budgets.storedBytes - usage.storedBytes });
    try {
      const put = await exports.default.fetch(new Request("https://sync.etch.test/v1/files/folders/G.json", {
        method: "PUT", body: "too much", headers: { authorization: `Bearer ${token}` },
      }));
      expect(put.status).toBe(507);
      expect(((await put.json()) as { error: string }).error).toContain("storage is full");
      const read = await exports.default.fetch(new Request("https://sync.etch.test/v1/files", { headers: { authorization: `Bearer ${token}` } }));
      expect(read.status).toBe(200);
      expect(((await read.json()) as { files: unknown[] }).files).toEqual([]);
      const shown = (await (await exports.default.fetch(new Request("https://sync.etch.test/v1/usage", { headers: { authorization: `Bearer ${token}` } }))).json()) as { budgets: typeof budgets };
      expect(shown.budgets.storedBytes).toBe(9 * gib);
    } finally {
      await recount(testEnv as never);
    }
  });

  it("moves a writer's version and size together with each write, and refuses one past their share", async () => {
    const user = `apple.share-${crypto.randomUUID()}`;
    const token = await issueSession(user, testEnv);
    const library = clock(testEnv as never, user);
    const write = (path: string, body: string, ifMatch?: string) => exports.default.fetch(new Request(`https://sync.etch.test/v1/files/${path}`, {
      method: "PUT", body, headers: { authorization: `Bearer ${token}`, ...(ifMatch ? { "if-match": ifMatch } : {}) },
    }));
    const first = (await (await write("folders/A.json", "x".repeat(5000))).json()) as { etag: string };
    expect([await library.current(), await library.bytes()]).toEqual([1, 5000]);
    await write("folders/A.json", "x".repeat(3000));
    expect([await library.current(), await library.bytes()], "a file replaced only counts its new size").toEqual([2, 3000]);
    await write("folders/A.json", "x".repeat(1000), first.etag);
    expect([await library.current(), await library.bytes()], "the replaced version is kept, and counted").toEqual([3, 4000]);

    await library.bump(accountBytes - 4000 - 10);
    const over = await write("folders/B.json", "x".repeat(100));
    expect(over.status).toBe(507);
    expect(((await over.json()) as { error: string }).error).toContain("byte share");
    expect(await library.current(), "nothing written, so nothing moved").toBe(4);
    expect(await testEnv.FILES.head(`users/${user}/files/folders/B.json`)).toBeNull();
  });
});
