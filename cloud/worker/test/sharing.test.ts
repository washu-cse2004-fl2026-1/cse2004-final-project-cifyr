import { env, exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { base64urlEncode, issueSession } from "../src/auth";
import { meter, liveBudget } from "../src/meter";

// Sharing a notebook by email, what each role may do with its files, and live writing relayed between the people
// who have it open.

type TestEnv = typeof env & { TEST_APPLE_PRIVATE_JWK: string; SESSION_SECRET: string };
const testEnv = env as TestEnv;
const base = "https://sync.etch.test";

async function appleToken(claims: Record<string, unknown>): Promise<string> {
  const jwk = JSON.parse(testEnv.TEST_APPLE_PRIVATE_JWK) as JsonWebKey;
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const now = Math.floor(Date.now() / 1000);
  const header = base64urlEncode(JSON.stringify({ alg: "RS256", kid: "test-key" }));
  const body = base64urlEncode(JSON.stringify({ iss: "https://appleid.apple.com", aud: "com.cadenwarren.etch", exp: now + 600, iat: now, ...claims }));
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(`${header}.${body}`));
  return `${header}.${body}.${base64urlEncode(new Uint8Array(signature))}`;
}

function call(path: string, init: RequestInit & { token?: string } = {}): Promise<Response> {
  const headers = new Headers(init.headers);
  if (init.token) headers.set("authorization", `Bearer ${init.token}`);
  return exports.default.fetch(new Request(`${base}${path}`, { ...init, headers }));
}

interface Person {
  token: string;
  userID: string;
  email: string;
}

async function person(): Promise<Person> {
  const id = crypto.randomUUID();
  const email = `p-${id.slice(0, 8)}@example.com`;
  const response = await call("/v1/auth/apple", {
    method: "POST",
    body: JSON.stringify({ identityToken: await appleToken({ sub: `p.${id}`, email: email.toUpperCase(), email_verified: "true" }) }),
  });
  expect(response.status).toBe(200);
  const body = (await response.json()) as { token: string; userID: string; email: string };
  expect(body.email).toBe(email);
  return { token: body.token, userID: body.userID, email };
}

// As the iPad does: the notebook is in the owner's library before it's shared.
async function share(owner: Person, notebookID: string, email: string, role: "edit" | "view"): Promise<Response> {
  await call(`/v1/files/notebooks/${notebookID}/notebook.json`, { method: "PUT", token: owner.token, body: "{}" });
  return call(`/v1/shares/${notebookID}`, { method: "PUT", token: owner.token, body: JSON.stringify({ email, role, name: "Physics" }) });
}

async function put(token: string, path: string, body: string): Promise<Response> {
  return call(path, { method: "PUT", token, body });
}

describe("sharing a notebook", () => {
  it("reaches the address it was shared with, and stops when unshared", async () => {
    const [owner, friend] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    expect((await share(owner, notebook, friend.email, "edit")).status).toBe(200);

    const members = (await (await call(`/v1/shares/${notebook}`, { token: owner.token })).json()) as { members: { email: string; role: string }[] };
    expect(members.members.map((m) => [m.email, m.role])).toEqual([[friend.email, "edit"]]);
    const shared = (await (await call("/v1/shared", { token: friend.token })).json()) as { notebooks: { owner: string; notebookID: string; role: string; name: string; ownerEmail: string }[] };
    expect(shared.notebooks).toMatchObject([{ owner: owner.userID, notebookID: notebook, role: "edit", name: "Physics", ownerEmail: owner.email }]);

    expect((await call(`/v1/shares/${notebook}?email=${encodeURIComponent(friend.email)}`, { method: "DELETE", token: owner.token })).status).toBe(200);
    expect(((await (await call("/v1/shared", { token: friend.token })).json()) as { notebooks: unknown[] }).notebooks).toEqual([]);
  });

  it("refuses a bad address, a bad role and the owner's own address", async () => {
    const owner = await person();
    const notebook = crypto.randomUUID();
    expect((await share(owner, notebook, "not-an-email", "edit")).status).toBe(400);
    expect((await call(`/v1/shares/${notebook}`, { method: "PUT", token: owner.token, body: JSON.stringify({ email: "a@b.co", role: "admin" }) })).status).toBe(400);
    expect((await share(owner, notebook, owner.email, "edit")).status).toBe(400);
  });

  it("asks a session from before sharing to sign in again", async () => {
    const old = await issueSession(`apple.old-${crypto.randomUUID()}`, testEnv);
    const response = await call("/v1/shared", { token: old });
    expect(response.status).toBe(403);
    expect(((await response.json()) as { error: string }).error).toContain("Sign in to Etch again");
  });
});

