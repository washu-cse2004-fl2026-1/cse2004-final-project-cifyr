import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it } from "vitest";
import sample from "../../fixtures/sample.ink.json";
import { createApi, ownScope } from "../src/api.js";
import App from "../src/App.jsx";
import Editor from "../src/components/Editor.jsx";
import { LiftedInk } from "../src/components/GestureLayer.jsx";
import LiveInk from "../src/components/LiveInk.jsx";
import { Store } from "../src/store.js";
import SignIn from "../src/components/SignIn.jsx";
import { inkPage, makeStroke, parseInk } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { NotebookSession } from "../src/sync.js";
import { clampView, fitZoom, layoutPages } from "../src/editor/viewport.js";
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
  const quick = makeNotebookDocument("Quick Notes", { paper: "dotted", isQuickNote: true });
  const cells = makeNotebookDocument("Cells", { folderID: bio.id, paper: "ruled" });
  const loose = makeNotebookDocument("Grocery list");
  const gone = makeNotebookDocument("Deleted on the iPad");
  for (const doc of [quick, cells, loose, gone]) server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
  server.write(`tombstones/notebook-${gone.notebook.id}.json`, "{}");
  server.write(paths.ink(cells.notebook.id, cells.notebook.pages[0].id), inkPage(strokes.slice(0, 2)));
  const lab = makeNotebookDocument("Lab partner notes");
  server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
  server.shared.set(`google.9/${lab.notebook.id}`, {
    entry: { owner: "google.9", ownerEmail: "friend@example.com", notebookID: lab.notebook.id, name: "Lab partner notes", role: "view" },
    version: 1,
  });
  return { server, quick, cells, loose, lab };
}

function signIn(email = "me@example.com") {
  localStorage.setItem(storageKey, JSON.stringify({ token: sessionToken, userID: "google.1", email }));
  localStorage.setItem("etch.writingHand", "right");
}

const factory = (server) => (options) => createApi({ ...options, fetch: server.fetch });
const settings = { baseURL: "https://etch.test", googleClientID: "" };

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
    render(<App apiFactory={factory(server)} settings={settings} />);
    expect(await screen.findByRole("alert")).toHaveProperty("textContent", expect.stringContaining("You were signed out"));
    expect(localStorage.getItem(storageKey)).toBeNull();
  });
});

