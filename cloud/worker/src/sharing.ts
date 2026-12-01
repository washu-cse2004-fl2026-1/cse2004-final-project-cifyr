import { DurableObject } from "cloudflare:workers";
import { meter, type MeterEnv } from "./meter";

// Shared notebooks. A notebook stays in its owner's library; its room (one Durable Object per owner and notebook)
// keeps who it's shared with and relays live writing between whoever has it open. Each invited address has an inbox
// listing what's been shared with it, so a share reaches someone who signs in for the first time later.
//
// Staying free: the room stores nothing per stroke (the ink is saved by each device's sync, as any page is), it only
// passes messages on. Outgoing WebSocket messages are free and incoming ones are billed 20 to 1; sockets are accepted
// with the hibernation API, so an open notebook nobody writes in costs nothing. Incoming messages are counted against
// the meter's daily live budget in batches, and past it the room pauses live writing for the day.

export type Role = "edit" | "view";

export interface RoomInfo {
  owner: string;
  ownerEmail?: string;
  notebookID: string;
  name: string;
}

export interface Member {
  email: string;
  role: Role;
  addedAt: string;
}

export interface SharedNotebook extends RoomInfo {
  role: Role;
  sharedAt: string;
}

export interface Peer {
  id: string;
  name: string;
  color: string;
  role: Role | "owner";
  email?: string;
  page?: string;
}

// The ink people's live writing shows in, picked by their account so it stays the same every session.
const peerColors = ["#2F6FDE", "#D2462F", "#1E9E6A", "#9A4FD0", "#D98A12", "#0F9AB0", "#C23B86", "#5A7A1A"];

export function colorFor(user: string): string {
  let hash = 0;
  for (const char of user) hash = (hash * 31 + char.charCodeAt(0)) >>> 0;
  return peerColors[hash % peerColors.length];
}

export function displayName(email: string | undefined, fallback: string): string {
  const local = email?.split("@")[0];
  return local && local.length > 0 ? local : fallback;
}

export class ShareError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
  }
}

// Kinds a client may send; anything else is dropped. Viewers may only say where they are.
const inkKinds = new Set(["pts", "end", "add", "remove", "saved"]);
const viewerKinds = new Set(["page", "ping"]);
// A stroke's portable ink runs to tens of KB; a batch of answer strokes stays under this.
export const maxMessageBytes = 512 * 1024;
// Per socket, in two allowances. Points of a stroke in progress stream about 20 a second from a hand writing; a burst
// past theirs drops points, which the finished stroke makes up for. Finished strokes, erasures and the rest have their
// own, so a fast writer's points never cost a whole stroke (found in review, 2026-11-23).
const burst = 80;
const refillPerSecond = 40;
const inkBurst = 60;
const inkRefillPerSecond = 30;
// A socket that keeps sending past the rate isn't a hand; it's closed.
const droppedBeforeClose = 200;
// A page or stroke key is a UUID; anything much longer is junk to relay to everyone.
const maxIDLength = 64;
// Each inbox and each notebook's member list stays small enough to list on every sync.
export const maxInbox = 200;
export const maxMembers = 50;
// The fields each kind of message may carry on to the others; anything else a client adds is dropped.
const relayedFields: Record<string, string[]> = {
  page: ["page"], pts: ["page", "s", "p", "c", "w"], end: ["s"], add: ["page", "d", "k"], remove: ["page", "ids"], saved: [],
};
// Messages counted against the daily budget at a time: one meter request per this many.
const reportEvery = 100;

interface Attachment extends Peer {
  user: string;
  device?: string;
}

export class NotebookRoom extends DurableObject<MeterEnv> {
  private buckets = new Map<WebSocket, { tokens: number; ink: number; at: number; dropped: number }>();
  private unreported = 0;
  private paused: string | null = null;
  // The pause is kept in storage with its day, so a room woken from hibernation still knows it.
  private pauseLoaded = false;

  private async info(): Promise<RoomInfo | undefined> {
    return this.ctx.storage.get<RoomInfo>("info");
  }

  private async memberMap(): Promise<Record<string, Member>> {
    return (await this.ctx.storage.get<Record<string, Member>>("members")) ?? {};
  }

