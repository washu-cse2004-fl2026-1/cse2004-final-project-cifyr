// GraphiteIcons (Etch/Design/Graphite/GraphiteIcons.swift) and the chrome drawings in InkMenuView.swift,
// BinderMarks.swift and GraphitePaper.swift, ported line for line. Each returns passes in its own box.

import { SketchRNG } from "./rng.js";
import { SketchPen, curve as sketchCurve, lineCurve, loop as sketchLoop } from "./sketch.js";

export const lineBoost = 3;

export const iconNames = [
  "notebooks", "pencil", "eraser", "highlighter", "undo", "redo", "search", "folder", "page", "pdf", "canvas", "plus",
  "recenter", "dogEar", "dial", "share", "trash", "more", "back", "settings", "sync", "picture", "importPage", "newFolder",
];

const box26 = new Set(["search", "folder", "page", "pdf", "canvas", "plus", "dogEar", "dial", "settings", "sync", "picture", "importPage", "newFolder"]);

export function iconViewBox(name) {
  if (box26.has(name)) return 26;
  if (name === "back") return 22;
  return 30;
}

const p = (x, y) => [x, y];

function drawIcon(name, accent, pen) {
  switch (name) {
    case "notebooks":
      pen.poly([p(9, 6), p(24, 6), p(24, 23), p(9, 23)], true, { width: 1.5, roughness: 0.5 });
      pen.line(6, 9, 6, 26, { width: 1.3, roughness: 0.5 });
      pen.line(6, 26, 21, 26, { width: 1.3, roughness: 0.5 });
      pen.line(13, 12, 21, 12, { width: 1.1, roughness: 0.4 });
      pen.line(13, 16, 19, 16, { width: 1.1, roughness: 0.4 });
      break;
    case "pencil":
      pen.poly([p(7, 22), p(20, 7), p(24, 10), p(11, 25)], true, { width: 1.5, roughness: 0.4 });
      pen.line(7, 22, 5, 27, { width: 1.4, roughness: 0.3 });
      pen.line(5, 27, 11, 25, { width: 1.4, roughness: 0.3 });
      pen.line(17, 10, 21, 13.5, { width: 1.1, roughness: 0.3 });
      if (accent) pen.loop(p(24, 24), 3.6, 3.6, { turns: 2.2, width: 2.4, ink: accent });
      break;
    case "eraser":
      pen.poly([p(6, 18), p(16, 8), p(24, 16), p(14, 26)], true, { width: 1.5, roughness: 0.4 });
      pen.line(10, 14, 18, 22, { width: 1.1, roughness: 0.3 });
      pen.line(16, 26, 26, 26, { width: 1.1, roughness: 0.3 });
      pen.line(21, 23, 23.5, 23, { width: 0.9, roughness: 0.2 });
      break;
    case "highlighter":
      pen.poly([p(12, 18), p(20, 8), p(25, 12), p(17, 22)], true, { width: 1.5, roughness: 0.4 });
      pen.poly([p(12, 18), p(8, 23), p(11, 25.5), p(17, 22)], false, { width: 1.3, roughness: 0.3 });
      pen.line(18, 10, 22.5, 13.5, { width: 1.1, roughness: 0.3 });
      pen.curve([p(4, 27.5), p(10, 27), p(17, 27.5)], { jitter: 0.3, width: 4, opacity: 0.3, ink: accent });
      break;
    case "undo":
      pen.curve([p(7, 11), p(17, 11), p(23.5, 15), p(22.5, 21), p(15, 24)], { jitter: 0.4, width: 1.6 });
      pen.arrowHead(p(7, 11), Math.PI, 5.5, 1.6);
      break;
    case "redo":
      pen.curve([p(23, 11), p(13, 11), p(6.5, 15), p(7.5, 21), p(15, 24)], { jitter: 0.4, width: 1.6 });
      pen.arrowHead(p(23, 11), 0, 5.5, 1.6);
      break;
    case "search":
      pen.loop(p(11, 11), 6.5, 6.5, { turns: 1.05, width: 1.6 });
      pen.line(16, 16, 22, 22, { width: 1.8, roughness: 0.4 });
      break;
    case "folder":
      pen.poly([p(3, 8), p(10, 8), p(12, 5), p(23, 5), p(23, 21), p(3, 21)], true, { width: 1.4, roughness: 0.4 });
      pen.line(3, 10, 23, 10, { width: 1, roughness: 0.3 });
      break;
    case "page":
    case "pdf":
      pen.poly([p(6, 4), p(17, 4), p(21, 8), p(21, 23), p(6, 23)], true, { width: 1.3, roughness: 0.4 });
      pen.line(17, 4, 17, 8, { width: 1, roughness: 0.2 });
      pen.line(17, 8, 21, 8, { width: 1, roughness: 0.2 });
      pen.line(9, 13, 17, 13, { width: 0.9, roughness: 0.2 });
      pen.line(9, 17, 15, 17, { width: 0.9, roughness: 0.2 });
      break;
    case "canvas":
      for (const [a, b, c, d] of [[4, 4, 10, 4], [16, 4, 22, 4], [22, 4, 22, 10], [22, 16, 22, 22], [22, 22, 16, 22], [10, 22, 4, 22], [4, 22, 4, 16], [4, 10, 4, 4]]) {
        pen.line(a, b, c, d, { width: 1.3, roughness: 0.3 });
      }
      pen.line(9, 15, 17, 11, { width: 1.1, roughness: 0.3 });
      break;
    case "plus":
      pen.line(13, 5, 13, 21, { width: 1.6, roughness: 0.4 });
      pen.line(5, 13, 21, 13, { width: 1.6, roughness: 0.4 });
      break;
    case "recenter":
      pen.loop(p(15, 15), 7.5, 7.5, { turns: 1.05, width: 1.5 });
      pen.line(15, 3, 15, 9, { width: 1.3, roughness: 0.3 });
      pen.line(15, 21, 15, 27, { width: 1.3, roughness: 0.3 });
      pen.line(3, 15, 9, 15, { width: 1.3, roughness: 0.3 });
      pen.line(21, 15, 27, 15, { width: 1.3, roughness: 0.3 });
      pen.loop(p(15, 15), 1.2, 1.2, { turns: 2, width: 1.6 });
      break;
    case "dogEar":
      pen.poly([p(5, 4), p(16, 4), p(22, 10), p(22, 23), p(5, 23)], true, { width: 1.3, roughness: 0.4 });
      pen.poly([p(16, 4), p(16, 10), p(22, 10)], false, { width: 1.2, roughness: 0.3 });
      break;
    case "dial":
      pen.loop(p(13, 13), 9, 9, { turns: 1.08, width: 1.4 });
      pen.line(13, 13, 17, 7, { width: 1.5, roughness: 0.3 });
      for (let k = 0; k < 5; k++) {
        const a = Math.PI * (0.8 + k * 0.35);
        pen.line(13 + Math.cos(a) * 11.5, 13 + Math.sin(a) * 11.5, 13 + Math.cos(a) * 13.5, 13 + Math.sin(a) * 13.5, { width: 1, roughness: 0.1 });
      }
      break;
    case "share":
      pen.poly([p(11, 12), p(7, 12), p(7, 26), p(23, 26), p(23, 12), p(19, 12)], false, { width: 1.4, roughness: 0.4 });
      pen.line(15, 19, 15, 4, { width: 1.5, roughness: 0.4 });
      pen.arrowHead(p(15, 4), -Math.PI / 2, 5, 1.5);
      break;
    case "trash":
      pen.line(6, 9, 24, 9, { width: 1.5, roughness: 0.4 });
      pen.poly([p(12, 9), p(12.5, 5.5), p(17.5, 5.5), p(18, 9)], false, { width: 1.2, roughness: 0.3 });
      pen.poly([p(8, 9), p(10, 26), p(20, 26), p(22, 9)], false, { width: 1.5, roughness: 0.4 });
      pen.line(13, 13, 13.5, 22, { width: 1, roughness: 0.3 });
      pen.line(17, 13, 16.5, 22, { width: 1, roughness: 0.3 });
      break;
    case "more":
      for (const x of [7, 15, 23]) pen.loop(p(x, 15), 1.6, 1.6, { turns: 2.2, width: 1.8 });
      break;
    case "back":
      pen.line(18, 11, 4, 11, { width: 1.5, roughness: 0.4 });
      pen.arrowHead(p(4, 11), Math.PI, 6, 1.5);
      break;
    case "settings":
      for (const [y, knob] of [[7, 17], [13, 8], [19, 14]]) {
        pen.line(4, y, 22, y, { width: 1.2, roughness: 0.4 });
        pen.loop(p(knob, y), 2.4, 2.4, { turns: 1.6, width: 1.5 });
      }
      break;
    case "importPage":
      pen.poly([p(5, 9), p(5, 23), p(21, 23), p(21, 9)], false, { width: 1.3, roughness: 0.4 });
      pen.line(9, 9, 5, 9, { width: 1.3, roughness: 0.3 });
      pen.line(17, 9, 21, 9, { width: 1.3, roughness: 0.3 });
      pen.line(13, 3, 13, 17, { width: 1.5, roughness: 0.3 });
      pen.arrowHead(p(13, 17), Math.PI / 2, 4.6, 1.5);
      break;
    case "newFolder":
      pen.poly([p(3, 8), p(10, 8), p(12, 5), p(23, 5), p(23, 21), p(3, 21)], true, { width: 1.4, roughness: 0.4 });
      pen.line(13, 10.5, 13, 18.5, { width: 1.4, roughness: 0.3 });
      pen.line(9, 14.5, 17, 14.5, { width: 1.4, roughness: 0.3 });
      break;
    case "picture":
      pen.poly([p(3, 5), p(23, 5), p(23, 21), p(3, 21)], true, { width: 1.4, roughness: 0.4 });
      pen.poly([p(5, 19), p(10, 12), p(13.5, 15.5), p(16.5, 12.5), p(21, 19)], false, { width: 1.1, roughness: 0.3 });
      pen.loop(p(17.5, 9), 1.7, 1.7, { turns: 1.6, width: 1.1 });
      break;
    case "sync":
      for (const [from, to] of [[198, 332], [18, 152]]) {
        const arc = [];
        for (let k = 0; k <= 8; k++) {
          const a = ((from + ((to - from) * k) / 8) * Math.PI) / 180;
          arc.push(p(13 + 8 * Math.cos(a), 13 + 8 * Math.sin(a)));
        }
        pen.curve(arc, { jitter: 0.4, width: 1.5 });
        pen.arrowHead(arc[arc.length - 1], (to * Math.PI) / 180 + Math.PI / 2, 4.6, 1.5);
      }
      break;
    default:
      throw new Error(`No Graphite icon named ${JSON.stringify(name)}`);
  }
}