describe("the binder", () => {
  it("opens straight into Quick Notes, with no library page", async () => {
    const { server, quick } = serverWithLibrary();
    signIn();
    render(<App apiFactory={factory(server)} settings={settings} />);
    expect(await screen.findByRole("button", { name: /Quick Notes\. Open the notebook index/ })).toBeTruthy();
    expect(location.hash).toBe(`#/n/${quick.notebook.id}`);
    expect(screen.getByTestId("tool-rail")).toBeTruthy();
  });

  it("makes Quick Notes, dotted, when the library has none", async () => {
    const server = fakeServer({ token: sessionToken });
    signIn();
    render(<App apiFactory={factory(server)} settings={settings} />);
    expect(await screen.findByRole("button", { name: /Quick Notes\. Open the notebook index/ })).toBeTruthy();
    const made = [...server.files].find(([path, f]) => path.endsWith("notebook.json") && f.body.includes("Quick Notes"));
    const notebook = JSON.parse(made[1].body).notebook;
    expect(notebook).toMatchObject({ isQuickNote: true, layoutMode: "pages" });
    expect(notebook.pages[0].paper).toBe("dotted");
    expect(made[1].writer).toBe("web");
  });

  it("reopens the notebook open last", async () => {
    const { server, cells } = serverWithLibrary();
    signIn();
    localStorage.setItem("etch.lastNotebook", `own::${cells.notebook.id}`);
    render(<App apiFactory={factory(server)} settings={settings} />);
    expect(await screen.findByRole("button", { name: /Cells\. Open the notebook index/ })).toBeTruthy();
    expect(screen.getByText("School / Biology")).toBeTruthy();
    expect(await screen.findByRole("img", { name: /Page 1, 2 strokes/ })).toBeTruthy();
  });

  it("lists sections, loose sheets and shared notebooks in the index, and hides deleted ones", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={settings} />);
    await user.click(await screen.findByRole("button", { name: "Notebooks" }));
    const index = screen.getByTestId("notebook-switcher");
    expect(within(index).getByRole("button", { name: /Section School, 0 notebooks/ })).toBeTruthy();
    expect(within(index).getByRole("button", { name: /Section Loose sheets, 2 notebooks/ })).toBeTruthy();
    expect(within(index).getByRole("button", { name: "Lab partner notes" })).toBeTruthy();
    expect(within(index).getByText("from friend · view")).toBeTruthy();
    expect(within(index).queryByText("Deleted on the iPad")).toBeNull();
    expect(within(index).getByText("open")).toBeTruthy();

    await user.click(within(index).getByRole("button", { name: /Section School/ }));
    await user.click(within(index).getByRole("button", { name: /Section Biology/ }));
    expect(within(index).getByRole("button", { name: "Cells" })).toBeTruthy();
    await user.click(within(index).getByRole("button", { name: "Back to all sections" }));
    expect(within(index).getByRole("button", { name: /Section School/ })).toBeTruthy();
  });

  it("finds a notebook by name and opens it", async () => {
    const { server, cells } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={settings} />);
    await user.click(await screen.findByRole("button", { name: "Notebooks" }));
    await user.type(screen.getByPlaceholderText("find a notebook"), "cell");
    expect(screen.getByRole("heading", { name: "Found" })).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Grocery list" })).toBeNull();
    await user.click(screen.getByRole("button", { name: "Cells" }));
    expect(await screen.findByRole("button", { name: /Cells\. Open the notebook index/ })).toBeTruthy();
    expect(location.hash).toBe(`#/n/${cells.notebook.id}`);
  });

  it("offers a new notebook named for a search that found nothing, and makes it", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={settings} />);
    await user.click(await screen.findByRole("button", { name: "Notebooks" }));
    await user.type(screen.getByPlaceholderText("find a notebook"), "Chemistry");
    expect(screen.getByRole("heading", { name: "Nothing called “Chemistry” yet" })).toBeTruthy();
    await user.click(screen.getByRole("button", { name: /New notebook “Chemistry”/ }));
    expect(screen.getByLabelText("Notebook name")).toHaveProperty("value", "Chemistry");
    await user.click(screen.getByRole("button", { name: "Create" }));
    expect(await screen.findByRole("button", { name: /Chemistry\. Open the notebook index/ })).toBeTruthy();
    const created = [...server.files].find(([path, f]) => path.endsWith("notebook.json") && f.body.includes("Chemistry"));
    expect(created[1].writer).toBe("web");
  });

  it("makes a section from the footer and steps into it", async () => {
    const { server } = serverWithLibrary();
    signIn();
    const user = userEvent.setup();
    render(<App apiFactory={factory(server)} settings={settings} />);
    await user.click(await screen.findByRole("button", { name: "Notebooks" }));
    await user.click(screen.getByTestId("switcher-new-folder"));
    await user.type(screen.getByLabelText("Section name, like MTX"), "MTX");
    await user.click(screen.getByRole("button", { name: "Save" }));
    expect(await screen.findByText("MTX", { selector: ".index-crumb-place" })).toBeTruthy();
    const folder = [...server.files].find(([path, f]) => path.startsWith("folders/") && f.body.includes("MTX"));
    expect(JSON.parse(folder[1].body)).toMatchObject({ name: "MTX" });
  });

  it("says plainly when the library can't be read, and tries again", async () => {
    const server = fakeServer({ token: sessionToken });
    const broken = (options) => createApi({ ...options, fetch: async (url, init) => (url.includes("/v1/version") ? new Response("down", { status: 503 }) : server.fetch(url, init)) });
    signIn();
    render(<App apiFactory={broken} settings={settings} />);
    expect(await screen.findByRole("heading", { name: /Your notebooks couldn.t be opened/ })).toBeTruthy();
    expect(screen.getByRole("button", { name: "Try again" })).toBeTruthy();
  });
});

