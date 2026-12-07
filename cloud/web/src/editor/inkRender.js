// Page ink drawn the way PencilKit draws stored strokes, calibrated against PKDrawing.image on macOS (scratchpad
// inkcmp): force is already baked into a point's size, a pen or monoline lays down 2 x size - 4 points, a pencil
// about 1.6 x size + 0.6 with tooth, and a marker is a chisel 0.98 x 0.47 of its size turned by the azimuth, laid
// down flat and translucent with soft edges.

import { points } from "../ink.js";
import { SketchRNG } from "../graphite/rng.js";

const identity = [1, 0, 0, 1, 0, 0];

// How wide each ink lays down at a point (the marker's figure is its chisel's long side).
export function inkWidth(ink, point) {
  const size = Math.max(point.width, 0);
  if (ink === "pencil" || ink === "crayon") return 1.6 * size + 0.6;
  if (ink === "marker" || ink === "watercolor") return 0.98 * size;
  return Math.max(0.15, 2 * size - 4);
}

// PencilKit lays a marker down at a little under its color's alpha.
export const markerOpacity = 0.935;

// The point sizes PencilKit stores for a tool width, read from the iPad's own drawings (clusters at 2.79, 3.23, 3.84
// and 4.96 for the 2, 3.5, 6 and 12 widths), so the web's strokes draw on the iPad the way its own do.
const penSizes = [[2, 2.79], [3.5, 3.23], [6, 3.84], [12, 4.96]];
export function penPointSize(width) {
  const t = penSizes;
  const segment = width <= t[1][0] ? 0 : width <= t[2][0] ? 1 : 2;
  const [w0, s0] = t[segment], [w1, s1] = t[segment + 1];
  return Math.max(2.1, Math.round((s0 + ((width - w0) * (s1 - s0)) / (w1 - w0)) * 100) / 100);
}

// A highlighter at 12.25 (3.5 x the 3.5 pen) stores 30.18 on the iPad.
export const markerPointSize = (toolWidth) => Math.round(toolWidth * (30.18 / 12.25) * 100) / 100;

// PencilKit's control points are a uniform cubic B-spline with clamped ends: the curve starts and ends on the
// first and last points but only passes near the ones between ((P0 + 4 P1 + P2) / 6 at a knot), so a sparse stroke
// comes out rounder than a line through its points. Resampled about every `step` page points.
export function bspline(list, step = 1.6, carry = (a) => a) {
  if (list.length <= 1) return list.slice();
  const q = [list[0], list[0], ...list, list[list.length - 1], list[list.length - 1]];
  const out = [];
  const at = (p0, p1, p2, p3, t) => {
    const t2 = t * t, t3 = t2 * t, u = 1 - t;
    const b0 = (u * u * u) / 6, b1 = (3 * t3 - 6 * t2 + 4) / 6, b2 = (-3 * t3 + 3 * t2 + 3 * t + 1) / 6, b3 = t3 / 6;
    return [b0 * p0.x + b1 * p1.x + b2 * p2.x + b3 * p3.x, b0 * p0.y + b1 * p1.y + b2 * p2.y + b3 * p3.y];
  };
  for (let i = 0; i + 3 < q.length; i++) {
    const p0 = q[i], p1 = q[i + 1], p2 = q[i + 2], p3 = q[i + 3];
    // Measured along the curve: at the clamped ends the control points coincide while the curve still moves.
    let len = 0;
    let prev = at(p0, p1, p2, p3, 0);
    for (let k = 1; k <= 4; k++) {
      const next = at(p0, p1, p2, p3, k / 4);
      len += Math.hypot(next[0] - prev[0], next[1] - prev[1]);
      prev = next;
    }
    const n = Math.max(1, Math.ceil(len / step));
    for (let k = 0; k < n; k++) {
      const t = k / n;
      const [x, y] = at(p0, p1, p2, p3, t);
      out.push({ ...carry(p1, p2, t), x, y });
    }
  }
  out.push({ ...list[list.length - 1] });
  return out;
}

const lerp = (a, b, t) => a + (b - a) * t;

