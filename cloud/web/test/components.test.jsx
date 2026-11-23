import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it } from "vitest";
import sample from "../../fixtures/sample.ink.json";
import { createApi, ownScope } from "../src/api.js";
import App from "../src/App.jsx";
import Library from "../src/components/Library.jsx";
import NotebookView from "../src/components/NotebookView.jsx";
import SignIn from "../src/components/SignIn.jsx";
import { inkPage, parseInk } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { NotebookSession } from "../src/sync.js";
import { fakeServer } from "./fakeServer.js";

const b64 = (value) => btoa(JSON.stringify(value)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
const sessionToken = `${b64({ alg: "HS256" })}.${b64({ sub: "google.1", exp: Math.floor(Date.now() / 1000) + 50 * 86400 })}.sig`;
const strokes = parseInk(structuredClone(sample)).strokes;

function serverWithLibrary() {
  const server = fakeServer({ token: sessionToken });
  const school = { id: "11111111-1111-4111-8111-111111111111", name: "School", createdAt: "2026-11-01T00:00:00Z" };
  const bio = { id: "22222222-2222-4222-8222-222222222222", name: "Biology", parentID: school.id, createdAt: "2026-11-01T00:00:00Z" };
  server.write(paths.folder(school.id), school);
  server.write(paths.folder(bio.id), bio);
  const cells = makeNotebookDocument("Cells", { folderID: bio.id, paper: "ruled" });
  const loose = makeNotebookDocument("Grocery list");
  const gone = makeNotebookDocument("Deleted on the iPad");
  for (const doc of [cells, loose, gone]) server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
  server.write(`tombstones/notebook-${gone.notebook.id}.json`, "{}");
  server.write(paths.ink(cells.notebook.id, cells.notebook.pages[0].id), inkPage(strokes.slice(0, 2)));
  const lab = makeNotebookDocument("Lab partner notes");
  server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
  server.shared.set(`google.9/${lab.notebook.id}`, {
    entry: { owner: "google.9", ownerEmail: "friend@example.com", notebookID: lab.notebook.id, name: "Lab partner notes", role: "view" },
    version: 1,
  });
  return { server, cells, loose, lab };
}

function signIn(email = "me@example.com") {
  localStorage.setItem(storageKey, JSON.stringify({ token: sessionToken, userID: "google.1", email }));
}

const factory = (server) => (options) => createApi({ ...options, fetch: server.fetch });

// jsdom lays nothing out; drawing needs the canvas to have a size on screen.
function sized(element, width = 400, height = 533) {
  element.getBoundingClientRect = () => ({ left: 0, top: 0, right: width, bottom: height, width, height, x: 0, y: 0 });
  return element;
}

beforeEach(() => {
  localStorage.clear();
  location.hash = "";
});

describe("signing in", () => {
  it("explains the missing Google client ID instead of showing a broken button", () => {
    render(<SignIn clientID="" onCredential={() => {}} />);
    expect(screen.getByRole("note").textContent).toContain("VITE_GOOGLE_CLIENT_ID");
    expect(screen.getByRole("heading", { name: /Etch/ })).toBeTruthy();
  });

  it("goes back to sign-in, saying why, when the server refuses the saved session", async () => {
    const server = fakeServer({ token: "a-different-token" });
    signIn();
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    expect(await screen.findByRole("alert")).toHaveProperty("textContent", expect.stringContaining("You were signed out"));
    expect(localStorage.getItem(storageKey)).toBeNull();
  });
});

describe("the library", () => {
  it("shows folders nested, loose notebooks and shared ones, and hides deleted notebooks", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);

    expect(await screen.findByRole("button", { name: /School/ })).toBeTruthy();
    // Recent and loose sheets both list it.
    expect(screen.getAllByRole("button", { name: /Grocery list/ })).toHaveLength(2);
    expect(screen.getByRole("button", { name: /Lab partner notes, shared by friend@example.com, view only/ })).toBeTruthy();
    expect(screen.queryByText("Deleted on the iPad")).toBeNull();
    expect(screen.getByText("me@example.com")).toBeTruthy();

    await user.click(screen.getByRole("button", { name: /School/ }));
    await user.click(screen.getByRole("button", { name: /Biology/ }));
    expect(screen.getByRole("button", { name: /Cells/ })).toBeTruthy();
    await user.click(screen.getByRole("button", { name: /School/ }));
    expect(screen.getByRole("button", { name: /Biology/ })).toBeTruthy();
  });

  it("finds a notebook by name", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await screen.findAllByRole("button", { name: /Grocery list/ });
    await user.type(screen.getByPlaceholderText("find a notebook"), "cell");
    expect(screen.getByRole("button", { name: /Cells/ })).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Grocery list/ })).toBeNull();
  });

  it("opens a notebook with its pages and goes back", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await user.type(await screen.findByPlaceholderText("find a notebook"), "Cells");
    await user.click(screen.getByRole("button", { name: /Cells/ }));
    expect(await screen.findByRole("button", { name: /Back to the library from Cells/ })).toBeTruthy();
    expect(screen.getByText("Biology")).toBeTruthy();
    expect(await screen.findByRole("img", { name: /Page 1, 2 strokes/ })).toBeTruthy();
    await user.click(screen.getByRole("button", { name: /Back to the library from Cells/ }));
    expect(await screen.findByPlaceholderText("find a notebook")).toBeTruthy();
  });

  it("opens a notebook shared to view without any drawing tools", async () => {
    const { server, lab } = serverWithLibrary();
    signIn();
    location.hash = `#/s/google.9/${lab.notebook.id}`;
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    expect(await screen.findByText(/view only · shared by friend@example.com/)).toBeTruthy();
    const tools = screen.getByRole("navigation", { name: "Tools" });
    expect(within(tools).queryByRole("button", { name: "Pen" })).toBeNull();
    expect(screen.queryByRole("button", { name: /add a page/ })).toBeNull();
  });

  it("makes a new notebook and opens it", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await screen.findAllByRole("button", { name: /Grocery list/ });
    await user.click(screen.getByRole("button", { name: /^new notebook$/ }));
    await user.type(screen.getByLabelText("Notebook name"), "Chemistry");
    await user.click(screen.getByRole("button", { name: "make it" }));
    expect(await screen.findByRole("button", { name: /Back to the library from Chemistry/ })).toBeTruthy();
    const created = [...server.files].find(([path, f]) => path.endsWith("notebook.json") && f.body.includes("Chemistry"));
    expect(created[1].writer).toBe("web");
  });

  it("renders the library's quiet states", () => {
    const library = { status: "error", error: "Couldn't load your library: offline", folders: [], notebooks: [], shared: [] };
    render(<Library library={library} account={{ userID: "u", email: null }} onOpen={() => {}} onCreate={() => {}} onSignOut={() => {}} onRetry={() => {}} />);
    expect(screen.getByRole("alert").textContent).toContain("offline");
    expect(screen.getByRole("button", { name: "try again" })).toBeTruthy();
  });
});