describe("writing in a notebook", () => {
  async function openNotebook({ ink = strokes.slice(0, 1), readOnly = false, doc = makeNotebookDocument("Sketches") } = {}) {
    localStorage.setItem("etch.writingHand", "right");
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const notebookID = doc.notebook.id;
    const pageID = doc.notebook.pages[0].id;
    const written = server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
    if (ink) server.write(paths.ink(notebookID, pageID), inkPage(ink));
    const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
    const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: written.etag, listing, readOnly, saveDelay: 10_000 });
    render(<Editor session={session} notebookID={notebookID} title={doc.notebook.name} library={{ notebooks: [], folders: [] }} readOnly={readOnly} />);
    await screen.findByRole("img", { name: /Page 1, \d+ strokes/ });
    const workspace = screen.getByTestId("notebook-pages-workspace").querySelector(".workspace");
    return { server, session, pageID, workspace, notebookID };
  }

  // Where page point (x, y) lands on screen in jsdom's 1024 x 768 window at fit zoom.
  const screenOf = (x, y) => {
    const layout = layoutPages([{ id: "p" }]);
    const view = clampView({ zoom: fitZoom(1024, 768), tx: 0, ty: 0 }, layout, 1024, 768);
    const frame = layout.frames[0];
    return [(frame.x + x) * view.zoom + view.tx, (frame.y + y) * view.zoom + view.ty];
  };

  const draw = (target, type = "mouse", from = [200, 200], to = [500, 300], id = 1) => {
    const [ax, ay] = screenOf(...from), [bx, by] = screenOf(...to);
    fireEvent.pointerDown(target, { pointerId: id, pointerType: type, button: 0, buttons: 1, clientX: ax, clientY: ay, pressure: 0.5 });
    fireEvent.pointerMove(target, { pointerId: id, pointerType: type, buttons: 1, clientX: (ax + bx) / 2, clientY: (ay + by) / 2, pressure: 0.6 });
    fireEvent.pointerMove(target, { pointerId: id, pointerType: type, buttons: 1, clientX: bx, clientY: by, pressure: 0.7 });
    fireEvent.pointerUp(target, { pointerId: id, pointerType: type, clientX: bx, clientY: by });
  };

  const openMenu = () => fireEvent.click(screen.getByTestId("island-tool"));

  it("draws a stroke from pointer events in page points, and saves it as ink the iPad reads", async () => {
    const { server, session, pageID, workspace, notebookID } = await openNotebook();
    draw(workspace);
    const page = session.pageState(pageID).strokes;
    expect(page).toHaveLength(2);
    const stroke = page[1];
    expect(stroke).toMatchObject({ ink: "pen", color: [0.07, 0.07, 0.07, 1] });
    expect(stroke.id).toMatch(/^[0-9A-F-]{36}$/);
    expect(stroke.points.x[0]).toBeCloseTo(200, 0);
    expect(stroke.points.y[0]).toBeCloseTo(200, 0);
    // The size PencilKit stores for a 3.5 point pen, so the iPad draws it as it draws its own.
    expect(stroke.points.width).toBe(3.23);
    expect(stroke.transform).toBeUndefined();
    await act(() => session.flush());
    const saved = JSON.parse(server.files.get(paths.ink(notebookID, pageID)).body);
    expect(() => parseInk(saved)).not.toThrow();
    expect(saved.strokes.map((s) => s.id)).toContain(stroke.id);
    expect(server.requests.some((r) => r.method === "PUT" && r.headers["x-etch-writer"] === "web")).toBe(true);
  });

  it("records a pen's pressure as force, and lets fingers navigate once a pen has drawn", async () => {
    const { session, pageID, workspace } = await openNotebook();
    draw(workspace, "pen");
    const stroke = session.pageState(pageID).strokes[1];
    expect(stroke.points.force).toEqual([1, 1.2, 1.4]);
    expect(stroke.points.width).toEqual([3.23, 3.36, 3.49]);
    draw(workspace, "touch", [200, 600], [500, 700], 2);
    expect(session.pageState(pageID).strokes).toHaveLength(2);
  });

  it("lets a finger draw before any pen is seen", async () => {
    const { session, pageID, workspace } = await openNotebook();
    draw(workspace, "touch");
    expect(session.pageState(pageID).strokes).toHaveLength(2);
  });

  it("takes no ink in a notebook shared to view", async () => {
    const { session, pageID, workspace } = await openNotebook({ readOnly: true });
    draw(workspace, "pen");
    expect(session.pageState(pageID).strokes).toHaveLength(1);
  });

  it("erases whole strokes the eraser passes over, then undoes and redoes it from the island", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    draw(workspace, "mouse", [100, 400], [700, 400]);
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    openMenu();
    fireEvent.click(within(screen.getByTestId("ink-menu")).getByRole("button", { name: "Eraser" }));
    expect(screen.getByRole("status").textContent).toContain("Eraser");
    draw(workspace, "mouse", [400, 300], [400, 500]);
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    fireEvent.click(screen.getByTestId("undo"));
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    expect(screen.getByRole("status").textContent).toContain("Undid erase");
    fireEvent.click(await screen.findByTestId("redo"));
    expect(session.pageState(pageID).strokes).toHaveLength(0);
  });

  it("draws with the highlighter in the chosen ink: a marker at 45% and 3.5 times the pen", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    openMenu();
    const menu = within(screen.getByTestId("ink-menu"));
    fireEvent.click(menu.getByRole("button", { name: "Highlighter" }));
    fireEvent.click(menu.getByRole("button", { name: "Red" }));
    draw(workspace);
    expect(session.pageState(pageID).strokes[0]).toMatchObject({ ink: "marker", color: [0.76, 0.18, 0.16, 0.45] });
    expect(session.pageState(pageID).strokes[0].points.width).toBe(30.18);
  });

  it("changes the pen width from the menu", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    openMenu();
    fireEvent.click(within(screen.getByTestId("ink-menu")).getByRole("button", { name: "6 point" }));
    expect(screen.getByRole("status").textContent).toContain("6 point");
    draw(workspace);
    expect(session.pageState(pageID).strokes[0].points.width).toBe(3.84);
  });

  it("undoes with Ctrl-Z and a two-finger tap, and redoes with Shift-Ctrl-Z and three fingers", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    draw(workspace, "pen");
    fireEvent.keyDown(window, { key: "z", ctrlKey: true });
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    fireEvent.keyDown(window, { key: "Z", ctrlKey: true, shiftKey: true });
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    // Touches within 300 ms of the pen lifting are the palm.
    await new Promise((resolve) => setTimeout(resolve, 350));
    const fingers = (n) => {
      for (let i = 0; i < n; i++) fireEvent.pointerDown(workspace, { pointerId: 10 + i, pointerType: "touch", clientX: 400 + i * 30, clientY: 400 });
      for (let i = 0; i < n; i++) fireEvent.pointerUp(workspace, { pointerId: 10 + i, pointerType: "touch", clientX: 400 + i * 30, clientY: 400 });
    };
    fingers(2);
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    fingers(3);
    expect(session.pageState(pageID).strokes).toHaveLength(1);
  });

  const click = (target, at, type = "mouse", id = 7) => {
    const [x, y] = screenOf(...at);
    fireEvent.pointerDown(target, { pointerId: id, pointerType: type, button: 0, buttons: 1, clientX: x, clientY: y, pressure: 0.5 });
    fireEvent.pointerUp(target, { pointerId: id, pointerType: type, clientX: x, clientY: y });
  };

  it("lets a mouse click confirm 'Tap for menu' on the line, leaving no dot", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    draw(workspace, "mouse", [300, 1500], [900, 1504]);
    expect(await screen.findByRole("button", { name: "Tap for menu" }, { timeout: 1000 })).toBeTruthy();
    click(workspace, [600, 1502]);
    expect(screen.getByTestId("ink-menu")).toBeTruthy();
    // The line was the gesture's mark and the click was the tap: no ink is left behind.
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    // A click on the paper closes the menu, also without a dot.
    click(workspace, [600, 1800]);
    expect(screen.queryByTestId("ink-menu")).toBeNull();
    expect(session.pageState(pageID).strokes).toHaveLength(0);
  });

  it("takes a click on the label scrap without starting a stroke under it", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    draw(workspace, "mouse", [300, 1500], [900, 1504]);
    const scrap = await screen.findByRole("button", { name: "Tap for menu" }, { timeout: 1000 });
    fireEvent.pointerDown(scrap, { pointerId: 9, pointerType: "mouse", button: 0, buttons: 1, clientX: 1, clientY: 1 });
    fireEvent.pointerUp(scrap, { pointerId: 9, pointerType: "mouse", clientX: 1, clientY: 1 });
    fireEvent.click(scrap);
    expect(screen.getByTestId("ink-menu")).toBeTruthy();
    expect(session.pageState(pageID).strokes).toHaveLength(0);
  });

  it("ends a selection with a click on the paper, leaving no dot", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [] });
    draw(workspace, "mouse", [300, 300], [700, 340]);
    const loop = [];
    for (let i = 0; i <= 40; i++) {
      const a = -Math.PI * 0.6 - (i / 40) * Math.PI * 2 * 0.97;
      loop.push(screenOf(500 + Math.cos(a) * 280, 320 + Math.sin(a) * 120));
    }
    fireEvent.pointerDown(workspace, { pointerId: 3, pointerType: "mouse", button: 0, buttons: 1, clientX: loop[0][0], clientY: loop[0][1] });
    for (const [x, y] of loop.slice(1)) fireEvent.pointerMove(workspace, { pointerId: 3, pointerType: "mouse", buttons: 1, clientX: x, clientY: y });
    fireEvent.pointerUp(workspace, { pointerId: 3, pointerType: "mouse", clientX: loop.at(-1)[0], clientY: loop.at(-1)[1] });
    expect(screen.getByTestId("selection-bar")).toBeTruthy();
    click(workspace, [1200, 1800]);
    expect(screen.queryByTestId("selection-bar")).toBeNull();
    // The loop stays as ink (it was dismissed), and the click added nothing.
    expect(session.pageState(pageID).strokes).toHaveLength(2);
  });

  it("adds a page at the end from the menu", async () => {
    const { server, notebookID } = await openNotebook();
    openMenu();
    fireEvent.click(within(screen.getByTestId("ink-menu")).getByRole("button", { name: "New page" }));
    expect(await screen.findByRole("img", { name: /Page 2/ })).toBeTruthy();
    await waitFor(() => {
      const saved = JSON.parse(server.files.get(paths.notebook(notebookID)).body);
      expect(saved.notebook.pages.map((p) => p.title)).toEqual(["Page 1", "Page 2"]);
    });
  });

  it("sets the page's paper from the menu, in notebook.json", async () => {
    const { server, notebookID } = await openNotebook();
    openMenu();
    fireEvent.click(within(screen.getByTestId("ink-menu")).getByRole("button", { name: "Grid paper" }));
    await waitFor(() => {
      const saved = JSON.parse(server.files.get(paths.notebook(notebookID)).body);
      expect(saved.notebook.pages[0].paper).toBe("grid");
    });
  });

  it("shows a calm wait for a page the iPad hasn't sent as ink yet", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const doc = makeNotebookDocument("From the iPad");
    const pageID = doc.notebook.pages[0].id;
    server.write(paths.drawing(doc.notebook.id, pageID), "pencilkit");
    const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
    const session = new NotebookSession({ api, scope: ownScope, notebookID: doc.notebook.id, doc, docETag: null, listing });
    render(<Editor session={session} notebookID={doc.notebook.id} title="From the iPad" library={{ notebooks: [], folders: [] }} />);
    await waitFor(() => expect(screen.getByText(/still on its way from the iPad/)).toBeTruthy());
  });

  it("asks which hand writes first, and docks the island under the other one", async () => {
    const doc = makeNotebookDocument("Hands");
    const session = new NotebookSession({ api: createApi({ baseURL: "https://etch.test", getToken: () => "t", fetch: fakeServer().fetch }), scope: ownScope, notebookID: doc.notebook.id, doc, docETag: null, listing: [] });
    render(<Editor session={session} notebookID={doc.notebook.id} title="Hands" library={{ notebooks: [], folders: [] }} />);
    expect(screen.getByTestId("tool-rail").dataset.edge).toBe("left");
    fireEvent.click(screen.getByRole("button", { name: /Left hand/ }));
    expect(screen.queryByRole("dialog", { name: "Which hand do you write with?" })).toBeNull();
    expect(screen.getByTestId("tool-rail").dataset.edge).toBe("right");
    expect(localStorage.getItem("etch.writingHand")).toBe("left");
  });
});

