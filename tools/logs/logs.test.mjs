// node --test tools/logs/logs.test.mjs
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import zlib from "node:zlib";
import { notes, problems, readEvents, sessions, timeline } from "./logs.mjs";

let seq = 0;
const at = (up, kind, fields = {}) => ({ kind, t: new Date(Date.UTC(2026, 10, 24, 12, 0, up)).toISOString(), up, seq: ++seq, session: "s1", ...fields });

// Written the way the app does: raw deflate, one JSON object per line, under <user>/<device>/<day>/.
function folderWith(events) {
  const out = fs.mkdtempSync(path.join(os.tmpdir(), "etch-logs-"));
  const file = path.join(out, "raw", "user-1", "ipad-1", "2026-11-24", "s1-0001.jsonl.z");
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, zlib.deflateRawSync(events.map((e) => JSON.stringify(e)).join("\n") + "\n"));
  return out;
}

test("reads chunks back in order with the device they came from", () => {
  seq = 0;
  const out = folderWith([at(100, "app.launch", { model: "iPad14,5" }), at(101, "ink.stroke", { added: [{ id: "a", points: [[1, 2]] }] })]);
  const events = readEvents(out);
  assert.deepEqual(events.map((e) => e.kind), ["app.launch", "ink.stroke"]);
  assert.equal(events[0].device, "ipad-1");
  const [s] = sessions(events);
  assert.equal(s.strokes, 1);
  assert.equal(s.model, "iPad14,5");
  assert.match(timeline(events, "s1")[1], /^ +1\.00s  ink\.stroke +added=\[1\]/);
});

test("finds a second circle, an undo right after the app acted, and an eraser that missed", () => {
  seq = 0;
  const events = readEvents(folderWith([
    at(5, "gesture.stroke", { strokes: [{ bounds: [500, 500, 10, 12] }] }),
    at(5, "gesture.enclosure", { rejection: "loop open (gap 9 > 6)" }),
    at(10, "gesture.stroke", { strokes: [{ bounds: [100, 100, 80, 60] }] }),
    at(10, "gesture.enclosure", { rejection: "loop open (gap 30 > 20)" }),
    at(14, "gesture.stroke", { strokes: [{ bounds: [95, 98, 85, 64] }] }),
    at(14, "gesture.enclosure", { rejection: "" }),
    at(20, "gesture.confirm", { _kind: "selection" }),
    at(22, "history.undo", { name: "Move" }),
    at(30, "tool.change", { tool: "eraser" }),
    at(31, "touch.pen.up", { at: [5, 5], travel: 40 }),
    at(40, "touch.pen.up", { at: [9, 9], travel: 40 }),
    at(40.5, "ink.stroke", { removed: ["x"], added: [] }),
  ]));
  const found = problems(events).map((p) => p.what);
  assert.deepEqual(found, ["circled again", "undid what the app did", "erased nothing"]);
});

test("looks only 1.5 s past an eraser lift for what it erased", () => {
  seq = 0;
  const events = [
    at(1, "tool.change", { tool: "eraser" }),
    at(10, "touch.pen.up", { at: [1, 1] }),
    at(11.5, "ink.stroke", { removed: ["a"], added: [] }),
    at(20, "touch.pen.up", { at: [2, 2] }),
    at(21, "touch.pen.down"),
    at(21.6, "ink.stroke", { removed: ["b"], added: [] }),
    at(30, "touch.pen.up", { at: [3, 3] }),
    at(30.2, "ink.stroke", { removed: [], added: [] }),
  ];
  assert.deepEqual(problems(events).map((p) => `${p.what} ${p.up}`), ["erased nothing 20", "erased nothing 30"]);
});

test("reads a long session in linear time", () => {
  const events = [{ kind: "tool.change", tool: "eraser", up: 0, session: "big" }];
  for (let i = 1; i <= 60_000; i++) events.push({ kind: i % 2 ? "touch.pen.up" : "ink.stroke", removed: ["x"], up: i * 0.1, session: "big" });
  const started = performance.now();
  assert.equal(problems(events).length, 0);
  assert.ok(performance.now() - started < 1000, `took ${Math.round(performance.now() - started)} ms`);
});

test("lists underline notes with what the recognizer read", () => {
  seq = 0;
  const events = readEvents(folderWith([at(5, "note.underline", { id: "n1", text: "math broke", png: "" })]));
  assert.deepEqual(notes(events).map((n) => n.text), ["math broke"]);
});
