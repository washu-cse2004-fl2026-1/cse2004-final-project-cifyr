#!/usr/bin/env node
// Reads every session's log.jsonl under a run folder and summarizes, per goal: how many reached it, how many thought
// they had when they hadn't, actions and undos spent, what people tried first, and which attempts did nothing.
//   node analyze.mjs <run-folder>
import fs from "node:fs";
import path from "node:path";

const root = process.argv[2];
const sessions = fs.readdirSync(root).filter((d) => fs.existsSync(path.join(root, d, "log.jsonl")));
const perGoal = {};
const touch = (g) => (perGoal[g] ??= { tries: 0, reached: 0, falseDone: 0, gaveUp: 0, actions: [], undos: 0, first: {}, nothing: {}, kinds: {} });
const verb = (a) => (a[0] === "draw" ? `draw ${a[1]}` : a[0]);
const target = (a) => {
  const [x, y] = a[0] === "draw" || a[0] === "write" ? [Number(a[a[0] === "write" ? 2 : 2]), Number(a[a[0] === "write" ? 3 : 3])] : [Number(a[1]), Number(a[2])];
  if (a[0] === "write") return `write "${a[1]}"`;
  if (Number.isNaN(x)) return verb(a);
  if (Math.hypot(x - 40, y - 540) < 30) return `${verb(a)} pencil button`;
  if (Math.hypot(x - 40, y - 605) < 30) return `${verb(a)} undo button`;
  if (x > 980 && y < 50) return `${verb(a)} folded corner`;
  if (x < 150 && y < 45) return `${verb(a)} title`;
  if (x > 80 && x < 200 && y > 280 && y < 790) return `${verb(a)} pen menu`;
  return verb(a);
};

for (const id of sessions) {
  const lines = fs.readFileSync(path.join(root, id, "log.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l));
  let firstSeen = new Set();
  for (const e of lines) {
    if (e.kind === "action") {
      const g = touch(e.goal);
      if (!firstSeen.has(e.goal)) { firstSeen.add(e.goal); const t = target(e.action); g.first[t] = (g.first[t] ?? 0) + 1; }
      const k = target(e.action); g.kinds[k] = (g.kinds[k] ?? 0) + 1;
      if (/^Nothing happened|did nothing|touched nothing|bounced/.test(e.outcome)) { g.nothing[k] = (g.nothing[k] ?? 0) + 1; }
    }
    if (e.kind === "done" || e.kind === "give-up") {
      const g = touch(e.goal);
      g.tries++; g.actions.push(e.actions); g.undos += e.undos;
      if (e.reached) g.reached++;
      if (e.kind === "done" && !e.reached) g.falseDone++;
      if (e.kind === "give-up") g.gaveUp++;
    }
  }
}

const top = (o, n = 4) => Object.entries(o).sort((a, b) => b[1] - a[1]).slice(0, n).map(([k, v]) => `${k} ×${v}`).join(", ") || "-";
const median = (a) => { const s = [...a].sort((x, y) => x - y); return s.length ? s[Math.floor(s.length / 2)] : 0; };
console.log(`${sessions.length} sessions\n`);
console.log("goal          reached  falseDone  gaveUp  medActions  undos | first tries | did nothing");
for (const [g, v] of Object.entries(perGoal).sort((a, b) => a[1].reached / Math.max(1, a[1].tries) - b[1].reached / Math.max(1, b[1].tries))) {
  console.log(`${g.padEnd(13)} ${`${v.reached}/${v.tries}`.padEnd(8)} ${String(v.falseDone).padEnd(10)} ${String(v.gaveUp).padEnd(7)} ${String(median(v.actions)).padEnd(11)} ${String(v.undos).padEnd(5)} | ${top(v.first)} | ${top(v.nothing, 3)}`);
}
