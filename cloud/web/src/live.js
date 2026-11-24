// Live writing on the web (Etch/Sync/LiveSession.swift and Etch/Views/Editor/LiveWriting.swift): the open notebook's
// room on the worker (cloud/worker/src/sharing.ts) relays strokes as they're drawn. Strokes arrive as portable ink
// (`k`); the web never reads the PencilKit data (`d`) and never sends it. Sync still carries every stroke: live only
// shows it sooner.

import { parseInk, inkPage } from "./ink.js";
import { fingerprint } from "./merge.js";

// About ten point messages a second while writing: live enough to watch, inside the room's rate and the daily budget.
export const pointInterval = 100;
export const pingInterval = 25_000;
// Pings unanswered in a row before the socket counts as gone.
export const missedPongs = 2;
// Under the room's 512 KB message limit with room for the envelope (LiveSession.maxStrokeBytes).
export const maxStrokeBytes = 360 * 1024;
// A stroke in progress whose "end" was lost to the room's rate limit is let go after this long quiet.
export const quietStrokeMs = 4000;
// A finished stroke's overlay fades over this once its real ink is on the page (the iPad's tint).
export const fadeMs = 2000;
// An ended stroke whose ink never comes (a tap that answered a gesture) starts fading after this.
export const endGraceMs = 1000;
export const savedDelay = 400;
export const busyRetry = 250;
export const maxReconnectDelay = 60_000;
export const closeCodes = { unshared: 4003, flooded: 4008, paused: 4029 };
// An overlay stroke stops growing past this many points; the real stroke arrives by `add` or sync.
const maxOverlayPoints = 20_000;
const open = 1;

class Store {
  constructor(state) {
    this.state = state;
    this.listeners = new Set();
    this.subscribe = this.subscribe.bind(this);
    this.getSnapshot = this.getSnapshot.bind(this);
  }
  subscribe(listener) {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }
  getSnapshot() {
    return this.state;
  }
  set(patch) {
    this.state = { ...this.state, ...patch };
    for (const listener of this.listeners) listener();
  }
}

// wss://<host>/v1/live/<owner>/<notebookID>. The session never goes in the URL: it rides as a subprotocol.
export function liveURL(baseURL, owner, notebookID) {
  const root = baseURL.replace(/\/+$/, "").replace(/^http(s?):/, (_, s) => `ws${s}:`);
  return `${root}/v1/live/${encodeURIComponent(owner)}/${notebookID}`;
}

// The room a notebook writes in: its owner's when it's shared with this account, else this account's own.
export function roomOwner(scope, userID) {
  return scope.kind === "shared" ? scope.owner : userID;
}

const hexPattern = /^#[0-9a-fA-F]{6}$/;
const byte = (v) => Math.round(Math.min(1, Math.max(0, v)) * 255).toString(16).padStart(2, "0").toUpperCase();
export const hexOf = ([r, g, b]) => `#${byte(r)}${byte(g)}${byte(b)}`;
const round1 = (v) => Math.round(v * 10) / 10;
export const initialOf = (peer) => (peer?.name?.trim()?.[0] ?? "?").toUpperCase();

// How strongly an overlay stroke shows at `now`: whole while drawn, then fading once its ink landed or it went quiet.
export function overlayOpacity(stroke, now) {
  const from = stroke.fadeFrom ?? stroke.updatedAt + (stroke.ended ? endGraceMs : quietStrokeMs);
  if (now < from) return 1;
  return Math.max(0, 1 - (now - from) / fadeMs);
}

const defaultTimers = {
  setTimeout: (fn, ms) => setTimeout(fn, ms),
  clearTimeout: (id) => clearTimeout(id),
  setInterval: (fn, ms) => setInterval(fn, ms),
  clearInterval: (id) => clearInterval(id),
};