const iconCache = new Map();

// GraphiteIcons.passes: seed "island:<name><seed>", 3x line wobble, every width 1.25x capped at 2.2.
export function iconPasses(name, { wobble = 1, accent = null, seed = "" } = {}) {
  const key = `${name}|${wobble}|${accent ?? ""}|${seed}`;
  let found = iconCache.get(key);
  if (found) return found;
  const pen = new SketchPen(`island:${name}${seed}`, { wobble, lineBoost });
  drawIcon(name, accent, pen);
  found = pen.passes.map((pass) => ({ ...pass, width: Math.min(2.2, pass.width * 1.25) }));
  if (iconCache.size >= 512) iconCache.clear();
  iconCache.set(key, found);
  return found;
}

// ChromeGlyph (InkMenuView.swift): a 30-unit box scaled to `size`, seeded "glyph:<seed>".
export const glyphKinds = ["paper-blank", "paper-ruled", "paper-grid", "paper-dotted", "newPage", "pages", "paste", "copy", "duplicate", "capture"];

export function glyphPasses(kind, size, seed, { wobble = 1 } = {}) {
  const pen = new SketchPen(`glyph:${seed}`, { wobble, lineBoost });
  const k = size / 30;
  const q = (x, y) => [x * k, y * k];
  const w = (width) => Math.min(2.2, width * 1.25) * k;
  const ln = (x1, y1, x2, y2, width, r) => pen.line(x1 * k, y1 * k, x2 * k, y2 * k, { width: w(width), roughness: r });
  const sheet = (x0, y0, x1, y1, width = 1.4) => pen.poly([q(x0, y0), q(x1, y0), q(x1, y1), q(x0, y1)], true, { width: w(width), roughness: 0.4 });
  const dot = (x, y, r = 0.7) => pen.loop(q(x, y), r * k, r * k, { turns: 2, width: w(1.3) });

  if (kind.startsWith("paper-")) {
    sheet(8, 5, 22, 25);
    const style = kind.slice(6);
    if (style === "ruled") for (const y of [10.5, 14.5, 18.5]) ln(10.5, y, 19.5, y, 0.9, 0.2);
    if (style === "grid") {
      for (const x of [12.7, 17.3]) ln(x, 6.5, x, 23.5, 0.8, 0.15);
      for (const y of [10, 15, 20]) ln(9.5, y, 20.5, y, 0.8, 0.15);
    }
    if (style === "dotted") for (const y of [9.5, 13.5, 17.5, 21.5]) for (const x of [11.5, 15, 18.5]) dot(x, y, 0.55);
    return pen.passes;
  }
  switch (kind) {
    case "newPage":
      pen.poly([q(7, 4), q(18, 4), q(23, 9), q(23, 26), q(7, 26)], true, { width: w(1.4), roughness: 0.4 });
      pen.poly([q(18, 4), q(18, 9), q(23, 9)], false, { width: w(1), roughness: 0.2 });
      ln(15, 12, 15, 21, 1.5, 0.3);
      ln(10.5, 16.5, 19.5, 16.5, 1.5, 0.3);
      break;
    case "pages":
      for (const [x, y] of [[6, 5], [16.5, 5], [6, 17], [16.5, 17]]) {
        pen.poly([q(x, y), q(x + 7.5, y), q(x + 7.5, y + 9.5), q(x, y + 9.5)], true, { width: w(1.2), roughness: 0.35 });
      }
      break;
    case "paste":
      pen.poly([q(11, 6.5), q(7, 6.5), q(7, 27), q(23, 27), q(23, 6.5), q(19, 6.5)], false, { width: w(1.4), roughness: 0.4 });
      pen.poly([q(11, 8.5), q(11, 4), q(19, 4), q(19, 8.5)], true, { width: w(1.2), roughness: 0.3 });
      ln(10.5, 14, 19.5, 14, 0.9, 0.2);
      ln(10.5, 18, 19.5, 18, 0.9, 0.2);
      ln(10.5, 22, 16.5, 22, 0.9, 0.2);
      break;
    case "copy":
      pen.poly([q(11, 8.5), q(11, 4), q(24, 4), q(24, 20), q(20, 20)], false, { width: w(1.2), roughness: 0.4 });
      sheet(6, 9, 19, 26);
      ln(9, 15, 16, 15, 0.9, 0.2);
      ln(9, 19, 14, 19, 0.9, 0.2);
      break;
    case "duplicate":
      pen.poly([q(10, 9), q(10, 4.5), q(25, 4.5), q(25, 19.5), q(21, 19.5)], false, { width: w(1.2), roughness: 0.4 });
      sheet(5, 10, 20, 25);
      ln(12.5, 13.5, 12.5, 21.5, 1.4, 0.3);
      ln(8.5, 17.5, 16.5, 17.5, 1.4, 0.3);
      break;
    case "capture":
      sheet(3, 6, 23, 21);
      pen.poly([q(5, 19), q(10, 12.5), q(13.5, 16), q(16.5, 13), q(21, 19)], false, { width: w(1.1), roughness: 0.3 });
      pen.loop(q(17.5, 9.8), 1.6 * k, 1.6 * k, { turns: 1.6, width: w(1.1) });
      ln(25.5, 20.5, 25.5, 28.5, 1.5, 0.3);
      ln(21.5, 24.5, 29.5, 24.5, 1.5, 0.3);
      break;
    default:
      throw new Error(`No chrome glyph ${JSON.stringify(kind)}`);
  }
  return pen.passes;
}

