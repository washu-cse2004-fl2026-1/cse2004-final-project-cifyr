#!/usr/bin/env node
// A text model of Etch on an iPad where the finger is the pen, for simulated first-time users. A user acts with
// physical actions only (tap, draw, write, drag, pinch...) and is told what the screen now shows; nothing explains how
// the app works. Every action, outcome, undo and goal result is logged to <session>/log.jsonl for later analysis.
//
//   node sim.mjs <session-dir> start <goals-file>      begin; prints the screen and the first goal
//   node sim.mjs <session-dir> <action ...>            see `help-actions` for the action list (physical input only)
//
// The rules mirror the app as of 2026-11-23 (circle to select or use a command word, "=" offers Tap to solve, scribble
// erases, hold snaps a shape, the island's pen menu, the dog-ear index). It's a model, not the app: check findings on
// the real thing before acting on them.
import fs from "node:fs";
import path from "node:path";

const W = 1032, H = 1376;
const COLORS = ["black", "blue", "red", "green", "orange", "purple", "gray", "pink", "yellow", "brown"];
const ISLAND = { pencil: [40, 540], undo: [40, 605], redo: [40, 650] };
const DOG_EAR = [990, 0, 1032, 45];
const TITLE = [10, 14, 140, 40];
const BANNER = [218, 1080, 662, 1140];
const MENU = { // the pen menu beside the island: icons only, no words
  pen: [112, 315], highlighter: [112, 362], eraser: [112, 408],
  black: [112, 467], red: [112, 513], blue: [112, 558], more: [112, 605],
  thin: [160, 313], medium: [160, 360], thick: [160, 405], thickest: [160, 452],
  blank: [160, 513], lined: [160, 558], grid: [160, 605], dotted: [160, 650],
  "new page": [160, 712], pages: [160, 757],
};
const MENU_LOOK = {
  pen: "a pencil", highlighter: "a highlighter", eraser: "an eraser",
  black: "a black dot", red: "a red dot", blue: "a blue dot", more: "a circled plus",
  thin: "a hairline", medium: "a thin line", thick: "a thick line", thickest: "a very thick line",
  blank: "an empty page outline", lined: "a page with lines", grid: "a page with a grid", dotted: "a page with dots",
  "new page": "a page with a plus", pages: "four small page outlines",
};
const COMMANDS = {
  pen: ["tool", "pen"], pencil: ["tool", "pen"], eraser: ["tool", "eraser"], erase: ["tool", "eraser"],
  marker: ["tool", "highlighter"], highlighter: ["tool", "highlighter"], highlight: ["tool", "highlighter"],
  blank: ["paper", "blank"], plain: ["paper", "blank"], lined: ["paper", "lined"], lines: ["paper", "lined"], ruled: ["paper", "lined"],
  grid: ["paper", "grid"], graph: ["paper", "grid"], dots: ["paper", "dotted"], dotted: ["paper", "dotted"],
  paste: ["paste"], undo: ["undo"], redo: ["redo"],
  "new page": ["newPage"], "add page": ["newPage"], "next page": ["newPage"],
  delete: ["deletePage"], "delete page": ["deletePage"], "remove page": ["deletePage"],
  clear: ["clear"], "clear page": ["clear"], "clear all": ["clear"], "erase all": ["clear"],
  menu: ["menu"], tools: ["menu"], text: ["typeText"], type: ["typeText"], image: ["image"], photo: ["image"], picture: ["image"],
  pages: ["pages"], dictate: ["dictate"], listen: ["dictate"],
  help: ["help"], commands: ["help"], "?": ["help"],
  rename: ["rename"], title: ["rename"], "new notebook": ["newNotebook"], "new note": ["newNotebook"],
  steps: ["steps"], explain: ["steps"], "show steps": ["steps"], "show work": ["steps"],
  thick: ["width", "thick"], thicker: ["width", "thick"], thin: ["width", "thin"], thinner: ["width", "thin"], bold: ["width", "thick"],
};
for (const c of COLORS) COMMANDS[c] = ["color", c];
const LABEL = {
  tool: (v) => `Tap for ${v}`, paper: (v) => `Tap for ${v} paper`, color: (v) => `Tap for ${v}`, width: (v) => `Tap for ${v} ink`,
  paste: () => "Tap to paste", undo: () => "Tap to undo", redo: () => "Tap to redo", newPage: () => "Tap for a new page",
  deletePage: () => "Tap to delete this page", clear: () => "Tap to clear this page", menu: () => "Tap for menu",
  typeText: () => "Tap to type", image: () => "Tap to place an image", pages: () => "Tap for the page editor", dictate: () => "Tap to dictate",
  help: () => "Tap for help", rename: (v) => (v ? `Tap to rename to ${v}` : "Tap to rename"), newNotebook: () => "Tap for a new notebook",
  steps: () => "Tap to explain", define: (v) => `Tap to define ${v}`, convert: (v) => `${v} · tap to write`,
};

// MARK: state

function fresh() {
  return {
    notebooks: [{ id: "n1", name: "Quick Notes", quick: true, pages: [{ paper: "dotted", items: [] }] },
      { id: "n2", name: "Start here", section: "Loose sheets", pages: [{ paper: "lined", items: [] }] }],
    nb: 0, page: 0, zoom: 1, tool: "pen", color: "black", width: "medium", banner: true,
    overlay: null, proposal: null, selection: null, field: null, statusLine: null, tour: null,
    history: [], future: [], nextID: 1, clipboard: null, lastTap: null, recentDots: [],
    goals: [], goal: 0, goalActions: 0, goalUndos: 0, actions: 0,
  };
}
const nb = (s) => s.notebooks[s.nb];
const pg = (s) => nb(s).pages[s.page];
const items = (s) => pg(s).items;
const snapshot = (s) => JSON.stringify({ notebooks: s.notebooks, nb: s.nb, page: s.page, tool: s.tool, color: s.color, width: s.width });
function record(s) { s.history.push(snapshot(s)); if (s.history.length > 60) s.history.shift(); s.future = []; }
function restore(s, snap) { Object.assign(s, JSON.parse(snap)); s.page = Math.min(s.page, nb(s).pages.length - 1); }
function undo(s) {
  if (!s.history.length) return "Nothing happened.";
  s.future.push(snapshot(s)); restore(s, s.history.pop()); s.goalUndos++; s.proposal = null; s.selection = null;
  return "The last change was taken back.";
}
function redo(s) {
  if (!s.future.length) return "Nothing happened.";
  s.history.push(snapshot(s)); restore(s, s.future.pop()); return "The change came back.";
}
const newID = (s) => `i${s.nextID++}`;
const inRect = (x, y, r) => x >= r[0] && x <= r[2] && y >= r[1] && y <= r[3];
const near = (x, y, p, d = 28) => Math.hypot(x - p[0], y - p[1]) <= d;
const box = (it) => [it.x, it.y, it.x + it.w, it.y + it.h];
const center = (it) => [it.x + it.w / 2, it.y + it.h / 2];
const overlaps = (a, b) => a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1];
const R = (n) => Math.round(n);
function itemAt(s, x, y, pad = 10) { return [...items(s)].reverse().find((it) => inRect(x, y, [it.x - pad, it.y - pad, it.x + it.w + pad, it.y + it.h + pad])); }

// MARK: reading writing

