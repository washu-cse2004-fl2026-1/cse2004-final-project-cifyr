import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createApi, ownScope } from "../src/api.js";
import App from "../src/App.jsx";
import Editor from "../src/components/Editor.jsx";
import { inkPage, makeStroke, strokeBounds } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { NotebookSession } from "../src/sync.js";
import { clampView, fitZoom, layoutPages } from "../src/editor/viewport.js";
import { fakeServer } from "./fakeServer.js";

// Time that passes at once: the hold timer and gesture windows run on setTimeout, palm rejection and taps read
// event.timeStamp (Date.now() in jsdom), the gesture session reads performance.now(), and the live stroke draws on
// requestAnimationFrame. Each test opens its notebook on real timers first, since loading it waits on real ones.
const fakeTime = () => vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date", "performance", "requestAnimationFrame", "cancelAnimationFrame"] });
const later = (ms) => act(() => vi.advanceTimersByTime(ms));

// Where page point (x, y) lands on screen in jsdom's 1024 x 768 window at fit zoom.
const screenOf = (x, y) => {
  const layout = layoutPages([{ id: "p" }]);
  const view = clampView({ zoom: fitZoom(1024, 768), tx: 0, ty: 0 }, layout, 1024, 768);
  const frame = layout.frames[0];
  return [(frame.x + x) * view.zoom + view.tx, (frame.y + y) * view.zoom + view.ty];
};

const word = (x, y) => makeStroke({ ink: "pen", color: [0, 0, 0, 1], points: Array.from({ length: 12 }, (_, i) => ({ x: x + i * 6, y: y + (i % 2) * 8, t: i * 0.02, width: 3.23, force: 1 })) });

async function openNotebook({ ink = [], onQuickNotes, faked = false } = {}) {
  localStorage.setItem("etch.writingHand", "right");
  const server = fakeServer();
  const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
  const doc = makeNotebookDocument("Interaction");
  const notebookID = doc.notebook.id, pageID = doc.notebook.pages[0].id;
  const written = server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
  server.write(paths.ink(notebookID, pageID), inkPage(ink));
  const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
  const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: written.etag, listing, saveDelay: 60_000 });
  render(<Editor session={session} notebookID={notebookID} title="Interaction" library={{ notebooks: [], folders: [] }} onQuickNotes={onQuickNotes} />);
  await screen.findByRole("img", { name: /Page 1, \d+ strokes/ });
  const root = document.querySelector(".editor");
  const workspace = root.querySelector(".workspace");
  if (faked) fakeTime();
  return { session, pageID, workspace, root };
}

const down = (target, at, { id = 1, type = "pen", button = 0, pressure = 0.5 } = {}) => {
  const [x, y] = screenOf(...at);
  fireEvent.pointerDown(target, { pointerId: id, pointerType: type, button, buttons: button === 0 ? 1 : 2, clientX: x, clientY: y, pressure });
};
const move = (target, at, { id = 1, type = "pen", pressure = 0.5 } = {}) => {
  const [x, y] = screenOf(...at);
  fireEvent.pointerMove(target, { pointerId: id, pointerType: type, buttons: 1, clientX: x, clientY: y, pressure });
};
const up = (target, at, { id = 1, type = "pen", button = 0 } = {}) => {
  const [x, y] = screenOf(...at);
  fireEvent.pointerUp(target, { pointerId: id, pointerType: type, button, clientX: x, clientY: y });
};
const draw = (target, from, to, options = {}) => {
  down(target, from, options);
  for (let i = 1; i <= 6; i++) move(target, [from[0] + ((to[0] - from[0]) * i) / 6, from[1] + ((to[1] - from[1]) * i) / 6], options);
  up(target, to, options);
};
const strokesOf = (session, pageID) => session.pageState(pageID).strokes;
const xs = (stroke) => (Array.isArray(stroke.points.x) ? stroke.points.x : [stroke.points.x]);
const deskTransform = () => document.querySelector(".desk")?.style.transform ?? "";

