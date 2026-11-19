import { AuthError, issueSession, providers, sessionUser, verifyIdentityToken, type AuthEnv } from "./auth";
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
  type FilesEnv,
} from "./files";
import { budgets, meter } from "./meter";

export { UsageMeter } from "./meter";
export { LibraryClock } from "./clock";
import { clock } from "./clock";

// Routes, all JSON except file bodies:
//   POST   /v1/auth/google|apple    {identityToken} -> {token, userID}
//   POST   /v1/auth/renew           (with a valid session) -> {token, userID}
//   GET    /v1/account              -> {userID}
//   GET    /v1/version              -> {version}: goes up with every change to the library
//   GET    /v1/files                -> {files: [{path, size, modified, etag, conflicts}]}
//   GET    /v1/files/<path>         -> the file, with its ETag
//   PUT    /v1/files/<path>         body, optional If-Match -> {etag, size, modified, conflicted}
//   DELETE /v1/files/tombstones/... -> 204 (nothing else is ever deleted)
//   GET    /v1/conflicts/<path>     -> {versions: [...]}; ?version=<id> -> that version's bytes
//   DELETE /v1/conflicts/<path>     -> {resolved: n}; ?versions=<id>,<id> -> only those
export type Env = AuthEnv & FilesEnv & { WEB_ORIGINS?: string };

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
    "access-control-allow-headers": "authorization, content-type, if-match",
    "access-control-expose-headers": "etag",
    "access-control-max-age": "86400",
    vary: "origin",
  };
}

async function route(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);
  const path = decodeURIComponent(url.pathname);

  const signIn = /^\/v1\/auth\/(apple|google)$/.exec(path);
  if (signIn && request.method === "POST") {
    const provider = providers[signIn[1] as "apple" | "google"];
    const body = (await request.json().catch(() => ({}))) as { identityToken?: unknown };
    if (typeof body.identityToken !== "string") throw new AuthError(`Send {identityToken} from ${provider.title}`, 400);
    const userID = await verifyIdentityToken(provider, body.identityToken, env);
    console.log("Signed in", { provider: provider.name, userID });
    return json({ token: await issueSession(userID, env), userID });
  }

  const user = await sessionUser(request, env);
  if (path === "/v1/account" && request.method === "GET") return json({ userID: user });
  // A session still valid is traded for a fresh one, so a device that syncs now and then never has to sign in again.
  if (path === "/v1/auth/renew" && request.method === "POST") {
    console.log("Renewed a session", { userID: user });
    return json({ token: await issueSession(user, env), userID: user });
  }
  // Polled every few seconds by open devices; costs no R2 operations.
  if (path === "/v1/version" && request.method === "GET") return json({ version: await clock(env, user).current() });
  if (path === "/v1/usage" && request.method === "GET") return json({ usage: await meter(env).current(), budgets });

  if (path === "/v1/files" && request.method === "GET") return json({ files: await listFiles(env, user) });
  if (path.startsWith("/v1/files/")) {
    const file = path.slice("/v1/files/".length);
    switch (request.method) {
      case "GET": {
        const object = await readFile(env, user, file);
        return new Response(object.body, { headers: { etag: object.httpEtag, "content-length": String(object.size) } });
      }
      case "PUT":
        return json(await writeFile(env, user, file, await request.arrayBuffer(), request.headers.get("if-match")));
      case "DELETE":
        await deleteTombstone(env, user, file);
        return new Response(null, { status: 204 });
    }
  }
  if (path.startsWith("/v1/conflicts/")) {
    const file = path.slice("/v1/conflicts/".length);
    const version = url.searchParams.get("version");
    if (request.method === "GET" && version) return new Response((await readConflict(env, user, file, version)).body);
    if (request.method === "GET") return json({ versions: await conflictVersions(env, user, file) });
    if (request.method === "DELETE") {
      const only = url.searchParams.get("versions");
      return json({ resolved: await resolveConflicts(env, user, file, only === null ? undefined : only.split(",").filter(Boolean)) });
    }
  }
  return json({ error: `No route for ${request.method} ${url.pathname}` }, 404);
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

  async fetch(request: Request, env: Env): Promise<Response> {
    const cors = corsHeaders(request, env);
    if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
    try {
      const response = await route(request, env);
      for (const [name, value] of Object.entries(cors)) response.headers.set(name, value);
      return response;
    } catch (error) {
      if (error instanceof AuthError || error instanceof FilesError) {
        console.log("Refused", { method: request.method, path: new URL(request.url).pathname, status: error.status, reason: error.message });
        return json({ error: error.message }, error.status, cors);
      }
      console.error("Request failed", { method: request.method, path: new URL(request.url).pathname, error: String(error), stack: (error as Error)?.stack });
      return json({ error: "Something went wrong on Etch's server" }, 500, cors);
    }
  },
} satisfies ExportedHandler<Env>;
