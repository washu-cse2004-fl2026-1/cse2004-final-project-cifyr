import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createApi, keepaliveLimit, ownScope } from "../src/api.js";
import App from "../src/App.jsx";
import Editor from "../src/components/Editor.jsx";
import { inkPage, makeStroke } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { NotebookSession } from "../src/sync.js";
import { fakeServer } from "./fakeServer.js";

const b64 = (value) => btoa(JSON.stringify(value)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
const token = `${b64({ alg: "HS256" })}.${b64({ sub: "google.1", exp: Math.floor(Date.now() / 1000) + 50 * 86400 })}.sig`;

const stroke = (x, n = 3) => makeStroke({ ink: "pen", color: [0, 0, 0, 1], points: Array.from({ length: n }, (_, i) => ({ x: x + i, y: 10 + i, t: i * 0.01, width: 3.23, force: 1 })) });

async function openSession({ fetch, saveDelay = 10_000, retryDelay = 1000, server = fakeServer() } = {}) {
  const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: fetch ?? server.fetch });
  const doc = makeNotebookDocument("Saving");
  const notebookID = doc.notebook.id, pageID = doc.notebook.pages[0].id;
  const written = server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
  server.write(paths.ink(notebookID, pageID), inkPage([]));
  const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
  const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: written.etag, listing, saveDelay, retryDelay });
  await session.loadPage(pageID);
  return { server, session, pageID, notebookID, doc };
}

const saved = (server, notebookID, pageID) => JSON.parse(server.files.get(paths.ink(notebookID, pageID)).body).strokes.map((s) => s.id);

beforeEach(() => {
  localStorage.clear();
  location.hash = "";
});
afterEach(() => vi.useRealTimers());

describe("saving as the tab goes away", () => {
  it("sends unsaved ink as a keepalive request that outlives the page", async () => {
    const { server, session, pageID, notebookID } = await openSession();
    const s = stroke(10);
    session.addStroke(pageID, s);
    expect(session.hasUnsaved).toBe(true);
    await session.flush({ keepalive: true });
    const put = server.requests.find((r) => r.method === "PUT" && r.path.includes(".ink.json"));
    expect(put.keepalive).toBe(true);
    expect(put.headers["x-etch-writer"]).toBe("web");
    expect(saved(server, notebookID, pageID)).toEqual([s.id]);
    expect(session.hasUnsaved).toBe(false);
  });

  it("sends a page over the keepalive limit as an ordinary request", async () => {
    const { server, session, pageID } = await openSession();
    let n = 0;
    while (JSON.stringify(session.pageState(pageID).strokes).length < keepaliveLimit) session.addStroke(pageID, stroke(n++, 40));
    await session.flush({ keepalive: true });
    expect(server.requests.filter((r) => r.method === "PUT").at(-1).keepalive).toBe(false);
  });

  it("asks before the tab closes while ink is unsaved, and flushes on pagehide", async () => {
    const server = fakeServer({ token });
    const doc = makeNotebookDocument("Quick Notes", { isQuickNote: true });
    server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
    server.write(paths.ink(doc.notebook.id, doc.notebook.pages[0].id), inkPage([]));
    localStorage.setItem(storageKey, JSON.stringify({ token, userID: "google.1", email: "me@example.com" }));
    localStorage.setItem("etch.writingHand", "right");
    render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await screen.findByRole("img", { name: /Page 1, 0 strokes/ });
    const leave = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(leave);
    expect(leave.defaultPrevented).toBe(false);
    const workspace = document.querySelector(".workspace");
    fireEvent.pointerDown(workspace, { pointerId: 1, pointerType: "pen", button: 0, buttons: 1, clientX: 400, clientY: 300, pressure: 0.5 });
    fireEvent.pointerMove(workspace, { pointerId: 1, pointerType: "pen", buttons: 1, clientX: 460, clientY: 330, pressure: 0.5 });
    fireEvent.pointerUp(workspace, { pointerId: 1, pointerType: "pen", clientX: 460, clientY: 330 });
    const again = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(again);
    expect(again.defaultPrevented).toBe(true);
    window.dispatchEvent(new Event("pagehide"));
    await waitFor(() => expect(saved(server, doc.notebook.id, doc.notebook.pages[0].id)).toHaveLength(1));
    expect(server.requests.find((r) => r.method === "PUT" && r.path.includes(".ink.json")).keepalive).toBe(true);
  });
});