// PencilSwatch.passes: a hatched disc and a loop round its rim, centred in a (d + 8) box.
export function swatchPasses(center, r, seed, fillOpacity = 0.85) {
  const rng = new SketchRNG(seed);
  const step = Math.max(2.2, r / 4.2);
  const slant = -Math.PI / 4 + rng.jitter(0.15);
  const ux = Math.cos(slant), uy = Math.sin(slant), vx = -uy, vy = ux;
  const zig = [];
  let offset = -r + step * 0.6;
  let flip = false;
  while (offset < r - step * 0.4) {
    const half = Math.sqrt(Math.max(0, r * 0.86 * (r * 0.86) - offset * offset));
    const a = [center[0] + vx * offset - ux * half, center[1] + vy * offset - uy * half];
    const b = [center[0] + vx * offset + ux * half, center[1] + vy * offset + uy * half];
    if (flip) zig.push(b, a);
    else zig.push(a, b);
    flip = !flip;
    offset += step;
  }
  const fill = sketchCurve(zig, 0.5, 1, rng);
  const rim = sketchLoop(center, r, r, 1.2, rng, { turns: 1.12 });
  return [
    { points: fill, width: Math.max(1.6, r / 5), opacity: fillOpacity },
    { points: rim, width: 1.6, opacity: 0.95 },
  ];
}