  async share(info: RoomInfo, email: string, role: Role): Promise<Member[]> {
    const members = await this.memberMap();
    if (!members[email] && Object.keys(members).length >= maxMembers) throw new ShareError(`A notebook is shared with at most ${maxMembers} people`, 429);
    members[email] = { email, role, addedAt: members[email]?.addedAt ?? new Date().toISOString() };
    await this.ctx.storage.put({ info, members });
    // Someone open in the notebook whose role changed: it applies now.
    for (const socket of this.ctx.getWebSockets()) {
      const peer = socket.deserializeAttachment() as Attachment | null;
      if (peer?.email === email && peer.role !== role) {
        socket.serializeAttachment({ ...peer, role });
        socket.send(JSON.stringify({ t: "role", role }));
      }
    }
    console.log("Shared a notebook", { owner: info.owner, notebook: info.notebookID, role, members: Object.keys(members).length });
    return Object.values(members);
  }

  // A device saved the notebook's files: the others open in it sync now. Nothing is sent to an empty room.
  // The saving device (its id in `by`) isn't told: its own notice would start a sync round that saves again.
  async saved(by?: string): Promise<void> {
    const sockets = this.ctx.getWebSockets();
    if (sockets.length === 0) return;
    const text = JSON.stringify(by ? { t: "saved", from: "server", by } : { t: "saved", from: "server" });
    let told = 0;
    for (const socket of sockets) {
      if (by && (socket.deserializeAttachment() as Attachment | null)?.device === by) continue;
      try {
        socket.send(text);
        told++;
      } catch (err) {
        console.error("Couldn't pass a live message on", { err: String(err) });
      }
    }
    console.log("Told the room a notebook was saved", { peers: sockets.length, told });
  }

  async unshare(email: string): Promise<{ members: Member[]; info?: RoomInfo }> {
    const members = await this.memberMap();
    delete members[email];
    await this.ctx.storage.put("members", members);
    for (const socket of this.ctx.getWebSockets()) {
      const peer = socket.deserializeAttachment() as Attachment | null;
      if (peer?.email === email && peer.role !== "owner") socket.close(4003, "No longer shared with you");
    }
    console.log("Stopped sharing a notebook", { members: Object.keys(members).length });
    return { members: Object.values(members), info: await this.info() };
  }

  async listing(): Promise<{ info?: RoomInfo; members: Member[] }> {
    return { info: await this.info(), members: Object.values(await this.memberMap()) };
  }

  async roleOf(email: string | undefined): Promise<Role | null> {
    if (!email) return null;
    return (await this.memberMap())[email]?.role ?? null;
  }

