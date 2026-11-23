// GraphiteSketch and SketchPen from Etch/Design/Graphite/GraphiteSketch.swift, line for line, so a seed draws the
// same wobble as on the iPad. Points are [x, y]; a pass is { points, width, opacity, ink? }.

import { SketchRNG } from "./rng.js";

export const samplesPerCurve = 12;
export const outlineJitter = 0.9;
export const outlineOverlap = 3;

export function sampleCubic(p0, c1, c2, p1, includeStart, samples = samplesPerCurve) {
  const out = [];
  for (let i = includeStart ? 0 : 1; i <= samples; i++) {
    const t = i / samples, u = 1 - t;
    const a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t;
    out.push([a * p0[0] + b * c1[0] + c * c2[0] + d * p1[0], a * p0[1] + b * c1[1] + c * c2[1] + d * p1[1]]);
  }
  return out;
}

// One pass of a straight-ish line: bowed, jittered ends, slight overshoot (prototype lineD).
export function lineCurve(a, b, wobble, rng) {
  const len = Math.max(Math.hypot(b[0] - a[0], b[1] - a[1]), 1);
  const dx = (b[0] - a[0]) / len, dy = (b[1] - a[1]) / len;
  const nx = -dy, ny = dx;
  const off = (Math.min(len * 0.03, 2.4) + 0.25) * wobble;
  const os = Math.min(len * 0.025, 4) * Math.min(wobble, 1.5);
  // Argument order matters: Swift evaluates x before y, unit before jitter.
  const sx = a[0] - dx * os * rng.unit() + rng.jitter(off * 0.6);
  const sy = a[1] - dy * os * rng.unit() + rng.jitter(off * 0.6);
  const ex = b[0] + dx * os * rng.unit() + rng.jitter(off * 0.6);
  const ey = b[1] + dy * os * rng.unit() + rng.jitter(off * 0.6);
  const bow = len * 0.011 * wobble * rng.jitter(1);
  const c1x = a[0] + (b[0] - a[0]) * 0.3 + nx * (bow + rng.jitter(off));
  const c1y = a[1] + (b[1] - a[1]) * 0.3 + ny * (bow + rng.jitter(off));
  const c2x = a[0] + (b[0] - a[0]) * 0.7 + nx * (bow + rng.jitter(off));
  const c2y = a[1] + (b[1] - a[1]) * 0.7 + ny * (bow + rng.jitter(off));
  return sampleCubic([sx, sy], [c1x, c1y], [c2x, c2y], [ex, ey], true);
}

// Two passes, the second lighter (prototype pline).
export function line(a, b, width, wobble, rng) {
  const passes = [{ points: lineCurve(a, b, wobble, rng), width, opacity: 0.95 }];
  if (wobble > 0.05) passes.push({ points: lineCurve(a, b, wobble * 0.8, rng), width: width * 0.7, opacity: 0.45 });
  return passes;
}

export function polygon(points, closed, width, wobble, rng) {
  if (points.length <= 1) return [];
  const count = closed ? points.length : points.length - 1;
  const out = [];
  for (let i = 0; i < count; i++) out.push(...line(points[i], points[(i + 1) % points.length], width, wobble, rng));
  return out;
}

export function catmullRom(points, closed = false) {
  if (points.length <= 1) return points.slice();
  const out = [points[0]];
  for (let i = 0; i < points.length - 1; i++) {
    const p0 = i > 0 ? points[i - 1] : points[i];
    const p1 = points[i], p2 = points[i + 1];
    const p3 = i + 2 < points.length ? points[i + 2] : p2;
    const c1 = [p1[0] + (p2[0] - p0[0]) / 6, p1[1] + (p2[1] - p0[1]) / 6];
    const c2 = [p2[0] - (p3[0] - p1[0]) / 6, p2[1] - (p3[1] - p1[1]) / 6];
    for (const p of sampleCubic(p1, c1, c2, p2, false)) out.push(p);
  }
  if (closed) out.push(points[0]);
  return out;
}

export function curve(points, jitter, wobble, rng, closed = false) {
  const amount = jitter * wobble;
  const moved = points.map((p) => {
    const x = p[0] + rng.jitter(amount);
    return [x, p[1] + rng.jitter(amount)];
  });
  return catmullRom(moved, closed);
}