// Circles the ink at (x, y) with a mouse loop and confirms "Tap to select" with a click on it.
async function select(workspace, cx, cy) {
  const loop = [];
  for (let i = 0; i <= 40; i++) {
    const a = -Math.PI * 0.6 - (i / 40) * Math.PI * 2 * 0.97;
    loop.push([cx + Math.cos(a) * 120, cy + Math.sin(a) * 60]);
  }
  down(workspace, loop[0], { id: 3, type: "mouse" });
  for (const p of loop.slice(1)) move(workspace, p, { id: 3, type: "mouse" });
  up(workspace, loop.at(-1), { id: 3, type: "mouse" });
  down(workspace, [cx, cy + 50], { id: 4, type: "mouse" });
  up(workspace, [cx, cy + 50], { id: 4, type: "mouse" });
  await waitFor(() => expect(screen.getByTestId("selection-bar")).toBeTruthy());
}

beforeEach(() => {
  localStorage.clear();
  location.hash = "";
});

afterEach(() => {
  vi.useRealTimers();
});

describe("hold to snap", () => {
  it("never snaps a mouse that pauses mid-stroke, and keeps every move after the pause", async () => {
    const { session, pageID, workspace } = await openNotebook({ faked: true });
    down(workspace, [300, 600], { type: "mouse" });
    for (let i = 1; i <= 10; i++) move(workspace, [300 + i * 30, 600], { type: "mouse" });
    later(320);
    move(workspace, [650, 700], { type: "mouse" });
    move(workspace, [700, 800], { type: "mouse" });
    up(workspace, [700, 800], { type: "mouse" });
    const stroke = strokesOf(session, pageID)[0];
    expect(stroke.points.count).toBe(13);
    expect(xs(stroke).at(-1)).toBeCloseTo(700, 0);
    expect(document.querySelector(".hold-ring"), "no hold ring for a mouse").toBeNull();
  });

  it("snaps a held Pencil line, keeps its end under the tip, and keeps it as a line rather than the menu", async () => {
    const { session, pageID, workspace } = await openNotebook({ faked: true });
    down(workspace, [300, 1500]);
    for (let i = 1; i <= 10; i++) move(workspace, [300 + i * 40, 1500 + (i % 2) * 2]);
    later(320);
    expect(document.querySelector(".hold-ring")).toBeTruthy();
    move(workspace, [900, 1500]);
    up(workspace, [900, 1500]);
    const stroke = strokesOf(session, pageID)[0];
    expect(stroke.points.count, "the clean line's 24 points").toBe(24);
    expect(xs(stroke).at(-1)).toBeCloseTo(900, 0);
    later(400);
    expect(screen.queryByRole("button", { name: "Tap for menu" })).toBeNull();
    expect(strokesOf(session, pageID)).toHaveLength(1);
  });

  it("doesn't snap a held stroke the size of the writing beside it", async () => {
    const letters = [0, 1, 2].map((i) => word(300 + i * 80, 400));
    const { session, pageID, workspace } = await openNotebook({ ink: letters, faked: true });
    down(workspace, [545, 400]);
    for (let i = 1; i <= 8; i++) move(workspace, [545 + i * 6, 400 + (i % 2) * 30]);
    later(320);
    up(workspace, [593, 400]);
    expect(strokesOf(session, pageID).at(-1).points.count).toBe(9);
  });
});

