import { env, exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { base64urlEncode } from "../src/auth";

// Beta event logs: each device uploads compressed chunks under the signed-in account; only the admin token reads them.

type TestEnv = typeof env & { TEST_APPLE_PRIVATE_JWK: string };
const base = "https://sync.etch.test";
const admin = "test-admin-token-that-is-at-least-32-characters";

async function appleToken(sub: string): Promise<string> {
  const jwk = JSON.parse((env as TestEnv).TEST_APPLE_PRIVATE_JWK) as JsonWebKey;
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const header = base64urlEncode(JSON.stringify({ alg: "RS256", kid: "test-key" }));
  const body = base64urlEncode(JSON.stringify({ iss: "https://appleid.apple.com", aud: "com.cadenwarren.etch", exp: now + 600, iat: now, sub }));
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${body}`));
  return `${header}.${body}.${base64urlEncode(new Uint8Array(signature))}`;
}

function call(path: string, init: RequestInit & { token?: string; admin?: string } = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  if (init.token) headers.set("authorization", `Bearer ${init.token}`);
  if (init.admin) headers.set("x-etch-admin", init.admin);
  return exports.default.fetch(new Request(`${base}${path}`, { ...init, headers }));
}

async function signIn(): Promise<{ token: string; userID: string }> {
  const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken(`logs.${crypto.randomUUID()}`) }) });
  return (await response.json()) as { token: string; userID: string };
}

describe("beta event logs", () => {
  it("stores a device's chunk under its account and lets only the admin read it back", async () => {
    const me = await signIn();
    const chunk = new TextEncoder().encode('{"kind":"stroke"}\n');
    const put = await call("/v1/logs/ipad-1/2026-11-24/s1-0001.jsonl.z", { method: "PUT", token: me.token, body: chunk });
    expect(put.status).toBe(200);

    expect((await call(`/v1/admin/logs?prefix=${me.userID}/`)).status, "no admin token, no logs").toBe(404);
    expect((await call(`/v1/admin/logs?prefix=${me.userID}/`, { admin: admin.replace("t", "x") })).status).toBe(404);
    const listed = (await (await call(`/v1/admin/logs?prefix=${me.userID}/`, { admin })).json()) as { objects: { key: string; size: number }[] };
    expect(listed.objects.map((o) => o.key)).toEqual([`${me.userID}/ipad-1/2026-11-24/s1-0001.jsonl.z`]);
    const read = await call(`/v1/admin/logs/${me.userID}/ipad-1/2026-11-24/s1-0001.jsonl.z`, { admin });
    expect(await read.text()).toBe('{"kind":"stroke"}\n');
  });

  it("refuses chunks without a session, empty or oversized ones, and odd names", async () => {
    const me = await signIn();
    expect((await call("/v1/logs/ipad/day/a.jsonl.z", { method: "PUT", body: "x" })).status).toBe(401);
    expect((await call("/v1/logs/ipad/day/a.jsonl.z", { method: "PUT", token: me.token, body: "" })).status).toBe(400);
    expect((await call("/v1/logs/ipad/a%20b", { method: "PUT", token: me.token, body: "x" })).status, "only plain names").toBe(400);
    expect((await call("/v1/logs/ipad/day/a.jsonl.z", { method: "PUT", token: me.token, body: new Uint8Array(8 * 1024 * 1024 + 1) })).status).toBe(413);
  });

  it("never lists a log chunk among the library's files", async () => {
    const me = await signIn();
    await call("/v1/logs/ipad/day/b.jsonl.z", { method: "PUT", token: me.token, body: "x" });
    const files = (await (await call("/v1/files", { token: me.token })).json()) as { files: { path: string }[] };
    expect(files.files.some((f) => f.path.includes("jsonl"))).toBe(false);
  });
});