// The spline as samples carrying the ink's radius and opacity.
export function splined(list, ink, step = 1.6) {
  return bspline(list, step, (a, b, t) => ({ width: lerp(a.width, b.width, t), opacity: lerp(a.opacity, b.opacity, t) }))
    .map((p) => ({ x: p.x, y: p.y, r: inkWidth(ink, p) / 2, o: p.opacity }));
}

// The outline of a variable-width stroke as one path: a disc at every sample and the tangent quad between each
// pair, all wound the same way so a nonzero fill is their union.
export function outlinePath(samples, path = new Path2D()) {
  for (let i = 0; i < samples.length; i++) {
    const a = samples[i];
    path.moveTo(a.x + a.r, a.y);
    path.arc(a.x, a.y, a.r, 0, Math.PI * 2, false);
    if (i === 0) continue;
    const b = samples[i - 1];
    const dx = a.x - b.x, dy = a.y - b.y, d = Math.hypot(dx, dy);
    if (d < 1e-6 || d <= Math.abs(a.r - b.r)) continue;
    const ux = dx / d, uy = dy / d;
    // Tangent offsets for two circles of different radii.
    const c = (b.r - a.r) / d, s = Math.sqrt(Math.max(0, 1 - c * c));
    const n1x = ux * c - uy * s, n1y = uy * c + ux * s;
    const n2x = ux * c + uy * s, n2y = uy * c - ux * s;
    const quad = [
      [b.x + n1x * b.r, b.y + n1y * b.r], [a.x + n1x * a.r, a.y + n1y * a.r],
      [a.x + n2x * a.r, a.y + n2y * a.r], [b.x + n2x * b.r, b.y + n2y * b.r],
    ];
    let area = 0;
    for (let k = 0; k < 4; k++) {
      const [x1, y1] = quad[k], [x2, y2] = quad[(k + 1) % 4];
      area += x1 * y2 - x2 * y1;
    }
    if (area < 0) quad.reverse();
    path.moveTo(quad[0][0], quad[0][1]);
    for (let k = 1; k < 4; k++) path.lineTo(quad[k][0], quad[k][1]);
    path.closePath();
  }
  return path;
}

function maskPath(mask) {
  const path = new Path2D();
  for (const [op, ...v] of mask) {
    if (op === "M") path.moveTo(v[0], v[1]);
    else if (op === "L") path.lineTo(v[0], v[1]);
    else if (op === "Q") path.quadraticCurveTo(v[0], v[1], v[2], v[3]);
    else if (op === "C") path.bezierCurveTo(v[0], v[1], v[2], v[3], v[4], v[5]);
    else if (op === "Z") path.closePath();
  }
  return path;
}

// The chisel's outline at one sample: a rounded rectangle, long side across the azimuth.
function nibPath(path, x, y, size, azimuth) {
  const a = (0.98 * size) / 2, b = (0.47 * size) / 2, r = Math.min(b * 0.9, 0.2 * size);
  const ux = Math.cos(azimuth), uy = -Math.sin(azimuth), vx = Math.sin(azimuth), vy = Math.cos(azimuth);
  const pts = [];
  const corner = (cx, cy, start) => {
    for (let k = 0; k <= 3; k++) {
      const t = start + (k / 3) * (Math.PI / 2);
      pts.push([cx + Math.cos(t) * r, cy + Math.sin(t) * r]);
    }
  };
  corner(a - r, b - r, 0);
  corner(-(a - r), b - r, Math.PI / 2);
  corner(-(a - r), -(b - r), Math.PI);
  corner(a - r, -(b - r), (3 * Math.PI) / 2);
  path.moveTo(x + pts[0][0] * ux + pts[0][1] * vx, y + pts[0][0] * uy + pts[0][1] * vy);
  for (let i = 1; i < pts.length; i++) path.lineTo(x + pts[i][0] * ux + pts[i][1] * vx, y + pts[i][0] * uy + pts[i][1] * vy);
  path.closePath();
}

