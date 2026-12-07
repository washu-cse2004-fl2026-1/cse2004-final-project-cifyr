import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ApiError, SignedOutError, createApi, ownScope } from "../src/api.js";
import { inkPage, makeStroke } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import {
  LiveRoom, LiveWriting, closeCodes, fadeMs, liveURL, maxReconnectDelay, overlayOpacity, pingInterval, pointInterval, roomOwner, savedDelay,
  strokeChanges,
} from "../src/live.js";
import { LibrarySync, NotebookSession } from "../src/sync.js";
import { fakeServer } from "./fakeServer.js";
import { socketClass } from "./support/fakeSocket.js";

const NOTEBOOK = "0A0B0C0D-0000-4000-8000-000000000001";
const PAGE = "0A0B0C0D-0000-4000-8000-0000000000AA";
const url = liveURL("https://etch.test", "google.1", NOTEBOOK);
const ipad = { id: "peer-ipad", name: "Caden", color: "#B11226", role: "owner" };
const me = { id: "peer-web", name: "Caden", color: "#B11226", role: "owner" };

const stroke = (x, { id, n = 3 } = {}) =>
  makeStroke({ id, ink: "pen", color: [0, 0, 0, 1], points: Array.from({ length: n }, (_, i) => ({ x: x + i, y: 10 + i, t: i * 0.01, width: 3.23, force: 1 })) });

function makeRoom(options = {}) {
  const Socket = socketClass();
  const room = new LiveRoom({ url, getToken: () => "secret-token", WebSocket: Socket, ...options });
  return { room, Socket, socket: () => Socket.instances.at(-1) };
}

// A room joined with `peers` already there.
function joined(peers = [ipad], options = {}) {
  const made = makeRoom(options);
  made.room.connect();
  made.socket().open();
  made.socket().deliver({ t: "welcome", you: options.you ?? me, peers });
  return made;
}

async function openNotebook(strokes = []) {
  const server = fakeServer();
  const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
  const doc = makeNotebookDocument("Live");
  const notebookID = doc.notebook.id, pageID = doc.notebook.pages[0].id;
  server.write(paths.notebook(notebookID), encodeNotebookDocument(doc));
  server.write(paths.ink(notebookID, pageID), inkPage(strokes));
  const listing = [...server.files].map(([path, f]) => ({ path, etag: f.etag }));
  const session = new NotebookSession({ api, scope: ownScope, notebookID, doc, docETag: null, listing, saveDelay: 60_000 });
  await session.loadPage(pageID);
  return { server, api, session, pageID };
}

beforeEach(() => {
  vi.spyOn(console, "error").mockImplementation(() => {});
});
afterEach(() => vi.useRealTimers());

describe("joining a notebook's room", () => {
  it("offers the session as a subprotocol, never in the URL", () => {
    const { room, socket } = makeRoom();
    room.connect();
    expect(socket().url).toBe(`wss://etch.test/v1/live/google.1/${NOTEBOOK}`);
    expect(socket().url).not.toContain("secret-token");
    expect(socket().protocols).toEqual(["etch", "bearer.secret-token"]);
    expect(room.getSnapshot().status).toBe("connecting");
    socket().open();
    expect(socket().protocol).toBe("etch");
    socket().deliver({ t: "welcome", you: me, peers: [ipad] });
    expect(room.getSnapshot()).toMatchObject({ status: "live", role: "owner", peers: [ipad] });
  });

  it("never logs the token", () => {
    const logged = [];
    vi.spyOn(console, "info").mockImplementation((...args) => logged.push(args));
    console.error.mockImplementation((...args) => logged.push(args));
    const { room, socket } = makeRoom();
    room.connect();
    socket().open();
    socket().serverClose(1006);
    expect(JSON.stringify(logged)).not.toContain("secret-token");
    room.disconnect();
  });

  it("is the owner's room for a shared notebook and this account's own otherwise", () => {
    expect(roomOwner({ kind: "shared", owner: "google.9", notebookID: NOTEBOOK }, "google.1")).toBe("google.9");
    expect(roomOwner(ownScope, "google.1")).toBe("google.1");
    expect(liveURL("http://localhost:8787/", "google.1", NOTEBOOK)).toBe(`ws://localhost:8787/v1/live/google.1/${NOTEBOOK}`);
  });

  it("doesn't dial without a session", () => {
    const { room, Socket } = makeRoom({ getToken: () => null });
    room.connect();
    expect(Socket.instances).toHaveLength(0);
    expect(room.getSnapshot().status).toBe("closed");
  });

  it("keeps the peers list from welcome, join, leave and page", () => {
    const { room, socket } = joined([ipad]);
    const phone = { id: "peer-phone", name: "Pat", color: "#E2401B", role: "edit" };
    socket().deliver({ t: "join", peer: phone });
    socket().deliver({ t: "page", page: PAGE, from: "peer-phone" });
    expect(room.getSnapshot().peers.map((p) => [p.id, p.page])).toEqual([["peer-ipad", undefined], ["peer-phone", PAGE]]);
    socket().deliver({ t: "pts", page: PAGE, s: "k1", p: [1, 2], c: "#000000", w: 3, from: "peer-phone" });
    socket().deliver({ t: "leave", id: "peer-phone" });
    expect(room.getSnapshot().peers.map((p) => p.id)).toEqual(["peer-ipad"]);
    expect(room.getSnapshot().drawing, "a peer's strokes in progress go with them").toEqual({});
  });
});