describe("the stroke being written", () => {
  it("wipes only the last frame's ink each frame, never the whole canvas, until it lifts", async () => {
    const clears = [];
    let matrix = { a: 1, b: 0, c: 0, d: 1, e: 0, f: 0 };
    const ctx = new Proxy({
      setTransform: (a, b, c, d, e, f) => { matrix = { a, b, c, d, e, f }; },
      getTransform: () => matrix,
      clearRect: (...box) => clears.push(box),
    }, { get: (target, key) => target[key] ?? (() => {}) });
    const getContext = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function () {
      return this.className === "live-ink" ? ctx : null;
    };
    try {
      const { workspace } = await openNotebook({ faked: true });
      const canvas = document.querySelector("canvas.live-ink:not(.live-others)");
      down(workspace, [300, 300]);
      for (let i = 1; i <= 4; i++) {
        move(workspace, [300 + i * 40, 300 + i * 10]);
        later(40);
      }
      expect(clears.length, "one wipe per frame after the first").toBeGreaterThanOrEqual(3);
      for (const [x, y, w, h] of clears) {
        expect(w * h, "a box around the stroke, not the canvas").toBeLessThan(canvas.width * canvas.height);
        expect(x >= 0 && y >= 0).toBe(true);
      }
      up(workspace, [460, 340]);
      expect(clears.at(-1), "the lift clears it all").toEqual([0, 0, canvas.width, canvas.height]);
    } finally {
      HTMLCanvasElement.prototype.getContext = getContext;
    }
  });
});