// Where a marker's nib is stamped: along the spline, filled in so no two stamps sit further apart than a fraction of
// the nib's short side. Without the fill, a sparse stroke (a straight highlight is often two points) left only its
// ends, since parametric samples bunch up and spread out along a segment.
export function markerStamps(list) {
  const minSize = list.reduce((m, p) => Math.min(m, Math.max(p.width, 0.5)), Infinity);
  const step = Math.max(0.5, 0.12 * minSize);
  const curve = bspline(list, step, (a, b, t) => ({ width: lerp(a.width, b.width, t), azimuth: a.azimuth }));
  const out = [];
  for (let i = 0; i < curve.length; i++) {
    const p = curve[i];
    const prev = out[out.length - 1];
    if (prev) {
      const gap = Math.hypot(p.x - prev.x, p.y - prev.y);
      for (let k = 1; k < Math.ceil(gap / step); k++) {
        const t = (k * step) / gap;
        out.push({ ...prev, x: lerp(prev.x, p.x, t), y: lerp(prev.y, p.y, t), width: lerp(prev.width, p.width ?? prev.width, t) });
      }
    }
    out.push({ ...p, width: p.width ?? prev?.width ?? minSize });
  }
  return out;
}

// A marker as its nib dragged along the spline: stamps close enough together that their union is the swath.
export function markerPath(list, path = new Path2D()) {
  for (const p of markerStamps(list)) nibPath(path, p.x, p.y, Math.max(p.width, 0.5), p.azimuth ?? 0);
  return path;
}

// Strokes never change in place, so each one's outline is built once.
const prepared = new WeakMap();

export function prepareStroke(stroke) {
  let found = prepared.get(stroke);
  if (found) return found;
  const list = points(stroke);
  const marker = stroke.ink === "marker" || stroke.ink === "watercolor";
  const samples = marker ? [] : splined(list, stroke.ink);
  const opacity = list.length ? list.reduce((sum, p) => sum + p.opacity, 0) / list.length : 1;
  let path = null, core = null;
  if (typeof Path2D !== "undefined" && list.length) {
    if (marker) {
      const azimuths = Array.isArray(stroke.points.azimuth) ? stroke.points.azimuth : null;
      path = markerPath(list.map((p, i) => ({ ...p, azimuth: azimuths ? azimuths[i] : stroke.points.azimuth ?? 0 })));
    } else {
      if (stroke.ink === "pencil") {
        // A pencil's edge is ragged where the graphite catches the tooth.
        const rng = new SketchRNG(`pencil:${stroke.id}`);
        path = outlinePath(samples.map((p) => ({ ...p, r: p.r * (0.88 + 0.22 * rng.unit()) })));
        core = outlinePath(samples.map((p) => ({ ...p, r: p.r * 0.7 })));
      } else {
        path = outlinePath(samples);
      }
    }
  }
  found = { samples, path, core, opacity, mask: stroke.mask?.length && typeof Path2D !== "undefined" ? maskPath(stroke.mask) : null };
  prepared.set(stroke, found);
  return found;
}

export const rgba = (color, alpha = color[3]) =>
  `rgba(${Math.round(color[0] * 255)}, ${Math.round(color[1] * 255)}, ${Math.round(color[2] * 255)}, ${alpha})`;

// The tooth a pencil stroke shows: paper specks knocked out of the graphite, in page points.
let pencilGrain;
function pencilTooth(ctx) {
  if (pencilGrain === undefined) {
    pencilGrain = null;
    if (typeof document !== "undefined" && typeof ImageData !== "undefined") {
      const size = 96;
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = size;
      const c = canvas.getContext?.("2d");
      if (c) {
        const rng = new SketchRNG("pencil-tooth");
        const data = new Uint8ClampedArray(size * size * 4);
        for (let j = 0; j < size; j++) for (let i = 0; i < size; i++) {
          const streak = 0.5 + 0.5 * Math.sin(i * 0.7 + j * 1.3 + rng.unit() * 2);
          const n = rng.unit();
          // Mostly graphite, with specks of paper showing where the tooth stands up.
          const keep = Math.min(1, Math.max(0.25, 0.72 + 0.3 * n + 0.08 * streak - (n < 0.1 ? 0.45 : 0)));
          data[(j * size + i) * 4 + 3] = Math.round(keep * 255);
        }
        c.putImageData(new ImageData(data, size, size), 0, 0);
        pencilGrain = canvas;
      }
    }
  }
  return pencilGrain ? ctx.createPattern(pencilGrain, "repeat") : null;
}