const isMath = (t) => /\d/.test(t) && /[+\-−×x*÷/^=]/.test(t.replace(/^[a-z]+$/i, ""));
const isQuestion = (t) => t.trim().endsWith("?") || /^(what|why|how|who|when|where|which|define)\b/i.test(t.trim());
function evalMath(expr) {
  const e = expr.replace(/=\s*$/, "").replace(/[×x]/g, "*").replace(/÷/g, "/").replace(/−/g, "-").replace(/\^/g, "**").replace(/\s+/g, "");
  if (!/^[\d+\-*/().*]+$/.test(e)) return null;
  try { const v = Function(`"use strict";return (${e})`)(); return Number.isFinite(v) ? +v.toFixed(6) : null; } catch { return null; }
}
function solveLinear(eq) {
  const m = eq.replace(/\s+/g, "").match(/^(.*[a-z].*)=(.*)$/i);
  if (!m) return null;
  const letter = (eq.match(/[a-z]/i) || [])[0];
  const f = (v) => evalMath(m[1].replace(new RegExp(`(\\d)${letter}`, "g"), `$1*(${v})`).replace(new RegExp(letter, "g"), `(${v})`)) - evalMath(m[2]);
  const a = f(1) - f(0), b = f(0);
  if (!Number.isFinite(a) || a === 0) return null;
  return { letter, value: +(-b / a).toFixed(4) };
}
function answerFor(text) {
  const t = text.trim();
  const conv = t.match(/^([\d.]+)\s*(mph|km\/h|kph|kg|lb|lbs|in|cm|ft|m|mi|km|f|c)\s+(to|in)\s+(mph|km\/h|kph|kg|lb|lbs|in|cm|ft|m|mi|km|f|c)$/i);
  if (conv) return { kind: "convert", lines: [`= (${conv[1]} ${conv[2]} in ${conv[4]})`] };
  if (/[a-z]/i.test(t.replace(/(sin|cos|tan|log|ln|sqrt)/g, "")) && t.includes("=")) {
    const sol = solveLinear(t.replace(/=\s*$/, ""));
    if (sol) return { kind: "solve", lines: [`${sol.letter} = ${sol.value}`], steps: [`move the number across`, `divide both sides`] };
  }
  const v = evalMath(t);
  if (v !== null) return { kind: "arith", lines: [`${v}`], steps: [`work it out piece by piece`] };
  return { kind: "other", lines: ["(an answer from the math reader)"] };
}
function commandFor(text) {
  const t = text.trim().toLowerCase().replace(/[.!,]+$/, "");
  if (COMMANDS[t]) return COMMANDS[t];
  const rn = t.match(/^rename (.+)$/); if (rn) return ["rename", rn[1]];
  const df = t.match(/^define (.+)$/); if (df) return ["define", df[1]];
  if (/^[\d.]+\s*(mph|km\/h|kph|kg|lb|lbs|in|cm|ft|m|mi|km|f|c)\s+(to|in)\s+\S+$/i.test(t)) return ["convert", text.trim()];
  if (/^\d+(\.\d+)?\s*(pt|point|points)$/.test(t)) return ["width", t];
  return null;
}

// MARK: describing the screen

function look(it) {
  const where = `at (${R(it.x)},${R(it.y)})-(${R(it.x + it.w)},${R(it.y + it.h)})`;
  const ink = `${it.highlighter ? "translucent " : ""}${it.color}`;
  const struck = it.struck ? ", struck through" : "";
  switch (it.type) {
    case "text": return `handwriting "${it.text}" in ${ink}${struck} ${where}`;
    case "answer": return `"${it.text}" written in handwriting like yours, ${ink}, ${where}`;
    case "line": return `a ${it.clean ? "perfectly straight " : ""}line in ${ink} ${where}`;
    case "box": return `a ${it.clean ? "clean square-cornered " : "rough hand-drawn "}rectangle in ${ink} ${where}`;
    case "circle": return `a ${it.clean ? "clean " : "hand-drawn "}circle in ${ink} ${where}`;
    case "scribble": return `a zigzag scribble in ${ink} ${where}`;
    case "tick": return `a tick mark in ${ink} ${where}`;
    case "dot": return `a small dot in ${ink} at (${R(it.x)},${R(it.y)})`;
    case "image": return `a picture ${where}`;
    default: return `a drawing (${it.what ?? "doodle"}) in ${ink} ${where}`;
  }
}
function describe(s) {
  const lines = [];
  const book = nb(s);
  lines.push(`SCREEN (1032 x 1376 points, a tablet held upright). Zoom ${Math.round(s.zoom * 100)}%.`);
  lines.push(`A sheet of ${pg(s).paper} paper fills the screen.${book.pages.length > 1 ? ` (page ${s.page + 1}; another page edge shows ${s.page + 1 < book.pages.length ? "below" : "above"})` : ""}`);
  lines.push(`Small text at the top left (${TITLE.join(",")}): "${book.name}". A folded-over page corner at the top right (${DOG_EAR.join(",")}).`);
  const dot = s.tool === "eraser" ? "an eraser icon" : `a ${s.tool === "highlighter" ? "highlighter" : "pencil"} icon with a ${s.color} dot`;
  lines.push(`A rounded pill on the left edge (12,510)-(70,${s.future.length ? 680 : 635}): ${dot} at (40,540), a short divider, a curved back-arrow at (40,605)${s.future.length ? ", a curved forward-arrow at (40,650)" : ""}.`);
  const ink = items(s);
  if (!ink.length) lines.push("The page is empty.");
  else { lines.push("On the page:"); for (const it of ink) lines.push(`  - ${look(it)}${s.selection?.ids.includes(it.id) ? " [inside a dashed outline]" : ""}`); }
  if (s.banner) lines.push(`A banner at the bottom (${BANNER.join(",")}): "New here? Take the tour — Try each gesture once, with a short demo", with an × at (640,1110).`);
  if (s.tour) lines.push(`A card at the bottom: "Step ${s.tour + 1} of 11 — ${TOUR[s.tour][0]}" / "${TOUR[s.tour][1]}", with "skip" at (600,1150) and "×" at (660,1100).`);
  if (s.proposal) {
    const p = s.proposal;
    lines.push(`The marks ${p.marks} now show as moving dashes, and a small paper scrap at (${R(p.scrap[0] - 70)},${R(p.scrap[1] - 16)})-(${R(p.scrap[0] + 70)},${R(p.scrap[1] + 16)}) reads "${p.label}"${p.destructive ? " in red" : ""}.${p.math && !p.shown ? ` Beside it, a smaller scrap "steps" at (${R(p.scrap[0] + 120)},${R(p.scrap[1])}).` : ""}`);
    if (p.ghost) lines.push(`Faint gray handwriting shows "${p.ghost}" at (${R(p.ghostAt[0])},${R(p.ghostAt[1])}).`);
  }
  if (s.selection) {
    const b = s.selection.bounds;
    const by = R(b[1] - 58), bx = (d) => R(b[0] + d);
    lines.push(`A dashed outline surrounds (${R(b[0])},${R(b[1])})-(${R(b[2])},${R(b[3])}). Above it, a rounded bar at y ${by}: icon "copy" (${bx(20)},${by}), icon "duplicate" (${bx(80)},${by}), icon "delete" in red (${bx(140)},${by}), a black dot (${bx(200)},${by}), a blue dot (${bx(230)},${by}), a red dot (${bx(260)},${by}), a green dot (${bx(290)},${by}), a thin line (${bx(330)},${by}), a thick line (${bx(370)},${by}).`);
    if (s.selection.ask) lines.push(`Under it a small paper scrap at (${R((b[0] + b[2]) / 2)},${R(b[3] + 26)}) reads "${s.selection.ask}"${s.selection.ask === "Tap to solve" ? `, and beside it a smaller scrap "steps" at (${R((b[0] + b[2]) / 2 + 120)},${R(b[3] + 26)})` : ""}.`);
  }
  if (s.overlay?.kind === "menu") {
    lines.push("A tall panel of small hand-drawn icons opened beside the pill (no words): " +
      Object.entries(MENU).map(([k, p]) => `${MENU_LOOK[k]} (${p[0]},${p[1]})${(k === s.tool || k === s.color || k === s.width || k === pg(s).paper) ? " [ringed]" : ""}`).join(", ") + ".");
  }
  if (s.overlay?.kind === "fan") lines.push("A fan of ink dots spreads from the pencil: black (130,470), blue (165,500), red (180,540), green (165,580), purple (130,612).");
  if (s.overlay?.kind === "index") {
    const ix = s.overlay;
    lines.push("A torn paper card hangs from the top (245,25)-(790,375):");
    lines.push(`  - a search line "find a notebook" (300,80)${s.field?.kind === "search" ? ` [typing: "${s.field.text}"]` : ""}`);
    if (s.field?.kind === "search" && s.field.text) {
      s.notebooks.filter((n) => n.name.toLowerCase().includes(s.field.text.toLowerCase())).forEach((n, i) => lines.push(`  - "${n.name}" (330,${137 + i * 45})`));
    } else if (ix.section) {
      lines.push(`  - "← all sections" (300,120)`);
      s.notebooks.filter((n) => n.section === ix.section).forEach((n, i) => lines.push(`  - "${n.name}" (330,${165 + i * 45})`));
    } else {
      lines.push(`  - "Quick Notes — always here" (330,137)`);
      lines.push(`  - "sections"; "Loose sheets — ${s.notebooks.filter((n) => n.section === "Loose sheets").length} notebooks →" (330,223)`);
      lines.push(`  - "+ New notebook" (330,273)`);
    }
    lines.push(`  - along the bottom: "import pdf" (330,333), "new section" (465,333), "settings" (590,333), "help" (700,333)`);
    if (ix.context) lines.push(`  A menu popped up beside "${ix.context}": "Rename" (560,300), "Share…" (560,340), "Move to Section" (560,380), "Export" (560,420), "Delete" in red (560,460).`);
  }
  if (s.overlay?.kind === "sheet") lines.push(s.overlay.text);
  if (s.field && s.field.kind !== "search") lines.push(`A text field is open and a keyboard is up: "${s.field.prompt}" [typed so far: "${s.field.text}"]; "Done" (900,700), "Cancel" (130,700).`);
  if (s.statusLine) lines.push(`A small note at the bottom of the screen: "${s.statusLine}".`);
  return lines.join("\n");
}