// The quick circling stroke that overlaps its start (prototype loopD).
export function loop(center, rx, ry, wobble, rng, { turns = 1.1, startAngle = null, squareness = 1 } = {}) {
  const n = Math.max(22, Math.round((rx + ry) / 5));
  const a0 = startAngle ?? -2.2 + rng.jitter(0.5);
  const ph1 = rng.unit() * 6;
  const ph2 = rng.unit() * 6;
  const tilt = rng.jitter(0.03) * (wobble + 0.3);
  const ct = Math.cos(tilt), st = Math.sin(tilt);
  const points = [];
  for (let i = 0; i <= n; i++) {
    const t = i / n;
    const a = a0 + t * turns * Math.PI * 2;
    const w = 1 + wobble * (0.035 * Math.sin(2 * a + ph1) + 0.02 * Math.sin(3 * a + ph2)) + (t - 0.5) * 0.035 * (wobble + 0.2);
    const ca = Math.cos(a), sa = Math.sin(a);
    const x = (ca < 0 ? -1 : 1) * Math.abs(ca) ** squareness * rx * w;
    const y = (sa < 0 ? -1 : 1) * Math.abs(sa) ** squareness * ry * w;
    points.push([center[0] + x * ct - y * st, center[1] + x * st + y * ct]);
  }
  return catmullRom(points);
}

export function outline(ideal, width, wobble, rng) {
  if (ideal.length <= 2) return [];
  const n = ideal.length;
  const around = [];
  for (let i = 0; i <= n + outlineOverlap; i++) around.push(ideal[i % n]);
  const passes = [{ points: curve(around, outlineJitter, wobble, rng), width, opacity: 0.95 }];
  if (wobble > 0.05) {
    const second = around.slice(2, Math.min(around.length, 2 + Math.floor(n / 2)));
    passes.push({ points: curve(second, 1.4, wobble, rng), width: width * 0.6, opacity: 0.45 });
  }
  return passes;
}

export const outlineSampleCount = (perimeter) => Math.max(16, Math.round(perimeter / 12.5));

// Evenly spaced points around a rounded rect, clockwise from the top-left end of the top edge.
export function roundedRectPerimeter(rect, cornerRadius) {
  const { x: minX, y: minY, width, height } = rect;
  const maxX = minX + width, maxY = minY + height;
  const r = Math.max(0, Math.min(cornerRadius, width / 2, height / 2));
  const top = width - 2 * r, side = height - 2 * r, arc = (Math.PI / 2) * r;
  const total = 2 * top + 2 * side + 4 * arc;
  if (!(total > 0)) return [];
  const n = outlineSampleCount(total);
  const out = [];
  for (let i = 0; i < n; i++) {
    let s = (i / n) * total;
    const corner = (cx, cy, start) => {
      const a = start + (r > 0 ? s / r : 0);
      return [cx + Math.cos(a) * r, cy + Math.sin(a) * r];
    };
    if (s < top) { out.push([minX + r + s, minY]); continue; }
    s -= top;
    if (s < arc) { out.push(corner(maxX - r, minY + r, -Math.PI / 2)); continue; }
    s -= arc;
    if (s < side) { out.push([maxX, minY + r + s]); continue; }
    s -= side;
    if (s < arc) { out.push(corner(maxX - r, maxY - r, 0)); continue; }
    s -= arc;
    if (s < top) { out.push([maxX - r - s, maxY]); continue; }
    s -= top;
    if (s < arc) { out.push(corner(minX + r, maxY - r, Math.PI / 2)); continue; }
    s -= arc;
    if (s < side) { out.push([minX, maxY - r - s]); continue; }
    s -= side;
    out.push(corner(minX + r, minY + r, Math.PI));
  }
  return out;
}

export function ellipsePerimeter(rect) {
  const rx = rect.width / 2, ry = rect.height / 2;
  const total = Math.PI * (3 * (rx + ry) - Math.sqrt((3 * rx + ry) * (rx + 3 * ry)));
  const n = outlineSampleCount(total);
  const cx = rect.x + rx, cy = rect.y + ry;
  const out = [];
  for (let i = 0; i < n; i++) {
    const a = -Math.PI * 0.75 + (i / n) * 2 * Math.PI;
    out.push([cx + Math.cos(a) * rx, cy + Math.sin(a) * ry]);
  }
  return out;
}