const translucent = (stroke) => stroke.ink === "marker" || stroke.ink === "watercolor" || stroke.ink === "pencil" || stroke.color[3] < 0.999;

/**
 * Draws one stroke in page points onto ctx (whose transform maps page points to pixels).
 * `scratch()` returns a context the size of ctx's canvas for inks laid down as one layer.
 */
export function drawStroke(ctx, stroke, { scratch = null, tint = null, alpha = 1 } = {}) {
  const prep = prepareStroke(stroke);
  if (!prep.path) return;
  const t = stroke.transform ?? identity;
  const color = tint ?? stroke.color;
  const marker = stroke.ink === "marker" || stroke.ink === "watercolor";
  const inkAlpha = (tint ? 1 : stroke.color[3]) * Math.min(1, prep.opacity) * alpha * (marker ? markerOpacity : 1);
  const layer = translucent(stroke) && scratch ? scratch() : null;
  const target = layer ?? ctx;
  target.save();
  if (layer) target.setTransform(ctx.getTransform());
  target.transform(t[0], t[1], t[2], t[3], t[4], t[5]);
  if (prep.mask) target.clip(prep.mask);
  target.fillStyle = rgba(color, layer ? 1 : inkAlpha);
  target.fill(prep.path, "nonzero");
  if (layer && stroke.ink === "pencil") {
    // Graphite solid down the middle, the paper's tooth showing only along the edges.
    const tooth = pencilTooth(target);
    if (tooth) {
      target.globalCompositeOperation = "destination-in";
      target.fillStyle = tooth;
      target.fill(prep.path, "nonzero");
      target.globalCompositeOperation = "source-over";
      target.fillStyle = rgba(color, 1);
      target.fill(prep.core, "nonzero");
    }
  }
  target.restore();
  if (layer) {
    const m = ctx.getTransform();
    const pixels = Math.hypot(m.a, m.b);
    const blur = marker && pixels > 0.3 ? pixels : 0;
    // Only the stroke's own box goes through the compositor: a full-page blur per highlight cost seconds on big pages.
    const box = pixelBox(m, strokeBox(stroke), blur * 3 + 2, layer.canvas.width, layer.canvas.height);
    if (box) {
      ctx.save();
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.globalAlpha = inkAlpha;
      // A marker darkens what it crosses, the way PencilKit's marker overlaps, and its edges are soft.
      if (marker) {
        ctx.globalCompositeOperation = "multiply";
        if (blur) ctx.filter = `blur(${blur.toFixed(2)}px)`;
      }
      ctx.drawImage(layer.canvas, box.x, box.y, box.width, box.height, box.x, box.y, box.width, box.height);
      ctx.restore();
      layer.save();
      layer.setTransform(1, 0, 0, 1, 0, 0);
      layer.clearRect(box.x, box.y, box.width, box.height);
      layer.restore();
    }
  }
}

// A stroke's box in page points, wide enough for any ink's nib (a pencil lays down 1.6 times its size).
export function strokeBox(stroke) {
  const { bounds, widest, scale } = placed(stroke);
  const pad = widest * scale * 0.6 + 2;
  return { x: bounds.x - pad, y: bounds.y - pad, width: bounds.width + 2 * pad, height: bounds.height + 2 * pad };
}

// A page-point box through the canvas transform, as whole pixels clamped to the canvas; null when off it.
export function pixelBox(m, box, pad, width, height) {
  const xs = [], ys = [];
  for (const [x, y] of [[box.x, box.y], [box.x + box.width, box.y], [box.x, box.y + box.height], [box.x + box.width, box.y + box.height]]) {
    xs.push(m.a * x + m.c * y + m.e);
    ys.push(m.b * x + m.d * y + m.f);
  }
  const x0 = Math.max(0, Math.floor(Math.min(...xs) - pad)), y0 = Math.max(0, Math.floor(Math.min(...ys) - pad));
  const x1 = Math.min(width, Math.ceil(Math.max(...xs) + pad)), y1 = Math.min(height, Math.ceil(Math.max(...ys) + pad));
  return x1 > x0 && y1 > y0 ? { x: x0, y: y0, width: x1 - x0, height: y1 - y0 } : null;
}

