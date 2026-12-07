// An in-memory stand-in for cloud/worker with the same file semantics (files.ts): a PUT whose If-Match isn't the
// current version still lands, and the version it replaced is kept as a conflict. Requests are recorded.

// `sharedInVersion: false` stands in for a worker from before /v1/version?shared=1.
export function fakeServer({ token = "session-token", email = "me@example.com", sharedInVersion = true } = {}) {
  const files = new Map();
  const conflicts = new Map();
  const shared = new Map();
  const requests = [];
  let version = 0;
  let etagCounter = 0;
  let conflictCounter = 0;
  const nextETag = () => `"etag-${++etagCounter}"`;

  const json = (body, status = 200, headers = {}) =>
    new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", ...headers } });

  function put(path, body, ifMatch, writer) {
    const current = files.get(path);
    let conflicted = false;
    if (current && ifMatch !== null && current.etag !== ifMatch) {
      const list = conflicts.get(path) ?? [];
      list.push({ id: `v${++conflictCounter}`, body: current.body });
      conflicts.set(path, list);
      conflicted = true;
    }
    const etag = nextETag();
    files.set(path, { body, etag, writer: writer ?? undefined, modified: new Date().toISOString() });
    version++;
    return { etag, size: body.length, modified: new Date().toISOString(), conflicted };
  }

  async function handle(url, init = {}) {
    const method = init.method ?? "GET";
    const parsed = new URL(url);
    const path = decodeURIComponent(parsed.pathname);
    const headers = Object.fromEntries(Object.entries(init.headers ?? {}).map(([k, v]) => [k.toLowerCase(), v]));
    requests.push({ method, path, search: parsed.search, headers, body: init.body, keepalive: !!init.keepalive });

    if (path === "/v1/auth/google" && method === "POST") return json({ token, userID: "google.1", email });
    if (headers.authorization !== `Bearer ${token}`) return json({ error: "The session has expired; sign in again" }, 401);
    if (path === "/v1/auth/renew") return json({ token, userID: "google.1", email });
    const sharedVersions = () => Object.fromEntries([...shared.values()].map((s) => [s.entry.owner, s.version]));
    if (path === "/v1/version") return json(sharedInVersion && parsed.searchParams.has("shared") ? { version, shared: sharedVersions() } : { version });
    if (path === "/v1/shared") return json({ notebooks: [...shared.values()].map((s) => s.entry) });
    if (path === "/v1/shared/versions") return json({ versions: sharedVersions() });

    let filePath = null, kind = null, within = "";
    let m = /^\/v1\/(files|conflicts)(?:\/(.+))?$/.exec(path);
    if (m) [kind, filePath] = [m[1], m[2]];
    m = /^\/v1\/shared\/([^/]+)\/([^/]+)\/(files|conflicts)(?:\/(.+))?$/.exec(path);
    if (m) {
      [kind, filePath] = [m[3], m[4]];
      within = `notebooks/${m[2]}/`;
      if (shared.get(`${m[1]}/${m[2]}`)?.entry.role === "view" && method !== "GET") return json({ error: "view only" }, 403);
    }

    if (kind === "files" && !filePath && method === "GET") {
      // A shared notebook's listing holds only that notebook's files (the worker adds its tombstone too).
      const listed = [...files].filter(([p]) => p.startsWith(within) || (within && p === `tombstones/notebook-${within.split("/")[1]}.json`));
      return json({ files: listed.map(([p, f]) => ({ path: p, size: f.body.length, modified: f.modified, etag: f.etag,
        conflicts: (conflicts.get(p) ?? []).length > 0, ...(f.writer ? { writer: f.writer } : {}) })) });
    }
    if (kind === "files" && method === "GET") {
      const file = files.get(filePath);
      if (!file) return json({ error: `No file at ${filePath}` }, 404);
      return new Response(file.body, { headers: { etag: file.etag } });
    }
    // Uploaded PDFs and pictures stay bytes, as R2 keeps them; JSON is kept as its text.
    const body = init.body instanceof Uint8Array ? init.body : String(init.body);
    if (kind === "files" && method === "PUT") return json(put(filePath, body, headers["if-match"] ?? null, headers["x-etch-writer"]));
    if (kind === "conflicts" && method === "GET") {
      const v = parsed.searchParams.get("version");
      const list = conflicts.get(filePath) ?? [];
      if (v) {
        const found = list.find((c) => c.id === v);
        return found ? new Response(found.body) : json({ error: "no version" }, 404);
      }
      return json({ versions: list.map((c) => c.id) });
    }
    if (kind === "conflicts" && method === "DELETE") {
      const only = parsed.searchParams.get("versions")?.split(",");
      const list = conflicts.get(filePath) ?? [];
      const keep = list.filter((c) => only && !only.includes(c.id));
      conflicts.set(filePath, keep);
      return json({ resolved: list.length - keep.length });
    }
    return json({ error: `No route for ${method} ${path}` }, 404);
  }

  return {
    fetch: handle,
    files,
    conflicts,
    requests,
    shared,
    // Another device's write, as the iPad would make it (no writer header).
    write(path, body, writer) {
      return put(path, typeof body === "string" ? body : JSON.stringify(body), null, writer);
    },
    get version() {
      return version;
    },
  };
}