/**
 * One notebook's live socket: who's here, the others' strokes in progress, and what this browser sends.
 * `probe` runs when a socket closes before it opened (a browser hides the HTTP status of a refused upgrade): a
 * SignedOutError or a 403/404 from it means retrying can't help.
 */
export class LiveRoom extends Store {
  constructor({ url, getToken, WebSocket: Socket = globalThis.WebSocket, probe = null, timers = defaultTimers, now = () => Date.now(), handlers = {} }) {
    super({ status: "idle", reason: null, me: null, peers: [], role: null, drawing: {} });
    this.url = url;
    this.getToken = getToken;
    this.Socket = Socket;
    this.probe = probe;
    this.timers = timers;
    this.now = now;
    this.handlers = handlers;
    this.socket = null;
    this.opened = false;
    this.attempts = 0;
    this.stopped = false;
    this.unanswered = 0;
    this.pinger = null;
    this.reconnectTimer = null;
    this.pending = new Map();
    this.lastSent = new Map();
    this.flushTimers = new Map();
    this.pageID = null;
  }

  connect() {
    if (this.socket || this.stopped) return;
    this.timers.clearTimeout(this.reconnectTimer);
    this.reconnectTimer = null;
    const token = this.getToken();
    if (!token) {
      console.error("live writing has no session to join with", { url: this.url });
      this.set({ status: "closed", reason: "Sign in to write together live." });
      return;
    }
    if (typeof this.Socket !== "function") {
      console.error("this browser has no WebSocket; live writing is off", { url: this.url });
      this.set({ status: "closed", reason: "This browser can't write live." });
      return;
    }
    console.info("connecting to live writing", { url: this.url, attempt: this.attempts });
    let socket;
    try {
      socket = new this.Socket(this.url, ["etch", `bearer.${token}`]);
    } catch (err) {
      console.error("couldn't open the live socket", { url: this.url, err });
      this.set({ status: "offline" });
      this.scheduleReconnect();
      return;
    }
    this.socket = socket;
    this.opened = false;
    this.unanswered = 0;
    this.set({ status: this.state.status === "paused" ? "paused" : "connecting" });
    socket.onopen = () => {
      if (socket !== this.socket) return;
      this.opened = true;
      // A browser drops a socket whose answer names no protocol, so "etch" here means the worker took the token.
      console.info("live socket open", { url: this.url, protocol: socket.protocol });
      this.pinger = this.timers.setInterval(() => this.ping(socket), pingInterval);
    };
    socket.onmessage = (event) => {
      if (socket === this.socket) this.receive(event.data);
    };
    socket.onerror = () => {
      if (socket === this.socket) console.error("the live socket failed", { url: this.url, opened: this.opened });
    };
    socket.onclose = (event) => this.closed(socket, { code: event?.code ?? 1006, reason: event?.reason ?? "" });
  }

  disconnect() {
    this.stopped = true;
    this.timers.clearTimeout(this.reconnectTimer);
    this.reconnectTimer = null;
    for (const timer of this.flushTimers.values()) this.timers.clearTimeout(timer);
    this.flushTimers.clear();
    this.pending.clear();
    const socket = this.socket;
    this.teardown();
    if (socket) {
      try {
        socket.close(1000, "Left the notebook");
      } catch (err) {
        console.error("couldn't close the live socket", { url: this.url, err });
      }
    }
    this.set({ status: "idle", peers: [], drawing: {} });
    console.info("left live writing", { url: this.url });
  }

  teardown() {
    this.timers.clearInterval(this.pinger);
    this.pinger = null;
    if (this.socket) {
      this.socket.onopen = this.socket.onmessage = this.socket.onerror = this.socket.onclose = null;
    }
    this.socket = null;
  }