describe("strokes in progress from the others", () => {
  it("builds a stroke from incremental points and fades it once its ink lands", () => {
    vi.useFakeTimers();
    const { room, socket } = joined();
    socket().deliver({ t: "pts", page: PAGE, s: "k1", p: [1, 2, 3, 4], c: "#112233", w: 3.5, from: "peer-ipad" });
    socket().deliver({ t: "pts", page: PAGE, s: "k1", p: [5, 6], c: "#112233", w: 3.5, from: "peer-ipad" });
    const key = "peer-ipad/k1";
    let drawn = room.getSnapshot().drawing[key];
    expect(drawn).toMatchObject({ peerID: "peer-ipad", pageID: PAGE, color: "#112233", width: 3.5, ended: false });
    expect(drawn.points).toEqual([{ x: 1, y: 2 }, { x: 3, y: 4 }, { x: 5, y: 6 }]);

    socket().deliver({ t: "end", s: "k1", from: "peer-ipad" });
    expect(room.getSnapshot().drawing[key].ended).toBe(true);
    socket().deliver({ t: "add", page: PAGE, d: "UEtEcmF3aW5n", k: inkPage([stroke(1)]), from: "peer-ipad" });
    drawn = room.getSnapshot().drawing[key];
    expect(drawn.fadeFrom).toBe(Date.now());
    expect(overlayOpacity(drawn, Date.now() + fadeMs / 2)).toBeCloseTo(0.5);
    vi.advanceTimersByTime(fadeMs + 1);
    room.settle();
    expect(room.getSnapshot().drawing).toEqual({});
  });

  it("lets go of a stroke whose end never came", () => {
    vi.useFakeTimers();
    const { room, socket } = joined();
    socket().deliver({ t: "pts", page: PAGE, s: "k1", p: [1, 2], from: "peer-ipad" });
    expect(room.getSnapshot().drawing["peer-ipad/k1"].color, "no color: the peer's").toBe(ipad.color);
    vi.advanceTimersByTime(4000 + fadeMs + 1);
    room.settle();
    expect(room.getSnapshot().drawing).toEqual({});
  });
});

