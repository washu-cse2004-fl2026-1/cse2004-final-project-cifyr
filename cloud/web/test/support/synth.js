// Synthesized strokes for gesture tests, after Etch/Services/InkGestureSynthesizer.swift: points are timed at a
// steady speed (points per second) the way a hand moves, so duration-based classifiers see real timings.

import { makeStroke } from "../../src/ink.js";
import { SketchRNG } from "../../src/graphite/rng.js";

export function timed(points, { start = 0, pointsPerSecond = 700 } = {}) {
  let t = start;
  return points.map((p, i) => {
    if (i > 0) t += Math.hypot(p.x - points[i - 1].x, p.y - points[i - 1].y) / pointsPerSecond;
    return { ...p, t };
  });
}

export function stroke(points, { id, width = 3.23, color = [0.07, 0.07, 0.07, 1], ...timing } = {}) {
  const pts = timed(points, timing).map((p) => ({ x: p.x, y: p.y, t: p.t, width, force: 1 }));
  return makeStroke({ ink: "pen", color, points: pts, id });
}

export const durationOf = (s) => {
  const t = s.points.t;
  return Array.isArray(t) ? t[t.length - 1] - t[0] : 0;
};

// InkGestureSynthesizer.loop: around a rect, padded, with a small gap and wobble.
export function loopAround(rect, { padding = 16, gapFraction = 0.04, wobble = 0.08, seed = "3", ...rest } = {}) {
  const rng = new SketchRNG(seed);
  const cx = rect.x + rect.width / 2, cy = rect.y + rect.height / 2;
  const rx = rect.width / 2 + padding, ry = rect.height / 2 + padding;
  const sweep = 2 * Math.PI * (1 - gapFraction);
  const pts = [];
  for (let i = 0; i <= 72; i++) {
    const t = i / 72;
    const angle = -Math.PI * 0.6 - sweep * t;
    const radial = 1 + rng.jitter(wobble) * 0.5 + Math.sin(t * Math.PI * 3) * wobble * 0.5;
    pts.push({ x: cx + Math.cos(angle) * rx * radial, y: cy + Math.sin(angle) * ry * radial });
  }
  return stroke(pts, { pointsPerSecond: 700, ...rest });
}

export const line = (from, to, options = {}) => {
  const n = Math.max(2, Math.ceil(Math.hypot(to.x - from.x, to.y - from.y) / 4));
  return stroke(Array.from({ length: n + 1 }, (_, i) => ({ x: from.x + ((to.x - from.x) * i) / n, y: from.y + ((to.y - from.y) * i) / n })), { pointsPerSecond: 400, ...options });
};

// A word-ish row of handwriting: small arches along a line.
export function writing(x, y, length = 160, { id, start = 0 } = {}) {
  const pts = [];
  for (let i = 0; i <= length; i += 2) pts.push({ x: x + i, y: y + Math.sin(i / 6) * 12 });
  return stroke(pts, { id, start, pointsPerSecond: 300 });
}

// A quick zigzag back and forth across a rect, `passes` times.
export function zigzag(rect, passes, { duration = 0.5, ...rest } = {}) {
  const pts = [];
  for (let k = 0; k <= passes; k++) {
    const x = rect.x + (rect.width * k) / passes;
    const y = k % 2 ? rect.y + rect.height : rect.y;
    if (pts.length) {
      const prev = pts[pts.length - 1];
      for (let s = 1; s <= 8; s++) pts.push({ x: prev.x + ((x - prev.x) * s) / 8, y: prev.y + ((y - prev.y) * s) / 8 });
    } else {
      pts.push({ x, y });
    }
  }
  let total = 0;
  for (let i = 1; i < pts.length; i++) total += Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
  return stroke(pts, { pointsPerSecond: total / duration, ...rest });
}

export function circle(cx, cy, r, options = {}) {
  const pts = Array.from({ length: 49 }, (_, i) => {
    const a = (i / 48) * Math.PI * 2 * 0.98 - Math.PI / 2;
    return { x: cx + Math.cos(a) * r, y: cy + Math.sin(a) * r };
  });
  return stroke(pts, { pointsPerSecond: 600, ...options });
}

export const tap = (x, y, options = {}) => stroke([{ x, y }, { x: x + 0.5, y: y + 0.5 }], { pointsPerSecond: 100, ...options });