// MARK: actions

const TOUR = [
  ["Loop a word to use it", "Write red, loop it, then tap inside with a finger. Any color or size works, like 8 pt."],
  ["Switch to the eraser", "Tap the tip three times quickly on one spot."], ["And back to the pen", "Tap the tip twice. Anything those taps erased comes back."],
  ["Clean up a shape", "Draw a rough box, then keep still until it snaps straight."], ["Move or resize it", "Tap the box with one finger, then drag it. Pinch it with two fingers to resize or turn it."],
  ["Scratch out", "Scribble loops or a zigzag over some ink and lift."], ["Draw the menu", "Draw a long, flat line in open space, then tap it. Tap the page to close the menu."],
  ["Favorite colors", "In open space, draw two short lines, ||, then tap them to cycle black, red, and blue."],
  ["Solve math", "Write 12+7=, then tap the = to see the answer and tap again to write it. Keep writing to ignore it."],
  ["Undo", "Tap the page with two fingers, or use undo on the island. Three fingers redo."], ["Switch notebooks", "Swipe in from the left edge with one finger to see every notebook."],
];

function addInk(s, it) {
  if (s.tool === "eraser") {
    const hit = items(s).filter((o) => overlaps(box(o), box(it)));
    if (!hit.length) return "The eraser touched nothing.";
    record(s); pg(s).items = items(s).filter((o) => !hit.includes(o));
    return `Erased: ${hit.map(look).join("; ")}.`;
  }
  record(s);
  const ink = { id: newID(s), color: s.color, highlighter: s.tool === "highlighter", width: s.width, ...it };
  items(s).push(ink);
  return null;
}
function settleWaiting(s) {
  s.pendingDrag = null;
  if (s.proposal) { s.proposal = null; }
  if (s.selection) s.selection = null;
  if (s.overlay && ["menu", "fan", "index"].includes(s.overlay.kind)) s.overlay = null;
}
function select(s, ids, ask) {
  const its = items(s).filter((it) => ids.includes(it.id));
  const b = its.reduce((a, it) => [Math.min(a[0], it.x), Math.min(a[1], it.y), Math.max(a[2], it.x + it.w), Math.max(a[3], it.y + it.h)], [1e9, 1e9, -1e9, -1e9]);
  s.selection = { ids, bounds: [b[0] - 14, b[1] - 14, b[2] + 14, b[3] + 14], ask };
}
function propose(s, marks, label, scrap, run, extra = {}) {
  s.proposal = { marks, label, scrap, run, ...extra };
}

function write(s, text, x, y) {
  settleWaiting(s);
  if (s.field) return "Nothing was written: a text field is open.";
  const w = Math.max(18, text.length * 15), h = 30;
  const erased = addInk(s, { type: "text", text, x, y, w, h });
  if (erased) return erased;
  const it = items(s).at(-1);
  // "12 x 4 =": the = waits for a pause, then offers.
  if (/=\s*$/.test(text) && isMath(text.replace(/=\s*$/, "") + "+0")) {
    const ans = answerFor(text);
    propose(s, `"=" at the end of "${text}"`, "Tap to solve", [x + w - 10, y - 24], null, { math: true, source: it.id, answer: ans, at: [x + w + 12, y], bounds: [x + w - 20, y, x + w, y + h] });
    return `Ink appeared. After a moment's pause, the "=" changed.`;
  }
  if (text.trim() === "||") { propose(s, `"||"`, `Tap for ${s.color === "red" ? "blue" : s.color === "black" ? "red" : "black"}`, [x + 10, y - 24], null, { cycle: it.id }); return "Ink appeared, then it changed."; }
  return "Ink appeared where you wrote.";
}

