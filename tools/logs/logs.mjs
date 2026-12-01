#!/usr/bin/env node
// Pulls the beta's event logs from the sync worker and reads them back: a session's timeline, the problems worth fixing
// (circles that didn't take, undos right after the app did something, erasing that erased nothing, errors), and the
// notes testers left by underlining their writing.
//   node logs.mjs pull [--prefix <user>/] [--out <dir>]
//   node logs.mjs sessions [--out <dir>]
//   node logs.mjs replay <session> [--out <dir>] [--all]
//   node logs.mjs problems [--out <dir>]
//   node logs.mjs notes [--out <dir>]
// The admin token is read from ~/.config/etch/admin-token and only ever sent as a header.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { fileURLToPath } from "node:url";

const baseURL = process.env.ETCH_SYNC_URL ?? "https://etch-sync.bearhug-api.workers.dev";
const tokenFile = path.join(os.homedir(), ".config/etch/admin-token");

function option(args, name, fallback) {
  const at = args.indexOf(name);
  return at >= 0 ? args[at + 1] : fallback;
}

function adminToken() {
  try {
    return fs.readFileSync(tokenFile, "utf8").trim();
  } catch (err) {
    throw new Error(`No admin token at ${tokenFile}`, { cause: err });
  }
}

async function admin(route) {
  const response = await fetch(`${baseURL}${route}`, { headers: { "x-etch-admin": adminToken() } });
  if (!response.ok) throw new Error(`GET ${route} failed: ${response.status} ${(await response.text()).slice(0, 300)}`);
  return response;
}

export async function pull(out, prefix = "") {
  let cursor, fetched = 0, skipped = 0;
  do {
    const query = new URLSearchParams({ prefix, ...(cursor ? { cursor } : {}) });
    const page = await (await admin(`/v1/admin/logs?${query}`)).json();
    for (const object of page.objects) {
      const raw = path.join(out, "raw", object.key);
      if (fs.existsSync(raw) && fs.statSync(raw).size === object.size) { skipped++; continue; }
      const body = Buffer.from(await (await admin(`/v1/admin/logs/${object.key}`)).arrayBuffer());
      fs.mkdirSync(path.dirname(raw), { recursive: true });
      fs.writeFileSync(raw, body);
      fetched++;
      console.error("Pulled", { key: object.key, bytes: object.size });
    }
    cursor = page.cursor;
  } while (cursor);
  console.error("Pull finished", { fetched, skipped, out });
}

// The app writes raw deflate (NSData's .zlib); a chunk that won't inflate is reported and skipped, not fatal.
export function inflate(buffer, file = "") {
  try {
    return zlib.inflateRawSync(buffer).toString("utf8");
  } catch (err) {
    console.error("Could not inflate a chunk", { file, err: err.message });
    return "";
  }
}

export function readEvents(out) {
  const root = path.join(out, "raw");
  if (!fs.existsSync(root)) return [];
  const events = [];
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) { walk(full); continue; }
      if (!entry.name.endsWith(".jsonl.z")) continue;
      const [user, device] = path.relative(root, full).split(path.sep);
      for (const line of inflate(fs.readFileSync(full), full).split("\n")) {
        if (!line) continue;
        try {
          events.push({ user, device, ...JSON.parse(line) });
        } catch (err) {
          console.error("Skipped a line that isn't JSON", { file: full, line: line.slice(0, 120), err: err.message });
        }
      }
    }
  };
  walk(root);
  return events.sort((a, b) => (a.session === b.session ? a.seq - b.seq : Date.parse(a.t) - Date.parse(b.t)));
}

export function sessions(events) {
  const by = new Map();
  for (const e of events) {
    const s = by.get(e.session) ?? { session: e.session, user: e.user, device: e.device, first: e.t, last: e.t, events: 0, strokes: 0, model: "" };
    s.events++;
    s.last = e.t;
    if (e.kind === "ink.stroke") s.strokes += e.added?.length ?? 0;
    if (e.kind === "app.launch") s.model = `${e.model ?? ""} ${e.os ?? ""}`.trim();
    by.set(e.session, s);
  }
  return [...by.values()].sort((a, b) => Date.parse(a.first) - Date.parse(b.first));
}

// The heavy fields (point lists, pictures) are left out of a line; --all keeps them.
function brief(e, all) {
  const skip = new Set(["kind", "t", "up", "seq", "session", "notebook", "page", "user", "device"]);
  const parts = [];
  for (const [key, value] of Object.entries(e)) {
    if (skip.has(key)) continue;
    if (!all && (key === "png" || key === "points")) continue;
    if (!all && Array.isArray(value) && value.length && typeof value[0] === "object") { parts.push(`${key}=[${value.length}]`); continue; }
    if (!all && typeof value === "object" && value && !Array.isArray(value) && value.points) { parts.push(`${key}={stroke}`); continue; }
    parts.push(`${key}=${typeof value === "string" ? value.replace(/\n/g, "\\n") : JSON.stringify(value)}`);
  }
  return parts.join(" ");
}

export function timeline(events, session, all = false) {
  const own = events.filter((e) => e.session === session || e.session?.startsWith(session));
  const start = own[0]?.up ?? 0;
  return own.map((e) => `${(e.up - start).toFixed(2).padStart(9)}s  ${e.kind.padEnd(22)} ${brief(e, all)}`);
}

// Area shared by two [x, y, w, h] boxes, over the smaller one's area.
function overlap(a, b) {
  const w = Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0]);
  const h = Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]);
  if (w <= 0 || h <= 0) return 0;
  return (w * h) / Math.max(1, Math.min(a[2] * a[3], b[2] * b[3]));
}

// A try at a circle spans at least a third of the circle that later took, across and down.
function comparable(miss, success) {
  return miss[2] >= success[2] / 3 && miss[3] >= success[3] / 3;
}

