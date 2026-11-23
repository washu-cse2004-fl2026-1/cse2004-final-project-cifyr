import { describe, expect, it, vi } from "vitest";
import { ApiError, createApi, ownScope, SignedOutError, unseenETag } from "../src/api.js";
import { fakeServer } from "./fakeServer.js";

const make = (server, extra = {}) => createApi({ baseURL: "https://etch.test/", getToken: () => "session-token", fetch: server.fetch, ...extra });

describe("the API client", () => {
  it("trades a Google ID token for a session without sending one", async () => {
    const server = fakeServer();
    const api = make(server, { getToken: () => null });
    expect(await api.signInWithGoogle("google-id-token")).toEqual({ token: "session-token", userID: "google.1", email: "me@example.com" });
    const [request] = server.requests;
    expect(request).toMatchObject({ method: "POST", path: "/v1/auth/google" });
    expect(JSON.parse(request.body)).toEqual({ identityToken: "google-id-token" });
    expect(request.headers.authorization).toBeUndefined();
  });

  it("sends If-Match with the last etag read and names itself as the web writer", async () => {
    const server = fakeServer();
    const api = make(server);
    const first = await api.writeFile(ownScope, "folders/A.json", "{}", null);
    await api.writeFile(ownScope, "folders/A.json", '{"a":1}', first.etag);
    const puts = server.requests.filter((r) => r.method === "PUT");
    expect(puts.map((r) => r.headers["if-match"])).toEqual([unseenETag, first.etag]);
    expect(puts.every((r) => r.headers["x-etch-writer"] === "web")).toBe(true);
    const listing = await api.listFiles(ownScope);
    expect(listing[0]).toMatchObject({ path: "folders/A.json", writer: "web" });
  });

  it("reports a write over a version it hadn't seen, then reads and resolves only the versions read", async () => {
    const server = fakeServer();
    const api = make(server);
    const mine = await api.writeFile(ownScope, "notebooks/N/drawings/P.ink.json", "mine", null);
    server.write("notebooks/N/drawings/P.ink.json", '{"theirs":true}');
    const result = await api.writeFile(ownScope, "notebooks/N/drawings/P.ink.json", "mine again", mine.etag);
    expect(result.conflicted).toBe(true);
    const versions = await api.conflictVersions(ownScope, "notebooks/N/drawings/P.ink.json");
    expect(versions).toHaveLength(1);
    expect(await api.readConflictJSON(ownScope, "notebooks/N/drawings/P.ink.json", versions[0])).toEqual({ theirs: true });
    expect(await api.resolveConflicts(ownScope, "notebooks/N/drawings/P.ink.json", versions)).toBe(1);
    const del = server.requests.find((r) => r.method === "DELETE");
    expect(del.path).toBe("/v1/conflicts/notebooks/N/drawings/P.ink.json");
    expect(del.search).toBe(`?versions=${versions[0]}`);
  });

  it("reaches a shared notebook through its owner's library", async () => {
    const server = fakeServer();
    const api = make(server);
    const scope = { kind: "shared", owner: "google.42", notebookID: "NB" };
    await api.listFiles(scope);
    await api.writeFile(scope, "notebooks/NB/drawings/P.ink.json", "{}", '"e1"');
    await api.conflictVersions(scope, "notebooks/NB/drawings/P.ink.json");
    expect(server.requests.map((r) => `${r.method} ${r.path}`)).toEqual([
      "GET /v1/shared/google.42/NB/files",
      "PUT /v1/shared/google.42/NB/files/notebooks/NB/drawings/P.ink.json",
      "GET /v1/shared/google.42/NB/conflicts/notebooks/NB/drawings/P.ink.json",
    ]);
  });

  it("signs out on a 401 and says what was refused", async () => {
    const server = fakeServer();
    const onSignedOut = vi.fn();
    const api = make(server, { getToken: () => "stale", onSignedOut });
    const failure = api.version();
    await expect(failure).rejects.toBeInstanceOf(SignedOutError);
    await expect(api.version()).rejects.toThrow("HTTP 401");
    expect(onSignedOut).toHaveBeenCalledTimes(2);
  });

  it("names the path and status of any other refusal, and a network failure", async () => {
    const api = make(fakeServer());
    const missing = await api.readFile(ownScope, "folders/missing.json").catch((err) => err);
    expect(missing).toBeInstanceOf(ApiError);
    expect(missing).toMatchObject({ status: 404, path: "folders/missing.json" });
    expect(missing.message).toContain("No file at folders/missing.json");

    const offline = createApi({ getToken: () => "t", fetch: () => Promise.reject(new TypeError("Failed to fetch")) });
    await expect(offline.version()).rejects.toThrow("Couldn't reach Etch's server for the library version: Failed to fetch");
  });
});