function runCommand(s, cmd, ids, at) {
  const [kind, arg] = cmd;
  const removeWord = () => { pg(s).items = items(s).filter((it) => !ids.includes(it.id)); };
  record(s); removeWord();
  switch (kind) {
    case "color": s.color = arg; s.tool = s.tool === "eraser" ? "pen" : s.tool; return `The word went away. The pencil's dot turned ${arg}.`;
    case "tool": s.tool = arg; return `The word went away. The pill now shows ${arg === "eraser" ? "an eraser" : arg === "highlighter" ? "a highlighter" : "a pencil"}.`;
    case "width": s.width = arg; return "The word went away. A note flashed: ink size changed.";
    case "paper": pg(s).paper = arg; return `The word went away. The paper is now ${arg}.`;
    case "undo": s.history.pop(); return undo(s);
    case "redo": s.history.pop(); return redo(s);
    case "newPage": nb(s).pages.splice(s.page + 1, 0, { paper: pg(s).paper, items: [] }); s.page++; return "The word went away. A new blank page slid in; you're on it.";
    case "deletePage":
      if (nb(s).pages.length === 1) { pg(s).items = []; return "The word went away. The page emptied (a notebook keeps at least one page)."; }
      nb(s).pages.splice(s.page, 1); s.page = Math.max(0, s.page - 1); return "The page was removed; the one before it shows.";
    case "clear": pg(s).items = []; return "Every mark on the page disappeared.";
    case "menu": s.overlay = { kind: "menu" }; return "The word went away and the icon panel opened.";
    case "typeText": s.field = { kind: "compose", prompt: "Type, and it's written in your handwriting", text: "", at }; return "The word went away. A text box with a keyboard appeared.";
    case "image": return "The word went away. A photo picker opened and closed (no photos on this test tablet).";
    case "pages": s.overlay = { kind: "sheet", text: `A full-screen overview shows each page as a thumbnail (${nb(s).pages.length}), with "Done" at the top right (980,40). Thumbnails can be dragged to reorder; each has a trash can.` }; return "The page editor opened.";
    case "dictate": return "The word went away. A blue dot breathed for a while; nothing was heard. It stopped.";
    case "help": s.overlay = { kind: "sheet", text: "A sheet titled \"What you can write and circle\" lists: colors (black, blue, red, green...), pen, eraser, highlighter, thick, thin, blank / lined / grid / dotted paper, new page, delete (this page), clear, undo, redo, paste, menu, text, image, pages, dictate, rename, new notebook, steps, define <word>, help; and gestures: circle ink to select it, scribble over ink to erase it, hold still at the end of a stroke to make it neat, write = after math and tap it, slide up on Tap to solve for steps, three fingers undo, the folded corner shows notebooks. \"Done\" at (980,40)." }; return "A help sheet opened.";
    case "rename":
      if (arg) { nb(s).name = arg; return `The word went away. The title now reads "${arg}".`; }
      s.field = { kind: "rename", prompt: "Notebook name", text: nb(s).name }; return "The word went away. A text field with the notebook's name and a keyboard appeared.";
    case "newNotebook": s.field = { kind: "newNotebook", prompt: "New notebook name", text: "" }; return "The word went away. A \"New Notebook\" form with a name field appeared, with Create and Cancel.";
    case "steps": {
      const target = items(s).filter((it) => it.type === "text" && isMath(it.text) && it.y < at[1] && at[1] - it.y < 140).at(-1);
      if (!target) return "The word went away. A note flashed: \"No math found near it\".";
      const ans = answerFor(target.text);
      items(s).push({ id: newID(s), type: "answer", text: `${ans.lines[0]}  (steps: ${(ans.steps ?? ["worked out"]).join("; ")})`, x: target.x, y: target.y + 45, w: 300, h: 80, color: s.color });
      return "The word went away. The worked steps and the answer were written under the problem in handwriting like yours.";
    }
    case "define": items(s).push({ id: newID(s), type: "answer", text: `${arg}: (a short definition)`, x: at[0], y: at[1] + 10, w: 320, h: 30, color: s.color }); return `A short definition of "${arg}" was written there in handwriting like yours.`;
    case "convert": items(s).push({ id: newID(s), type: "answer", text: answerFor(arg).lines[0], x: at[0] + 10, y: at[1] - 30, w: 160, h: 30, color: s.color }); return "The circle went away and the converted amount was written after it.";
    default: return "Nothing happened.";
  }
}

function confirmProposal(s) {
  const p = s.proposal; s.proposal = null;
  if (p.math) {
    if (!p.shown) {
      p.shown = true; p.label = p.explain ? "Tap to write with steps" : "Tap to write"; p.ghost = p.answer.lines.join(" ") + (p.explain && p.answer.steps ? `  + steps: ${p.answer.steps.join("; ")}` : "");
      p.ghostAt = p.at; s.proposal = p; return "The answer appeared faintly.";
    }
    record(s);
    items(s).push({ id: newID(s), type: "answer", text: p.ghost, x: p.at[0], y: p.at[1], w: 30 + p.ghost.length * 12, h: p.explain ? 90 : 30, color: s.color });
    return "The answer was written in handwriting like yours.";
  }
  if (p.cycle) { const next = p.label.replace("Tap for ", ""); record(s); pg(s).items = items(s).filter((it) => it.id !== p.cycle); s.color = next; return `The marks went away. The pencil's dot is ${next}.`; }
  if (p.menuLine) { record(s); pg(s).items = items(s).filter((it) => it.id !== p.menuLine); s.overlay = { kind: "menu" }; return "The line went away and a tall panel of icons opened."; }
  if (p.command) return runCommand(s, p.command, p.ids, p.scrap);
  if (p.select) { select(s, p.ids); pg(s).items = items(s).filter((it) => it.id !== p.loop); return "The loop became a dashed outline with a bar of buttons."; }
  return "Nothing happened.";
}

function tap(s, x, y, fingers = 1) {
  s.statusLine = null;
  if (fingers === 2) return undo(s);
  if (fingers === 3) return redo(s);
  if (fingers > 3) return "Nothing happened.";
  if (s.field) {
    if (near(x, y, [900, 700], 60)) return finishField(s, true);
    if (near(x, y, [130, 700], 60)) { s.field = null; return "The text field closed."; }
    if (s.field.kind === "search") { s.field = null; return tap(s, x, y); }
    return "The keyboard stays up.";
  }
  if (s.overlay?.kind === "sheet") {
    if (near(x, y, [980, 40], 60)) { s.overlay = null; return "The sheet closed."; }
    if (s.overlay.colors && Math.abs(y - 300) < 24) {
      const c = ["orange", "purple", "gray", "pink", "yellow", "brown"][Math.round((x - 300) / 60)];
      if (c) { s.color = c; if (s.tool === "eraser") s.tool = "pen"; s.overlay = null; return `The grid closed; the pencil's dot is ${c}.`; }
    }
    return "Nothing happened.";
  }
  if (s.banner && inRect(x, y, BANNER)) {
    s.banner = false;
    if (near(x, y, [640, 1110], 30)) return "The banner closed.";
    s.tour = 0; return "A tour card opened at the bottom.";
  }
  if (s.tour !== null && near(x, y, [600, 1150], 40)) { s.tour = s.tour + 1 < TOUR.length ? s.tour + 1 : null; return s.tour === null ? "The tour ended." : "The card moved to the next step."; }
  if (s.tour !== null && near(x, y, [660, 1100], 30)) { s.tour = null; return "The tour card closed."; }
  if (near(x, y, ISLAND.pencil, 26)) { settleWaiting(s); s.overlay = s.overlay?.kind === "menu" ? null : { kind: "menu" }; return s.overlay ? "A panel of icons opened beside the pill." : "The panel closed."; }
  if (near(x, y, ISLAND.undo, 24)) return undo(s);
  if (s.future.length && near(x, y, ISLAND.redo, 24)) return redo(s);
  if (inRect(x, y, DOG_EAR) || inRect(x, y, TITLE)) {
    if (s.overlay?.kind === "index") { s.overlay = null; return "The card went away."; }
    settleWaiting(s); s.overlay = { kind: "index" }; return "A paper card dropped down from the top.";
  }
  if (s.overlay?.kind === "menu") {
    const hit = Object.entries(MENU).find(([, p]) => near(x, y, p, 22));
    if (!hit) { s.overlay = null; return "The panel closed."; }
    const [k] = hit;
    if (["pen", "highlighter", "eraser"].includes(k)) { s.tool = k; return `The ${MENU_LOOK[k]} icon is ringed now.`; }
    if (["black", "red", "blue"].includes(k)) { s.color = k; if (s.tool === "eraser") s.tool = "pen"; return `The ${k} dot is ringed; the pencil's dot is ${k}.`; }
    if (k === "more") { s.overlay = { kind: "sheet", text: "A grid of more ink colors opened: orange (300,300), purple (360,300), gray (420,300), pink (480,300), yellow (540,300), brown (600,300). \"Done\" (980,40)." , colors: true }; return "A color grid opened."; }
    if (["thin", "medium", "thick", "thickest"].includes(k)) { s.width = k; return `The ${MENU_LOOK[k]} is ringed.`; }
    if (["blank", "lined", "grid", "dotted"].includes(k)) { record(s); pg(s).paper = k; return `The paper changed to ${k}.`; }
    if (k === "new page") { record(s); nb(s).pages.splice(s.page + 1, 0, { paper: pg(s).paper, items: [] }); s.page++; s.overlay = null; return "The panel closed and a new blank page slid in."; }
    if (k === "pages") { s.overlay = null; return runCommand(s, ["pages"], [], [x, y]); }
  }
  if (s.overlay?.kind === "index") return tapIndex(s, x, y);
  if (s.overlay?.kind === "fan") { s.overlay = null; return "The fan closed."; }
  if (s.proposal) {
    const p = s.proposal;
    if (p.math && !p.shown && Math.abs(x - (p.scrap[0] + 120)) <= 40 && Math.abs(y - p.scrap[1]) <= 24) { p.explain = true; s.proposal = p; return confirmProposal(s); }
    const onScrap = Math.abs(x - p.scrap[0]) <= 80 && Math.abs(y - p.scrap[1]) <= 24;
    const onMarks = p.bounds && inRect(x, y, [p.bounds[0] - 24, p.bounds[1] - 24, p.bounds[2] + 24, p.bounds[3] + 24]);
    const onGhost = p.ghostAt && inRect(x, y, [p.ghostAt[0] - 24, p.ghostAt[1] - 24, p.ghostAt[0] + 260, p.ghostAt[1] + 50]);
    if (onScrap || onMarks || onGhost) return confirmProposal(s);
    s.proposal = null; return "The dashes stopped; the marks stayed as ordinary ink.";
  }
  if (s.selection) {
    const b = s.selection.bounds, barY = b[1] - 58;
    if (Math.abs(y - barY) <= 22 && x >= b[0] && x <= b[0] + 390) return tapToolbar(s, x - b[0]);
    if (s.selection.ask === "Tap to solve" && Math.abs(y - (b[3] + 26)) <= 24 && Math.abs(x - ((b[0] + b[2]) / 2 + 120)) <= 40) return askSelection(s, true);
    if (s.selection.ask && Math.abs(y - (b[3] + 26)) <= 24 && Math.abs(x - (b[0] + b[2]) / 2) <= 90) return askSelection(s, false);
    s.selection = null; return "The dashed outline went away.";
  }
  // On an iPad with a Pencil a finger tap leaves no ink: it picks up a drawn shape under it, or does nothing.
  if (s.device === "pencil" && !s.pencilTap) {
    const shape = [...items(s)].reverse().find((it) => it.type !== "text" && it.type !== "answer" && inRect(x, y, [it.x - 12, it.y - 12, it.x + it.w + 12, it.y + it.h + 12]));
    if (shape) { select(s, [shape.id]); return "The drawing under your finger got a dashed outline and a bar of buttons."; }
    return "Nothing happened.";
  }
  // Nothing waiting: the finger (or the Pencil tip) is the pen, so a tap is a dot.
  const now = Date.now();
  const repeat = s.lastTap && near(x, y, s.lastTap.at, 16) && now - s.lastTap.t < 600 ? s.lastTap.n + 1 : 1;
  s.lastTap = { at: [x, y], t: now, n: repeat };
  if (repeat === 3 && s.tool !== "eraser") { pg(s).items = items(s).filter((it) => !(it.type === "dot" && near(it.x, it.y, [x, y], 16))); s.tool = "eraser"; return "The dots vanished; the pill shows an eraser now."; }
  if (repeat === 2 && s.tool === "eraser") { s.tool = "pen"; return "The pill shows the pencil again."; }
  const erased = addInk(s, { type: "dot", x, y, w: 4, h: 4 });
  return erased ?? "A small dot of ink appeared.";
}