  // The live socket. The worker has checked the session and the role and says who's connecting in headers.
  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
    const user = request.headers.get("x-etch-user") ?? "";
    const role = (request.headers.get("x-etch-role") ?? "view") as Peer["role"];
    const email = request.headers.get("x-etch-email") ?? undefined;
    const device = request.headers.get("x-etch-device")?.slice(0, 64) || undefined;
    const peer: Attachment = {
      id: crypto.randomUUID(),
      user,
      device,
      email,
      role,
      name: displayName(email, role === "owner" ? "Owner" : "Guest"),
      color: colorFor(user),
    };
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    this.ctx.acceptWebSocket(server);
    server.serializeAttachment(peer);
    const others = this.peers().filter((other) => other.id !== peer.id);
    server.send(JSON.stringify({ t: "welcome", you: this.public(peer), peers: others }));
    if (this.paused) server.send(JSON.stringify({ t: "paused", reason: this.paused }));
    this.broadcast({ t: "join", peer: this.public(peer) }, server);
    console.log("Joined a live notebook", { user, role, peers: others.length + 1 });
    // A browser offered "etch" with its token (webSocketBearer) and drops a socket whose answer names no protocol.
    const offered = (request.headers.get("sec-websocket-protocol") ?? "").split(",").map((p) => p.trim());
    const headers: HeadersInit = offered.includes("etch") ? { "sec-websocket-protocol": "etch" } : {};
    return new Response(null, { status: 101, webSocket: client, headers });
  }

  private public(peer: Attachment): Peer {
    return { id: peer.id, name: peer.name, color: peer.color, role: peer.role, email: peer.email, page: peer.page };
  }

  private peers(): Peer[] {
    return this.ctx.getWebSockets()
      .map((socket) => socket.deserializeAttachment() as Attachment | null)
      .filter((peer): peer is Attachment => peer !== null)
      .map((peer) => this.public(peer));
  }

  private broadcast(message: unknown, except?: WebSocket): void {
    const text = JSON.stringify(message);
    for (const socket of this.ctx.getWebSockets()) {
      if (socket === except) continue;
      try {
        socket.send(text);
      } catch (err) {
        console.error("Couldn't pass a live message on", { err: String(err) });
      }
    }
  }

  private admitted(socket: WebSocket, kind: string): boolean {
    const now = Date.now();
    const bucket = this.buckets.get(socket) ?? { tokens: burst, ink: inkBurst, at: now, dropped: 0 };
    const elapsed = (now - bucket.at) / 1000;
    bucket.tokens = Math.min(burst, bucket.tokens + elapsed * refillPerSecond);
    bucket.ink = Math.min(inkBurst, bucket.ink + elapsed * inkRefillPerSecond);
    bucket.at = now;
    this.buckets.set(socket, bucket);
    const points = kind === "pts";
    if ((points ? bucket.tokens : bucket.ink) < 1) {
      bucket.dropped++;
      if (bucket.dropped === 1) socket.send(JSON.stringify({ t: "error", reason: "Writing faster than live can carry; some ink waits for sync" }));
      if (bucket.dropped >= droppedBeforeClose) {
        console.log("Closed a live socket sending far past the rate", { dropped: bucket.dropped });
        socket.close(4008, "Too many live messages");
      }
      return false;
    }
    if (points) bucket.tokens -= 1;
    else bucket.ink -= 1;
    return true;
  }

  private async loadPause(): Promise<void> {
    if (this.pauseLoaded) return;
    this.pauseLoaded = true;
    const stored = await this.ctx.storage.get<{ day: string; reason: string }>("paused");
    if (stored?.day === new Date().toISOString().slice(0, 10)) this.paused = stored.reason;
  }

  // Only what the kind carries, with ids of a sane length; null for anything else.
  static relayable(kind: string, message: Record<string, unknown>): Record<string, unknown> | null {
    const fields = relayedFields[kind];
    if (!fields) return null;
    const out: Record<string, unknown> = { t: kind };
    for (const field of fields) {
      const value = message[field];
      if (value === undefined) continue;
      if ((field === "page" || field === "s") && (typeof value !== "string" || value.length > maxIDLength)) return null;
      out[field] = value;
    }
    return out;
  }

  async webSocketMessage(socket: WebSocket, data: string | ArrayBuffer): Promise<void> {
    const peer = socket.deserializeAttachment() as Attachment | null;
    if (!peer) return;
    await this.loadPause();
    if (this.paused) return;
    const size = typeof data === "string" ? data.length : data.byteLength;
    if (size > maxMessageBytes) {
      socket.send(JSON.stringify({ t: "error", reason: `A live message of ${size} bytes is over ${maxMessageBytes}; it goes by sync instead` }));
      return;
    }
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(typeof data === "string" ? data : new TextDecoder().decode(data));
    } catch {
      if (!this.admitted(socket, "")) return;
      socket.send(JSON.stringify({ t: "error", reason: "Live messages are JSON" }));
      return;
    }
    const kind = typeof message.t === "string" ? message.t : "";
    if (!this.admitted(socket, kind)) return;
    if (kind === "ping") {
      socket.send(JSON.stringify({ t: "pong" }));
      return;
    }
    const canWrite = peer.role === "owner" || peer.role === "edit";
    if (!viewerKinds.has(kind) && !(inkKinds.has(kind) && canWrite)) return;
    const relayed = NotebookRoom.relayable(kind, message);
    if (!relayed) return;
    if (kind === "page") socket.serializeAttachment({ ...peer, page: relayed.page as string });
    // Only what's passed on counts against the day's budget: dropped junk costs the room nothing.
    this.unreported++;
    this.broadcast({ ...relayed, from: peer.id }, socket);
    if (this.unreported >= reportEvery) await this.report();
  }

  async webSocketClose(socket: WebSocket, code: number): Promise<void> {
    const peer = socket.deserializeAttachment() as Attachment | null;
    this.buckets.delete(socket);
    if (peer) this.broadcast({ t: "leave", id: peer.id }, socket);
    if (this.unreported > 0) await this.report();
    try {
      socket.close(code === 1005 ? 1000 : code, "Closed");
    } catch {
      // Already closed by the other end.
    }
  }

  async webSocketError(socket: WebSocket, error: unknown): Promise<void> {
    console.error("A live socket failed", { error: String(error) });
    await this.webSocketClose(socket, 1011);
  }

  private async report(): Promise<void> {
    const count = this.unreported;
    this.unreported = 0;
    try {
      const answer = await meter(this.env).spendLive(count);
      if (!answer.allowed && !this.paused) {
        this.paused = answer.reason ?? "Live writing is paused for today";
        await this.ctx.storage.put("paused", { day: new Date().toISOString().slice(0, 10), reason: this.paused });
        console.log("Paused live writing to stay free", { usage: answer.usage });
        this.broadcast({ t: "paused", reason: this.paused });
        // Closed, so each device reconnects (and is refused until the day turns) instead of idling on a dead room.
        for (const socket of this.ctx.getWebSockets()) socket.close(4029, this.paused);
      }
    } catch (err) {
      // Uncounted messages are a few dozen at most; live goes on.
      console.error("Couldn't count live messages", { count, err: String(err) });
    }
  }
}

