import { describe, expect, it, vi } from "vitest";
import sample from "../../fixtures/sample.ink.json";
import { createApi, ownScope } from "../src/api.js";
import { inkPage, makeStroke, parseInk } from "../src/ink.js";
import { makeNotebookDocument, encodeNotebookDocument, parseNotebookDocument, paths } from "../src/library.js";
import { LibrarySync, NotebookSession } from "../src/sync.js";
import { fakeServer } from "./fakeServer.js";

const [a, b, c] = parseInk(structuredClone(sample)).strokes;
const ids = (list) => list.map((s) => s.id);
const line = (x) => makeStroke({ ink: "pen", color: [0, 0, 0, 1], points: [{ x, y: 10, t: 0, width: 3.5, force: 1 }, { x: x + 20, y: 30, t: 0.1, width: 3.5, force: 1 }] });

function setup({ strokes = null, drawingOnly = false, saveDelay = 5 } = {}) {
  const server = fakeServer();
  const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
  const doc = makeNotebookDocument("Physics");
  const notebookID = doc.notebook.id;
  const pageID = doc.notebook.pages[0].id;
  const docWrite = server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
  if (strokes) server.write(paths.ink(notebookID, pageID), inkPage(strokes));
  if (drawingOnly) server.write(paths.drawing(notebookID, pageID), "pencilkit-bytes");
  const listing = () => [...server.files].map(([path, f]) => ({ path, etag: f.etag, conflicts: false }));
  const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: docWrite.etag, listing: listing(), saveDelay });
  const inkPath = paths.ink(notebookID, pageID);
  const stored = () => parseInk(JSON.parse(server.files.get(inkPath).body)).strokes;
  return { server, api, session, notebookID, pageID, inkPath, listing, stored };
}