  ping(socket) {
    if (socket !== this.socket) return;
    // A paused room answers nothing, pings included; it isn't gone.
    if (this.state.status === "paused") return;
    if (this.unanswered >= missedPongs) {
      console.error("the live socket stopped answering; reconnecting", { url: this.url, unanswered: this.unanswered });
      try {
        socket.close(4000, "No pong");
      } catch (err) {
        console.error("couldn't close a silent live socket", { url: this.url, err });
      }
      this.closed(socket, { code: 4000, reason: "No pong" });
      return;
    }
    this.unanswered++;
    this.send({ t: "ping" });
  }

  closed(socket, { code, reason }) {
    if (socket !== this.socket) return;
    const opened = this.opened;
    this.teardown();
    this.set({ peers: [], drawing: {} });
    if (this.stopped) return;
    const details = { url: this.url, code, reason, opened, attempts: this.attempts };
    if (code === closeCodes.unshared) {
      console.error("live writing closed: no longer shared", details);
      this.set({ status: "closed", reason: "This notebook is no longer shared with you." });
      return;
    }
    if (code === closeCodes.paused) {
      console.error("live writing paused for the day", details);
      this.set({ status: "paused", reason: reason || this.state.reason || "Live writing is paused for today." });
      return;
    }
    console.error("live socket closed", details);
    if (!opened && this.probe) {
      this.checkRefusal();
      return;
    }
    if (this.state.status !== "paused") this.set({ status: "offline" });
    this.scheduleReconnect();
  }

  // The upgrade was refused or never got through: a cheap request says whether the session or the share is the cause.
  checkRefusal() {
    this.set({ status: this.state.status === "paused" ? "paused" : "offline" });
    Promise.resolve()
      .then(() => this.probe())
      .then(() => this.scheduleReconnect())
      .catch((err) => {
        if (this.stopped) return;
        if (err?.name === "SignedOutError" || err?.status === 401) {
          console.error("live writing refused the session", { url: this.url, err });
          this.set({ status: "closed", reason: "Sign in again to write together live." });
          return;
        }
        if (err?.status === 403 || err?.status === 404) {
          console.error("live writing refused: not shared with this account", { url: this.url, status: err.status, err });
          this.set({ status: "closed", reason: "This notebook is no longer shared with you." });
          return;
        }
        console.error("couldn't tell why live writing was refused; trying again", { url: this.url, err });
        this.scheduleReconnect();
      });
  }

  scheduleReconnect() {
    if (this.stopped || this.reconnectTimer) return;
    this.attempts++;
    const delay = Math.min(maxReconnectDelay, 1000 * 2 ** Math.min(this.attempts, 6));
    console.info("live writing reconnects", { url: this.url, attempt: this.attempts, delay });
    this.reconnectTimer = this.timers.setTimeout(() => {
      this.reconnectTimer = null;
      this.connect();
    }, delay);
  }

  peer(id) {
    return this.state.peers.find((p) => p.id === id) ?? null;
  }

