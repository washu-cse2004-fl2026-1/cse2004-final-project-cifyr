import { AuthError, issueSession, providers, sessionIdentity, verifyIdentityToken, type AuthEnv, type Identity } from "./auth";
import {
  conflictVersions,
  deleteTombstone,
  FilesError,
  listFiles,
  readConflict,
  readFile,
  resolveConflicts,
  writeFile,
  listAll,
  fileExists,
  checkWriter,
  type FilesEnv,
} from "./files";
import { budgets, liveBudget, meter } from "./meter";
import {
  checkEmail,
  checkNotebookID,
  checkOwner,
  checkRole,
  inbox,
  room,
  ShareError,
  sharedPath,
  type Role,
  type SharingEnv,
} from "./sharing";

export { NotebookRoom, ShareInbox } from "./sharing";

export { UsageMeter } from "./meter";
export { LibraryClock } from "./clock";
import { clock } from "./clock";
import { getLog, isAdmin, listLogs, LogsError, putLog, type LogsEnv } from "./logs";

// Routes, all JSON except file bodies:
//   POST   /v1/auth/google|apple    {identityToken} -> {token, userID}
//   POST   /v1/auth/renew           (with a valid session) -> {token, userID}
//   GET    /v1/account              -> {userID}
//   GET    /v1/version              -> {version}: goes up with every change to the library
//          ?shared=1                -> {version, shared: {"<owner>": n}}: /v1/shared/versions in the same request
//   GET    /v1/files                -> {files: [{path, size, modified, etag, conflicts, writer?}]}
//   GET    /v1/files/<path>         -> the file, with its ETag
//   PUT    /v1/files/<path>         body, optional If-Match and X-Etch-Writer -> {etag, size, modified, conflicted}
//   DELETE /v1/files/tombstones/... -> 204 (nothing else is ever deleted)
//   GET    /v1/conflicts/<path>     -> {versions: [...]}; ?version=<id> -> that version's bytes
//   DELETE /v1/conflicts/<path>     -> {resolved: n}; ?versions=<id>,<id> -> only those
// Sharing (sharing.ts), by verified email:
//   GET    /v1/shares/<notebook>                    -> {members: [{email, role}]}   one of your own notebooks
//   PUT    /v1/shares/<notebook>                    {email, role, name} -> {members}
//   DELETE /v1/shares/<notebook>?email=<address>    -> {members}
//   GET    /v1/shared                               -> {notebooks: [{owner, ownerEmail, notebookID, name, role}]}
//   GET    /v1/shared/versions                      -> {versions: {"<owner>": n}}: what to sync, in one request
//   DELETE /v1/shared/<owner>/<notebook>            -> 204: leave a notebook shared with you
//   GET    /v1/shared/<owner>/<notebook>/files      -> that notebook's files, and its tombstone if deleted
//   GET|PUT /v1/shared/<owner>/<notebook>/files/<path>, GET|DELETE .../conflicts/<path>: as /v1/files (PUT: edit only)
//   GET    /v1/live/<owner>/<notebook>              WebSocket: live writing (owner, editors and viewers)
//   PUT    /v1/logs/<device>/<day>/<file>           a compressed chunk of this device's beta event log
//   GET    /v1/admin/logs?prefix=  /v1/admin/logs/<key>   list and read logs (x-etch-admin: ADMIN_TOKEN)
export type Env = AuthEnv & FilesEnv & SharingEnv & LogsEnv & { WEB_ORIGINS?: string };

function json(body: unknown, status = 200, headers: HeadersInit = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", ...headers } });
}

function corsHeaders(request: Request, env: Env): Record<string, string> {
  const origin = request.headers.get("origin");
  const allowed = (env.WEB_ORIGINS ?? "").split(",").map((o) => o.trim()).filter(Boolean);
  if (!origin || !allowed.includes(origin)) return {};
  return {
    "access-control-allow-origin": origin,
    "access-control-allow-methods": "GET, PUT, POST, DELETE, OPTIONS",
    "access-control-allow-headers": "authorization, content-type, if-match, x-etch-writer, x-etch-device",
    "access-control-expose-headers": "etag",
    "access-control-max-age": "86400",
    vary: "origin",
  };
}