// Each finding names its session and the uptime it happened at, so `replay` can show what led up to it.
export function problems(events) {
  const found = [];
  const add = (e, what, detail) => found.push({ session: e.session, device: e.device, up: e.up, t: e.t, what, detail });
  const bySession = new Map();
  for (const e of events) {
    const own = bySession.get(e.session);
    if (own) own.push(e);
    else bySession.set(e.session, [e]);
  }
  for (const own of bySession.values()) {
    let tool = "pen";
    let lastAppAction = null;
    let lastHistoryAt = -Infinity;
    let misses = [];
    let lastStrokeBounds = null;
    for (let i = 0; i < own.length; i++) {
      const e = own[i];
      if (e.kind === "tool.change") tool = e.tool;
      if (e.kind === "error" || e.kind === "sync.error") add(e, e.kind, e.message ?? e.error ?? brief(e, false));
      // A circle turned down, then one that took over the same spot within 10 s: the first should have taken. Every
      // stroke is checked for a loop (an open e or a is "loop open" too), so only a later success over it counts, and
      // only a miss near the success's size: the letters and dots of the words then circled aren't tries at it.
      if (e.kind === "gesture.stroke") lastStrokeBounds = e.strokes?.[0]?.bounds ?? null;
      if (e.kind === "gesture.enclosure" && lastStrokeBounds) {
        if (e.rejection) {
          if (!e.rejection.startsWith("too few points")) misses.push({ up: e.up, bounds: lastStrokeBounds, rejection: e.rejection });
        } else {
          const missed = misses.filter((m) => e.up - m.up <= 10 && overlap(m.bounds, lastStrokeBounds) >= 0.4 && comparable(m.bounds, lastStrokeBounds));
          if (missed.length) add(e, "circled again", `took ${missed.length + 1} tries; missed: ${missed.map((m) => m.rejection).join("; ")}`);
          misses = [];
        }
        misses = misses.filter((m) => e.up - m.up <= 10);
      }
      // An undo or redo puts its ink back as ink.applied too; the next undo in a row isn't undoing the app.
      if (e.kind === "history.undo" || e.kind === "history.redo") lastHistoryAt = e.up;
      if (e.kind === "gesture.confirm" || (e.kind === "ink.applied" && e.up - lastHistoryAt > 0.2)) lastAppAction = e;
      if (e.kind === "history.undo" && lastAppAction && e.up - lastAppAction.up <= 5) {
        add(e, "undid what the app did", `${e.name || "?"} undone ${(e.up - lastAppAction.up).toFixed(1)}s after ${lastAppAction.kind}${lastAppAction._kind ? ` (${lastAppAction._kind})` : ""}`);
        lastAppAction = null;
      }
      if (e.kind === "history.undo" && e.empty) add(e, "undo with nothing to undo", "");
      // An eraser stroke with no ink removed within 1.5 s: the eraser missed.
      if (e.kind === "touch.pen.up" && tool === "eraser") {
        let erased = false;
        // A session's events run in uptime order, so the look ends at the first one past 1.5 s.
        for (let j = i + 1; j < own.length && own[j].up - e.up <= 1.5 && !erased; j++) {
          erased = own[j].kind === "ink.stroke" && own[j].removed?.length > 0;
        }
        if (!erased) add(e, "erased nothing", `eraser at ${JSON.stringify(e.at)}, travel ${Math.round(e.travel ?? 0)}`);
      }
      if (e.kind === "touch.pen.abandoned") add(e, "stroke dropped", e.reason ?? "");
    }
  }
  return found;
}

export function notes(events) {
  return events.filter((e) => e.kind === "note.underline");
}

async function main(argv) {
  const [command, ...args] = argv;
  const out = option(args, "--out", path.join(os.homedir(), "EtchLogs"));
  switch (command) {
    case "pull":
      await pull(out, option(args, "--prefix", ""));
      break;
    case "sessions":
      for (const s of sessions(readEvents(out))) console.log(`${s.session}  ${s.device}  ${s.first} .. ${s.last}  ${s.events} events, ${s.strokes} strokes  ${s.model}`);
      break;
    case "replay": {
      const session = args.find((a) => !a.startsWith("--") && a !== option(args, "--out"));
      if (!session) throw new Error("replay needs a session id (see `sessions`)");
      for (const line of timeline(readEvents(out), session, args.includes("--all"))) console.log(line);
      break;
    }
    case "problems": {
      const found = problems(readEvents(out));
      const counts = {};
      for (const p of found) counts[p.what] = (counts[p.what] ?? 0) + 1;
      console.log(Object.entries(counts).sort((a, b) => b[1] - a[1]).map(([w, n]) => `${n.toString().padStart(5)}  ${w}`).join("\n"));
      console.log();
      for (const p of found) console.log(`${p.t}  ${p.session.slice(0, 8)} @${p.up.toFixed(1)}s  ${p.what}  ${p.detail}`);
      break;
    }
    case "notes": {
      const folder = path.join(out, "notes");
      fs.mkdirSync(folder, { recursive: true });
      for (const n of notes(readEvents(out))) {
        if (n.png) fs.writeFileSync(path.join(folder, `${n.id}.png`), Buffer.from(n.png, "base64"));
        console.log(`${n.t}  ${n.device}  session ${n.session.slice(0, 8)} @${n.up.toFixed(1)}s  "${n.text}"  ${n.png ? path.join(folder, `${n.id}.png`) : "(no picture)"}`);
      }
      break;
    }
    default:
      console.error("usage: logs.mjs pull|sessions|replay <session>|problems|notes [--out dir]");
      process.exitCode = 2;
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).catch((err) => {
    console.error("logs.mjs failed", { err });
    process.exitCode = 1;
  });
}