describe("ink between the room and the open notebook", () => {
  it("puts added strokes on the page by id without sending them back", async () => {
    const mine = stroke(50);
    const { session, pageID } = await openNotebook([mine]);
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    live.start();
    const theirs = stroke(10);
    socket().deliver({ t: "add", page: pageID, d: "UEtEcmF3aW5n", k: inkPage([theirs]), from: "peer-ipad" });
    expect(session.pageState(pageID).strokes.map((s) => s.id)).toEqual([mine.id, theirs.id]);
    expect(session.getSnapshot().canUndo, "someone else's ink is no undo step here").toBe(false);
    expect(session.hasUnsaved, "the device that drew it saves it").toBe(false);

    const moved = { ...stroke(30, { id: theirs.id }) };
    socket().deliver({ t: "add", page: pageID, k: inkPage([moved]), from: "peer-ipad" });
    expect(session.pageState(pageID).strokes.map((s) => s.points.x[0])).toEqual([50, 30]);
    expect(socket().sentOf("add").concat(socket().sentOf("remove")), "nothing echoed").toEqual([]);
    live.stop();
  });

  it("waits while a stroke is being written here, and applies on lift", async () => {
    vi.useFakeTimers();
    const { session, pageID } = await openNotebook();
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    let down = true;
    live.setBusy(() => down);
    live.start();
    socket().deliver({ t: "add", page: pageID, k: inkPage([stroke(10)]), from: "peer-ipad" });
    vi.advanceTimersByTime(1000);
    expect(session.pageState(pageID).strokes).toHaveLength(0);
    down = false;
    live.applyQueued();
    expect(session.pageState(pageID).strokes).toHaveLength(1);
    live.stop();
  });

  it("erases strokes the others removed", async () => {
    const a = stroke(10), b = stroke(20);
    const { session, pageID } = await openNotebook([a, b]);
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    live.start();
    socket().deliver({ t: "remove", page: pageID, ids: [a.id], from: "peer-ipad" });
    expect(session.pageState(pageID).strokes.map((s) => s.id)).toEqual([b.id]);
    live.stop();
  });

  it("leaves a page that isn't open here to sync", async () => {
    const { session } = await openNotebook();
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    live.start();
    socket().deliver({ t: "add", page: PAGE, k: inkPage([stroke(1)]), from: "peer-ipad" });
    expect(session.pageState(PAGE).strokes).toEqual([]);
    live.stop();
  });

  it("ignores strokes without portable ink and ink that doesn't parse", async () => {
    const { session, pageID } = await openNotebook();
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    live.start();
    socket().deliver({ t: "add", page: pageID, d: "UEtEcmF3aW5n", from: "peer-ipad" });
    socket().deliver({ t: "add", page: pageID, k: { format: "nope" }, from: "peer-ipad" });
    socket().deliver("not json");
    expect(session.pageState(pageID).strokes).toEqual([]);
    live.stop();
  });

  it("refreshes once for a burst of saves", async () => {
    vi.useFakeTimers();
    const { session } = await openNotebook();
    const { room, socket } = joined();
    const onSaved = vi.fn();
    const live = new LiveWriting({ room, session, onSaved });
    live.start();
    socket().deliver({ t: "saved", from: "server" });
    socket().deliver({ t: "saved", from: "server" });
    socket().deliver({ t: "saved", from: "peer-ipad" });
    expect(onSaved).not.toHaveBeenCalled();
    vi.advanceTimersByTime(savedDelay);
    expect(onSaved).toHaveBeenCalledTimes(1);
    live.stop();
  });
});