// A write to a notebook's files tells whoever has it open live, so their devices fetch it now instead of at their next
// poll: an iPad hears about the web's edits as soon as the phone's.
function announceSaved(env: Env, ctx: ExecutionContext | undefined, owner: string, path: string, device?: string | null): void {
  const notebookID = /^notebooks\/([^/]+)\//.exec(path)?.[1];
  if (!notebookID) return;
  const poke = room(env, owner, notebookID).saved(device ?? undefined).catch((err: unknown) => {
    console.error("Couldn't tell the room a notebook was saved", { notebook: notebookID, err: String(err) });
  });
  if (ctx) ctx.waitUntil(poke);
}

async function route(request: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
  const url = new URL(request.url);
  let path: string;
  try {
    path = decodeURIComponent(url.pathname);
  } catch {
    return json({ error: `Not a readable path: ${url.pathname.slice(0, 200)}` }, 400);
  }

  const signIn = /^\/v1\/auth\/(apple|google)$/.exec(path);
  if (signIn && request.method === "POST") {
    const provider = providers[signIn[1] as "apple" | "google"];
    const body = (await request.json().catch(() => ({}))) as { identityToken?: unknown };
    if (typeof body.identityToken !== "string") throw new AuthError(`Send {identityToken} from ${provider.title}`, 400);
    const identity = await verifyIdentityToken(provider, body.identityToken, env);
    console.log("Signed in", { provider: provider.name, userID: identity.userID, hasEmail: identity.email !== undefined });
    return json({ token: await issueSession(identity.userID, env, undefined, identity.email), userID: identity.userID, email: identity.email ?? null });
  }

  // The developer reads beta logs back with ADMIN_TOKEN; without it these routes don't exist.
  if (path.startsWith("/v1/admin/")) {
    if (!isAdmin(request, env)) return json({ error: "Not found" }, 404);
    if (path === "/v1/admin/logs" && request.method === "GET") {
      return json(await listLogs(env, url.searchParams.get("prefix") ?? "", url.searchParams.get("cursor") ?? undefined));
    }
    if (path.startsWith("/v1/admin/logs/") && request.method === "GET") {
      const object = await getLog(env, path.slice("/v1/admin/logs/".length));
      return new Response(object.body, { headers: { "content-length": String(object.size) } });
    }
    return json({ error: "Not found" }, 404);
  }

  const identity = await sessionIdentity(request, env);
  const user = identity.userID;
  if (path.startsWith("/v1/logs/") && request.method === "PUT") {
    return json(await putLog(env, user, path.slice("/v1/logs/".length), await request.arrayBuffer()));
  }
  if (path === "/v1/account" && request.method === "GET") return json({ userID: user });
  // A session still valid is traded for a fresh one, so a device that syncs now and then never has to sign in again.
  if (path === "/v1/auth/renew" && request.method === "POST") {
    console.log("Renewed a session", { userID: user });
    return json({ token: await issueSession(user, env, undefined, identity.email), userID: user, email: identity.email ?? null });
  }
  // Polled every few seconds by open devices; costs no R2 operations. Only a caller that asks pays for the shared
  // versions' inbox and clock lookups, since the iPad polls /v1/shared/versions on its own.
  if (path === "/v1/version" && request.method === "GET") {
    if (!url.searchParams.has("shared") || !identity.email) return json({ version: await clock(env, user).current() });
    const [version, shared] = await Promise.all([clock(env, user).current(), sharedVersions(env, identity.email)]);
    return json({ version, shared });
  }
  if (path === "/v1/usage" && request.method === "GET") {
    return json({ usage: await meter(env).current(), live: (await meter(env).spendLive(0)).usage, budgets: { ...budgets, live: liveBudget } });
  }

  if (path === "/v1/files" && request.method === "GET") return json({ files: await listFiles(env, user) });
  const own = /^\/v1\/(files|conflicts)\/([\s\S]*)$/.exec(path);
  if (own) {
    const library: Library = { owner: user, shared: false, path: (file) => file, checkEdit: () => {} };
    const answer = await fileRoute(request, env, url, ctx, library, own[1] as "files" | "conflicts", own[2]);
    if (answer) return answer;
  }
  const sharing = await routeSharing(request, env, identity, path, url, ctx);
  if (sharing) return sharing;
  return json({ error: `No route for ${request.method} ${url.pathname}` }, 404);
}

// Where a file route reads and writes: the writer's own library, or one notebook shared from someone else's.
interface Library {
  owner: string;
  shared: boolean;
  // The stored path a request names; a shared notebook keeps it to that notebook's files.
  path(file: string, writing: boolean): string;
  checkEdit(): void;
}