function tapToolbar(s, dx) {
  const sel = s.selection;
  const its = items(s).filter((it) => sel.ids.includes(it.id));
  if (dx < 50) { s.clipboard = JSON.parse(JSON.stringify(its)); s.statusLine = "Copied"; return "A note flashed: Copied."; }
  if (dx < 110) { record(s); const copies = its.map((it) => ({ ...it, id: newID(s), x: it.x + 30, y: it.y + 30 })); items(s).push(...copies); select(s, copies.map((c) => c.id)); return "A copy appeared, offset a little, and it's the one outlined now."; }
  if (dx < 170) { record(s); pg(s).items = items(s).filter((it) => !sel.ids.includes(it.id)); s.selection = null; return "The outlined ink disappeared."; }
  if (dx < 305) { const c = ["black", "blue", "red", "green"][Math.min(3, Math.max(0, Math.floor((dx - 185) / 30)))]; record(s); its.forEach((it) => { it.color = c; }); return `The outlined ink turned ${c}.`; }
  if (dx < 350) { record(s); its.forEach((it) => { it.width = "thin"; }); return "The outlined ink got thinner."; }
  record(s); its.forEach((it) => { it.width = "thick"; }); return "The outlined ink got thicker.";
}

function tapIndex(s, x, y) {
  const ix = s.overlay;
  if (!inRect(x, y, [245, 25, 790, 375]) && !ix.context) { s.overlay = null; s.field = null; return "The card went away."; }
  if (ix.context) {
    const book = s.notebooks.find((n) => n.name === ix.context); ix.context = null;
    if (near(x, y, [560, 300], 30)) { s.field = { kind: "rename", prompt: "Rename notebook", text: book.name, target: book.id }; return "A Rename form with the name and a keyboard appeared."; }
    if (near(x, y, [560, 460], 30)) { if (book.quick) return "Nothing happened."; record(s); s.notebooks = s.notebooks.filter((n) => n !== book); s.nb = 0; s.page = 0; return `"${book.name}" was moved to Recently Deleted.`; }
    return "The popup closed.";
  }
  if (near(x, y, [300, 80], 40) || (x > 260 && x < 760 && Math.abs(y - 80) < 22)) { s.field = { kind: "search", text: "" }; return "The search line is active; a keyboard came up."; }
  if (s.field?.kind === "search" && s.field.text) {
    const hits = s.notebooks.filter((n) => n.name.toLowerCase().includes(s.field.text.toLowerCase()));
    const i = Math.round((y - 137) / 45);
    if (hits[i]) return openNotebook(s, s.notebooks.indexOf(hits[i]));
  }
  if (ix.section) {
    if (Math.abs(y - 120) < 18) { ix.section = null; return "The card shows all sections again."; }
    const list = s.notebooks.filter((n) => n.section === ix.section);
    const i = Math.round((y - 165) / 45);
    if (list[i]) return openNotebook(s, s.notebooks.indexOf(list[i]));
    return "Nothing happened.";
  }
  if (Math.abs(y - 137) < 20) return openNotebook(s, 0);
  if (Math.abs(y - 223) < 20) { ix.section = "Loose sheets"; return "The card shows the notebooks in Loose sheets."; }
  if (Math.abs(y - 273) < 20) { s.field = { kind: "newNotebook", prompt: "New notebook name", text: "" }; s.overlay = null; return "A \"New Notebook\" form appeared with a name field, a section choice, Create and Cancel."; }
  if (Math.abs(y - 333) < 20) {
    if (x < 400) return "A file picker opened and closed (no files on this test tablet).";
    if (x < 530) { s.field = { kind: "section", prompt: "Section name", text: "" }; return "A form for a section name appeared."; }
    if (x > 650) { s.overlay = null; return runCommand(s, ["help"], [], [x, y]); }
    s.overlay = { kind: "sheet", text: "A Settings sheet: Writing hand (Right/Left), Worked out by (Gemini/Claude/Ollama) with a key field, Sync (signed out), Record gesture diagnostics. \"Done\" (980,40)." };
    return "Settings opened.";
  }
  return "Nothing happened.";
}

function openNotebook(s, i) { s.nb = i; s.page = 0; s.overlay = null; s.field = null; return `The card went away; "${s.notebooks[i].name}" is open.`; }

