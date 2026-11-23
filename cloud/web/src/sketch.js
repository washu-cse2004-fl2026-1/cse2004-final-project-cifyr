// The Graphite prototype's pencil geometry (design-lab/2026-11-16/b-graphite): lines that bow, overshoot and go over
// themselves twice, from a seeded generator so a mark looks the same every time it's drawn.

export function hash(text) {
  let h = 2166136261;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

export function rng(seed) {
  let s = (typeof seed === "string" ? hash(seed) : seed) >>> 0 || 1;
  return () => {
    s ^= s << 13;
    s ^= s >>> 17;
    s ^= s << 5;
    return (s >>> 0) / 4294967296;
  };
}

const jit = (r, a) => (r() - 0.5) * 2 * a;
const f1 = (n) => Math.round(n * 10) / 10;

export function catmull(pts, closed = false) {
  if (pts.length < 2) return "";
  let d = `M${f1(pts[0][0])} ${f1(pts[0][1])}`;
  for (let i = 0; i < pts.length - 1; i++) {
    const p0 = pts[i - 1] || pts[i], p1 = pts[i], p2 = pts[i + 1], p3 = pts[i + 2] || p2;
    const c1 = [p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6];
    const c2 = [p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6];
    d += `C${f1(c1[0])} ${f1(c1[1])} ${f1(c2[0])} ${f1(c2[1])} ${f1(p2[0])} ${f1(p2[1])}`;
  }
  return closed ? `${d}Z` : d;
}

// One pass of a straight-ish line: bowed, ends jittered, a little overshoot.
export function lineD(x1, y1, x2, y2, r, k = 1, wobble = 1) {
  const W = wobble * k, len = Math.hypot(x2 - x1, y2 - y1) || 1;
  const dx = (x2 - x1) / len, dy = (y2 - y1) / len, nx = -dy, ny = dx;
  const off = (Math.min(len * 0.03, 2.4) + 0.25) * W;
  const os = Math.min(len * 0.025, 4) * Math.min(W, 1.5);
  const ax = x1 - dx * os * r() + jit(r, off * 0.6), ay = y1 - dy * os * r() + jit(r, off * 0.6);
  const bx = x2 + dx * os * r() + jit(r, off * 0.6), by = y2 + dy * os * r() + jit(r, off * 0.6);
  const bow = len * 0.011 * W * jit(r, 1);
  const c1 = [x1 + (x2 - x1) * 0.3 + nx * (bow + jit(r, off)), y1 + (y2 - y1) * 0.3 + ny * (bow + jit(r, off))];
  const c2 = [x1 + (x2 - x1) * 0.7 + nx * (bow + jit(r, off)), y1 + (y2 - y1) * 0.7 + ny * (bow + jit(r, off))];
  return `M${f1(ax)} ${f1(ay)}C${f1(c1[0])} ${f1(c1[1])} ${f1(c2[0])} ${f1(c2[1])} ${f1(bx)} ${f1(by)}`;
}

// A quick circling stroke that overlaps its start, like circling a word.
export function loopD(cx, cy, rx, ry, r, { turns = 1.1, a0, sq = 1, wobble = 1 } = {}) {
  const W = wobble, n = Math.max(22, Math.round((rx + ry) / 5));
  const start = a0 ?? -2.2 + jit(r, 0.5), ph1 = r() * 6, ph2 = r() * 6, tilt = jit(r, 0.03) * (W + 0.3);
  const pts = [];
  for (let i = 0; i <= n; i++) {
    const t = i / n, a = start + t * turns * Math.PI * 2;
    const w = 1 + W * (0.035 * Math.sin(2 * a + ph1) + 0.02 * Math.sin(3 * a + ph2)) + (t - 0.5) * 0.035 * (W + 0.2);
    const ca = Math.cos(a), sa = Math.sin(a);
    const x = Math.sign(ca) * Math.abs(ca) ** sq * rx * w, y = Math.sign(sa) * Math.abs(sa) ** sq * ry * w;
    pts.push([cx + x * Math.cos(tilt) - y * Math.sin(tilt), cy + x * Math.sin(tilt) + y * Math.cos(tilt)]);
  }
  return catmull(pts);
}

export function curveD(pts, r, j = 1, closed = false) {
  return catmull(pts.map((p) => [p[0] + jit(r, j), p[1] + jit(r, j)]), closed);
}

// A line gone over twice, the second pass lighter: how a designer draws.
export function pline(out, x1, y1, x2, y2, r, w = 1.5, k = 1) {
  out.push({ d: lineD(x1, y1, x2, y2, r, k), w, o: 0.95 });
  out.push({ d: lineD(x1, y1, x2, y2, r, k * 0.8), w: w * 0.7, o: 0.45 });
}

function ppoly(out, pts, r, w, closed, k) {
  const n = closed ? pts.length : pts.length - 1;
  for (let i = 0; i < n; i++) {
    const a = pts[i], b = pts[(i + 1) % pts.length];
    pline(out, a[0], a[1], b[0], b[1], r, w, k);
  }
}

function arrowHead(out, x, y, angle, size, r, w) {
  for (const s of [-1, 1]) {
    const a = angle + Math.PI - s * 0.45;
    out.push({ d: lineD(x, y, x + Math.cos(a) * size, y + Math.sin(a) * size, r, 0.5), w, o: 0.95 });
  }
}

// Icons on a 30-unit grid. Small marks need more relative jitter to read as drawn, so lines here wobble at 3x.
const K = 3;
export const icons = {
  stack(o, r) {
    ppoly(o, [[9, 6], [24, 6], [24, 23], [9, 23]], r, 1.5, true, 0.5 * K);
    pline(o, 6, 9, 6, 26, r, 1.3, 0.5 * K); pline(o, 6, 26, 21, 26, r, 1.3, 0.5 * K);
    pline(o, 13, 12, 21, 12, r, 1.1, 0.4 * K); pline(o, 13, 16, 19, 16, r, 1.1, 0.4 * K);
  },
  pen(o, r) {
    ppoly(o, [[7, 22], [20, 7], [24, 10], [11, 25]], r, 1.5, true, 0.4 * K);
    pline(o, 7, 22, 5, 27, r, 1.4, 0.3 * K); pline(o, 5, 27, 11, 25, r, 1.4, 0.3 * K);
    pline(o, 17, 10, 21, 13.5, r, 1.1, 0.3 * K);
  },
  pencil(o, r) {
    ppoly(o, [[8, 21], [20, 7], [24, 11], [12, 25]], r, 1.4, true, 0.4 * K);
    pline(o, 8, 21, 5, 27, r, 1.3, 0.3 * K); pline(o, 5, 27, 12, 25, r, 1.3, 0.3 * K);
    pline(o, 6.5, 24, 8.5, 25.5, r, 2, 0.2 * K);
    pline(o, 10, 23, 22, 9, r, 0.8, 0.3 * K);
  },
  marker(o, r) {
    ppoly(o, [[6, 19], [17, 8], [24, 15], [13, 26]], r, 1.5, true, 0.4 * K);
    ppoly(o, [[6, 19], [3, 25], [7, 27], [13, 26]], r, 1.3, false, 0.3 * K);
    pline(o, 14, 11, 21, 18, r, 1, 0.3 * K);
  },
  eraser(o, r) {
    ppoly(o, [[5, 18], [16, 7], [25, 16], [14, 27]], r, 1.5, true, 0.4 * K);
    pline(o, 9.5, 13.5, 18.5, 22.5, r, 1.2, 0.3 * K);
    pline(o, 14, 27, 26, 27, r, 1, 0.3 * K);
  },
  undo(o, r) {
    o.push({ d: curveD([[8, 12], [15, 8], [23, 11], [24, 19], [17, 24]], r, 0.5), w: 1.6, o: 0.95 });
    arrowHead(o, 8, 12, Math.PI * 1.05, 6, r, 1.6);
  },
  redo(o, r) {
    o.push({ d: curveD([[22, 12], [15, 8], [7, 11], [6, 19], [13, 24]], r, 0.5), w: 1.6, o: 0.95 });
    arrowHead(o, 22, 12, -Math.PI * 0.05, 6, r, 1.6);
  },
  plus(o, r) {
    pline(o, 15, 6, 15, 24, r, 1.6, 0.4 * K); pline(o, 6, 15, 24, 15, r, 1.6, 0.4 * K);
  },
  addPage(o, r) {
    ppoly(o, [[7, 4], [18, 4], [23, 9], [23, 26], [7, 26]], r, 1.3, true, 0.4 * K);
    pline(o, 18, 4, 18, 9, r, 1, 0.2 * K); pline(o, 18, 9, 23, 9, r, 1, 0.2 * K);
    pline(o, 15, 12, 15, 21, r, 1.4, 0.3 * K); pline(o, 10.5, 16.5, 19.5, 16.5, r, 1.4, 0.3 * K);
  },
  search(o, r) {
    o.push({ d: loopD(13, 13, 7, 7, r, { turns: 1.05 }), w: 1.6, o: 0.95 });
    pline(o, 18, 18, 25, 25, r, 1.8, 0.4 * K);
  },
  sheet(o, r) {
    ppoly(o, [[7, 4], [18, 4], [23, 9], [23, 26], [7, 26]], r, 1.3, true, 0.4 * K);
    pline(o, 18, 4, 18, 9, r, 1, 0.2 * K); pline(o, 18, 9, 23, 9, r, 1, 0.2 * K);
    pline(o, 10, 14, 19, 14, r, 0.9, 0.2 * K); pline(o, 10, 18, 17, 18, r, 0.9, 0.2 * K); pline(o, 10, 22, 18, 22, r, 0.9, 0.2 * K);
  },
  canvas(o, r) {
    for (const [a, b, c, d] of [[4, 4, 10, 4], [20, 4, 26, 4], [26, 4, 26, 10], [26, 20, 26, 26], [26, 26, 20, 26], [10, 26, 4, 26], [4, 26, 4, 20], [4, 10, 4, 4]]) {
      pline(o, a, b, c, d, r, 1.3, 0.3 * K);
    }
    pline(o, 10, 17, 20, 12, r, 1.1, 0.3 * K);
  },
  folder(o, r) {
    ppoly(o, [[3, 9], [11, 9], [13, 6], [27, 6], [27, 24], [3, 24]], r, 1.4, true, 0.4 * K);
    pline(o, 3, 12, 27, 12, r, 1, 0.3 * K);
  },
  folderOpen(o, r) {
    ppoly(o, [[3, 9], [11, 9], [13, 6], [25, 6], [25, 11]], r, 1.3, false, 0.4 * K);
    ppoly(o, [[3, 9], [3, 24], [23, 24], [28, 12], [8, 12], [3, 24]], r, 1.4, false, 0.4 * K);
  },
  people(o, r) {
    o.push({ d: loopD(11, 10, 4, 4.5, r, { turns: 1.08 }), w: 1.4, o: 0.95 });
    o.push({ d: curveD([[3, 25], [5, 18], [11, 16], [17, 18], [19, 25]], r, 0.4), w: 1.4, o: 0.95 });
    o.push({ d: loopD(21, 11, 3.4, 3.8, r, { turns: 1.08 }), w: 1.2, o: 0.8 });
    o.push({ d: curveD([[19.5, 17], [24, 17.5], [27, 21], [27.5, 25]], r, 0.4), w: 1.2, o: 0.8 });
  },
  door(o, r) {
    ppoly(o, [[13, 5], [5, 5], [5, 25], [13, 25]], r, 1.4, false, 0.4 * K);
    pline(o, 11, 15, 25, 15, r, 1.5, 0.4 * K);
    arrowHead(o, 25, 15, 0, 5, r, 1.5);
  },
  chevron(o, r) {
    pline(o, 11, 8, 19, 15, r, 1.6, 0.3 * K); pline(o, 19, 15, 11, 22, r, 1.6, 0.3 * K);
  },
  back(o, r) {
    pline(o, 24, 15, 7, 15, r, 1.6, 0.4 * K);
    arrowHead(o, 7, 15, Math.PI, 6, r, 1.6);
  },
  lock(o, r) {
    ppoly(o, [[7, 14], [23, 14], [23, 26], [7, 26]], r, 1.4, true, 0.4 * K);
    o.push({ d: curveD([[10, 14], [10, 7], [15, 5], [20, 7], [20, 14]], r, 0.3), w: 1.4, o: 0.95 });
  },
  zoomIn(o, r) {
    o.push({ d: loopD(13, 13, 7.5, 7.5, r, { turns: 1.05 }), w: 1.5, o: 0.95 });
    pline(o, 19, 19, 25, 25, r, 1.8, 0.3 * K);
    pline(o, 13, 9.5, 13, 16.5, r, 1.2, 0.2 * K); pline(o, 9.5, 13, 16.5, 13, r, 1.2, 0.2 * K);
  },
  zoomOut(o, r) {
    o.push({ d: loopD(13, 13, 7.5, 7.5, r, { turns: 1.05 }), w: 1.5, o: 0.95 });
    pline(o, 19, 19, 25, 25, r, 1.8, 0.3 * K);
    pline(o, 9.5, 13, 16.5, 13, r, 1.2, 0.2 * K);
  },
};

const iconCache = new Map();

// The strokes of an icon, the same every time for the same name and seed.
export function iconStrokes(name, seed = "") {
  const key = `${name}|${seed}`;
  if (!iconCache.has(key)) {
    const out = [];
    const draw = icons[name];
    if (draw) draw(out, rng(`icon:${name}${seed}`));
    iconCache.set(key, out.map((s) => ({ ...s, w: Math.min(2.2, s.w * 1.2) })));
  }
  return iconCache.get(key);
}

// The pencil outline of a pill (the island's border) of width w and height h, drawn twice.
export function pillStrokes(w, h, seed = "island") {
  const r = rng(seed);
  const rr = h / 2 - 4;
  const top = w - 2 * rr - 8, arc = Math.PI * rr, per = 2 * top + 2 * arc;
  const pts = [];
  const n = 40;
  for (let i = 0; i <= n + 3; i++) {
    const s = ((i / n) % 1) * per;
    let x, y;
    if (s < top) { x = rr + 4 + s; y = 5; }
    else if (s < top + arc) { const a = -Math.PI / 2 + (s - top) / rr; x = w - rr - 4 + Math.cos(a) * rr; y = h / 2 + Math.sin(a) * rr; }
    else if (s < 2 * top + arc) { x = w - rr - 4 - (s - top - arc); y = h - 5; }
    else { const a = Math.PI / 2 + (s - 2 * top - arc) / rr; x = rr + 4 + Math.cos(a) * rr; y = h / 2 + Math.sin(a) * rr; }
    pts.push([x, y]);
  }
  const out = [{ d: curveD(pts, r, 0.9), w: 1.8, o: 0.95 }, { d: curveD(pts.slice(2, 20), r, 1.4), w: 1.1, o: 0.45 }];
  pline(out, rr + 10, h - 2, w - rr - 4, h - 2.5, r, 1.4, 0.8);
  const fill = `M${rr + 4} 5H${w - rr - 4}A${rr} ${rr} 0 0 1 ${w - rr - 4} ${h - 5}H${rr + 4}A${rr} ${rr} 0 0 1 ${rr + 4} 5Z`;
  return { fill, strokes: out };
}

// A torn sheet (the switcher's paper): torn top edge, drawn sides and a weight line instead of a shadow.
export function sheetArt(w, h, seed = "sheet", { fold = true, tape = true } = {}) {
  const r = rng(seed);
  const top = [];
  for (let x = 0; x <= w; x += 9) top.push([x, 8 + jit(r, 2.4) + (r() < 0.08 ? 3 : 0)]);
  if (top[top.length - 1][0] < w) top.push([w, 8]);
  const f = fold ? 30 : 0;
  const body = [...top, [w, h - f], [w - f, h], [0, h]];
  const fill = `M${body.map((p) => p.map(f1).join(" ")).join("L")}Z`;
  const strokes = [{ d: `M${top.map((p) => p.map(f1).join(" ")).join("L")}`, w: 1, o: 0.55 }];
  pline(strokes, w, 8, w, h - f, r, 1.3, 0.6);
  pline(strokes, 0, 8, 0, h, r, 1.3, 0.6);
  pline(strokes, 0, h, w - f, h, r, 1.3, 0.6);
  pline(strokes, 6, h + 3, w - f - 2, h + 3, r, 1.6, 0.15);
  pline(strokes, w + 3, 14, w + 3, h - f - 2, r, 1.6, 0.15);
  const foldPath = f ? `M${w} ${h - f}L${w - f} ${h}L${w - f + 5} ${h - f + 5}Z` : null;
  if (f) {
    strokes.push({ d: `M${w} ${h - f}L${w - f + 5} ${h - f + 5}`, w: 1.2, o: 0.8 });
    strokes.push({ d: `M${w - f + 5} ${h - f + 5}L${w - f} ${h}`, w: 1.2, o: 0.8 });
  }
  let tapePath = null;
  if (tape) {
    const tw = 104, th = 28;
    const left = [], right = [];
    for (let k = 0; k <= 6; k++) {
      const y = -th / 2 + (k * th) / 6;
      left.push([-tw / 2 + jit(r, 3.5), y]);
      right.push([tw / 2 + jit(r, 3.5), y]);
    }
    tapePath = { d: `M${[...left.reverse(), ...right].map((p) => p.map(f1).join(" ")).join("L")}Z`, x: w / 2, y: -2, angle: -3 + jit(r, 1) };
  }
  return { fill, strokes, foldPath, tape: tapePath };
}

// An underline gone over twice, for headings and the current row.
export function underline(w, seed) {
  const out = [];
  pline(out, 2, 4, Math.max(4, w * 0.96), 3, rng(`ul:${seed}`), 1.2, 0.5);
  return out;
}