describe("an open notebook", () => {
  it("loads a page's ink and saves new strokes a moment after the last one", async () => {
    vi.useFakeTimers();
    try {
      const { session, pageID, server, stored, inkPath } = setup({ strokes: [a], saveDelay: 800 });
      await session.loadPage(pageID);
      expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a]));
      const s1 = line(5), s2 = line(50);
      session.addStroke(pageID, s1);
      await vi.advanceTimersByTimeAsync(500);
      session.addStroke(pageID, s2);
      await vi.advanceTimersByTimeAsync(700);
      expect(server.requests.filter((r) => r.method === "PUT" && r.path.endsWith(inkPath))).toHaveLength(0);
      await vi.advanceTimersByTimeAsync(200);
      await session.flush();
      const puts = server.requests.filter((r) => r.method === "PUT" && r.path.endsWith(inkPath));
      expect(puts).toHaveLength(1);
      expect(puts[0].headers["if-match"]).toMatch(/^"etag-/);
      expect(puts[0].headers["x-etch-writer"]).toBe("web");
      expect(ids(stored())).toEqual(ids([a, s1, s2]));
    } finally {
      vi.useRealTimers();
    }
  });

  it("merges the version its save replaced, saves again, and resolves only what it read", async () => {
    const { session, pageID, server, stored, inkPath } = setup({ strokes: [a, b] });
    await session.loadPage(pageID);
    // The iPad erases b and adds c meanwhile.
    server.write(inkPath, inkPage([a, c]));
    const mine = line(5);
    session.addStroke(pageID, mine);
    await session.flush();
    // c lands after a, the stroke it followed on the iPad.
    expect(ids(stored())).toEqual(ids([a, c, mine]));
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a, c, mine]));
    const del = server.requests.find((r) => r.method === "DELETE");
    expect(del.search).toMatch(/^\?versions=v\d+$/);
    expect(server.conflicts.get(inkPath)).toEqual([]);
  });

  it("merges another device's newer ink into the open page without losing unsaved strokes", async () => {
    const { session, pageID, server, inkPath, listing, stored } = setup({ strokes: [a, b], saveDelay: 10_000 });
    await session.loadPage(pageID);
    const unsaved = line(9);
    session.addStroke(pageID, unsaved);
    server.write(inkPath, inkPage([a, b, c]), "web");
    await session.applyListing(listing());
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a, b, c, unsaved]));
    await session.flush();
    expect(ids(stored())).toEqual(ids([a, b, c, unsaved]));
  });

  it("undoes and redoes a stroke and an eraser drag, keeping strokes written elsewhere since", async () => {
    const { session, pageID, server, inkPath, listing } = setup({ strokes: [a, b], saveDelay: 10_000 });
    await session.loadPage(pageID);
    const mine = line(1);
    session.addStroke(pageID, mine);
    session.beginErase(pageID);
    session.erase(pageID, new Set([a.id]));
    session.endErase();
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([b, mine]));
    await session.flush();
    server.write(inkPath, inkPage([b, mine, c]));
    await session.applyListing(listing());
    session.undo();
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a, b, mine, c]));
    session.undo();
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a, b, c]));
    session.redo();
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a, b, mine, c]));
    expect(session.getSnapshot().canRedo).toBe(true);
  });

  it("waits for the iPad's ink instead of showing an empty page, and takes no strokes meanwhile", async () => {
    const { session, pageID, server, listing, inkPath } = setup({ drawingOnly: true });
    session.loadPage(pageID);
    expect(session.pageState(pageID).status).toBe("awaiting");
    session.addStroke(pageID, line(3));
    expect(session.pageState(pageID).strokes).toEqual([]);
    server.write(inkPath, inkPage([a]));
    await session.applyListing(listing());
    expect(session.pageState(pageID).status).toBe("ready");
    expect(ids(session.pageState(pageID).strokes)).toEqual(ids([a]));
  });

  it("adds a page to the notebook the iPad reads, merging a notebook changed meanwhile", async () => {
    const { session, server, notebookID } = setup();
    const docPath = paths.notebook(notebookID);
    const theirs = parseNotebookDocument(JSON.parse(server.files.get(docPath).body));
    theirs.notebook = { ...theirs.notebook, name: "Physics (renamed on iPad)", updatedAt: "2030-01-01T00:00:00Z" };
    server.write(docPath, encodeNotebookDocument(theirs));
    const page = await session.addPage();
    const saved = JSON.parse(server.files.get(docPath).body);
    expect(saved.notebook.pages.map((p) => p.id)).toContain(page.id);
    expect(saved.notebook.pages).toHaveLength(2);
    expect(saved.notebook.name).toBe("Physics (renamed on iPad)");
    expect(saved.deletedIDs).toEqual([]);
    expect(session.getSnapshot().pages).toHaveLength(2);
  });

  it("names the page that failed to save", async () => {
    const { session, pageID, server } = setup({ saveDelay: 10_000 });
    await session.loadPage(pageID);
    const full = async (url, init) => (init?.method === "PUT" ? new Response('{"error":"Etch is at its free limit"}', { status: 507 }) : server.fetch(url, init));
    session.api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: full });
    session.addStroke(pageID, line(2));
    await session.flush();
    expect(session.getSnapshot().error).toContain(`Couldn't save ${pageID}.ink.json`);
    expect(session.getSnapshot().error).toContain("HTTP 507");
    expect(session.pageState(pageID).dirty).toBe(true);
  });
});

