// The client for Etch's sync server (cloud/worker/src/index.ts lists every route). Files are read and written by
// library path; a notebook shared with this account is reached through its owner's library.

import { defaults } from "./config.js";

export const defaultBaseURL = defaults.baseURL;
export const writerName = "web";
// Sent as If-Match for a file this browser never read: if one exists after all, the server keeps it as a conflict
// version instead of overwriting it unseen.
export const unseenETag = '"etch-web-unseen"';
// Browsers refuse keepalive requests whose bodies add up past 64 KB; this leaves room for headers.
export const keepaliveLimit = 60_000;

export class ApiError extends Error {
  constructor(message, { status, path, method, cause } = {}) {
    super(message, { cause });
    this.name = "ApiError";
    this.status = status;
    this.path = path;
    this.method = method;
  }
}

// The session was refused: the app signs out and asks for a sign-in.
export class SignedOutError extends ApiError {
  constructor(message, details) {
    super(message, details);
    this.name = "SignedOutError";
  }
}

/** @typedef {{ kind: "own" } | { kind: "shared", owner: string, notebookID: string }} Scope */
export const ownScope = Object.freeze({ kind: "own" });

/**
 * @param {{ baseURL?: string, getToken?: () => string | null | undefined, onSignedOut?: (err: Error) => void,
 *   fetch?: typeof fetch }} options
 */