describe("pointers", () => {
  it("pinches from where both fingers are when a second lands on a finger's stroke", async () => {
    const { session, pageID, workspace } = await openNotebook();
    down(workspace, [400, 400], { type: "touch", id: 1 });
    move(workspace, [420, 420], { type: "touch", id: 1 });
    down(workspace, [800, 800], { type: "touch", id: 2 });
    move(workspace, [380, 380], { type: "touch", id: 1 });
    move(workspace, [850, 850], { type: "touch", id: 2 });
    move(workspace, [860, 860], { type: "touch", id: 2 });
    up(workspace, [380, 380], { type: "touch", id: 1 });
    up(workspace, [860, 860], { type: "touch", id: 2 });
    await waitFor(() => expect(deskTransform()).toMatch(/scale/));
    expect(deskTransform()).not.toMatch(/NaN/);
    expect(strokesOf(session, pageID), "the finger's stroke went").toHaveLength(0);
  });

  it("ignores the palm while the Pencil writes and just after, and stops a finger's scroll when the Pencil lands", async () => {
    const { session, pageID, workspace } = await openNotebook({ faked: true });
    const before = deskTransform();
    down(workspace, [300, 300]);
    move(workspace, [340, 310]);
    down(workspace, [700, 900], { type: "touch", id: 5 });
    move(workspace, [800, 1100], { type: "touch", id: 5 });
    move(workspace, [400, 320]);
    up(workspace, [400, 320]);
    up(workspace, [800, 1100], { type: "touch", id: 5 });
    expect(strokesOf(session, pageID)).toHaveLength(1);
    later(50);
    expect(deskTransform(), "the palm moved nothing").toBe(before);

    later(350);
    down(workspace, [700, 900], { type: "touch", id: 6 });
    move(workspace, [700, 950], { type: "touch", id: 6 });
    down(workspace, [300, 500], { id: 7 });
    move(workspace, [700, 1300], { type: "touch", id: 6 });
    move(workspace, [350, 510], { id: 7 });
    move(workspace, [400, 520], { id: 7 });
    up(workspace, [400, 520], { id: 7 });
    up(workspace, [700, 1300], { type: "touch", id: 6 });
    expect(strokesOf(session, pageID)).toHaveLength(2);
  });

  it("drags a selection with the mouse only from its ink; a still click on it ends it; a right click never drags", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [word(500, 400)] });
    await select(workspace, 530, 404);
    // Inside the selection's box but off its ink: the mouse writes, which ends the selection.
    draw(workspace, [460, 380], [470, 440], { type: "mouse", id: 8 });
    expect(screen.queryByTestId("selection-bar")).toBeNull();
    expect(strokesOf(session, pageID)).toHaveLength(2);

    await select(workspace, 530, 404);
    down(workspace, [530, 404], { type: "mouse", id: 9, button: 2 });
    move(workspace, [630, 504], { type: "mouse", id: 9 });
    up(workspace, [630, 504], { type: "mouse", id: 9, button: 2 });
    expect(session.undoName, "a right drag moves nothing").not.toBe("Move");
    expect(screen.getByTestId("selection-bar")).toBeTruthy();

    draw(workspace, [530, 404], [630, 404], { type: "mouse", id: 10 });
    expect(session.undoName).toBe("Move");
    down(workspace, [630, 404], { type: "mouse", id: 11 });
    up(workspace, [630, 404], { type: "mouse", id: 11 });
    expect(screen.queryByTestId("selection-bar")).toBeNull();
  });

  it("doesn't take a right click as a tap on an offer", async () => {
    const { session, pageID, workspace } = await openNotebook();
    draw(workspace, [300, 1500], [900, 1504], { type: "mouse" });
    expect(await screen.findByRole("button", { name: "Tap for menu" }, { timeout: 1000 })).toBeTruthy();
    down(workspace, [600, 1502], { type: "mouse", id: 2, button: 2 });
    up(workspace, [600, 1502], { type: "mouse", id: 2, button: 2 });
    expect(screen.getByRole("button", { name: "Tap for menu" })).toBeTruthy();
    expect(screen.queryByTestId("ink-menu")).toBeNull();
    expect(strokesOf(session, pageID)).toHaveLength(1);
  });

  it("finishes a stroke whose lift was lost, on a lost capture or the next press", async () => {
    const { session, pageID, workspace } = await openNotebook();
    down(workspace, [300, 300]);
    move(workspace, [400, 320]);
    const [x, y] = screenOf(400, 320);
    fireEvent(workspace, new PointerEvent("lostpointercapture", { pointerId: 1, pointerType: "pen", clientX: x, clientY: y, bubbles: true }));
    expect(strokesOf(session, pageID)).toHaveLength(1);

    down(workspace, [300, 600], { id: 2 });
    move(workspace, [400, 620], { id: 2 });
    draw(workspace, [300, 800], [400, 820], { id: 3 });
    expect(strokesOf(session, pageID)).toHaveLength(3);
  });

  it("keeps a cancelled Pencil stroke as ink and drops a cancelled finger's", async () => {
    const { session, pageID, workspace } = await openNotebook({ faked: true });
    down(workspace, [300, 300]);
    move(workspace, [400, 320]);
    const [x, y] = screenOf(400, 320);
    fireEvent.pointerCancel(workspace, { pointerId: 1, pointerType: "pen", clientX: x, clientY: y });
    expect(strokesOf(session, pageID)).toHaveLength(1);
    later(350);
    down(workspace, [300, 600], { type: "touch", id: 2 });
    move(workspace, [400, 620], { type: "touch", id: 2 });
    fireEvent.pointerCancel(workspace, { pointerId: 2, pointerType: "touch", clientX: x, clientY: y });
    expect(strokesOf(session, pageID)).toHaveLength(1);
  });

  it("gives a Pencil's pressure-less first sample the first real pressure", async () => {
    const { session, pageID, workspace } = await openNotebook();
    down(workspace, [300, 300], { pressure: 0 });
    move(workspace, [350, 310], { pressure: 0.25 });
    move(workspace, [400, 320], { pressure: 0.25 });
    up(workspace, [400, 320]);
    expect(strokesOf(session, pageID)[0].points.force).toBe(0.5);
  });

  it("remembers a Pencil across notebooks: fingers keep navigating in the next one", async () => {
    const first = await openNotebook();
    draw(first.workspace, [300, 300], [400, 320]);
    cleanup();
    const next = await openNotebook({ faked: true });
    later(350);
    draw(next.workspace, [300, 300], [400, 320], { type: "touch", id: 4 });
    expect(strokesOf(next.session, next.pageID)).toHaveLength(0);
  });
});