describe("the library", () => {
  it("loads folders, notebooks and shared notebooks, hiding deleted ones, and re-reads only what changed", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const kept = makeNotebookDocument("Kept");
    const gone = makeNotebookDocument("Gone");
    server.write(paths.notebook(kept.notebook.id), encodeNotebookDocument(kept));
    server.write(paths.notebook(gone.notebook.id), encodeNotebookDocument(gone));
    server.write(`tombstones/notebook-${gone.notebook.id}.json`, "{}");
    server.write("folders/F1.json", { id: "F1", name: "School", createdAt: "2026-11-01T00:00:00Z" });
    const lab = makeNotebookDocument("Lab");
    server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
    const LAB = lab.notebook.id;
    server.shared.set(`google.9/${LAB}`, { entry: { owner: "google.9", ownerEmail: "friend@example.com", notebookID: LAB, name: "Lab", role: "view" }, version: 3 });
    server.shared.set("google.9/DEAD", { entry: { owner: "google.9", notebookID: gone.notebook.id, name: "Gone", role: "edit" }, version: 3 });

    const library = new LibrarySync({ api, email: "me@example.com" });
    await library.load();
    const state = library.getSnapshot();
    // The fake server is one library, so the shared notebook shows in both lists here.
    expect(state.notebooks.map((n) => n.notebook.name)).toEqual(["Kept", "Lab"]);
    expect(state.folders.map((f) => f.name)).toEqual(["School"]);
    expect(state.shared.map((s) => s.entry.name), "a deleted shared notebook is hidden").toEqual(["Lab"]);
    expect(state.shared[0].scope).toEqual({ kind: "shared", owner: "google.9", notebookID: LAB });
    expect(state.shared[0].doc.notebook.name).toBe("Lab");

    const reads = () => server.requests.filter((r) => r.method === "GET" && r.path.startsWith("/v1/files/")).length;
    const before = reads();
    await library.poll();
    expect(reads(), "nothing changed, so nothing is re-read").toBe(before);
    server.write("folders/F1.json", { id: "F1", name: "School 2", createdAt: "2026-11-01T00:00:00Z" });
    await library.poll();
    expect(reads()).toBe(before + 1);
    expect(library.getSnapshot().folders[0].name).toBe("School 2");
  });

  it("polls its own and the shared versions in one request, and lists a shared notebook again only when its owner's moved", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const [lab, other] = [makeNotebookDocument("Lab"), makeNotebookDocument("Other")];
    for (const doc of [lab, other]) server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
    const LAB = lab.notebook.id, OTHER = other.notebook.id;
    server.shared.set(`google.9/${LAB}`, { entry: { owner: "google.9", notebookID: LAB, name: "Lab", role: "edit" }, version: 3 });
    server.shared.set(`google.7/${OTHER}`, { entry: { owner: "google.7", notebookID: OTHER, name: "Other", role: "view" }, version: 5 });
    const library = new LibrarySync({ api, email: "me@example.com" });
    await library.load();
    const roleOf = (id) => library.getSnapshot().shared.find((s) => s.scope.notebookID === id).entry.role;

    let start = server.requests.length;
    const since = (path) => server.requests.slice(start).filter((r) => (typeof path === "string" ? r.path === path : path.test(r.path)));
    for (let i = 0; i < 6; i++) await library.poll();
    expect(since("/v1/version").map((r) => r.search), "one request a poll").toEqual(Array(6).fill("?shared=1"));
    expect(since("/v1/shared/versions")).toHaveLength(0);
    expect(since("/v1/shared"), "the inbox, every sixth poll").toHaveLength(1);
    expect(since(/\/files$/), "no owner's library moved, so nothing is listed again").toHaveLength(0);

    // A role changes without the owner's library moving: the next inbox read carries it, still without a listing.
    server.shared.get(`google.7/${OTHER}`).entry.role = "edit";
    const before = library.getSnapshot().shared;
    for (let i = 0; i < 5; i++) await library.poll();
    expect(library.getSnapshot().shared, "nothing new, so the state is left alone").toBe(before);
    start = server.requests.length;
    await library.poll();
    expect(roleOf(OTHER)).toBe("edit");
    expect(since(/\/files$/)).toHaveLength(0);

    start = server.requests.length;
    server.shared.get(`google.9/${LAB}`).version = 4;
    await library.poll();
    expect(since(/\/files$/).map((r) => r.path), "only the moved owner's notebook").toEqual([`/v1/shared/google.9/${LAB}/files`]);
  });

  it("asks for the shared versions on their own from a server that doesn't send them with its version", async () => {
    const server = fakeServer({ sharedInVersion: false });
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const lab = makeNotebookDocument("Lab");
    server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
    server.shared.set(`google.9/${lab.notebook.id}`, { entry: { owner: "google.9", notebookID: lab.notebook.id, name: "Lab", role: "edit" }, version: 3 });
    const library = new LibrarySync({ api, email: "me@example.com" });
    await library.load();
    expect(library.getSnapshot().shared.map((s) => s.entry.name)).toEqual(["Lab"]);
    const start = server.requests.length;
    server.shared.get(`google.9/${lab.notebook.id}`).version = 4;
    await library.poll();
    const seen = server.requests.slice(start).map((r) => r.path);
    expect(seen.filter((p) => p === "/v1/shared/versions")).toHaveLength(1);
    expect(seen).toContain(`/v1/shared/google.9/${lab.notebook.id}/files`);
  });

  it("creates a notebook the iPad can read", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const library = new LibrarySync({ api });
    await library.load();
    const doc = await library.createNotebook("  Lab notes ");
    const stored = JSON.parse(server.files.get(paths.notebook(doc.notebook.id)).body);
    expect(stored.notebook.name).toBe("Lab notes");
    expect(server.files.get(paths.notebook(doc.notebook.id)).writer).toBe("web");
    expect(library.getSnapshot().notebooks.map((n) => n.notebook.name)).toEqual(["Lab notes"]);
  });
});