describe("a save that fails", () => {
  it("retries with backoff, says so, and clears once it lands", async () => {
    const server = fakeServer();
    let failures = 2;
    const flaky = async (url, init) => {
      if (init?.method === "PUT" && url.includes(".ink.json") && failures > 0) {
        failures--;
        throw new TypeError("Failed to fetch");
      }
      return server.fetch(url, init);
    };
    const { session, pageID, notebookID } = await openSession({ server, fetch: flaky, retryDelay: 5 });
    const s = stroke(10);
    session.addStroke(pageID, s);
    await session.flush().catch(() => {});
    expect(session.getSnapshot().saveProblem).toMatch(/Couldn't reach Etch's server/);
    await waitFor(() => expect(saved(server, notebookID, pageID)).toEqual([s.id]));
    await waitFor(() => expect(session.getSnapshot().saveProblem).toBeNull());
    expect(session.getSnapshot().error).toBeNull();
    expect(failures).toBe(0);
  });

  it("says it isn't saved in the status pill until it is", async () => {
    const server = fakeServer();
    let down = true;
    const net = async (url, init) => {
      if (down && init?.method === "PUT") throw new TypeError("Failed to fetch");
      return server.fetch(url, init);
    };
    const { session, pageID, doc } = await openSession({ server, fetch: net, retryDelay: 60_000 });
    render(<Editor session={session} notebookID={doc.notebook.id} title="Saving" library={{ notebooks: [], folders: [] }} />);
    session.addStroke(pageID, stroke(10));
    await act(() => session.flush());
    expect((await screen.findByRole("status")).textContent).toMatch(/Not saved: Couldn't reach Etch's server/);
    down = false;
    await act(async () => session.retryNow());
    await waitFor(() => expect(screen.queryByText(/Not saved/)).toBeNull());
  });

  it("tries again at once when the browser comes back online", async () => {
    const server = fakeServer();
    let offline = true;
    const net = async (url, init) => {
      if (offline && init?.method === "PUT") throw new TypeError("Failed to fetch");
      return server.fetch(url, init);
    };
    const { session, pageID, notebookID } = await openSession({ server, fetch: net, retryDelay: 60_000 });
    const s = stroke(10);
    session.addStroke(pageID, s);
    await session.flush();
    expect(session.hasUnsaved).toBe(true);
    offline = false;
    session.retryNow();
    await waitFor(() => expect(saved(server, notebookID, pageID)).toEqual([s.id]));
  });

  it("catches a refused session inside the scheduled save instead of leaving it unhandled", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => null, fetch: server.fetch });
    const doc = makeNotebookDocument("Refused");
    const session = new NotebookSession({ api, scope: ownScope, notebookID: doc.notebook.id, doc, docETag: null, listing: [], saveDelay: 1 });
    const pageID = doc.notebook.pages[0].id;
    await session.loadPage(pageID);
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    session.addStroke(pageID, stroke(10));
    await waitFor(() => expect(errors.mock.calls.some(([m]) => m === "a scheduled save failed")).toBe(true));
  });
});

describe("signing out with ink unsaved", () => {
  it("keeps ink the server refused in this browser and merges it back next time", async () => {
    const { server, session, pageID, notebookID, doc } = await openSession();
    const s = stroke(10);
    session.addStroke(pageID, s);
    session.stashUnsaved();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
    const next = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: null, listing, saveDelay: 1 });
    await next.loadPage(pageID);
    expect(next.pageState(pageID).strokes.map((x) => x.id)).toEqual([s.id]);
    await waitFor(() => expect(saved(server, notebookID, pageID)).toEqual([s.id]));
    expect(Object.keys(localStorage).some((k) => k.startsWith("etch.unsaved."))).toBe(false);
  });

  it("saves the open notebook before the token is cleared", async () => {
    const server = fakeServer({ token });
    const doc = makeNotebookDocument("Quick Notes", { isQuickNote: true });
    server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
    server.write(paths.ink(doc.notebook.id, doc.notebook.pages[0].id), inkPage([]));
    localStorage.setItem(storageKey, JSON.stringify({ token, userID: "google.1", email: "me@example.com" }));
    localStorage.setItem("etch.writingHand", "right");
    render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await screen.findByRole("img", { name: /Page 1, 0 strokes/ });
    const workspace = document.querySelector(".workspace");
    fireEvent.pointerDown(workspace, { pointerId: 1, pointerType: "pen", button: 0, buttons: 1, clientX: 400, clientY: 300, pressure: 0.5 });
    fireEvent.pointerMove(workspace, { pointerId: 1, pointerType: "pen", buttons: 1, clientX: 460, clientY: 330, pressure: 0.5 });
    fireEvent.pointerUp(workspace, { pointerId: 1, pointerType: "pen", clientX: 460, clientY: 330 });
    fireEvent.click(screen.getByRole("button", { name: "Notebooks" }));
    fireEvent.click(screen.getByTestId("switcher-settings"));
    await act(async () => fireEvent.click(within(screen.getByRole("dialog", { name: "Settings" })).getByRole("button", { name: "Sign out" })));
    await waitFor(() => expect(localStorage.getItem(storageKey)).toBeNull());
    expect(saved(server, doc.notebook.id, doc.notebook.pages[0].id)).toHaveLength(1);
  });
});