  receive(data) {
    let message;
    try {
      message = JSON.parse(typeof data === "string" ? data : new TextDecoder().decode(data));
    } catch (err) {
      console.error("a live message didn't read", { preview: String(data).slice(0, 200), err });
      return;
    }
    // Anything arriving shows the line is alive.
    this.unanswered = 0;
    this.settle();
    const { t, from } = message ?? {};
    switch (t) {
      case "welcome": {
        const role = message.you?.role ?? null;
        this.attempts = 0;
        this.set({ status: "live", reason: null, me: message.you ?? null, peers: Array.isArray(message.peers) ? message.peers : [], role });
        console.info("writing live", { url: this.url, peers: this.state.peers.length, role });
        if (this.pageID) this.sendPage(this.pageID);
        break;
      }
      case "join": {
        const peer = message.peer;
        if (!peer?.id || this.peer(peer.id)) break;
        this.set({ peers: [...this.state.peers, peer] });
        console.info("someone joined live writing", { peer: peer.id, name: peer.name, role: peer.role });
        // They learn where this browser is: the room only knows a page once it's been said.
        if (this.pageID) this.sendPage(this.pageID);
        break;
      }
      case "leave": {
        const drawing = Object.fromEntries(Object.entries(this.state.drawing).filter(([, s]) => s.peerID !== message.id));
        this.set({ peers: this.state.peers.filter((p) => p.id !== message.id), drawing });
        console.info("someone left live writing", { peer: message.id });
        break;
      }
      case "page":
        this.set({ peers: this.state.peers.map((p) => (p.id === from ? { ...p, page: message.page } : p)) });
        break;
      case "role":
        console.info("this account's role in the notebook changed", { role: message.role });
        this.set({ role: message.role ?? null });
        this.handlers.onRole?.(message.role);
        break;
      case "paused":
        console.error("live writing paused", { reason: message.reason });
        this.set({ status: "paused", reason: message.reason ?? "Live writing is paused for today." });
        break;
      case "pong":
        break;
      case "error":
        console.error("the live room said", { reason: message.reason });
        break;
      case "pts":
        this.points(message);
        break;
      case "end": {
        const key = `${from}/${message.s}`;
        const stroke = this.state.drawing[key];
        if (stroke) this.set({ drawing: { ...this.state.drawing, [key]: { ...stroke, ended: true, updatedAt: this.now() } } });
        break;
      }
      case "add":
        this.added(message);
        break;
      case "remove": {
        const ids = Array.isArray(message.ids) ? message.ids.filter((id) => typeof id === "string") : [];
        if (typeof message.page === "string" && ids.length) this.handlers.onErase?.(message.page.toUpperCase(), ids, from);
        break;
      }
      case "saved":
        this.handlers.onSaved?.(from);
        break;
      default:
        break;
    }
  }

  points({ from, s, page, p, c, w }) {
    if (typeof from !== "string" || typeof s !== "string" || typeof page !== "string" || !Array.isArray(p)) return;
    const fresh = [];
    for (let i = 0; i + 1 < p.length; i += 2) {
      if (Number.isFinite(p[i]) && Number.isFinite(p[i + 1])) fresh.push({ x: p[i], y: p[i + 1] });
    }
    const key = `${from}/${s}`;
    const known = this.state.drawing[key];
    const now = this.now();
    const stroke = known
      ? { ...known, points: known.points.length >= maxOverlayPoints ? known.points : [...known.points, ...fresh], updatedAt: now }
      : {
        key,
        peerID: from,
        pageID: page.toUpperCase(),
        points: fresh,
        color: typeof c === "string" && hexPattern.test(c) ? c : (this.peer(from)?.color ?? "#3E5F8C"),
        width: Number.isFinite(w) && w > 0 ? Math.min(w, 200) : 3,
        updatedAt: now,
        ended: false,
        fadeFrom: null,
      };
    this.set({ drawing: { ...this.state.drawing, [key]: stroke } });
  }

  added({ from, page, k }) {
    if (typeof page !== "string") return;
    if (!k) {
      console.error("live strokes came without portable ink; sync brings them", { from, page });
      return;
    }
    let strokes;
    try {
      strokes = parseInk(k).strokes;
    } catch (err) {
      console.error("live strokes didn't read as Etch ink; sync brings them", { from, page, err });
      return;
    }
    // The real ink is on its way to the page: that peer's finished overlays fade out over it.
    const now = this.now();
    let faded = false;
    const drawing = { ...this.state.drawing };
    for (const [key, stroke] of Object.entries(drawing)) {
      if (stroke.peerID === from && stroke.ended && stroke.fadeFrom === null) {
        drawing[key] = { ...stroke, fadeFrom: now };
        faded = true;
      }
    }
    if (faded) this.set({ drawing });
    if (strokes.length) this.handlers.onStrokes?.(page.toUpperCase(), strokes, from);
  }