function finishField(s, ok) {
  const f = s.field; s.field = null;
  if (!ok) return "The form closed.";
  if (f.kind === "rename") { record(s); const book = f.target ? s.notebooks.find((n) => n.id === f.target) : nb(s); book.name = f.text || book.name; return `The notebook is now called "${book.name}".`; }
  if (f.kind === "newNotebook") { record(s); s.notebooks.push({ id: `n${s.notebooks.length + 1}`, name: f.text || "Untitled", section: "Loose sheets", pages: [{ paper: "dotted", items: [] }] }); return openNotebook(s, s.notebooks.length - 1).replace("The card went away; ", ""); }
  if (f.kind === "section") return `A section "${f.text}" was added.`;
  if (f.kind === "compose") { record(s); items(s).push({ id: newID(s), type: "text", text: f.text, x: f.at?.[0] ?? 120, y: f.at?.[1] ?? 200, w: f.text.length * 15, h: 30, color: s.color }); select(s, [items(s).at(-1).id]); return "What you typed was written in handwriting like yours, outlined."; }
  return "Done.";
}

function circle(s, x1, y1, x2, y2, hold) {
  settleWaiting(s);
  const area = [Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)];
  if (s.tool === "eraser") return addInk(s, { type: "circle", x: area[0], y: area[1], w: area[2] - area[0], h: area[3] - area[1] }) ?? "";
  const inside = items(s).filter((it) => inRect(...center(it), area));
  record(s);
  const loop = { id: newID(s), type: "circle", x: area[0], y: area[1], w: area[2] - area[0], h: area[3] - area[1], color: s.color, clean: !!hold };
  if (hold || !inside.length) { items(s).push(loop); return hold ? "The loop snapped into a clean circle." : "A loop of ink appeared."; }
  const text = inside.filter((it) => it.type === "text" || it.type === "answer").sort((a, b) => a.y - b.y || a.x - b.x).map((it) => it.text).join(" ");
  const ids = inside.map((it) => it.id);
  const cmd = text && commandFor(text);
  if (cmd) {
    items(s).push(loop);
    const label = LABEL[cmd[0]](cmd[1]);
    propose(s, `the loop around "${text}"`, label, [(area[0] + area[2]) / 2, area[1] - 25], null, { command: cmd, ids: [...ids, loop.id], bounds: area, destructive: ["deletePage", "clear"].includes(cmd[0]) });
    s.selection = null; s.pendingDrag = { ids, bounds: area };
    return "The loop turned into moving dashes and a label appeared.";
  }
  if (text && isMath(text)) { select(s, ids, "Tap to solve"); s.selection.mathText = text; return "The loop became a dashed outline with a bar of buttons, and a scrap appeared under it."; }
  if (text && isQuestion(text)) { select(s, ids, "Tap to answer"); s.selection.question = text; return "The loop became a dashed outline with a bar of buttons, and a scrap appeared under it."; }
  if (text && /^[a-z'-]{3,}$/i.test(text.trim())) { select(s, ids, "Tap to define"); s.selection.define = text.trim(); return "The loop became a dashed outline with a bar of buttons, and a scrap appeared under it."; }
  select(s, ids); return "The loop became a dashed outline with a bar of buttons.";
}

function askSelection(s, explain) {
  const sel = s.selection; s.selection = null;
  if (sel.define) { record(s); const b = sel.bounds; items(s).push({ id: newID(s), type: "answer", text: `${sel.define}: (a short definition)`, x: b[0], y: b[3] + 10, w: 320, h: 30, color: s.color }); return "After a moment, a short definition was written under it in handwriting like yours."; }
  if (sel.question) { record(s); const b = sel.bounds; items(s).push({ id: newID(s), type: "answer", text: "(a short answer)", x: b[0], y: b[3] + 10, w: 300, h: 30, color: s.color }); return "After a moment, an answer was written under it in handwriting like yours."; }
  const ans = answerFor(sel.mathText);
  const b = sel.bounds;
  s.proposal = { math: true, answer: ans, at: [b[2] + 10, b[1] + 14], scrap: [b[2] + 60, b[1] - 10], marks: "the outlined math", explain, label: "" };
  return confirmProposal(s);
}

function line(s, x1, y1, x2, y2, hold) {
  settleWaiting(s);
  const it = { type: "line", x: Math.min(x1, x2), y: Math.min(y1, y2), w: Math.max(2, Math.abs(x2 - x1)), h: Math.max(2, Math.abs(y2 - y1)), clean: !!hold };
  const erased = addInk(s, it); if (erased) return erased;
  const ink = items(s).at(-1);
  const flat = Math.abs(y2 - y1) < 0.15 * Math.abs(x2 - x1) && Math.abs(x2 - x1) >= 150;
  if (!hold && flat) { propose(s, "the line", "Tap for menu", [(x1 + x2) / 2, Math.min(y1, y2) - 25], null, { menuLine: ink.id, bounds: box(ink) }); return "A line appeared, then turned into moving dashes and a label appeared."; }
  return hold ? "The line snapped perfectly straight." : "A line of ink appeared.";
}

function shape(s, kind, x1, y1, x2, y2, hold) {
  settleWaiting(s);
  const area = [Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)];
  if (kind === "scribble") {
    const under = items(s).filter((it) => overlaps(box(it), area));
    if (under.length) {
      record(s); pg(s).items = items(s).filter((it) => !under.includes(it));
      return `${s.tool === "eraser" ? "Erased" : "The scribble and what was under it disappeared"} (${under.map(look).join("; ")}).`;
    }
  }
  if (kind === "tick") {
    const boxIt = items(s).find((it) => it.type === "box" && inRect(x1, y1, box(it)) && it.w < 90);
    if (boxIt) {
      const lineText = items(s).find((it) => it.type === "text" && Math.abs(center(it)[1] - center(boxIt)[1]) < 30 && it.x > boxIt.x);
      if (lineText) { record(s); items(s).push({ id: newID(s), type: "tick", x: x1 - 10, y: y1 - 10, w: 24, h: 24, color: s.color }); lineText.struck = true; return "A tick appeared in the box and a line struck through the writing beside it."; }
    }
  }
  const it = { type: kind, x: area[0], y: area[1], w: Math.max(8, area[2] - area[0]), h: Math.max(8, area[3] - area[1]), clean: !!hold, what: kind };
  const erased = addInk(s, it); if (erased) return erased;
  if (hold && (kind === "box" || kind === "circle")) return `The ${kind === "box" ? "rectangle" : "circle"} snapped clean; small round handles show at its corners for a few seconds.`;
  return "Ink appeared where you drew.";
}

function drag(s, x1, y1, x2, y2) {
  const sel = s.selection ?? s.pendingDrag;
  if (sel && inRect(x1, y1, sel.bounds ?? sel.bounds)) {
    record(s); const dx = x2 - x1, dy = y2 - y1;
    for (const it of items(s)) if (sel.ids.includes(it.id)) { it.x += dx; it.y += dy; }
    s.proposal = null; s.pendingDrag = null; select(s, sel.ids);
    return "The outlined ink moved with your finger.";
  }
  const onPart = itemAt(s, x1, y1, 0);
  if (near(x1, y1, ISLAND.pencil, 26)) return pressSlide(s, x1, y1, x2 - x1, y2 - y1);
  if (s.overlay?.kind === "menu" || s.overlay?.kind === "index") { s.overlay = null; }
  if (s.device === "pencil" && !(s.proposal?.math && Math.abs(x1 - s.proposal.scrap[0]) < 80)) return scroll(s, x2 - x1, y2 - y1);
  if (s.proposal && s.proposal.math && Math.abs(x1 - s.proposal.scrap[0]) < 80 && Math.abs(y1 - s.proposal.scrap[1]) < 24) return pressSlide(s, x1, y1, x2 - x1, y2 - y1);
  return line(s, x1, y1, x2, y2, false) + (onPart ? " (Your finger started on existing ink; it drew a new stroke rather than moving it.)" : "");
}