// A stored file as it was written. JSON says so, which lets Cloudflare compress it on the way out.
function fileResponse(object: R2ObjectBody, path: string, headers: Record<string, string> = {}): Response {
  if (path.endsWith(".json")) headers["content-type"] = "application/json";
  return new Response(object.body, { headers });
}

async function fileRoute(request: Request, env: Env, url: URL, ctx: ExecutionContext | undefined, library: Library, kind: "files" | "conflicts",
  file: string): Promise<Response | null> {
  const { owner } = library;
  if (kind === "files") {
    if (request.method === "GET") {
      const target = library.path(file, false);
      const object = await readFile(env, owner, target);
      return fileResponse(object, target, { etag: object.httpEtag, "content-length": String(object.size) });
    }
    if (request.method === "PUT") {
      library.checkEdit();
      const target = library.path(file, true);
      const written = await writeFile(env, owner, target, await request.arrayBuffer(), request.headers.get("if-match"),
        checkWriter(request.headers.get("x-etch-writer")), library.shared);
      announceSaved(env, ctx, owner, target, request.headers.get("x-etch-device"));
      return json(written);
    }
    if (request.method === "DELETE" && !library.shared) {
      await deleteTombstone(env, owner, file);
      return new Response(null, { status: 204 });
    }
    return null;
  }
  const target = library.path(file, request.method !== "GET");
  const version = url.searchParams.get("version");
  if (request.method === "GET" && version) return fileResponse(await readConflict(env, owner, target, version), target);
  if (request.method === "GET") return json({ versions: await conflictVersions(env, owner, target) });
  if (request.method === "DELETE") {
    library.checkEdit();
    const only = url.searchParams.get("versions");
    return json({ resolved: await resolveConflicts(env, owner, target, only === null ? undefined : only.split(",").filter(Boolean)) });
  }
  return null;
}

function needEmail(identity: Identity): string {
  if (!identity.email) throw new ShareError("Sign in to Etch again so it knows your email; sharing goes by it", 403);
  return identity.email;
}

// What the signed-in person may do in a notebook: its owner, or the role it was shared with them in.
async function access(env: Env, identity: Identity, owner: string, notebookID: string): Promise<Role | "owner"> {
  if (identity.userID === owner) return "owner";
  const role = await room(env, owner, notebookID).roleOf(identity.email);
  if (!role) throw new ShareError("This notebook isn't shared with you", 403);
  return role;
}

// The library version of each owner whose notebooks are shared with this address.
async function sharedVersions(env: Env, email: string): Promise<Record<string, number>> {
  const owners = [...new Set((await inbox(env, email).list()).map((entry) => entry.owner))];
  const versions: Record<string, number> = {};
  await Promise.all(owners.map(async (owner) => { versions[owner] = await clock(env, owner).current(); }));
  return versions;
}