// How to bring a page's ink canvas from what it shows to `after`: lay new strokes on top, repaint only the box
// around what changed (an erase, an undo, a move), or repaint it all when most of the page changed.
export function repaintPlan(before, after, pageArea = Infinity) {
  if (!before) return { kind: "full" };
  if (after.length >= before.length && before.every((s, i) => after[i] === s)) return { kind: "append", from: before.length };
  const was = new Set(before), now = new Set(after);
  const changed = [...before.filter((s) => !now.has(s)), ...after.filter((s) => !was.has(s))];
  if (!changed.length) return { kind: "rect", rect: null };
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const s of changed) {
    const b = strokeBox(s);
    x0 = Math.min(x0, b.x); y0 = Math.min(y0, b.y);
    x1 = Math.max(x1, b.x + b.width); y1 = Math.max(y1, b.y + b.height);
  }
  const rect = { x: x0, y: y0, width: x1 - x0, height: y1 - y0 };
  if (rect.width * rect.height > pageArea * 0.6) return { kind: "full" };
  return { kind: "rect", rect };
}

export const boxesMeet = (a, b) => a.x <= b.x + b.width && a.x + a.width >= b.x && a.y <= b.y + b.height && a.y + a.height >= b.y;

// A scratch-canvas factory matched to `canvas`, for drawStroke's layered inks.
export function scratchFor(canvas) {
  let scratch = null;
  return () => {
    if (typeof document === "undefined") return null;
    if (!scratch) scratch = document.createElement("canvas");
    if (scratch.width !== canvas.width) scratch.width = canvas.width;
    if (scratch.height !== canvas.height) scratch.height = canvas.height;
    return scratch.getContext("2d");
  };
}

// Placed points (after the transform), bounds and widest pen, worked out once per stroke.
const placedCache = new WeakMap();

export function placed(stroke) {
  let found = placedCache.get(stroke);
  if (found) return found;
  const [a, b, c, d, tx, ty] = stroke.transform ?? identity;
  const list = points(stroke).map((p) => ({ x: a * p.x + c * p.y + tx, y: b * p.x + d * p.y + ty, w: p.width, t: p.t, force: p.force }));
  const box = { minX: Infinity, minY: Infinity, maxX: -Infinity, maxY: -Infinity };
  let widest = 0;
  for (const p of list) {
    box.minX = Math.min(box.minX, p.x); box.maxX = Math.max(box.maxX, p.x);
    box.minY = Math.min(box.minY, p.y); box.maxY = Math.max(box.maxY, p.y);
    widest = Math.max(widest, p.w);
  }
  const scale = Math.max(Math.hypot(a, b), 1e-6);
  const pad = (widest * scale) / 2;
  const bounds = { x: box.minX - pad, y: box.minY - pad, width: box.maxX - box.minX + 2 * pad, height: box.maxY - box.minY + 2 * pad };
  found = { list, box, bounds, scale, widest };
  placedCache.set(stroke, found);
  return found;
}

// Whether a disc at (x, y) of `radius` touches the stroke, in page points.
export function hitsStroke(stroke, x, y, radius) {
  const { list, box, scale } = placed(stroke);
  if (list.length === 0) return false;
  if (x < box.minX - radius - 20 || x > box.maxX + radius + 20 || y < box.minY - radius - 20 || y > box.maxY + radius + 20) return false;
  const reach = (w) => radius + (w * scale) / 2;
  if (list.length === 1) return Math.hypot(list[0].x - x, list[0].y - y) <= reach(list[0].w);
  for (let i = 1; i < list.length; i++) {
    const p = list[i - 1], q = list[i];
    const dx = q.x - p.x, dy = q.y - p.y;
    const len2 = dx * dx + dy * dy;
    const k = len2 === 0 ? 0 : Math.max(0, Math.min(1, ((x - p.x) * dx + (y - p.y) * dy) / len2));
    if (Math.hypot(p.x + k * dx - x, p.y + k * dy - y) <= reach(Math.max(p.w, q.w))) return true;
  }
  return false;
}