function pressSlide(s, x, y, dx, dy) {
  if (near(x, y, ISLAND.pencil, 26)) {
    const end = [x + dx, y + dy];
    const fan = { black: [130, 470], blue: [165, 500], red: [180, 540], green: [165, 580], purple: [130, 612] };
    const pick = Object.entries(fan).find(([, p]) => near(end[0], end[1], p, 24));
    if (pick) { s.color = pick[0]; if (s.tool === "eraser") s.tool = "pen"; return `While you slid, a fan of ink dots opened beside the pencil; you let go on ${pick[0]} and the pencil's dot is ${pick[0]} now.`; }
    return "While you slid, a fan of ink dots opened beside the pencil (black, blue, red, green, purple); you let go between them and it closed.";
  }
  const scrap = s.proposal?.math ? s.proposal.scrap : s.selection?.ask ? [(s.selection.bounds[0] + s.selection.bounds[2]) / 2, s.selection.bounds[3] + 26] : null;
  if (scrap && Math.abs(x - scrap[0]) < 80 && Math.abs(y - scrap[1]) < 24) {
    if (dy <= -30) {
      if (s.selection?.ask === "Tap to solve") return "As you slid up, a second scrap \"Explain\" rose above it; you let go on it. " + askSelection(s, true);
      s.proposal.explain = true; return "As you slid up, a second scrap \"Explain\" rose above it; you let go on it. " + confirmProposal(s);
    }
    return "Nothing happened.";
  }
  return drag(s, x, y, x + dx, y + dy);
}

function hold(s, x, y) {
  if (s.device === "pencil" && !(near(x, y, ISLAND.pencil, 26) || near(x, y, ISLAND.undo, 24) || s.overlay)) return "Nothing happened.";
  if (near(x, y, ISLAND.pencil, 26)) return "A small label \"Pens and paper\" appeared above the pencil while you held.";
  if (near(x, y, ISLAND.undo, 24)) return "A small label \"Undo\" appeared while you held.";
  if (s.overlay?.kind === "menu") {
    const hit = Object.entries(MENU).find(([, p]) => near(x, y, p, 22));
    const names = { pen: "Pen", highlighter: "Highlighter", eraser: "Eraser", black: "Black", red: "Red", blue: "Blue", more: "More inks", thin: "Fine", medium: "Medium", thick: "Bold", thickest: "Heavy", blank: "Blank paper", lined: "Lined paper", grid: "Grid paper", dotted: "Dotted paper", "new page": "New page", pages: "Pages" };
    return hit ? `A small label "${names[hit[0]]}" appeared above it while you held.` : "Nothing happened.";
  }
  if (s.overlay?.kind === "index") {
    if (Math.abs(y - 137) < 20) { s.overlay.context = "Quick Notes"; return "A popup menu appeared."; }
    if (s.overlay.section) { const list = s.notebooks.filter((n) => n.section === s.overlay.section); const i = Math.round((y - 165) / 45); if (list[i]) { s.overlay.context = list[i].name; return "A popup menu appeared."; } }
    return "Nothing happened.";
  }
  return tap(s, x, y);
}

function scroll(s, dx, dy) {
  settleWaiting(s);
  const book = nb(s);
  if (dy < -150) {
    if (s.page + 1 < book.pages.length) { s.page++; return `The page scrolled; page ${s.page + 1} is in view.`; }
    if (dy < -300) { record(s); book.pages.push({ paper: pg(s).paper, items: [] }); s.page++; return "You pulled past the end of the last page; a new blank page slid in and is in view."; }
    return "The page bounced at the end.";
  }
  if (dy > 150) { if (s.page > 0) { s.page--; return `The page scrolled; page ${s.page + 1} is in view.`; } return "The page bounced at the top."; }
  return "The page moved a little and settled.";
}

// MARK: goals

const GOALS = {
  write: { text: "Write the words \"buy milk\" on the page.", ok: (s) => items(s).some((it) => it.type === "text" && /buy milk/i.test(it.text)) },
  blueEggs: { text: "Change the pen color to blue, then write \"eggs\" under it.", ok: (s) => items(s).some((it) => /eggs/i.test(it.text ?? "") && it.color === "blue") },
  recolor: { text: "Make the words \"buy milk\" red.", ok: (s) => items(s).some((it) => /buy milk/i.test(it.text ?? "") && it.color === "red") },
  deleteWord: { text: "Get rid of the word \"eggs\", leaving everything else.", ok: (s, g) => !items(s).some((it) => /eggs/i.test(it.text ?? "")) && items(s).some((it) => /milk/i.test(it.text ?? "")) },
  bringBack: { text: "Oops, you want \"eggs\" back. Bring it back.", ok: (s) => items(s).some((it) => /eggs/i.test(it.text ?? "")) },
  move: { text: "Move \"buy milk\" to the bottom half of the page.", ok: (s) => items(s).some((it) => /buy milk/i.test(it.text ?? "") && it.y > H / 2) },
  math: { text: "Use the app to work out 47 × 23, and get the answer onto the page.", ok: (s) => items(s).some((it) => it.type === "answer" && /1081/.test(it.text)) },
  square: { text: "Draw a neat square (straight sides, sharp corners).", ok: (s) => items(s).some((it) => it.type === "box" && it.clean) },
  thicker: { text: "Make your pen write thicker lines.", ok: (s) => ["thick", "thickest"].includes(s.width) },
  paper: { text: "Change this page to lined paper.", ok: (s) => pg(s).paper === "lined" },
  newPage: { text: "Add a second page to this notebook.", ok: (s) => nb(s).pages.length >= 2 },
  clearPage: { text: "Erase everything on the current page at once.", ok: (s) => items(s).length === 0 && s.actions > 0 },
  rename: { text: "Rename this notebook to \"Groceries\".", ok: (s) => s.notebooks.some((n) => n.name.trim().toLowerCase() === "groceries") },
  newNotebook: { text: "Make a brand-new notebook called \"Biology\" and open it.", ok: (s) => nb(s).name.trim().toLowerCase() === "biology" },
  backToQuick: { text: "Go back to the notebook you started in.", ok: (s) => s.nb === 0 },
  steps: { text: "Write 3x + 5 = 20 and get the app to show the steps to solve it.", ok: (s) => items(s).some((it) => it.type === "answer" && /steps/i.test(it.text)) },
  define: { text: "Find out what \"photosynthesis\" means without leaving the app.", ok: (s) => items(s).some((it) => it.type === "answer" && /photosynthesis|answer/i.test(it.text)) },
  checklist: { text: "Make a short to-do list of two items and mark one as done.", ok: (s) => items(s).some((it) => it.struck) },
  typed: { text: "Put the sentence \"meeting at noon\" on the page using a keyboard instead of handwriting.", ok: (s) => items(s).some((it) => it.type === "text" && /meeting at noon/i.test(it.text) && it.typed) },
  eraserTool: { text: "Switch to an eraser and erase one word.", ok: (s) => s.tool === "eraser" && s.erasedWithEraser },
  help: { text: "Find a list of everything this app can do.", ok: (s) => /What you can write/.test(s.overlay?.text ?? "") },
};

// MARK: CLI

