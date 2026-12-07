import { env, exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { base64urlEncode, issueSession } from "../src/auth";
import inkFixture from "../../fixtures/ipad-attempt-24.ink.json";

// The sync API end to end in the Workers runtime, with R2 in memory: signing in, each writer's own files, writes that
// keep the other device's version instead of losing it, and only tombstones ever deleted.

type TestEnv = typeof env & { TEST_APPLE_PRIVATE_JWK: string; APPLE_AUDIENCES: string; SESSION_SECRET: string };
const testEnv = env as TestEnv;
const base = "https://sync.etch.test";

async function appleToken(claims: Record<string, unknown>, kid = "test-key"): Promise<string> {
  const jwk = JSON.parse(testEnv.TEST_APPLE_PRIVATE_JWK) as JsonWebKey;
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const header = base64urlEncode(JSON.stringify({ alg: "RS256", kid }));
  const body = base64urlEncode(JSON.stringify({ iss: "https://appleid.apple.com", aud: "com.cadenwarren.etch", sub: "001234.abcd", exp: now + 600, iat: now, ...claims }));
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${body}`));
  return `${header}.${body}.${base64urlEncode(new Uint8Array(signature))}`;
}

function call(path: string, init: RequestInit & { token?: string } = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  if (init.token) headers.set("authorization", `Bearer ${init.token}`);
  return exports.default.fetch(new Request(`${base}${path}`, { ...init, headers }));
}

// Each test signs in as its own writer: storage isn't wiped between tests here.
async function signIn(sub = `writer.${crypto.randomUUID()}`): Promise<string> {
  const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken({ sub }) }) });
  expect(response.status).toBe(200);
  return ((await response.json()) as { token: string }).token;
}

describe("signing in", () => {
  it("trades a valid Apple token for a session", async () => {
    const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken({}) }) });
    expect(response.status).toBe(200);
    const body = (await response.json()) as { token: string; userID: string };
    expect(body.userID).toBe("apple.001234.abcd");
    const account = await call("/v1/account", { token: body.token });
    expect(await account.json()).toEqual({ userID: "apple.001234.abcd" });
  });

  it.each([
    ["an expired token", { exp: Math.floor(Date.now() / 1000) - 10 }, "expired"],
    ["another app's token", { aud: "com.someone.else" }, "not this app"],
    ["a token not from Apple", { iss: "https://evil.example" }, "issued by"],
  ])("refuses %s", async (_, claims, reason) => {
    const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken(claims) }) });
    expect(response.status).toBe(401);
    expect(((await response.json()) as { error: string }).error).toContain(reason);
  });

  it("refuses a token signed with a key Apple doesn't have", async () => {
    const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken({}, "other-key") }) });
    expect(response.status).toBe(401);
  });

  it("refuses a token whose claims were changed after signing", async () => {
    const [header, , signature] = (await appleToken({})).split(".");
    const forged = base64urlEncode(JSON.stringify({ iss: "https://appleid.apple.com", aud: "com.cadenwarren.etch", sub: "someone-else", exp: 9e9 }));
    const response = await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: `${header}.${forged}.${signature}` }) });
    expect(response.status).toBe(401);
  });

  it("needs a session for files, and an unexpired one", async () => {
    expect((await call("/v1/files")).status).toBe(401);
    expect((await call("/v1/files", { token: "not.a.token" })).status).toBe(401);
    const stale = await issueSession("apple.x", testEnv, Math.floor(Date.now() / 1000) - 61 * 24 * 60 * 60);
    expect((await call("/v1/files", { token: stale })).status).toBe(401);
  });
});

describe("files", () => {
  it("stores, lists and returns a writer's files byte for byte", async () => {
    const token = await signIn();
    const drawing = new Uint8Array(4096).map((_, i) => (i * 37) % 256);
    const put = await call("/v1/files/notebooks/AB12/drawings/CD34.drawing", { method: "PUT", token, body: drawing });
    expect(put.status).toBe(200);
    const written = (await put.json()) as { etag: string; size: number; conflicted: boolean };
    expect(written.size).toBe(4096);
    expect(written.conflicted).toBe(false);

    const list = (await (await call("/v1/files", { token })).json()) as { files: { path: string; etag: string; conflicts: boolean }[] };
    expect(list.files).toEqual([expect.objectContaining({ path: "notebooks/AB12/drawings/CD34.drawing", etag: written.etag, conflicts: false })]);

    const get = await call("/v1/files/notebooks/AB12/drawings/CD34.drawing", { token });
    expect(get.headers.get("etag")).toBe(written.etag);
    expect(new Uint8Array(await get.arrayBuffer())).toEqual(drawing);
  });

  it("keeps the portable ink the iPad wrote unchanged for the web", async () => {
    const token = await signIn();
    const text = JSON.stringify(inkFixture);
    await call("/v1/files/notebooks/AB12/drawings/CD34.ink.json", { method: "PUT", token, body: text });
    const back = await call("/v1/files/notebooks/AB12/drawings/CD34.ink.json", { token });
    expect(JSON.parse(await back.text())).toEqual(inkFixture);
  });

  it("serves JSON files and their conflict versions as JSON, so they're compressed, and leaves other files untyped", async () => {
    const token = await signIn();
    const path = "notebooks/AB12/notebook.json";
    const first = (await (await call(`/v1/files/${path}`, { method: "PUT", token, body: "{\"v\":1}" })).json()) as { etag: string };
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "{\"v\":2}" });
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "{\"v\":3}", headers: { "if-match": first.etag } });
    const get = await call(`/v1/files/${path}`, { token });
    expect(get.headers.get("content-type")).toBe("application/json");
    expect(get.headers.get("etag")).toMatch(/^"/);
    expect(await get.json()).toEqual({ v: 3 });
    const [version] = ((await (await call(`/v1/conflicts/${path}`, { token })).json()) as { versions: string[] }).versions;
    const conflict = await call(`/v1/conflicts/${path}?version=${version}`, { token });
    expect(conflict.headers.get("content-type")).toBe("application/json");
    expect(await conflict.json()).toEqual({ v: 2 });

    await call("/v1/files/notebooks/AB12/drawings/CD34.drawing", { method: "PUT", token, body: new Uint8Array([1, 2, 3]) });
    expect((await call("/v1/files/notebooks/AB12/drawings/CD34.drawing", { token })).headers.get("content-type")).toBeNull();
  });

  it("lists which client wrote a file, and an iPad write clears the web's mark", async () => {
    const token = await signIn();
    const path = "/v1/files/notebooks/AB12/drawings/CD34.ink.json";
    type Listing = { files: { path: string; writer?: string }[] };
    const listed = async () => ((await (await call("/v1/files", { token })).json()) as Listing).files.find((f) => f.path.endsWith("CD34.ink.json"));

    await call(path, { method: "PUT", token, body: JSON.stringify(inkFixture), headers: { "x-etch-writer": "web" } });
    expect((await listed())?.writer).toBe("web");
    await call(path, { method: "PUT", token, body: JSON.stringify(inkFixture) });
    expect((await listed())?.writer).toBeUndefined();
    await call(path, { method: "PUT", token, body: JSON.stringify(inkFixture), headers: { "x-etch-writer": "<script>" } });
    expect((await listed())?.writer).toBeUndefined();
  });

  it("lets the web app send who's writing across origins", async () => {
    const preflight = await call("/v1/files/notebooks/AB12/notebook.json", { method: "OPTIONS", headers: { origin: "https://etch.example" } });
    expect(preflight.headers.get("access-control-allow-headers")).toContain("x-etch-writer");
  });

  it("keeps each writer's library to themselves", async () => {
    const mine = await signIn();
    const theirs = await signIn();
    await call("/v1/files/folders/F1.json", { method: "PUT", token: mine, body: "{\"name\":\"mine\"}" });
    expect(((await (await call("/v1/files", { token: theirs })).json()) as { files: unknown[] }).files).toEqual([]);
    expect((await call("/v1/files/folders/F1.json", { token: theirs })).status).toBe(404);
  });

  it.each(["../users/x/files/a.json", "notebooks/../../a", "/etc/passwd", "a//b", "notebooks/a b.json", ".hidden"])(
    "refuses the path %s", async (path) => {
      const token = await signIn();
      const response = await call(`/v1/files/${path}`, { method: "PUT", token, body: "x" });
      expect([400, 404]).toContain(response.status);
      const list = (await (await call("/v1/files", { token })).json()) as { files: unknown[] };
      expect(list.files).toEqual([]);
    });

  it("keeps the version a write replaced when the writer hadn't seen it", async () => {
    const token = await signIn();
    const path = "notebooks/AB12/notebook.json";
    const first = (await (await call(`/v1/files/${path}`, { method: "PUT", token, body: "ipad" })).json()) as { etag: string };
    // The web edits on top of the iPad's version...
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "web", headers: { "if-match": first.etag } });
    // ...while the iPad, still on its own version, writes again: the web's edit is kept, not lost.
    const late = (await (await call(`/v1/files/${path}`, { method: "PUT", token, body: "ipad again", headers: { "if-match": first.etag } })).json()) as { conflicted: boolean };
    expect(late.conflicted).toBe(true);
    expect(await (await call(`/v1/files/${path}`, { token })).text()).toBe("ipad again");

    const list = (await (await call("/v1/files", { token })).json()) as { files: { path: string; conflicts: boolean }[] };
    expect(list.files.find((f) => f.path === path)?.conflicts).toBe(true);
    const versions = ((await (await call(`/v1/conflicts/${path}`, { token })).json()) as { versions: string[] }).versions;
    expect(versions).toHaveLength(1);
    expect(await (await call(`/v1/conflicts/${path}?version=${versions[0]}`, { token })).text()).toBe("web");

    expect(await (await call(`/v1/conflicts/${path}`, { method: "DELETE", token })).json()).toEqual({ resolved: 1 });
    const after = (await (await call("/v1/files", { token })).json()) as { files: { path: string; conflicts: boolean }[] };
    expect(after.files.find((f) => f.path === path)?.conflicts).toBe(false);
  });

  it("resolves only the conflict versions the device read", async () => {
    const token = await signIn();
    const path = "notebooks/CD34/drawings/P.drawing";
    const first = (await (await call(`/v1/files/${path}`, { method: "PUT", token, body: "a" })).json()) as { etag: string };
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "b" });
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "c", headers: { "if-match": first.etag } });
    const read = ((await (await call(`/v1/conflicts/${path}`, { token })).json()) as { versions: string[] }).versions;
    expect(read).toHaveLength(1);
    // Another device's stale write lands after the read: its replaced version is set aside too.
    await call(`/v1/files/${path}`, { method: "PUT", token, body: "d", headers: { "if-match": first.etag } });
    expect(await (await call(`/v1/conflicts/${path}?versions=${read.join(",")}`, { method: "DELETE", token })).json()).toEqual({ resolved: 1 });
    const left = ((await (await call(`/v1/conflicts/${path}`, { token })).json()) as { versions: string[] }).versions;
    expect(left).toHaveLength(1);
    expect(await (await call(`/v1/conflicts/${path}?version=${left[0]}`, { token })).text()).toBe("c");
    expect((await call(`/v1/conflicts/${path}?versions=../x`, { method: "DELETE", token })).status).toBe(400);
  });

  it("deletes tombstones and nothing else", async () => {
    const token = await signIn();
    await call("/v1/files/tombstones/notebook-AB12.json", { method: "PUT", token, body: "{}" });
    await call("/v1/files/notebooks/AB12/notebook.json", { method: "PUT", token, body: "{}" });
    expect((await call("/v1/files/notebooks/AB12/notebook.json", { method: "DELETE", token })).status).toBe(403);
    expect((await call("/v1/files/tombstones/notebook-AB12.json", { method: "DELETE", token })).status).toBe(204);
    const list = (await (await call("/v1/files", { token })).json()) as { files: { path: string }[] };
    expect(list.files.map((f) => f.path)).toEqual(["notebooks/AB12/notebook.json"]);
  });

  it("lets the web app's origin call it, and no other", async () => {
    const token = await signIn();
    const allowed = await call("/v1/files", { token, headers: { origin: "https://etch.example" } });
    expect(allowed.headers.get("access-control-allow-origin")).toBe("https://etch.example");
    const other = await call("/v1/files", { token, headers: { origin: "https://elsewhere.example" } });
    expect(other.headers.get("access-control-allow-origin")).toBeNull();
  });
});

describe("signing in with Google", () => {
  async function googleToken(claims: Record<string, unknown>): Promise<string> {
    const jwk = JSON.parse(testEnv.TEST_APPLE_PRIVATE_JWK) as JsonWebKey;
    const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
    const now = Math.floor(Date.now() / 1000);
    const header = base64urlEncode(JSON.stringify({ alg: "RS256", kid: "test-key" }));
    const body = base64urlEncode(JSON.stringify({
      iss: "https://accounts.google.com", aud: "ios-client.apps.googleusercontent.com", sub: "1098765", email: "w@example.com",
      email_verified: true, exp: now + 600, iat: now, ...claims,
    }));
    const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${body}`));
    return `${header}.${body}.${base64urlEncode(new Uint8Array(signature))}`;
  }

  it("trades a Google ID token from the iPad's client for a session", async () => {
    const response = await call("/v1/auth/google", { method: "POST", body: JSON.stringify({ identityToken: await googleToken({}) }) });
    expect(response.status).toBe(200);
    const body = (await response.json()) as { token: string; userID: string };
    expect(body.userID).toBe("google.1098765");
    expect(await (await call("/v1/account", { token: body.token })).json()).toEqual({ userID: "google.1098765" });
  });

  it("accepts Google's short issuer and the web client", async () => {
    const response = await call("/v1/auth/google", { method: "POST", body: JSON.stringify({
      identityToken: await googleToken({ iss: "accounts.google.com", aud: "web-client.apps.googleusercontent.com" }) }) });
    expect(response.status).toBe(200);
  });

  it.each([
    ["another app's client", { aud: "someone-else.apps.googleusercontent.com" }, "not this app"],
    ["an Apple-issued token", { iss: "https://appleid.apple.com" }, "issued by"],
    ["an expired token", { exp: Math.floor(Date.now() / 1000) - 5 }, "expired"],
  ])("refuses %s", async (_, claims, reason) => {
    const response = await call("/v1/auth/google", { method: "POST", body: JSON.stringify({ identityToken: await googleToken(claims) }) });
    expect(response.status).toBe(401);
    expect(((await response.json()) as { error: string }).error).toContain(reason);
  });

  it("keeps a Google writer and an Apple writer with the same subject apart", async () => {
    const google = (await (await call("/v1/auth/google", { method: "POST", body: JSON.stringify({ identityToken: await googleToken({ sub: "same" }) }) })).json()) as { userID: string };
    const apple = (await (await call("/v1/auth/apple", { method: "POST", body: JSON.stringify({ identityToken: await appleToken({ sub: "same" }) }) })).json()) as { userID: string };
    expect(google.userID).not.toBe(apple.userID);
  });
});