// What's been shared with one email address, newest first.
export class ShareInbox extends DurableObject {
  private async entries(): Promise<Record<string, SharedNotebook>> {
    return (await this.ctx.storage.get<Record<string, SharedNotebook>>("shared")) ?? {};
  }

  // False when the inbox is full: a flood of shares would make every one of the recipient's devices list them all.
  async add(entry: SharedNotebook): Promise<boolean> {
    const entries = await this.entries();
    const key = `${entry.owner}/${entry.notebookID}`;
    if (!entries[key] && Object.keys(entries).length >= maxInbox) return false;
    entries[key] = { ...entry, sharedAt: entries[key]?.sharedAt ?? entry.sharedAt };
    await this.ctx.storage.put("shared", entries);
    return true;
  }

  async remove(owner: string, notebookID: string): Promise<void> {
    const entries = await this.entries();
    delete entries[`${owner}/${notebookID}`];
    await this.ctx.storage.put("shared", entries);
  }

  async list(): Promise<SharedNotebook[]> {
    return Object.values(await this.entries()).sort((a, b) => b.sharedAt.localeCompare(a.sharedAt));
  }
}

export interface SharingEnv extends MeterEnv {
  ROOMS: DurableObjectNamespace<NotebookRoom>;
  INBOXES: DurableObjectNamespace<ShareInbox>;
}

export const room = (env: SharingEnv, owner: string, notebookID: string) => env.ROOMS.get(env.ROOMS.idFromName(`${owner}/${notebookID}`));
export const inbox = (env: SharingEnv, email: string) => env.INBOXES.get(env.INBOXES.idFromName(email));

const uuid = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const ownerPattern = /^(apple|google)\.[A-Za-z0-9._-]{1,128}$/;
const emailPattern = /^[^\s@]{1,64}@[^\s@]{1,255}\.[^\s@]{2,}$/;

export function checkNotebookID(id: string): string {
  if (!uuid.test(id)) throw new ShareError(`Not a notebook ID: ${JSON.stringify(id.slice(0, 80))}`, 400);
  return id.toUpperCase();
}

export function checkOwner(owner: string): string {
  if (!ownerPattern.test(owner)) throw new ShareError(`Not an account: ${JSON.stringify(owner.slice(0, 80))}`, 400);
  return owner;
}

export function checkEmail(email: unknown): string {
  if (typeof email !== "string" || !emailPattern.test(email.trim())) throw new ShareError(`Not an email address: ${JSON.stringify(String(email).slice(0, 80))}`, 400);
  return email.trim().toLowerCase();
}

export function checkRole(role: unknown): Role {
  if (role !== "edit" && role !== "view") throw new ShareError(`A share is "edit" or "view", not ${JSON.stringify(role)}`, 400);
  return role;
}

// A shared notebook's files: its own folder for reading and writing, and its tombstone (read only) so a delete reaches
// the people it was shared with.
export function sharedPath(notebookID: string, path: string, writing: boolean): string {
  if (path.startsWith(`notebooks/${notebookID}/`)) return path;
  if (!writing && path === `tombstones/notebook-${notebookID}.json`) return path;
  throw new ShareError(`${path} isn't part of shared notebook ${notebookID}`, 403);
}