function log(dir, entry) { fs.appendFileSync(path.join(dir, "log.jsonl"), JSON.stringify({ t: Date.now(), ...entry }) + "\n"); }
function goalLine(s) { return s.goal < s.goals.length ? `\nGOAL ${s.goal + 1} of ${s.goals.length}: ${GOALS[s.goals[s.goal]].text}\n(When you think it's done, run: done. If you can't, run: give-up "why".)` : "\nALL GOALS FINISHED. Stop here."; }

const ACTIONS = `Actions (screen points; the finger is the pen):
  look                                   describe the screen again
  tap X Y [FINGERS]                      tap (FINGERS 2-4 taps with that many fingers)
  double-tap X Y | triple-tap X Y
  hold X Y                               press and hold still about a second
  write "TEXT" X Y                       handwrite TEXT starting at X,Y (top-left)
  draw line X1 Y1 X2 Y2 [hold]           a stroke; "hold" keeps the finger still at the end
  draw circle X1 Y1 X2 Y2 [hold]         a loop around that rectangle
  draw box X1 Y1 X2 Y2 [hold]            a rectangle shape
  draw scribble X1 Y1 X2 Y2              a fast back-and-forth zigzag over that area
  draw tick X Y                          a check mark
  draw doodle X1 Y1 X2 Y2 "WHAT"         any other drawing (a smiley, an arrow...)
  drag X1 Y1 X2 Y2                       press with one finger and move it
  press-slide X Y DX DY                  press on something, slide by DX,DY, let go
  scroll DX DY                           two-finger drag (negative DY moves the page up)
  pinch in|out                           two-finger pinch
  swipe-edge left|right|top|bottom       one finger in from a screen edge
  type "TEXT"                            type on an on-screen keyboard (only when one is up)
  key backspace [N] | key select-all | key return
  done | give-up "WHY"`;

const PENCIL_ACTIONS = `You hold an Apple Pencil in one hand; your other hand's fingers touch the glass too.
${ACTIONS.replace("(screen points; the finger is the pen)", "(screen points)").replace("  look ", "  pencil-tap X Y                          tap with the Pencil tip\n  look ")}
  write and draw use the Pencil; tap, hold, drag, scroll, pinch and swipe-edge use your finger.`;

function act(s, args) {
  const [cmd, ...rest] = args;
  const n = (i) => Number(rest[i]);
  s.statusLine = null;
  switch (cmd) {
    case "look": return "";
    case "tap": return tap(s, n(0), n(1), rest[2] ? Number(rest[2]) : 1);
    case "double-tap": { tap(s, n(0), n(1)); return tap(s, n(0), n(1)); }
    case "triple-tap": { tap(s, n(0), n(1)); tap(s, n(0), n(1)); return tap(s, n(0), n(1)); }
    case "hold": return hold(s, n(0), n(1));
    case "write": {
      if (s.field) return "A keyboard is up; writing with the finger did nothing.";
      return write(s, rest[0], n(1), n(2));
    }
    case "draw": {
      const kind = rest[0], held = rest.includes("hold");
      const v = rest.slice(1).filter((a) => !Number.isNaN(Number(a))).map(Number);
      if (s.field) return "A keyboard is up; drawing did nothing.";
      if (kind === "line") return line(s, ...v, held);
      if (kind === "circle") return circle(s, ...v, held);
      if (kind === "tick") return shape(s, "tick", v[0], v[1], v[0] + 20, v[1] + 20, false);
      if (kind === "box" || kind === "scribble") return shape(s, kind, ...v, held);
      return shape(s, "doodle", ...v, held);
    }
    case "drag": return drag(s, n(0), n(1), n(2), n(3));
    case "press-slide": return pressSlide(s, n(0), n(1), n(2), n(3));
    case "scroll": return scroll(s, n(0), n(1));
    case "pinch": s.zoom = rest[0] === "out" ? Math.min(3, s.zoom * 1.5) : Math.max(0.5, s.zoom / 1.5); return `The page ${rest[0] === "out" ? "grew larger" : "got smaller"}.`;
    case "swipe-edge":
      if (rest[0] !== "left") return "Nothing happened.";
      if (s.device === "pencil") { settleWaiting(s); s.overlay = { kind: "index" }; return "A paper card dropped down from the top."; }
      return line(s, 2, 600, 220, 610, false) + " (It drew from the edge.)";
    case "pencil-tap": { s.pencilTap = true; try { return tap(s, n(0), n(1)); } finally { s.pencilTap = false; } }
    case "type": {
      if (!s.field) return "There's no keyboard on screen; nothing happened.";
      if (s.field.selected) { s.field.text = ""; s.field.selected = false; }
      s.field.text += rest[0];
      if (s.field.kind === "search") return "The list on the card narrowed as you typed.";
      return "The text appeared in the field.";
    }
    case "key": {
      if (!s.field) return "There's no keyboard on screen; nothing happened.";
      if (rest[0] === "select-all") { s.field.selected = true; return "All the text in the field is highlighted."; }
      if (rest[0] === "backspace") { s.field.text = s.field.selected ? "" : s.field.text.slice(0, -Math.max(1, Number(rest[1] ?? 1))); s.field.selected = false; return "Characters were deleted."; }
      if (rest[0] === "return") return tap(s, 900, 700);
      return "Nothing happened.";
    }
    default: return `Unknown action. ${ACTIONS}`;
  }
}

function main() {
  const [dir, ...args] = process.argv.slice(2);
  if (!dir || !args.length) { console.log(ACTIONS); process.exit(1); }
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, "state.json");
  if (args[0] === "start") {
    const s = fresh();
    s.device = args[2] === "pencil" ? "pencil" : "finger";
    s.goals = fs.readFileSync(args[1], "utf8").split(/\s+/).filter((g) => GOALS[g]);
    fs.writeFileSync(file, JSON.stringify(s));
    log(dir, { kind: "start", goals: s.goals });
    console.log(describe(s) + goalLine(s) + "\n\n" + (s.device === "pencil" ? PENCIL_ACTIONS : ACTIONS));
    return;
  }
  if (args[0] === "help-actions") { console.log(ACTIONS); return; }
  const s = JSON.parse(fs.readFileSync(file, "utf8"));
  if (s.goal >= s.goals.length) { console.log("ALL GOALS FINISHED. Stop here."); return; }
  const goal = s.goals[s.goal];
  if (args[0] === "done" || args[0] === "give-up") {
    const reached = GOALS[goal].ok(s);
    log(dir, { kind: args[0], goal, reached, actions: s.goalActions, undos: s.goalUndos, why: args[1] ?? "" });
    s.goal++; s.goalActions = 0; s.goalUndos = 0;
    fs.writeFileSync(file, JSON.stringify(s));
    console.log(`Noted.\n\n${describe(s)}${goalLine(s)}`);
    return;
  }
  s.actions++; s.goalActions++;
  const before = items(s).length;
  const typedField = s.field?.kind === "compose";
  let outcome = act(s, args);
  if (typedField && !s.field) { const last = items(s).at(-1); if (last) last.typed = true; }
  if (s.tool === "eraser" && /Erased/.test(outcome)) s.erasedWithEraser = true;
  const capped = s.goalActions >= 25;
  log(dir, { kind: "action", goal, action: args, outcome, reachedNow: GOALS[goal].ok(s) });
  if (capped) {
    log(dir, { kind: "give-up", goal, reached: GOALS[goal].ok(s), actions: s.goalActions, undos: s.goalUndos, why: "ran out of tries (25 actions)" });
    s.goal++; s.goalActions = 0; s.goalUndos = 0;
    outcome += "\n(You've used all your tries for this goal; moving on.)";
  }
  fs.writeFileSync(file, JSON.stringify(s));
  console.log(`${outcome}\n\n${describe(s)}${capped ? goalLine(s) : `\nGOAL ${s.goal + 1} of ${s.goals.length}: ${GOALS[goal].text}`}`);
}

main();