// PencilPlusSwatch: an empty loop with a plus, in a (d + 8) box, graphiteSoft.
export function plusSwatchPasses(diameter, seed) {
  const r = diameter / 2, s = diameter + 8;
  const pen = new SketchPen(seed);
  const c = [s / 2, s / 2];
  pen.loop(c, r, r, { turns: 1.12, width: 1.4 });
  pen.line(c[0] - r * 0.45, c[1], c[0] + r * 0.45, c[1], { width: 1.5, roughness: 0.3 });
  pen.line(c[0], c[1] - r * 0.45, c[0], c[1] + r * 0.45, { width: 1.5, roughness: 0.3 });
  return pen.passes;
}

export const widthStrokeWeight = (width) => Math.min(9, 1.2 + width * 0.62);

// PencilWidthStroke: one rising stroke at the weight the width picks.
export function widthStrokePasses(width, height, weight, seed) {
  const rng = new SketchRNG(seed);
  const inset = weight / 2 + 2;
  const points = lineCurve([inset, height * 0.68], [width - inset, height * 0.32], 0.6, rng);
  return [{ points, width: weight, opacity: 0.95 }];
}

// DogEarCorner's pencil (BinderMarks.swift), in a w x h box.
export function dogEarPasses(w, h) {
  const pen = new SketchPen("dog-ear");
  pen.poly([[0, 0], [w * 0.17, h * 0.87], [w, h]], true, { width: 1.3, roughness: 0.4 });
  pen.line(w * 0.22, h * 0.5, w * 0.5, h * 0.82, { width: 0.8, roughness: 0.3 });
  pen.line(w * 0.26, h * 0.68, w * 0.42, h * 0.86, { width: 0.8, roughness: 0.3 });
  return pen.passes;
}

