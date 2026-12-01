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

// 2026-11-30 15:33, E514D8AA: eight undos in a row were each listed as undoing the ink the undo before put back.
test("undos in a row aren't undoing what the app did", () => {
  seq = 0;
  const events = [
    at(1, "history.step", { name: "Write" }),
    at(2, "history.undo", { name: "Write" }),
    at(2.01, "ink.applied", {}),
    at(2.5, "history.undo", { name: "Scratch out" }),
    at(2.51, "ink.applied", {}),
    at(3, "history.redo", { name: "Scratch out" }),
    at(3.01, "ink.applied", {}),
    at(3.4, "history.undo", { name: "Scratch out" }),
  ];
  assert.deepEqual(problems(events), []);
});

// 2026-11-30 20:17: "how old is the sun?" written, then circled at once, read as 19 tries at the circle.
test("the words then circled, and dots, aren't tries at the circle", () => {
  seq = 0;
  const events = [
    at(1, "gesture.stroke", { strokes: [{ bounds: [100, 100, 30, 28] }] }),
    at(1, "gesture.enclosure", { rejection: "too small (25 < 30)" }),
    at(2, "gesture.stroke", { strokes: [{ bounds: [140, 100, 40, 30] }] }),
    at(2, "gesture.enclosure", { rejection: "loop open (gap 78 > 39)" }),
    at(3, "gesture.stroke", { strokes: [{ bounds: [190, 110, 6, 6] }] }),
    at(3, "gesture.enclosure", { rejection: "too few points (3)" }),
    at(5, "gesture.stroke", { strokes: [{ bounds: [80, 80, 400, 70] }] }),
    at(5, "gesture.enclosure", { rejection: "" }),
  ];
  assert.deepEqual(problems(events), []);
  events.splice(6, 0, at(4, "gesture.stroke", { strokes: [{ bounds: [85, 82, 380, 66] }] }), at(4, "gesture.enclosure", { rejection: "loop open (gap 105 > 38)" }));
  assert.deepEqual(problems(events).map((p) => p.detail), ["took 2 tries; missed: loop open (gap 105 > 38)"]);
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