describe("what this browser sends", () => {
  it("sends nothing but pings to an empty room", async () => {
    vi.useFakeTimers();
    const { session, pageID } = await openNotebook();
    const { room, socket } = joined([]);
    const live = new LiveWriting({ room, session });
    live.start();
    live.pageShown(pageID);
    live.points(pageID, [{ x: 1, y: 2 }], { color: "#000000", width: 3.5 });
    live.endStroke();
    session.addStroke(pageID, stroke(10));
    session.erase(pageID, new Set([session.pageState(pageID).strokes[0].id]));
    vi.advanceTimersByTime(pingInterval);
    expect(socket().sent).toEqual([{ t: "ping" }]);

    // Someone arrives: they hear which page this browser is on, then its ink.
    socket().deliver({ t: "join", peer: ipad });
    expect(socket().sent.at(-1)).toEqual({ t: "page", page: pageID });
    const s = stroke(20);
    session.addStroke(pageID, s);
    const add = socket().sentOf("add")[0];
    expect(add).toEqual({ t: "add", page: pageID, k: inkPage([s]) });
    expect(add.d, "the web never sends PencilKit data").toBeUndefined();
    live.stop();
  });

  it("streams a stroke about ten times a second, only the new points, then its end", () => {
    vi.useFakeTimers();
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session: { onLocalChange: () => () => {} } });
    const style = { color: "#1F54B8", width: 3.5 };
    live.points(PAGE, [{ x: 1.04, y: 2.06 }], style);
    live.points(PAGE, [{ x: 3, y: 4 }], style);
    live.points(PAGE, [{ x: 5, y: 6 }], style);
    let pts = socket().sentOf("pts");
    expect(pts).toHaveLength(1);
    const key = pts[0].s;
    expect(pts[0]).toEqual({ t: "pts", page: PAGE, s: key, p: [1, 2.1], c: "#1F54B8", w: 3.5 });
    vi.advanceTimersByTime(pointInterval);
    pts = socket().sentOf("pts");
    expect(pts).toHaveLength(2);
    expect(pts[1].p).toEqual([3, 4, 5, 6]);
    live.points(PAGE, [{ x: 7, y: 8 }], style);
    live.endStroke();
    expect(socket().sent.slice(-2)).toEqual([{ t: "pts", page: PAGE, s: key, p: [7, 8], c: "#1F54B8", w: 3.5 }, { t: "end", s: key }]);
    live.points(PAGE, [{ x: 0, y: 0 }], style);
    expect(socket().sentOf("pts").at(-1).s, "the next stroke has its own key").not.toBe(key);
  });

  it("sends erasures, undo and edits as add and remove", async () => {
    const a = stroke(10), b = stroke(20);
    const { session, pageID } = await openNotebook([a, b]);
    const { room, socket } = joined();
    const live = new LiveWriting({ room, session });
    live.start();
    session.beginErase(pageID);
    session.erase(pageID, new Set([a.id]));
    session.endErase();
    expect(socket().sentOf("remove")).toEqual([{ t: "remove", page: pageID, ids: [a.id] }]);
    session.undo();
    expect(socket().sentOf("add").at(-1)).toEqual({ t: "add", page: pageID, k: inkPage([a]) });
    const recolored = { ...b, color: [1, 0, 0, 1] };
    session.applyEdit(pageID, [a, recolored], "Recolor");
    expect(socket().sentOf("add").at(-1).k.strokes, "only the recolored stroke").toEqual([recolored]);
    const moved = { ...recolored, transform: [1, 0, 0, 1, 5, 5] };
    session.applyEdit(pageID, [a, moved], "Move");
    expect(socket().sentOf("add").at(-1).k.strokes.map((s) => s.id)).toEqual([b.id]);
    expect(socket().sentOf("add")).toHaveLength(3);
    live.stop();
  });

  it("sends no ink as a viewer, or after the role becomes view", async () => {
    const { session, pageID } = await openNotebook();
    const { room, socket } = joined([ipad], { you: { ...me, role: "edit" } });
    const live = new LiveWriting({ room, session });
    live.start();
    socket().deliver({ t: "role", role: "view" });
    live.points(pageID, [{ x: 1, y: 1 }], { color: "#000000", width: 2 });
    live.endStroke();
    expect(session.readOnly).toBe(true);
    session.readOnly = false;
    session.addStroke(pageID, stroke(1));
    expect(socket().sent.filter((m) => m.t !== "page")).toEqual([]);
    live.stop();
  });

  it("splits a big batch under the room's message limit", () => {
    const { room, socket } = joined();
    const big = Array.from({ length: 5 }, (_, i) => stroke(i, { n: 6000 }));
    room.sendStrokes(PAGE, big);
    const adds = socket().sentOf("add");
    expect(adds.length).toBeGreaterThan(1);
    expect(adds.flatMap((m) => m.k.strokes.map((s) => s.id))).toEqual(big.map((s) => s.id));
    for (const text of socket().raw) expect(text.length).toBeLessThan(512 * 1024);
  });

  it("reports what changed between two versions of a page", () => {
    const a = stroke(1), b = stroke(2), c = stroke(3);
    expect(strokeChanges([a, b], [b, c])).toEqual({ added: [c], erased: [a.id] });
    expect(strokeChanges([a], [{ ...a }])).toEqual({ added: [], erased: [] });
    expect(strokeChanges([a], [{ ...a, color: [1, 0, 0, 1] }]).added).toHaveLength(1);
  });
});