export function createApi({ baseURL = defaultBaseURL, getToken = () => null, onSignedOut = () => {}, fetch: fetchImpl } = {}) {
  const root = baseURL.replace(/\/+$/, "");
  const doFetch = fetchImpl ?? ((...args) => globalThis.fetch(...args));

  /** @param {Scope} scope */
  const route = (scope, kind, path = "") => {
    const tail = path ? `/${path}` : "";
    if (scope.kind === "shared") return `/v1/shared/${encodeURIComponent(scope.owner)}/${scope.notebookID}/${kind}${tail}`;
    return `/v1/${kind}${tail}`;
  };

  async function send(method, route, { body, headers = {}, auth = true, what = route, keepalive = false } = {}) {
    const allHeaders = { ...headers };
    if (auth) {
      const token = getToken();
      if (!token) {
        const err = new SignedOutError(`Sign in to Etch to reach ${what}`, { status: 401, path: what, method });
        onSignedOut(err);
        throw err;
      }
      allHeaders.authorization = `Bearer ${token}`;
    }
    let response;
    try {
      response = await doFetch(root + route, keepalive ? { method, headers: allHeaders, body, keepalive: true } : { method, headers: allHeaders, body });
    } catch (err) {
      console.error("request didn't reach Etch's server", { method, route, err });
      throw new ApiError(`Couldn't reach Etch's server for ${what}: ${err?.message ?? err}`, { path: what, method, cause: err });
    }
    if (response.ok) return response;
    let reason = "";
    try {
      const text = await response.text();
      try {
        reason = JSON.parse(text).error ?? text;
      } catch {
        reason = text;
      }
    } catch (err) {
      reason = String(err);
    }
    const message = `Etch's server refused ${method} ${what} (HTTP ${response.status})${reason ? `: ${reason}` : ""}`;
    console.error("request refused", { method, route, status: response.status, reason });
    if (response.status === 401 && auth) {
      const err = new SignedOutError(message, { status: 401, path: what, method });
      onSignedOut(err);
      throw err;
    }
    throw new ApiError(message, { status: response.status, path: what, method });
  }

  const json = async (response, what) => {
    try {
      return await response.json();
    } catch (err) {
      throw new ApiError(`Etch's server sent something unreadable for ${what}`, { status: response.status, path: what, cause: err });
    }
  };

  return {
    baseURL: root,

    /** @returns {Promise<{ token: string, userID: string, email: string | null }>} */
    async signInWithGoogle(identityToken) {
      console.info("signing in with Google", { baseURL: root });
      const response = await send("POST", "/v1/auth/google", {
        auth: false,
        what: "Google sign-in",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ identityToken }),
      });
      return json(response, "Google sign-in");
    },

    async renew() {
      console.info("renewing the session");
      return json(await send("POST", "/v1/auth/renew", { what: "session renewal" }), "session renewal");
    },

    async version() {
      return (await json(await send("GET", "/v1/version", { what: "the library version" }), "the library version")).version;
    },

    // The library version and, when asked, each sharing owner's in the same request; `shared` is null from a server
    // that doesn't send it yet.
    async versions({ shared = false } = {}) {
      const what = "the library version";
      const body = await json(await send("GET", shared ? "/v1/version?shared=1" : "/v1/version", { what }), what);
      return { version: body.version, shared: body.shared ?? null };
    },

    async sharedVersions() {
      return (await json(await send("GET", "/v1/shared/versions", { what: "shared versions" }), "shared versions")).versions ?? {};
    },

    async sharedNotebooks() {
      return (await json(await send("GET", "/v1/shared", { what: "notebooks shared with you" }), "notebooks shared with you")).notebooks ?? [];
    },

    /** @param {Scope} scope @returns {Promise<{ path: string, size: number, modified: string, etag: string, conflicts: boolean, writer?: string }[]>} */
    async listFiles(scope = ownScope) {
      const what = scope.kind === "shared" ? `the files of shared notebook ${scope.notebookID}` : "your library";
      return (await json(await send("GET", route(scope, "files"), { what }), what)).files ?? [];
    },

    /** @param {Scope} scope @returns {Promise<{ etag: string | null, response: Response }>} */
    async readFile(scope, path) {
      const response = await send("GET", route(scope, "files", path), { what: path });
      return { etag: response.headers.get("etag"), response };
    },

    async readJSON(scope, path) {
      const { etag, response } = await this.readFile(scope, path);
      return { etag, json: await json(response, path) };
    },

    async readBlob(scope, path) {
      const { etag, response } = await this.readFile(scope, path);
      return { etag, blob: await response.blob() };
    },

    /**
     * Every write names its base version (If-Match) and its writer, so the server keeps any newer version as a
     * conflict and the iPad knows the web wrote it.
     * `keepalive` lets the request outlive the page (a save started as the tab closes); browsers cap such bodies at
     * 64 KB, so a larger one goes as an ordinary request.
     * @param {Scope} scope @param {string} path @param {string} body @param {string | null | undefined} etag
     * @returns {Promise<{ etag: string, size: number, modified: string, conflicted: boolean }>}
     */
    async writeFile(scope, path, body, etag, { keepalive = false, contentType = "application/json" } = {}) {
      const survives = keepalive && body.length < keepaliveLimit;
      console.info("saving", { path, scope: scope.kind, ifMatch: etag ?? unseenETag, bytes: body.length, keepalive: survives });
      const response = await send("PUT", route(scope, "files", path), {
        what: path,
        body,
        keepalive: survives,
        headers: { "content-type": contentType, "if-match": etag ?? unseenETag, "x-etch-writer": writerName },
      });
      const result = await json(response, path);
      console.info("saved", { path, etag: result.etag, conflicted: result.conflicted });
      return result;
    },

    /** @returns {Promise<string[]>} */
    async conflictVersions(scope, path) {
      const what = `conflict versions of ${path}`;
      return (await json(await send("GET", route(scope, "conflicts", path), { what }), what)).versions ?? [];
    },

    async readConflictJSON(scope, path, version) {
      const what = `conflict version ${version} of ${path}`;
      return json(await send("GET", `${route(scope, "conflicts", path)}?version=${encodeURIComponent(version)}`, { what }), what);
    },

    // Only the versions this browser read and merged: one set aside since then waits for the next round.
    // Who one of your own notebooks is shared with, by verified Google address (sharing.ts).
    async members(notebookID) {
      const what = "who it's shared with";
      return (await json(await send("GET", `/v1/shares/${notebookID.toUpperCase()}`, { what }), what)).members ?? [];
    },

    async share(notebookID, { email, role, name }) {
      const what = "the share";
      console.info("sharing a notebook", { notebookID, role });
      const body = JSON.stringify({ email, role, name });
      return (await json(await send("PUT", `/v1/shares/${notebookID.toUpperCase()}`, { body, headers: { "content-type": "application/json" }, what }), what)).members ?? [];
    },

    async unshare(notebookID, email) {
      const what = "the share";
      console.info("unsharing a notebook", { notebookID });
      return (await json(await send("DELETE", `/v1/shares/${notebookID.toUpperCase()}?email=${encodeURIComponent(email)}`, { what }), what)).members ?? [];
    },

    async resolveConflicts(scope, path, versions) {
      const what = `conflict versions of ${path}`;
      const query = `?versions=${versions.map(encodeURIComponent).join(",")}`;
      return (await json(await send("DELETE", route(scope, "conflicts", path) + query, { what }), what)).resolved;
    },
  };
}