describe("the library version devices poll", () => {
  it("goes up with each change to a writer's library and only theirs", async () => {
    const mine = await signIn(), theirs = await signIn();
    const version = async (token: string) => ((await (await call("/v1/version", { token })).json()) as { version: number }).version;
    expect(await version(mine)).toBe(0);
    await call("/v1/files/folders/A.json", { method: "PUT", token: mine, body: "{}" });
    expect(await version(mine)).toBe(1);
    await call("/v1/files/tombstones/folder-A.json", { method: "PUT", token: mine, body: "{}" });
    await call("/v1/files/tombstones/folder-A.json", { method: "DELETE", token: mine });
    expect(await version(mine)).toBe(3);
    expect(await version(theirs), "another writer's library didn't change").toBe(0);
    await call("/v1/files", { token: mine });
    expect(await version(mine), "reading changes nothing").toBe(3);
  });
});

describe("renewing a session", () => {
  it("trades a valid session for a fresh one, and an expired one for nothing", async () => {
    const now = Math.floor(Date.now() / 1000);
    const old = await issueSession("google.renewer", testEnv, now - 50 * 24 * 60 * 60);
    const renewed = await call("/v1/auth/renew", { method: "POST", token: old });
    expect(renewed.status).toBe(200);
    const body = (await renewed.json()) as { token: string; userID: string };
    expect(body.userID).toBe("google.renewer");
    const claims = JSON.parse(atob(body.token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))) as { exp: number };
    expect(claims.exp).toBeGreaterThan(now + 59 * 24 * 60 * 60);

    const expired = await issueSession("google.renewer", testEnv, now - 61 * 24 * 60 * 60);
    expect((await call("/v1/auth/renew", { method: "POST", token: expired })).status).toBe(401);
  });
});