  // Overlays that have faded out, or went quiet and faded, are let go.
  settle(now = this.now()) {
    const entries = Object.entries(this.state.drawing);
    const kept = entries.filter(([, s]) => overlayOpacity(s, now) > 0);
    if (kept.length !== entries.length) this.set({ drawing: Object.fromEntries(kept) });
  }

  // Ink goes out only to someone listening, and only from someone who may write.
  get canSend() {
    return this.state.status === "live" && this.state.peers.length > 0 && this.state.role !== "view";
  }

  send(message) {
    const socket = this.socket;
    if (!socket || socket.readyState !== open) return false;
    try {
      socket.send(JSON.stringify(message));
      return true;
    } catch (err) {
      console.error("a live message didn't send", { t: message.t, err });
      return false;
    }
  }

  sendPage(pageID) {
    this.pageID = pageID;
    if (this.state.status !== "live" || this.state.peers.length === 0) return;
    this.send({ t: "page", page: pageID });
  }

  // Points of a stroke being drawn, gathered and sent about ten times a second, each message holding only the new ones.
  sendPoints(key, pageID, points, { color, width }) {
    if (!this.canSend || points.length === 0) return;
    const message = this.pending.get(key) ?? { t: "pts", page: pageID, s: key, p: [], c: color, w: round1(width) };
    for (const point of points) message.p.push(round1(point.x), round1(point.y));
    this.pending.set(key, message);
    const since = this.now() - (this.lastSent.get(key) ?? -Infinity);
    if (since >= pointInterval) {
      this.flushPoints(key);
    } else if (!this.flushTimers.has(key)) {
      this.flushTimers.set(key, this.timers.setTimeout(() => {
        this.flushTimers.delete(key);
        this.flushPoints(key);
      }, pointInterval - since));
    }
  }

  flushPoints(key) {
    this.timers.clearTimeout(this.flushTimers.get(key));
    this.flushTimers.delete(key);
    const message = this.pending.get(key);
    this.pending.delete(key);
    if (!message || message.p.length === 0 || !this.canSend) return;
    this.lastSent.set(key, this.now());
    this.send(message);
  }

  sendEnd(key) {
    const started = this.lastSent.has(key) || this.pending.has(key);
    this.flushPoints(key);
    this.lastSent.delete(key);
    if (started && this.canSend) this.send({ t: "end", s: key });
  }

  // Finished strokes as portable ink only, in batches under the room's message limit; a stroke too big goes by sync.
  sendStrokes(pageID, strokes) {
    if (!this.canSend || strokes.length === 0) return;
    let batch = [];
    let size = 0;
    const flush = () => {
      if (batch.length) this.send({ t: "add", page: pageID, k: inkPage(batch) });
      batch = [];
      size = 0;
    };
    for (const stroke of strokes) {
      const bytes = JSON.stringify(stroke).length;
      if (bytes > maxStrokeBytes) {
        console.error("a stroke is too big to send live; it reaches the others by sync", { pageID, strokeID: stroke.id, bytes });
        continue;
      }
      if (size + bytes > maxStrokeBytes) flush();
      batch.push(stroke);
      size += bytes;
    }
    flush();
  }

  sendErase(pageID, ids) {
    if (!this.canSend || ids.length === 0) return;
    this.send({ t: "remove", page: pageID, ids });
  }
}

// What changed between two versions of a page's strokes: strokes new or changed (by id and look, a recolor
// included), and ids gone. Strokes an edit left alone keep their object, so only the touched ones are compared.
const sameLook = (a, b) => a.ink === b.ink && String(a.color) === String(b.color) && fingerprint(a) === fingerprint(b);
export function strokeChanges(before, after) {
  const was = new Map(before.map((s) => [s.id, s]));
  const added = [];
  for (const stroke of after) {
    const old = was.get(stroke.id);
    if (old === stroke) continue;
    if (!old || !sameLook(old, stroke)) added.push(stroke);
  }
  const present = new Set(after.map((s) => s.id));
  const erased = before.filter((s) => !present.has(s.id)).map((s) => s.id);
  return { added, erased };
}

