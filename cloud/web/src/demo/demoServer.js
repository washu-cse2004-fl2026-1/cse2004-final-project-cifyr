// The demo's sync server, inside the browser: the same routes and file semantics as cloud/worker for one library,
// kept in IndexedDB, so the demo runs the signed-in app's own code with no account and no network.
// One writer at a time, so a write never conflicts; sharing and live writing need a real account.

import { demoLibrary } from "./seed.js";

const dbName = "etch-demo";
const storeName = "files";

// Each file as { body, etag, modified, writer }, keyed by its library path.
export function memoryStorage(initial = []) {
  const files = new Map(initial);
  return {
    load: async () => [...files],
    save: async (path, record) => void files.set(path, record),
    files,
  };
}

function request(req) {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

// Falls back to memory, logged, where IndexedDB isn't there (a private window in some browsers, or tests).
export function browserStorage(indexedDB = globalThis.indexedDB) {
  if (!indexedDB) {
    console.error("this browser has no IndexedDB; the demo's notebooks last until the tab closes");
    return memoryStorage();
  }
  let opening = null;
  const open = () => {
    opening ??= new Promise((resolve, reject) => {
      const req = indexedDB.open(dbName, 1);
      req.onupgradeneeded = () => req.result.createObjectStore(storeName);
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(new Error(`Couldn't open the demo's storage: ${req.error?.message ?? req.error}`, { cause: req.error }));
    });
    return opening;
  };
  return {
    async load() {
      const db = await open();
      const store = db.transaction(storeName, "readonly").objectStore(storeName);
      const [keys, values] = await Promise.all([request(store.getAllKeys()), request(store.getAll())]);
      return keys.map((key, i) => [key, values[i]]);
    },
    async save(path, record) {
      const db = await open();
      const tx = db.transaction(storeName, "readwrite");
      tx.objectStore(storeName).put(record, path);
      await new Promise((resolve, reject) => {
        tx.oncomplete = resolve;
        tx.onerror = () => reject(tx.error);
      });
    },
  };
}

const json = (body, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const newETag = () => `"demo-${crypto.randomUUID()}"`;

/** @param {{ storage?: ReturnType<typeof memoryStorage>, seed?: () => [string, string][] }} options */
export function demoServer({ storage = browserStorage(), seed = demoLibrary } = {}) {
  const files = new Map();
  let version = 1;

  const put = (path, body, writer = "web") => {
    const record = { body, etag: newETag(), modified: new Date().toISOString(), writer };
    files.set(path, record);
    version++;
    storage.save(path, record).catch((err) => console.error("the demo couldn't keep a file in this browser", { path, err }));
    return record;
  };

  const ready = (async () => {
    let stored = [];
    try {
      stored = await storage.load();
    } catch (err) {
      console.error("couldn't read the demo's saved notebooks; starting fresh", { err });
    }
    for (const [path, record] of stored) files.set(path, record);
    if (files.size === 0) {
      const seeded = seed();
      console.info("starting the demo library", { files: seeded.length });
      for (const [path, body] of seeded) put(path, body);
    } else {
      console.info("reopened the demo library", { files: files.size });
    }
  })();

  async function handle(url, init = {}) {
    await ready;
    const method = init.method ?? "GET";
    const parsed = new URL(url);
    const path = decodeURIComponent(parsed.pathname);

    if (path === "/v1/version") return json(parsed.searchParams.has("shared") ? { version, shared: {} } : { version });
    if (path === "/v1/shared") return json({ notebooks: [] });
    if (path === "/v1/shared/versions") return json({ versions: {} });
    if (path.startsWith("/v1/shares/")) return json({ error: "Sign in with Google to share notebooks" }, 403);
    if (path.startsWith("/v1/auth/")) return json({ error: "The demo has no account to sign in to" }, 400);

    const m = /^\/v1\/(files|conflicts)(?:\/(.+))?$/.exec(path);
    if (!m) {
      console.error("the demo has no route for a request", { method, path });
      return json({ error: `No route for ${method} ${path}` }, 404);
    }
    const [, kind, filePath] = m;
    if (kind === "conflicts") return json(method === "DELETE" ? { resolved: 0 } : { versions: [] });
    if (!filePath && method === "GET") {
      return json({ files: [...files].map(([p, f]) => ({ path: p, size: f.body.length, modified: f.modified, etag: f.etag, conflicts: false, writer: f.writer })) });
    }
    if (method === "GET") {
      const file = files.get(filePath);
      return file ? new Response(file.body, { headers: { etag: file.etag } }) : json({ error: `No file at ${filePath}` }, 404);
    }
    if (method === "PUT") {
      // PDFs and pictures stay bytes, as R2 keeps them; JSON stays text.
      const body = ArrayBuffer.isView(init.body) ? new Uint8Array(init.body.buffer, init.body.byteOffset, init.body.byteLength) : String(init.body);
      const record = put(filePath, body, init.headers?.["x-etch-writer"] ?? "web");
      return json({ etag: record.etag, size: body.length, modified: record.modified, conflicted: false });
    }
    return json({ error: `No route for ${method} ${path}` }, 404);
  }

  return { fetch: handle, ready, files, get version() { return version; } };
}