describe("zoom", () => {
  it("zooms with Safari's trackpad pinch about the cursor", async () => {
    const { root } = await openNotebook();
    await waitFor(() => expect(deskTransform()).toMatch(/scale/));
    const zoomOf = () => Number(/scale\(([\d.]+)\)/.exec(deskTransform())[1]);
    const before = zoomOf();
    const start = new Event("gesturestart", { cancelable: true, bubbles: true });
    root.dispatchEvent(start);
    const change = Object.assign(new Event("gesturechange", { cancelable: true, bubbles: true }), { scale: 1.5, clientX: 500, clientY: 400 });
    root.dispatchEvent(change);
    root.dispatchEvent(new Event("gestureend", { cancelable: true, bubbles: true }));
    expect(start.defaultPrevented && change.defaultPrevented).toBe(true);
    await waitFor(() => expect(zoomOf()).toBeCloseTo(before * 1.5, 3));
  });

  it("keeps a ctrl-wheel over the chrome from zooming the browser", async () => {
    await openNotebook();
    const title = screen.getByTestId("binder-title");
    const pinch = new WheelEvent("wheel", { deltaY: -5, ctrlKey: true, cancelable: true, bubbles: true });
    title.dispatchEvent(pinch);
    expect(pinch.defaultPrevented).toBe(true);
    const scroll = new WheelEvent("wheel", { deltaY: 5, cancelable: true, bubbles: true });
    title.dispatchEvent(scroll);
    expect(scroll.defaultPrevented, "a plain wheel over the chrome is the chrome's").toBe(false);
  });
});

describe("the keyboard", () => {
  it("deletes, copies, pastes and duplicates the selection", async () => {
    const { session, pageID, workspace } = await openNotebook({ ink: [word(500, 400)] });
    await select(workspace, 530, 404);
    fireEvent.keyDown(window, { key: "d", metaKey: true });
    expect(strokesOf(session, pageID)).toHaveLength(2);
    fireEvent.keyDown(window, { key: "c", metaKey: true });
    fireEvent.keyDown(window, { key: "v", metaKey: true });
    expect(strokesOf(session, pageID)).toHaveLength(3);
    fireEvent.keyDown(window, { key: "Delete" });
    expect(strokesOf(session, pageID)).toHaveLength(2);
    fireEvent.keyDown(window, { key: "Backspace" });
    expect(strokesOf(session, pageID), "nothing selected: nothing goes").toHaveLength(2);
  });

  it("calls off a stroke with Escape, and opens Quick Notes on Shift-Cmd-0, not Cmd-0", async () => {
    const onQuickNotes = vi.fn();
    const { session, pageID, workspace } = await openNotebook({ onQuickNotes });
    down(workspace, [300, 300]);
    move(workspace, [400, 320]);
    fireEvent.keyDown(window, { key: "Escape" });
    move(workspace, [500, 320]);
    up(workspace, [500, 320]);
    expect(strokesOf(session, pageID)).toHaveLength(0);
    fireEvent.keyDown(window, { key: "0", code: "Digit0", metaKey: true });
    expect(onQuickNotes).not.toHaveBeenCalled();
    fireEvent.keyDown(window, { key: ")", code: "Digit0", metaKey: true, shiftKey: true });
    expect(onQuickNotes).toHaveBeenCalledTimes(1);
  });
});