describe("importing a PDF on the web", () => {
  it("puts the PDF up first, then a notebook with one page per PDF page pointing at it", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const library = new LibrarySync({ api, email: "me@example.com" });
    await library.load();
    const bytes = new TextEncoder().encode("%PDF-1.4 fake");
    const doc = await library.importPDF(bytes, { name: "Problem Set 5", folderID: null, sizes: [{ width: 612, height: 792 }, { width: 792, height: 612 }] });
    const puts = server.requests.filter((r) => r.method === "PUT");
    expect(puts.map((r) => r.path.split("/").slice(-2, -1)[0])).toEqual(["assets", doc.notebook.id]);
    expect(puts[0].headers["content-type"]).toBe("application/pdf");
    const filename = doc.notebook.sourcePDFFile;
    expect(filename).toMatch(/\.pdf$/);
    expect(doc.notebook.kind).toBe("pdf");
    expect(doc.notebook.pages.map((p) => [p.backgroundAsset, p.size])).toEqual([
      [{ kind: "pdf", filename, pageIndex: 0 }, { width: 612, height: 792 }],
      [{ kind: "pdf", filename, pageIndex: 1 }, { width: 792, height: 612 }],
    ]);
    expect(library.getSnapshot().notebooks.map((n) => n.notebook.name)).toContain("Problem Set 5");
  });

  it("refuses a PDF with no pages without writing anything", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const library = new LibrarySync({ api, email: "me@example.com" });
    await expect(library.importPDF(new Uint8Array(4), { name: "Empty", sizes: [] })).rejects.toThrow("no pages");
    expect(server.requests.filter((r) => r.method === "PUT")).toEqual([]);
  });

  it("adds a PDF's pages after the last page of a notebook that isn't open, the PDF first", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const lab = makeNotebookDocument("Lab");
    server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
    const library = new LibrarySync({ api, email: "me@example.com" });
    await library.load();
    const next = await library.appendPDF(lab.notebook.id, new TextEncoder().encode("%PDF"), { sizes: [{ width: 612, height: 792 }] });
    const puts = server.requests.filter((r) => r.method === "PUT").map((r) => r.path);
    expect(puts[0]).toMatch(/assets\/.+\.pdf$/);
    expect(puts[1]).toMatch(/notebook\.json$/);
    expect(next.notebook.pages.map((p) => [p.order, p.backgroundAsset?.pageIndex ?? null])).toEqual([[0, null], [1, 0]]);
    expect(parseNotebookDocument(JSON.parse(server.files.get(paths.notebook(lab.notebook.id)).body)).notebook.pages).toHaveLength(2);
  });

  it("adds a PDF's pages to the open notebook through its session, where they show at once", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const doc = makeNotebookDocument("Open one");
    const written = server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
    const session = new NotebookSession({ api, scope: ownScope, notebookID: doc.notebook.id, doc, docETag: written.etag, listing: [] });
    const pages = await session.appendPDF(new TextEncoder().encode("%PDF"), { sizes: [{ width: 612, height: 792 }, { width: 792, height: 612 }] });
    expect(pages).toHaveLength(2);
    expect(session.getSnapshot().pages.map((p) => p.size)).toEqual([doc.notebook.pages[0].size, { width: 612, height: 792 }, { width: 792, height: 612 }]);
    expect(server.requests.filter((r) => r.method === "PUT").map((r) => r.path.split("/").at(-2))).toEqual(["assets", doc.notebook.id]);
  });
});