describe("ink lifted by a drag", () => {
  const line = (x0, x1) => makeStroke({ ink: "pen", color: [0, 0, 0, 1], points: [{ x: x0, y: 100, t: 0, width: 3, force: 1 }, { x: x1, y: 120, t: 0.1, width: 3, force: 1 }] });
  const view = { zoom: 2, tx: 0, ty: 0 }, frame = { x: 0, y: 0 }, size = { width: 800, height: 600 };

  // A 2D context that counts how often the canvas is wiped for a redraw, and a width setter that counts reallocations.
  function countingCanvas() {
    const counts = { clears: 0, resizes: 0 };
    const width = Object.getOwnPropertyDescriptor(HTMLCanvasElement.prototype, "width");
    const getContext = HTMLCanvasElement.prototype.getContext;
    const ctx = new Proxy({ clearRect: () => counts.clears++ }, { get: (target, key) => target[key] ?? (() => {}) });
    HTMLCanvasElement.prototype.getContext = () => ctx;
    Object.defineProperty(HTMLCanvasElement.prototype, "width", { ...width, set(v) { counts.resizes++; width.set.call(this, v); } });
    const restore = () => {
      HTMLCanvasElement.prototype.getContext = getContext;
      Object.defineProperty(HTMLCanvasElement.prototype, "width", width);
    };
    return { counts, restore };
  }

  it("draws ink that's on screen once and slides it, without resizing the canvas each move", () => {
    const { counts, restore } = countingCanvas();
    try {
      const strokes = [line(100, 200)];
      const { container, rerender } = render(<LiftedInk view={view} frame={frame} strokes={strokes} drag={{ dx: 0, dy: 0 }} size={size} />);
      for (let i = 1; i <= 5; i++) rerender(<LiftedInk view={view} frame={frame} strokes={[...strokes]} drag={{ dx: i * 10, dy: i * 5 }} size={size} />);
      expect(counts).toEqual({ clears: 1, resizes: 1 });
      expect(container.querySelector("canvas").style.transform).toBe("translate(100px, 50px)");
    } finally {
      restore();
    }
  });

  it("leaves the others' ink canvas alone while nobody writes, and redraws it only when something it shows changes", () => {
    const { counts, restore } = countingCanvas();
    try {
      const room = new Store({ drawing: {}, peers: [] });
      room.settle = () => {};
      const frames = [{ id: "P", x: 0, y: 0 }];
      const { rerender } = render(<LiveInk room={room} view={view} frames={frames} size={size} />);
      for (let i = 0; i < 3; i++) rerender(<LiveInk room={room} view={view} frames={frames} size={size} />);
      expect(counts.clears, "nothing drawn, nothing to clear").toBe(0);
      const stroke = { key: "k", peerID: "x", pageID: "P", color: "#000", width: 2, points: [{ x: 1, y: 1 }, { x: 5, y: 5 }], ended: false, fadeFrom: null };
      act(() => room.set({ drawing: { k: stroke } }));
      expect(counts.clears).toBe(1);
      for (let i = 0; i < 3; i++) rerender(<LiveInk room={room} view={view} frames={frames} size={size} />);
      expect(counts.clears, "a parent's re-render with the same props draws nothing").toBe(1);
      act(() => room.set({ drawing: {} }));
      expect(counts.clears, "the last stroke gone: cleared once").toBe(2);
      rerender(<LiveInk room={room} view={{ ...view, tx: 5 }} frames={frames} size={size} />);
      expect(counts.clears).toBe(2);
    } finally {
      restore();
    }
  });

  it("redraws ink that started off screen as it moves, still without resizing", () => {
    const { counts, restore } = countingCanvas();
    try {
      // At zoom 2 this line's right end lands past the 800-point-wide screen.
      const strokes = [line(300, 420)];
      const { container, rerender } = render(<LiftedInk view={view} frame={frame} strokes={strokes} drag={{ dx: 0, dy: 0 }} size={size} />);
      for (let i = 1; i <= 5; i++) rerender(<LiftedInk view={view} frame={frame} strokes={strokes} drag={{ dx: -i * 10, dy: 0 }} size={size} />);
      expect(counts).toEqual({ clears: 6, resizes: 1 });
      expect(container.querySelector("canvas").style.transform).toBe("");
    } finally {
      restore();
    }
  });
});