/**
 * The open notebook and its room (LiveWriting.swift): every change to a page here goes out as strokes added and
 * erased (pen, eraser, undo and gestures alike); strokes from the others go onto the page once nothing is being
 * written here, so a stroke in progress is never disturbed. Ink from the room is never sent back.
 */
export class LiveWriting {
  constructor({ room, session, onSaved = () => {}, timers = defaultTimers, saveDelay = savedDelay }) {
    this.room = room;
    this.session = session;
    this.onSaved = onSaved;
    this.timers = timers;
    this.saveDelay = saveDelay;
    this.isBusy = () => false;
    this.queued = [];
    this.retry = null;
    this.savedTimer = null;
    this.strokeKey = null;
    this.unsubscribe = null;
    room.handlers = {
      onStrokes: (pageID, strokes) => this.receive(pageID, strokes, []),
      onErase: (pageID, ids) => this.receive(pageID, [], ids),
      onSaved: (from) => this.saved(from),
      onRole: (role) => {
        if (role === "view") this.session.readOnly = true;
      },
    };
  }

  // Whether a stroke is being written here right now; the editor says how to tell.
  setBusy(isBusy) {
    this.isBusy = isBusy ?? (() => false);
  }

  start() {
    if (this.unsubscribe) return;
    this.unsubscribe = this.session.onLocalChange((pageID, before, after) => this.publish(pageID, before, after));
    this.room.connect();
  }

  stop() {
    this.unsubscribe?.();
    this.unsubscribe = null;
    this.timers.clearTimeout(this.retry);
    this.timers.clearTimeout(this.savedTimer);
    this.retry = this.savedTimer = null;
    this.queued = [];
    this.room.disconnect();
  }

  publish(pageID, before, after) {
    // Nobody else in the room: sending would only spend the day's shared live budget.
    if (!this.room.canSend) return;
    const { added, erased } = strokeChanges(before, after);
    if (added.length) this.room.sendStrokes(pageID, added);
    if (erased.length) this.room.sendErase(pageID, erased);
    if (added.length || erased.length) console.info("sent ink live", { pageID, added: added.length, erased: erased.length });
  }

  points(pageID, points, style) {
    if (!this.room.canSend) return;
    this.strokeKey ??= crypto.randomUUID().toUpperCase();
    this.room.sendPoints(this.strokeKey, pageID, points, style);
  }

  endStroke() {
    if (this.strokeKey) this.room.sendEnd(this.strokeKey);
    this.strokeKey = null;
  }

  pageShown(pageID) {
    if (pageID) this.room.sendPage(pageID);
  }

  receive(pageID, strokes, erased) {
    this.queued.push({ pageID, strokes, erased });
    this.applyQueued();
  }

  // Waits out a stroke being written here, checking again shortly (and at once when it lifts).
  applyQueued() {
    if (this.queued.length === 0) return;
    if (this.isBusy()) {
      if (!this.retry) {
        this.retry = this.timers.setTimeout(() => {
          this.retry = null;
          this.applyQueued();
        }, busyRetry);
      }
      return;
    }
    const batch = this.queued;
    this.queued = [];
    for (const change of batch) {
      this.session.applyRemote(change.pageID, { added: change.strokes, erased: change.erased });
    }
  }

  // A device saved this notebook (often several files at once): one refresh for the burst.
  saved(from) {
    this.timers.clearTimeout(this.savedTimer);
    this.savedTimer = this.timers.setTimeout(() => {
      this.savedTimer = null;
      console.info("the notebook was saved on the server; refreshing now", { from });
      try {
        Promise.resolve(this.onSaved()).catch((err) => console.error("the refresh after a save failed", { from, err }));
      } catch (err) {
        console.error("the refresh after a save failed", { from, err });
      }
    }, this.saveDelay);
  }
}