describe("the page around the editor", () => {
  it("switches notebooks without adding to the browser's history", async () => {
    const b64 = (value) => btoa(JSON.stringify(value)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
    const token = `${b64({ alg: "HS256" })}.${b64({ sub: "google.1", exp: Math.floor(Date.now() / 1000) + 50 * 86400 })}.sig`;
    const server = fakeServer({ token });
    for (const doc of [makeNotebookDocument("Quick Notes", { isQuickNote: true }), makeNotebookDocument("Cells")]) {
      server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
    }
    localStorage.setItem(storageKey, JSON.stringify({ token, userID: "google.1", email: "me@example.com" }));
    localStorage.setItem("etch.writingHand", "right");
    const user = userEvent.setup();
    render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={{ baseURL: "https://etch.test", googleClientID: "" }} />);
    await screen.findByRole("button", { name: /Quick Notes\. Open the notebook index/ });
    const depth = history.length;
    await user.click(screen.getByRole("button", { name: "Notebooks" }));
    await user.type(screen.getByPlaceholderText("find a notebook"), "cell");
    await user.keyboard("{Enter}");
    expect(await screen.findByRole("button", { name: /Cells\. Open the notebook index/ })).toBeTruthy();
    expect(history.length).toBe(depth);
  });

  it("keeps the browser from scrolling or zooming the editor, clears the notch, and draws with a crosshair", () => {
    const css = readFileSync(resolve(process.cwd(), "src/styles.css"), "utf8");
    expect(css).toMatch(/\.editor \{[^}]*touch-action: none/);
    expect(css).toMatch(/\.index-list \{[^}]*touch-action: pan-y/);
    expect(css).toMatch(/\.chrome-layer \{[^}]*env\(safe-area-inset-top/);
    expect(css).toMatch(/\.workspace \{[^}]*cursor: crosshair/);
  });
});

describe("typing on a desktop", () => {
  it("opens the composer from Aa, writes the words in pencil on Return, and closes", async () => {
    const { session, pageID } = await openNotebook({ ink: [word(100, 100)] });
    fireEvent.click(screen.getByTestId("phone-type"));
    const field = await screen.findByTestId("phone-type-field");
    fireEvent.change(field, { target: { value: "lab notes" } });
    fireEvent.keyDown(field, { key: "Enter" });
    await waitFor(() => expect(strokesOf(session, pageID).length).toBeGreaterThan(8));
    expect(screen.queryByTestId("phone-type-field")).toBeNull();
    expect(session.undoName).toBe("Type");
    await waitFor(() => expect(screen.getByTestId("selection-bar")).toBeTruthy());
  });

  it("answers a typed question from Wikipedia, under the question", async () => {
    const asked = [];
    vi.stubGlobal("fetch", (url) => {
      asked.push(url);
      return Promise.resolve(new Response(JSON.stringify({ type: "standard", title: "Osmosis", extract: "Osmosis is the movement of water." })));
    });
    try {
      const { session, pageID } = await openNotebook();
      fireEvent.click(screen.getByTestId("phone-type"));
      fireEvent.change(await screen.findByTestId("phone-type-field"), { target: { value: "define osmosis" } });
      fireEvent.keyDown(screen.getByTestId("phone-type-field"), { key: "Enter" });
      const question = await waitFor(() => {
        const now = strokesOf(session, pageID);
        expect(now.length).toBeGreaterThan(8);
        return now;
      });
      await waitFor(() => expect(strokesOf(session, pageID).length).toBeGreaterThan(question.length + 30));
      expect(asked).toEqual(["https://en.wikipedia.org/api/rest_v1/page/summary/osmosis?redirect=true"]);
      const lowest = (strokes) => Math.max(...strokes.map((s) => strokeBounds(s).y + strokeBounds(s).height));
      const answer = strokesOf(session, pageID).slice(question.length);
      expect(Math.min(...answer.map((s) => strokeBounds(s).y))).toBeGreaterThan(lowest(question));
      expect(await screen.findByText("From Wikipedia: Osmosis")).toBeTruthy();
    } finally {
      vi.unstubAllGlobals();
    }
  });

  it("closes on Escape without writing, and Shift-Return doesn't write", async () => {
    const { session, pageID } = await openNotebook({ ink: [word(100, 100)] });
    fireEvent.click(screen.getByTestId("phone-type"));
    const field = await screen.findByTestId("phone-type-field");
    fireEvent.change(field, { target: { value: "draft" } });
    fireEvent.keyDown(field, { key: "Enter", shiftKey: true });
    expect(strokesOf(session, pageID)).toHaveLength(1);
    fireEvent.keyDown(field, { key: "Escape" });
    await waitFor(() => expect(screen.queryByTestId("phone-type-field")).toBeNull());
    expect(strokesOf(session, pageID)).toHaveLength(1);
  });
});