describe("writing in a notebook", () => {
  async function openNotebook({ ink = strokes.slice(0, 1) } = {}) {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const doc = makeNotebookDocument("Sketches");
    const notebookID = doc.notebook.id;
    const pageID = doc.notebook.pages[0].id;
    const written = server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
    if (ink) server.write(paths.ink(notebookID, pageID), inkPage(ink));
    const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
    const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: written.etag, listing, saveDelay: 10_000 });
    render(<NotebookView session={session} onBack={() => {}} />);
    const canvas = sized(await screen.findByRole("img", { name: /Page 1, \d+ strokes/ }));
    return { server, session, pageID, canvas, notebookID };
  }

  const draw = (canvas, type = "mouse", from = [50, 50], to = [120, 90]) => {
    fireEvent.pointerDown(canvas, { pointerId: 1, pointerType: type, button: 0, buttons: 1, clientX: from[0], clientY: from[1], pressure: 0.5 });
    fireEvent.pointerMove(canvas, { pointerId: 1, pointerType: type, buttons: 1, clientX: (from[0] + to[0]) / 2, clientY: (from[1] + to[1]) / 2, pressure: 0.6 });
    fireEvent.pointerMove(canvas, { pointerId: 1, pointerType: type, buttons: 1, clientX: to[0], clientY: to[1], pressure: 0.7 });
    fireEvent.pointerUp(canvas, { pointerId: 1, pointerType: type, clientX: to[0], clientY: to[1] });
  };

  it("draws a stroke from pointer events in page points, and saves it as ink the iPad reads", async () => {
    const { server, session, pageID, canvas, notebookID } = await openNotebook();
    draw(canvas);
    const page = session.pageState(pageID).strokes;
    expect(page).toHaveLength(2);
    const stroke = page[1];
    expect(stroke).toMatchObject({ ink: "pen", color: [0.07, 0.07, 0.07, 1] });
    expect(stroke.id).toMatch(/^[0-9A-F-]{36}$/);
    // 400 css px across a 1536-point page: x 50 is 192 points.
    expect(stroke.points.x[0]).toBeCloseTo(192, 1);
    expect(stroke.points.width).toBe(3.5);
    expect(stroke.transform).toBeUndefined();
    await act(() => session.flush());
    const saved = JSON.parse(server.files.get(paths.ink(notebookID, pageID)).body);
    expect(() => parseInk(saved)).not.toThrow();
    expect(saved.strokes.map((s) => s.id)).toContain(stroke.id);
    expect(screen.getByText("saved")).toBeTruthy();
  });

  it("records a pen's pressure as force, and lets touch scroll once a pen has drawn", async () => {
    const { session, pageID, canvas } = await openNotebook();
    draw(canvas, "pen");
    const stroke = session.pageState(pageID).strokes[1];
    expect(stroke.points.force).toEqual([1, 1.2, 1.4]);
    expect(canvas.style.touchAction).toBe("pan-x pan-y");
    draw(canvas, "touch");
    expect(session.pageState(pageID).strokes).toHaveLength(2);
  });

  it("lets a finger draw before any pen is seen", async () => {
    const { session, pageID, canvas } = await openNotebook();
    expect(canvas.style.touchAction).toBe("none");
    draw(canvas, "touch");
    expect(session.pageState(pageID).strokes).toHaveLength(2);
  });

  it("erases whole strokes the eraser passes over, then undoes and redoes it", async () => {
    const { session, pageID, canvas } = await openNotebook({ ink: [] });
    const user = userEvent.setup();
    draw(canvas, "mouse", [50, 50], [150, 50]);
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    await user.click(screen.getByRole("button", { name: /Eraser/ }));
    draw(canvas, "mouse", [100, 20], [100, 80]);
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    await user.click(screen.getByRole("button", { name: "Undo" }));
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    await user.click(screen.getByRole("button", { name: "Redo" }));
    expect(session.pageState(pageID).strokes).toHaveLength(0);
  });

  it("draws with the marker in the chosen color", async () => {
    const { session, pageID, canvas } = await openNotebook({ ink: [] });
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "Marker" }));
    await user.click(screen.getByRole("button", { name: /Ink color/ }));
    await user.click(screen.getByRole("button", { name: "yellow" }));
    draw(canvas);
    expect(session.pageState(pageID).strokes[0]).toMatchObject({ ink: "marker", color: [1, 0.8, 0.1, 0.45] });
  });

  it("adds a page at the end", async () => {
    const { server, notebookID } = await openNotebook();
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: /add a page/ }));
    expect(await screen.findByRole("img", { name: /Page 2/ })).toBeTruthy();
    const saved = JSON.parse(server.files.get(paths.notebook(notebookID)).body);
    expect(saved.notebook.pages.map((p) => p.title)).toEqual(["Page 1", "Page 2"]);
  });

  it("shows a calm wait for a page the iPad hasn't sent as ink yet", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const doc = makeNotebookDocument("From the iPad");
    const pageID = doc.notebook.pages[0].id;
    server.write(paths.drawing(doc.notebook.id, pageID), "pencilkit");
    const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
    const session = new NotebookSession({ api, scope: ownScope, notebookID: doc.notebook.id, doc, docETag: null, listing });
    render(<NotebookView session={session} onBack={() => {}} />);
    await waitFor(() => expect(screen.getByText(/still on its way from the iPad/)).toBeTruthy());
  });
});