// GraphiteSketch.passes(for:in:seed:width:wobble:). Geometry: { kind: "line", from, to } (unit points),
// "roundedRect" { cornerRadius }, "capsule", "ellipse", "loop" { turns, startAngle, squareness }, "polyline" { points, closed }.
export function geometryPasses(geometry, rect, seed, width, wobble) {
  const rng = new SketchRNG(seed);
  const at = (u) => [rect.x + u[0] * rect.width, rect.y + u[1] * rect.height];
  switch (geometry.kind) {
    case "line":
      return line(at(geometry.from), at(geometry.to), width, wobble, rng);
    case "roundedRect":
      return outline(roundedRectPerimeter(rect, geometry.cornerRadius), width, wobble, rng);
    case "capsule":
      return outline(roundedRectPerimeter(rect, Math.min(rect.width, rect.height) / 2), width, wobble, rng);
    case "ellipse":
      return outline(ellipsePerimeter(rect), width, wobble, rng);
    case "loop": {
      const points = loop([rect.x + rect.width / 2, rect.y + rect.height / 2], rect.width / 2, rect.height / 2, wobble, rng, {
        turns: geometry.turns ?? 1.08,
        startAngle: geometry.startAngle ?? null,
        squareness: geometry.squareness ?? 1,
      });
      return [{ points, width, opacity: 0.95 }];
    }
    case "polyline":
      return polygon(geometry.points.map(at), geometry.closed, width, wobble, rng);
    default:
      throw new Error(`Unknown sketch geometry ${JSON.stringify(geometry.kind)}`);
  }
}

// Accumulates passes in one seeded hand (SketchPen).
export class SketchPen {
  constructor(seed, { wobble = 1, lineBoost = 1 } = {}) {
    this.rng = new SketchRNG(seed);
    this.lineWobble = wobble * lineBoost;
    this.loopWobble = wobble * Math.min(lineBoost, 1.6);
    this.curveWobble = wobble;
    this.passes = [];
  }

  line(x1, y1, x2, y2, { width = 1.5, roughness = 1 } = {}) {
    this.passes.push(...line([x1, y1], [x2, y2], width, this.lineWobble * roughness, this.rng));
  }

  poly(points, closed, { width = 1.5, roughness = 1 } = {}) {
    this.passes.push(...polygon(points, closed, width, this.lineWobble * roughness, this.rng));
  }

  curve(points, { jitter = 1, width = 1.5, opacity = 0.95, ink = null } = {}) {
    this.passes.push({ points: curve(points, jitter, this.curveWobble, this.rng), width, opacity, ink });
  }

  loop(center, rx, ry, { turns = 1.1, startAngle = null, squareness = 1, width = 1.5, opacity = 0.95, ink = null } = {}) {
    const points = loop(center, rx, ry, this.loopWobble, this.rng, { turns, startAngle, squareness });
    this.passes.push({ points, width, opacity, ink });
  }

  raw(points, width, opacity, ink = null) {
    this.passes.push({ points, width, opacity, ink });
  }

  arrowHead(tip, angle, size, width = 1.5) {
    for (const s of [-1, 1]) {
      const a = angle + Math.PI - s * 0.45;
      const end = [tip[0] + Math.cos(a) * size, tip[1] + Math.sin(a) * size];
      this.passes.push({ points: lineCurve(tip, end, this.lineWobble * 0.5, this.rng), width, opacity: 0.95 });
    }
  }
}

// The loop the blue pencil circles a chosen thing with (SketchLoopShape).
export function circleMarkPoints(width, height, seed, { wobble = 1, turns = 1.08, startAngle = -2.6, squareness = 0.55, inset = 2 } = {}) {
  const rng = new SketchRNG(seed);
  return loop([width / 2, height / 2], Math.max(1, width / 2 - inset), Math.max(1, height / 2 - inset), wobble, rng, {
    turns, startAngle, squareness,
  });
}

export function svgPath(points) {
  if (points.length === 0) return "";
  let d = `M${points[0][0].toFixed(2)} ${points[0][1].toFixed(2)}`;
  for (let i = 1; i < points.length; i++) d += `L${points[i][0].toFixed(2)} ${points[i][1].toFixed(2)}`;
  return d;
}