async function routeSharing(request: Request, env: Env, identity: Identity, path: string, url: URL, ctx?: ExecutionContext): Promise<Response | null> {
  const user = identity.userID;
  const own = /^\/v1\/shares\/([^/]+)$/.exec(path);
  if (own) {
    const notebookID = checkNotebookID(own[1]);
    const notebookRoom = room(env, user, notebookID);
    if (request.method === "GET") return json({ members: (await notebookRoom.listing()).members });
    if (request.method === "PUT") {
      const body = (await request.json().catch(() => ({}))) as { email?: unknown; role?: unknown; name?: unknown };
      const email = checkEmail(body.email), role = checkRole(body.role);
      // Shared from a verified address, and only a notebook that's really in this library: no shares under someone
      // else's notebook ID, and no anonymous ones.
      needEmail(identity);
      if (email === identity.email) throw new ShareError("That's your own address; the notebook is already yours", 400);
      if (!(await fileExists(env, user, `notebooks/${notebookID}/notebook.json`))) {
        throw new ShareError("This notebook hasn't synced to Etch's server yet; share it once it has", 404);
      }
      const name = typeof body.name === "string" && body.name.trim() ? body.name.trim().slice(0, 200) : "Shared notebook";
      const info = { owner: user, ownerEmail: identity.email, notebookID, name };
      const members = await notebookRoom.share(info, email, role);
      if (!(await inbox(env, email).add({ ...info, role, sharedAt: new Date().toISOString() }))) {
        await notebookRoom.unshare(email);
        throw new ShareError("That person has too many notebooks shared with them", 429);
      }
      return json({ members });
    }
    if (request.method === "DELETE") {
      const email = checkEmail(url.searchParams.get("email"));
      const { members } = await notebookRoom.unshare(email);
      await inbox(env, email).remove(user, notebookID);
      return json({ members });
    }
  }

  if (path === "/v1/shared" && request.method === "GET") return json({ notebooks: await inbox(env, needEmail(identity)).list() });
  if (path === "/v1/shared/versions" && request.method === "GET") return json({ versions: await sharedVersions(env, needEmail(identity)) });

  const shared = /^\/v1\/shared\/([^/]+)\/([^/]+)(?:\/(files|conflicts)(?:\/(.+))?)?$/.exec(path);
  if (shared) {
    const owner = checkOwner(shared[1]), notebookID = checkNotebookID(shared[2]);
    const [, , , kind, file] = shared;
    if (!kind && request.method === "DELETE") {
      const email = needEmail(identity);
      await room(env, owner, notebookID).unshare(email);
      await inbox(env, email).remove(owner, notebookID);
      console.log("Left a shared notebook", { user, owner, notebookID });
      return new Response(null, { status: 204 });
    }
    const role = await access(env, identity, owner, notebookID);
    if (kind === "files" && !file && request.method === "GET") {
      const files = await listFiles(env, owner, `notebooks/${notebookID}/`);
      const tombstone = await fileExists(env, owner, `tombstones/notebook-${notebookID}.json`);
      return json({ files: tombstone ? [...files, tombstone] : files });
    }
    if (kind && file) {
      const library: Library = {
        owner,
        shared: true,
        path: (named, writing) => sharedPath(notebookID, named, writing),
        checkEdit: () => {
          if (role === "view") throw new ShareError("This notebook is shared with you to view, not to edit", 403);
        },
      };
      const answer = await fileRoute(request, env, url, ctx, library, kind as "files" | "conflicts", file);
      if (answer) return answer;
    }
  }

  const live = /^\/v1\/live\/([^/]+)\/([^/]+)$/.exec(path);
  if (live && request.method === "GET") {
    const owner = checkOwner(live[1]), notebookID = checkNotebookID(live[2]);
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") throw new ShareError("Live writing needs a WebSocket", 426);
    const role = await access(env, identity, owner, notebookID);
    // The owner's own devices write together live even in a notebook shared with nobody; a quiet socket hibernates.
    const notebookRoom = room(env, owner, notebookID);
    const today = await meter(env).spendLive(0);
    if (!today.allowed) throw new ShareError(today.reason ?? "Live writing is paused for today", 429);
    const headers = new Headers(request.headers);
    headers.set("x-etch-user", user);
    headers.set("x-etch-role", role);
    if (identity.email) headers.set("x-etch-email", identity.email);
    else headers.delete("x-etch-email");
    return notebookRoom.fetch(new Request(request.url, { headers }));
  }
  return null;
}

// The bucket's real size, hourly: the running total drifts with deletes and failed writes, and this corrects it.
export async function recount(env: Env): Promise<void> {
  const objects = await listAll(env.FILES, "");
  const bytes = objects.reduce((sum, object) => sum + object.size, 0);
  const usage = await meter(env).reconcile(bytes, objects.calls ?? 1);
  console.log("Recounted storage", { objects: objects.length, bytes, usage });
}

export default {
  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(recount(env));
  },

  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const cors = corsHeaders(request, env);
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    try {
      const response = await route(request, env, ctx);
      // A WebSocket upgrade's headers are immutable, and a browser applies no CORS to a socket anyway.
      if (response.status === 101) return response;
      for (const [name, value] of Object.entries(cors)) response.headers.set(name, value);
      return response;
    } catch (error) {
      if (error instanceof AuthError || error instanceof FilesError || error instanceof ShareError || error instanceof LogsError) {
        console.log("Refused", { method: request.method, path: new URL(request.url).pathname, status: error.status, reason: error.message });
        return json({ error: error.message }, error.status, cors);
      }
      console.error("Request failed", { method: request.method, path: new URL(request.url).pathname, error: String(error), stack: (error as Error)?.stack });
      return json({ error: "Something went wrong on Etch's server" }, 500, cors);
    }
  },
} satisfies ExportedHandler<Env>;