describe("a shared notebook's files", () => {
  it("lets an editor write, a viewer read and a stranger nothing", async () => {
    const [owner, editor, viewer, stranger] = [await person(), await person(), await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    const page = `notebooks/${notebook}/drawings/${crypto.randomUUID().toUpperCase()}.drawing`;
    expect((await put(owner.token, `/v1/files/${page}`, "owner ink")).status).toBe(200);
    expect((await put(owner.token, `/v1/files/notebooks/${crypto.randomUUID().toUpperCase()}/notebook.json`, "{}")).status).toBe(200);
    await share(owner, notebook, editor.email, "edit");
    await share(owner, notebook, viewer.email, "view");
    const shared = `/v1/shared/${owner.userID}/${notebook}`;

    const listing = (await (await call(`${shared}/files`, { token: viewer.token })).json()) as { files: { path: string }[] };
    expect(listing.files.map((f) => f.path).sort()).toEqual([page, `notebooks/${notebook}/notebook.json`].sort());
    expect(await (await call(`${shared}/files/${page}`, { token: viewer.token })).text()).toBe("owner ink");
    expect((await put(viewer.token, `${shared}/files/${page}`, "viewer ink")).status).toBe(403);

    expect((await put(editor.token, `${shared}/files/${page}`, "editor ink")).status).toBe(200);
    expect(await (await call(`/v1/files/${page}`, { token: owner.token })).text()).toBe("editor ink");
    const kept = (await (await call(`/v1/conflicts/${page}`, { token: owner.token })).json()) as { versions: string[] };
    expect(kept.versions).toHaveLength(1);
    expect(await (await call(`/v1/conflicts/${page}?version=${kept.versions[0]}`, { token: owner.token })).text())
      .toBe("owner ink");
    expect((await put(editor.token, `${shared}/files/folders/x.json`, "{}")).status).toBe(403);

    expect((await call(`${shared}/files`, { token: stranger.token })).status).toBe(403);
    expect((await call(`${shared}/files/${page}`, { token: stranger.token })).status).toBe(403);
  });

  it("lets an editor resolve a shared page's conflicts and a viewer only read them, and deletes nothing through a share", async () => {
    const [owner, editor, viewer] = [await person(), await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    const page = `notebooks/${notebook}/pages/${crypto.randomUUID().toUpperCase()}.ink.json`;
    await put(owner.token, `/v1/files/${page}`, "{\"by\":\"owner\"}");
    await share(owner, notebook, editor.email, "edit");
    await share(owner, notebook, viewer.email, "view");
    const shared = `/v1/shared/${owner.userID}/${notebook}`;
    expect((await put(editor.token, `${shared}/files/${page}`, "{\"by\":\"editor\"}")).status).toBe(200);

    const read = await call(`${shared}/files/${page}`, { token: viewer.token });
    expect(read.headers.get("content-type")).toBe("application/json");
    expect(await read.json()).toEqual({ by: "editor" });
    const versions = ((await (await call(`${shared}/conflicts/${page}`, { token: viewer.token })).json()) as { versions: string[] }).versions;
    expect(versions).toHaveLength(1);
    const kept = await call(`${shared}/conflicts/${page}?version=${versions[0]}`, { token: viewer.token });
    expect(kept.headers.get("content-type")).toBe("application/json");
    expect(await kept.json()).toEqual({ by: "owner" });

    expect((await call(`${shared}/conflicts/${page}`, { method: "DELETE", token: viewer.token })).status).toBe(403);
    expect((await call(`${shared}/conflicts/folders/x.json`, { method: "DELETE", token: editor.token })).status).toBe(403);
    expect(await (await call(`${shared}/conflicts/${page}`, { method: "DELETE", token: editor.token })).json()).toEqual({ resolved: 1 });
    expect((await call(`${shared}/files/${page}`, { method: "DELETE", token: editor.token })).status).toBe(404);
    expect((await call(`/v1/files/${page}`, { token: owner.token })).status).toBe(200);
  });

  it("shows the notebook's tombstone once its owner deletes it", async () => {
    const [owner, friend] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await put(owner.token, `/v1/files/notebooks/${notebook}/notebook.json`, "{}");
    await put(owner.token, `/v1/files/tombstones/notebook-${notebook}.json`, "{}");
    await share(owner, notebook, friend.email, "view");
    const listing = (await (await call(`/v1/shared/${owner.userID}/${notebook}/files`, { token: friend.token })).json()) as { files: { path: string }[] };
    expect(listing.files.map((f) => f.path).sort()).toEqual([`notebooks/${notebook}/notebook.json`, `tombstones/notebook-${notebook}.json`]);
  });

  it("gives each owner's version in one request, moving when an editor writes", async () => {
    const [owner, editor] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    const versions = async () => ((await (await call("/v1/shared/versions", { token: editor.token })).json()) as { versions: Record<string, number> }).versions[owner.userID];
    const before = await versions();
    await put(editor.token, `/v1/shared/${owner.userID}/${notebook}/files/notebooks/${notebook}/notebook.json`, "{}");
    expect(await versions()).toBeGreaterThan(before);

    // The web asks for its own version and the shared ones in one poll; the plain poll stays as it was.
    const both = (await (await call("/v1/version?shared=1", { token: editor.token })).json()) as { version: number; shared: Record<string, number> };
    expect(both).toEqual({ version: 0, shared: { [owner.userID]: await versions() } });
    expect(await (await call("/v1/version", { token: editor.token })).json()).toEqual({ version: 0 });
    const old = await issueSession(`apple.old-${crypto.randomUUID()}`, testEnv);
    expect(await (await call("/v1/version?shared=1", { token: old })).json(), "a session with no email has nothing shared").toEqual({ version: 0 });
  });

  it("lets someone leave a notebook shared with them", async () => {
    const [owner, friend] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, friend.email, "edit");
    expect((await call(`/v1/shared/${owner.userID}/${notebook}`, { method: "DELETE", token: friend.token })).status).toBe(204);
    expect((await call(`/v1/shared/${owner.userID}/${notebook}/files`, { token: friend.token })).status).toBe(403);
    const members = (await (await call(`/v1/shares/${notebook}`, { token: owner.token })).json()) as { members: unknown[] };
    expect(members.members).toEqual([]);
  });
});

interface Socket {
  ws: WebSocket;
  messages: Record<string, unknown>[];
  closed: { code: number } | null;
  next: (kind: string) => Promise<Record<string, unknown>>;
}

async function connect(who: Person, owner: Person, notebook: string, device?: string): Promise<Socket | Response> {
  const response = await call(`/v1/live/${owner.userID}/${notebook}`, {
    token: who.token,
    headers: device ? { upgrade: "websocket", "x-etch-device": device } : { upgrade: "websocket" },
  });
  const ws = response.webSocket;
  if (!ws) return response;
  ws.accept();
  const socket: Socket = {
    ws,
    messages: [],
    closed: null,
    next: async (kind) => {
      for (let i = 0; i < 200; i++) {
        const index = socket.messages.findIndex((m) => m.t === kind);
        if (index >= 0) return socket.messages.splice(index, 1)[0];
        await new Promise((resolve) => setTimeout(resolve, 5));
      }
      throw new Error(`No ${kind} message; got ${JSON.stringify(socket.messages)}`);
    },
  };
  ws.addEventListener("message", (event) => { socket.messages.push(JSON.parse(event.data as string)); });
  ws.addEventListener("close", (event) => { socket.closed = { code: event.code }; });
  return socket;
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 40));