describe("staying connected", () => {
  it("reconnects with growing backoff, and resets it once welcomed", () => {
    vi.useFakeTimers();
    const { room, Socket, socket } = makeRoom();
    room.connect();
    socket().open();
    socket().serverClose(1006);
    expect(room.getSnapshot().status).toBe("offline");
    vi.advanceTimersByTime(1999);
    expect(Socket.instances).toHaveLength(1);
    vi.advanceTimersByTime(1);
    expect(Socket.instances).toHaveLength(2);
    socket().open();
    socket().serverClose(closeCodes.flooded, "Too many live messages");
    vi.advanceTimersByTime(3999);
    expect(Socket.instances).toHaveLength(2);
    vi.advanceTimersByTime(1);
    expect(Socket.instances).toHaveLength(3);
    socket().open();
    socket().deliver({ t: "welcome", you: me, peers: [] });
    socket().serverClose(1001);
    vi.advanceTimersByTime(2000);
    expect(Socket.instances, "back to the first delay").toHaveLength(4);
    for (let i = 0; i < 10; i++) {
      socket().open();
      socket().serverClose(1006);
      vi.advanceTimersByTime(maxReconnectDelay);
    }
    expect(Socket.instances).toHaveLength(14);
    room.disconnect();
    expect(socket().closedWith).toEqual({ code: 1000, reason: "Left the notebook" });
  });

  it("doesn't reconnect once unshared or paused for the day", () => {
    vi.useFakeTimers();
    for (const [code, status] of [[closeCodes.unshared, "closed"], [closeCodes.paused, "paused"]]) {
      const { room, Socket, socket } = makeRoom();
      room.connect();
      socket().open();
      socket().deliver({ t: "welcome", you: me, peers: [ipad] });
      if (code === closeCodes.paused) socket().deliver({ t: "paused", reason: "Live writing has used today's free share" });
      socket().serverClose(code, "Closed");
      vi.advanceTimersByTime(10 * maxReconnectDelay);
      expect(Socket.instances).toHaveLength(1);
      expect(room.getSnapshot().status).toBe(status);
    }
  });

  it("pings every 25 seconds and reconnects after two missed pongs", () => {
    vi.useFakeTimers();
    const { room, Socket, socket } = joined([]);
    const first = socket();
    vi.advanceTimersByTime(pingInterval);
    first.deliver({ t: "pong" });
    vi.advanceTimersByTime(pingInterval * 2);
    expect(first.sentOf("ping")).toHaveLength(3);
    expect(Socket.instances).toHaveLength(1);
    vi.advanceTimersByTime(pingInterval);
    expect(first.closedWith?.code).toBe(4000);
    expect(room.getSnapshot().status).toBe("offline");
    vi.advanceTimersByTime(2000);
    expect(Socket.instances).toHaveLength(2);
    room.disconnect();
  });

  it("stops when a refused upgrade turns out to be a bad session or a lost share", async () => {
    vi.useFakeTimers();
    for (const [err, reason] of [
      [new SignedOutError("refused", { status: 401 }), /Sign in again/],
      [new ApiError("gone", { status: 403 }), /no longer shared/],
    ]) {
      const probe = vi.fn().mockRejectedValue(err);
      const { room, Socket, socket } = makeRoom({ probe });
      room.connect();
      socket().serverClose(1006);
      await vi.advanceTimersByTimeAsync(maxReconnectDelay * 2);
      expect(probe).toHaveBeenCalledTimes(1);
      expect(Socket.instances).toHaveLength(1);
      expect(room.getSnapshot()).toMatchObject({ status: "closed", reason: expect.stringMatching(reason) });
    }
    const probe = vi.fn().mockResolvedValue(3);
    const { room, Socket, socket } = makeRoom({ probe });
    room.connect();
    socket().serverClose(1006);
    await vi.advanceTimersByTimeAsync(2000);
    expect(Socket.instances, "a session that works: try again").toHaveLength(2);
    room.disconnect();
  });
});

describe("a saved notice from the room", () => {
  it("runs one poll at a time, and one more after for a poke during it", async () => {
    const server = fakeServer();
    const api = createApi({ baseURL: "https://etch.test", getToken: () => "session-token", fetch: server.fetch });
    const library = new LibrarySync({ api });
    await library.load();
    const versions = () => server.requests.filter((r) => r.path === "/v1/version").length;
    const before = versions();
    const first = library.poll();
    const second = library.poll();
    const third = library.poll();
    expect(second).toBe(first);
    await Promise.all([first, second, third]);
    expect(versions() - before).toBe(2);
  });
});