export const sheetFoldSize = 34;
export const tornEdgeInset = 8;

// GraphiteSheetArt.draw as data: fill outline, fold flap, pencil passes and tape strip for a w x h sheet.
export function sheetArt(w, h, seed, { tape = true, fold = true, wobble = 1 } = {}) {
  if (w <= 20 || h <= 20) return null;
  const pen = new SketchPen(seed, { wobble });
  const top = [];
  for (let x = 0; x <= w; x += 9) {
    const y = tornEdgeInset + pen.rng.jitter(2.4) + (pen.rng.unit() < 0.08 ? 3 : 0);
    top.push([x, y]);
  }
  if (top[top.length - 1][0] < w) top.push([w, tornEdgeInset + pen.rng.jitter(2.4)]);
  const f = fold ? sheetFoldSize : 0;
  const body = [...top, [w, h - f], [w - f, h], [0, h]];
  pen.raw(top, 1, 0.55);
  pen.line(w, tornEdgeInset, w, h - f, { width: 1.3, roughness: 0.6 });
  pen.line(0, tornEdgeInset, 0, h, { width: 1.3, roughness: 0.6 });
  pen.line(0, h, w - f, h, { width: 1.3, roughness: 0.6 });
  pen.line(6, h + 3, w - f - 2, h + 3, { width: 1.6, roughness: 0.15 });
  pen.line(w + 3, 14, w + 3, h - f - 2, { width: 1.6, roughness: 0.15 });
  let flap = null;
  if (fold) {
    const a = [w, h - f], b = [w - f, h], c = [w - f + 5, h - f + 5];
    flap = [a, b, c];
    pen.raw([a, c], 1.2, 0.8);
    pen.raw([c, b], 1.2, 0.8);
    pen.raw([a, b], 1.2, 0.8);
  }
  let strip = null;
  if (tape) {
    const tw = 104, th = 28;
    const angle = -3 + pen.rng.jitter(1);
    const left = [], right = [];
    for (let k = 0; k <= 6; k++) {
      const y = -th / 2 + (k * th) / 6;
      left.push([-tw / 2 + pen.rng.jitter(3.5), y]);
      right.push([tw / 2 + pen.rng.jitter(3.5), y]);
    }
    strip = {
      x: w / 2, y: -4, angle,
      points: [...left.reverse(), ...right],
      edges: [
        { points: [[-tw / 2 + 4, -th / 2], [tw / 2 - 4, -th / 2]], width: 0.9, opacity: 0.45 },
        { points: [[-tw / 2 + 4, th / 2], [tw / 2 - 4, th / 2]], width: 0.9, opacity: 0.45 },
      ],
    };
  }
  return { body, flap, passes: pen.passes, tape: strip };
}