describe("live writing", () => {
  it("passes an editor's strokes to the others, and a viewer's only where they are", async () => {
    const [owner, editor, viewer] = [await person(), await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    await share(owner, notebook, viewer.email, "view");

    const a = (await connect(owner, owner, notebook)) as Socket;
    const welcome = await a.next("welcome");
    expect((welcome.you as { role: string }).role).toBe("owner");
    const b = (await connect(editor, owner, notebook)) as Socket;
    const joined = await a.next("join");
    expect((joined.peer as { role: string; name: string }).role).toBe("edit");
    expect(((await b.next("welcome")).peers as unknown[]).length).toBe(1);
    const v = (await connect(viewer, owner, notebook)) as Socket;
    await v.next("welcome");

    b.ws.send(JSON.stringify({ t: "add", page: "P", d: "S1" }));
    const added = await a.next("add");
    expect(added.d).toBe("S1");
    expect(added.from).toBe((await v.next("add")).from);

    v.ws.send(JSON.stringify({ t: "add", page: "P", d: "V1" }));
    v.ws.send(JSON.stringify({ t: "page", page: "Q" }));
    expect((await a.next("page")).page).toBe("Q");
    expect(a.messages.some((m) => m.t === "add")).toBe(false);

    v.ws.send(JSON.stringify({ t: "ping" }));
    await v.next("pong");
    for (const s of [a, b, v]) s.ws.close(1000);
  });

  it("lets the web join with its session as a subprotocol, since a browser can't set headers on a WebSocket", async () => {
    const owner = await person();
    const notebook = crypto.randomUUID().toUpperCase();
    // With the Origin a browser always sends: the upgrade's headers can't take CORS ones, and trying failed every join.
    const response = await call(`/v1/live/${owner.userID}/${notebook}`, {
      headers: { upgrade: "websocket", "sec-websocket-protocol": `etch, bearer.${owner.token}`, origin: "https://etch.example" },
    });
    expect(response.status).toBe(101);
    expect(response.headers.get("sec-websocket-protocol")).toBe("etch");
    response.webSocket?.accept();
    response.webSocket?.close(1000);
    const forged = await call(`/v1/live/${owner.userID}/${notebook}`, {
      headers: { upgrade: "websocket", "sec-websocket-protocol": `etch, bearer.${owner.token}x` },
    });
    expect(forged.status).toBe(401);
    const plain = await call(`/v1/files`, { headers: { "sec-websocket-protocol": `bearer.${owner.token}` } });
    expect(plain.status, "only a WebSocket upgrade reads it").toBe(401);
  });

  it("never lets a flood of points cost a finished stroke", async () => {
    const owner = await person();
    const notebook = crypto.randomUUID().toUpperCase();
    const ipad = (await connect(owner, owner, notebook)) as Socket;
    await ipad.next("welcome");
    const phone = (await connect(owner, owner, notebook)) as Socket;
    await phone.next("welcome");
    for (let i = 0; i < 150; i++) phone.ws.send(JSON.stringify({ t: "pts", page: "P", s: "k", p: [i, i] }));
    phone.ws.send(JSON.stringify({ t: "end", s: "k" }));
    phone.ws.send(JSON.stringify({ t: "add", page: "P", d: "S1" }));
    expect((await ipad.next("end")).s).toBe("k");
    expect((await ipad.next("add")).d, "the stroke itself gets through").toBe("S1");
    const points = ipad.messages.filter((m) => m.t === "pts").length;
    expect(points, "some points were dropped past the allowance").toBeLessThan(150);
    for (const s of [ipad, phone]) s.ws.close(1000);
  });

  it("lets the owner's own devices write together in a notebook shared with nobody", async () => {
    const owner = await person();
    const notebook = crypto.randomUUID().toUpperCase();
    const ipad = (await connect(owner, owner, notebook)) as Socket;
    await ipad.next("welcome");
    const phone = (await connect(owner, owner, notebook)) as Socket;
    expect(((await phone.next("welcome")).peers as unknown[]).length).toBe(1);
    phone.ws.send(JSON.stringify({ t: "add", page: "P", d: "S1" }));
    expect((await ipad.next("add")).d).toBe("S1");
    for (const s of [ipad, phone]) s.ws.close(1000);
  });

  it("tells the devices open in a notebook when another one saves it, whichever route it wrote through", async () => {
    const [owner, editor] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    const ipad = (await connect(owner, owner, notebook)) as Socket;
    await ipad.next("welcome");

    // The web saves the owner's page: the iPad, open in it, hears so at once.
    expect((await put(owner.token, `/v1/files/notebooks/${notebook}/drawings/P.drawing`, "ink")).status).toBe(200);
    expect((await ipad.next("saved")).from).toBe("server");
    // An editor's save through the shared route reaches the owner's room too.
    expect((await put(editor.token, `/v1/shared/${owner.userID}/${notebook}/files/notebooks/${notebook}/drawings/P.drawing`, "more")).status).toBe(200);
    await ipad.next("saved");
    // Files outside a notebook tell nobody.
    await put(owner.token, "/v1/files/folders/F.json", "{}");
    await settle();
    expect(ipad.messages.some((m) => m.t === "saved")).toBe(false);
    ipad.ws.close(1000);
  });

    it("doesn't tell the device that saved, and tells the others", async () => {
    const owner = await person();
    const notebook = crypto.randomUUID().toUpperCase();
    const ipad = (await connect(owner, owner, notebook, "ipad-1")) as Socket;
    const phone = (await connect(owner, owner, notebook, "phone-1")) as Socket;
    await ipad.next("welcome");
    await phone.next("welcome");
    const saved = await call(`/v1/files/notebooks/${notebook}/drawings/P.drawing`, {
      method: "PUT", token: owner.token, body: "ink", headers: { "x-etch-device": "ipad-1" },
    });
    expect(saved.status).toBe(200);
    expect(await phone.next("saved")).toMatchObject({ from: "server", by: "ipad-1" });
    await settle();
    expect(ipad.messages.some((m) => m.t === "saved"), "the saving device hears nothing").toBe(false);
    for (const s of [ipad, phone]) s.ws.close(1000);
  });

  it("closes a socket whose share was taken away", async () => {
    const [owner, editor, stranger] = [await person(), await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    expect(((await connect(stranger, owner, notebook)) as Response).status).toBe(403);
    const b = (await connect(editor, owner, notebook)) as Socket;
    await b.next("welcome");
    await call(`/v1/shares/${notebook}?email=${encodeURIComponent(editor.email)}`, { method: "DELETE", token: owner.token });
    for (let i = 0; i < 100 && !b.closed; i++) await settle();
    expect(b.closed?.code).toBe(4003);
  });

  it("tells an editor made a viewer at once", async () => {
    const [owner, editor] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    const b = (await connect(editor, owner, notebook)) as Socket;
    await b.next("welcome");
    await share(owner, notebook, editor.email, "view");
    expect((await b.next("role")).role).toBe("view");
    b.ws.close(1000);
  });
});

describe("the live budget", () => {
  it("refuses live writing past the day's free share", async () => {
    const stub = meter(testEnv as never);
    const day = Date.UTC(2031, 0, 5);
    expect((await stub.spendLive(liveBudget.messagesPerDay - 10, day)).allowed).toBe(true);
    const over = await stub.spendLive(20, day);
    expect(over.allowed).toBe(false);
    expect(over.reason).toContain("midnight UTC");
    expect((await stub.spendLive(0, day + 24 * 60 * 60 * 1000)).allowed).toBe(true);
  });
});

describe("limits that keep one account from spending everyone's free tier", () => {
  it("refuses files outside a library's folders, and ones too big to be a page", async () => {
    const owner = await person();
    expect((await put(owner.token, "/v1/files/junk/a1", "x")).status).toBe(400);
    const big = new Uint8Array(64 * 1024 * 1024 + 1);
    const response = await call("/v1/files/notebooks/AB12/assets/huge.pdf", { method: "PUT", token: owner.token, body: big });
    expect(response.status).toBe(413);
  });

  it("only shares a notebook that's in the sharer's library", async () => {
    const [owner, friend] = [await person(), await person()];
    const squatted = crypto.randomUUID().toUpperCase();
    const response = await call(`/v1/shares/${squatted}`, { method: "PUT", token: owner.token,
      body: JSON.stringify({ email: friend.email, role: "edit", name: "Physics notes" }) });
    expect(response.status).toBe(404);
    expect(((await (await call("/v1/shared", { token: friend.token })).json()) as { notebooks: unknown[] }).notebooks).toHaveLength(0);
  });

  it("answers a malformed path with 400, not a crash", async () => {
    const owner = await person();
    expect((await call("/v1/files/%E0%A4%A", { token: owner.token })).status).toBe(400);
  });

  it("relays only the fields a message kind carries, and only counts what it relays", async () => {
    const [owner, editor] = [await person(), await person()];
    const notebook = crypto.randomUUID().toUpperCase();
    await share(owner, notebook, editor.email, "edit");
    const a = (await connect(owner, owner, notebook)) as Socket;
    await a.next("welcome");
    const b = (await connect(editor, owner, notebook)) as Socket;
    await b.next("welcome");
    await a.next("join");
    b.ws.send(JSON.stringify({ t: "add", page: "P", d: "S1", role: "owner", name: "Alice", strokes: ["injected"] }));
    const added = await a.next("add");
    expect(Object.keys(added).sort()).toEqual(["d", "from", "page", "t"]);
    b.ws.send(JSON.stringify({ t: "page", page: "x".repeat(3000) }));
    b.ws.send(JSON.stringify({ t: "page", page: "Q" }));
    expect((await a.next("page")).page).toBe("Q");
    for (const s of [a, b]) s.ws.close(1000);
  });
});
