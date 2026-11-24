// The ink gesture classifiers, ported from Etch/Services/InkGestureEngine.swift and InkShapeRecognizer.swift with
// the same thresholds. Points are { x, y }; a record is { id, points, beganAt, endedAt } (seconds).

export const dist = (a, b) => Math.hypot(a.x - b.x, a.y - b.y);

export function distToSegment(p, a, b) {
  const dx = b.x - a.x, dy = b.y - a.y;
  const len2 = dx * dx + dy * dy;
  const t = len2 > 0 ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0;
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

export function boundsOf(points) {
  if (!points.length) return { x: 0, y: 0, width: 0, height: 0, minX: 0, minY: 0, maxX: 0, maxY: 0, midX: 0, midY: 0 };
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const p of points) {
    if (p.x < minX) minX = p.x;
    if (p.x > maxX) maxX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.y > maxY) maxY = p.y;
  }
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY, minX, minY, maxX, maxY, midX: (minX + maxX) / 2, midY: (minY + maxY) / 2 };
}

export function inset(r, dx, dy = dx) {
  return boundsOf([{ x: r.minX + dx, y: r.minY + dy }, { x: r.maxX - dx, y: r.maxY - dy }]);
}

export const contains = (r, p) => p.x >= r.minX && p.x <= r.maxX && p.y >= r.minY && p.y <= r.maxY;
const intersects = (a, b) => a.minX <= b.maxX && a.maxX >= b.minX && a.minY <= b.maxY && a.maxY >= b.minY;

export function pathLength(points) {
  let total = 0;
  for (let i = 1; i < points.length; i++) total += dist(points[i - 1], points[i]);
  return total;
}

export function record(id, points, beganAt = 0, endedAt = beganAt) {
  return { id, points, beganAt, endedAt, bounds: boundsOf(points), pathLength: pathLength(points) };
}

// Evenly spaced along the path.
export function resampled(points, count) {
  if (points.length <= 1 || count < 2) return points.slice();
  const total = pathLength(points);
  if (total === 0) return Array.from({ length: count }, () => ({ ...points[0] }));
  const step = total / (count - 1);
  const out = [points[0]];
  let carried = 0;
  for (let i = 1; i < points.length && out.length < count; i++) {
    const a = points[i - 1], b = points[i];
    const seg = dist(a, b);
    if (seg === 0) continue;
    let d = step - carried;
    while (d <= seg + 1e-9 && out.length < count) {
      const t = d / seg;
      out.push({ x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t });
      d += step;
    }
    carried = seg - (d - step);
  }
  while (out.length < count) out.push({ ...points[points.length - 1] });
  return out;
}

export function pointInPolygon(point, polygon) {
  if (polygon.length < 4) return false;
  let inside = false;
  for (let i = 0; i < polygon.length - 1; i++) {
    const start = polygon[i], end = polygon[i + 1];
    if (distToSegment(point, start, end) <= 2) return true;
    if ((start.y > point.y) !== (end.y > point.y)) {
      const crossingX = ((end.x - start.x) * (point.y - start.y)) / (end.y - start.y) + start.x;
      if (point.x < crossingX) inside = !inside;
    }
  }
  return inside;
}

const encloses = (outline, p) => pointInPolygon(p, [...outline, outline[0]]);

// Degrees the path turns around the middle of its bounds, squashed to a square.
export function sweep(points) {
  const b = boundsOf(points);
  const hw = Math.max(b.width / 2, 1), hh = Math.max(b.height / 2, 1);
  let total = 0, previous = null;
  for (const p of points) {
    const angle = Math.atan2((p.y - b.midY) / hh, (p.x - b.midX) / hw);
    if (previous !== null) {
      let step = angle - previous;
      if (step > Math.PI) step -= 2 * Math.PI;
      else if (step < -Math.PI) step += 2 * Math.PI;
      total += step;
    }
    previous = angle;
  }
  return (total * 180) / Math.PI;
}

// Degrees the heading turns along the path; steps under 2 points are jitter.
export function turning(points) {
  if (!points.length) return 0;
  let last = points[0], total = 0, heading = null;
  for (const p of points.slice(1)) {
    if (dist(p, last) < 2) continue;
    const next = Math.atan2(p.y - last.y, p.x - last.x);
    last = p;
    if (heading !== null) {
      let step = next - heading;
      if (step > Math.PI) step -= 2 * Math.PI;
      else if (step < -Math.PI) step += 2 * Math.PI;
      total += step;
    }
    heading = next;
  }
  return (total * 180) / Math.PI;
}

export function reversals(points, axis) {
  let count = 0, direction = 0, anchor = points[0][axis];
  for (const p of points.slice(1)) {
    const delta = p[axis] - anchor;
    if (Math.abs(delta) < 6) continue;
    if (direction !== 0 && Math.sign(delta) !== Math.sign(direction)) count++;
    direction = delta;
    anchor = p[axis];
  }
  return count;
}

function dedupe(points) {
  const out = [];
  for (const p of points) if (!out.length || dist(out[out.length - 1], p) > 0.5) out.push(p);
  return out;
}

function signedArea(polygon) {
  let a = 0;
  for (let i = 0; i < polygon.length - 1; i++) a += polygon[i].x * polygon[i + 1].y - polygon[i + 1].x * polygon[i].y;
  return a / 2;
}

export function permittedClosureGap(bounds, floor = 22) {
  const a = bounds.width / 2, b = bounds.height / 2;
  const perimeter = Math.PI * (3 * (a + b) - Math.sqrt((3 * a + b) * (a + 3 * b)));
  return Math.max(floor, Math.min(bounds.width, bounds.height) * 0.62, perimeter * 0.17);
}

export function closureGap(points) {
  if (points.length < 4) return Infinity;
  const first = points[0], last = points[points.length - 1];
  const quarter = Math.max(2, Math.floor(points.length / 4));
  const head = points.slice(0, quarter), tail = points.slice(-quarter);
  let gap = dist(first, last);
  if (Math.abs(sweep(points)) < 320) return gap;
  for (let i = 1; i < head.length; i++) gap = Math.min(gap, distToSegment(last, head[i - 1], head[i]));
  for (let i = 1; i < tail.length; i++) gap = Math.min(gap, distToSegment(first, tail[i - 1], tail[i]));
  return gap;
}

// InkGestureEnclosureRecognizer.evaluate: strokes joined end to start; content inside if 58% of 24 samples are (or
// 30% and its center). `scale` is the gesture scale: zoomed in, the size floors shrink with the page.
export function enclosure(strokes, content, { minimumDimension = 30, minimumRatio = 0.58, scale = 1 } = {}) {
  const s = Number.isFinite(scale) ? Math.max(scale, 1) : 1;
  const minDim = minimumDimension / s;
  const ordered = [...strokes].sort((a, b) => a.beganAt - b.beganAt);
  let joined = [];
  for (const stroke of ordered) {
    const forward = dedupe(stroke.points);
    const lastJoined = joined[joined.length - 1];
    if (!lastJoined || !forward.length) {
      joined = joined.concat(forward);
      continue;
    }
    joined = joined.concat(dist(lastJoined, forward[0]) <= dist(lastJoined, forward[forward.length - 1]) ? forward : [...forward].reverse());
  }
  const points = dedupe(joined);
  if (points.length < 8) return { rejection: `too few points (${points.length})` };
  const bounds = boundsOf(points);
  const min = Math.min(bounds.width, bounds.height), max = Math.max(bounds.width, bounds.height);
  if (min < minDim) return { rejection: "too small", bounds };
  if (max / Math.max(min, 1) > 6.5) return { rejection: "too thin", bounds };
  const gap = closureGap(points);
  if (gap > permittedClosureGap(bounds, 22 / s)) return { rejection: "loop open", bounds, gap };
  if (pathLength(points) < (bounds.width + bounds.height) * 1.2) return { rejection: "does not wrap around", bounds };
  const polygon = [...points, points[0]];
  const areaRatio = Math.abs(signedArea(polygon)) / Math.max(bounds.width * bounds.height, 1);
  if (areaRatio < 0.16) return { rejection: "encloses too little area", bounds };
  const ids = new Set(strokes.map((r) => r.id));
  const selected = new Set();
  for (const stroke of content) {
    if (ids.has(stroke.id) || !stroke.points.length) continue;
    const samples = resampled(stroke.points, 24);
    const inside = samples.filter((p) => pointInPolygon(p, polygon)).length;
    const ratio = inside / samples.length;
    const center = { x: stroke.bounds.midX, y: stroke.bounds.midY };
    if (ratio >= minimumRatio || (ratio >= 0.3 && pointInPolygon(center, polygon))) selected.add(stroke.id);
  }
  if (!selected.size) return { rejection: "no ink inside", bounds, outline: points };
  return { match: { bounds, selected, gap, outline: points } };
}

// "||" bars.
export const barLeanLimit = 22;

function lean(stroke) {
  const first = stroke.points[0], last = stroke.points[stroke.points.length - 1];
  if (!first || !last || first.y === last.y) return null;
  const [top, bottom] = first.y < last.y ? [first, last] : [last, first];
  return (Math.atan2(top.x - bottom.x, bottom.y - top.y) * 180) / Math.PI;
}

export function isBarShaped(stroke) {
  const b = stroke.bounds;
  if (stroke.points.length < 2 || b.height < 28) return false;
  const first = stroke.points[0], last = stroke.points[stroke.points.length - 1];
  if (Math.abs(last.y - first.y) < b.height * 0.82) return false;
  const l = lean(stroke);
  if (l === null || Math.abs(l) > barLeanLimit) return false;
  const chord = dist(first, last);
  if (stroke.pathLength > chord * 1.2) return false;
  const dx = last.x - first.x, dy = last.y - first.y;
  return stroke.points.every((p) => Math.abs(dy * (p.x - first.x) - dx * (p.y - first.y)) / Math.max(chord, 1) <= Math.max(5, chord * 0.1));
}

export function barLean(stroke) {
  if (!isBarShaped(stroke) || stroke.endedAt < stroke.beganAt || stroke.endedAt - stroke.beganAt > 0.8) return null;
  return lean(stroke);
}

export function isColorCycleMark(strokes, { maximumGap = 0.65, scale = 1 } = {}) {
  if (strokes.length !== 2) return false;
  const [first, second] = [...strokes].sort((a, b) => a.bounds.midX - b.bounds.midX);
  const [c0, c1] = [...strokes].sort((a, b) => a.beganAt - b.beganAt);
  const gap = c1.beganAt - c0.endedAt;
  const l1 = barLean(first), l2 = barLean(second);
  if (l1 === null || l2 === null || gap < -0.05 || gap > maximumGap || Math.abs(l1 - l2) > 12) return false;
  const separation = second.bounds.midX - first.bounds.midX;
  const averageHeight = (first.bounds.height + second.bounds.height) / 2;
  const overlap = Math.max(0, Math.min(first.bounds.maxY, second.bounds.maxY) - Math.max(first.bounds.minY, second.bounds.minY));
  return separation >= 7 && separation <= Math.min(58 * Math.max(scale, 1), averageHeight * 1.1) && overlap / Math.max(first.bounds.height, second.bounds.height) >= 0.58;
}

export function isFlatLine(stroke) {
  const b = stroke.bounds;
  return stroke.points.length >= 2 && b.width >= 48 && b.height <= Math.max(12, b.width * 0.18) && stroke.pathLength <= b.width * 1.3;
}

// A Pencil tip tap: a mark no bigger than 7, a path under 9, in under 0.15 s (hand-scaled).
export function isTapMark(stroke) {
  const b = stroke.bounds;
  return Math.max(b.width, b.height) <= 7 && stroke.pathLength <= 9 && stroke.endedAt - stroke.beganAt <= 0.15;
}

// Scratch-outs.
export function isScribble(points) {
  if (points.length < 8) return false;
  const b = boundsOf(points);
  const size = Math.max(b.width, b.height);
  if (size < 36 || pathLength(points) < size * 2.6) return false;
  if (Math.max(reversals(points, "x"), reversals(points, "y")) < 4) return false;
  return Math.abs(sweep(points)) < 300;
}

function scribblePasses(points) {
  if (!isScribble(points)) return null;
  const b = boundsOf(points);
  const ax = reversals(points, "x"), ay = reversals(points, "y");
  return ay >= ax ? { passes: ay + 1, amplitude: b.height, advance: b.width } : { passes: ax + 1, amplitude: b.width, advance: b.height };
}

export function isDenseScribble(points) {
  const s = scribblePasses(points);
  return !!s && s.passes >= 9 && s.amplitude >= 28 && s.advance / s.passes <= s.amplitude * 0.33;
}

export function isLoopScratch(points) {
  if (points.length < 8) return false;
  const b = boundsOf(points);
  const size = Math.max(b.width, b.height);
  if (size < 22 || pathLength(points) < size * 4.5) return false;
  return Math.abs(turning(points)) >= 540;
}

export function isQuickWiggle(points, duration) {
  if (!(duration > 0) || duration > 0.9) return false;
  const s = scribblePasses(points);
  if (!s || s.passes < 6 || s.amplitude < 24 || s.advance / s.passes > s.amplitude * 0.5) return false;
  return s.passes / duration >= 9;
}

export function isQuickZigzag(points, duration) {
  if (points.length < 8 || !(duration > 0) || duration > 0.8) return false;
  const b = boundsOf(points);
  const ax = reversals(points, "x"), ay = reversals(points, "y");
  const turns = Math.max(ax, ay);
  const amplitude = ay >= ax ? b.height : b.width;
  if (turns < 3 || amplitude < 24 || pathLength(points) < Math.max(b.width, b.height) * 1.5 || (turns + 1) / duration < 6) return false;
  return Math.abs(sweep(points)) < 300;
}

export function isSelfErasingScratch(points) {
  const s = scribblePasses(points);
  return !!s && s.passes >= 9 && s.amplitude >= 28 && s.advance / s.passes <= s.amplitude * 0.15;
}

function segmentsCross(a, b, c, d) {
  const side = (p, q, r) => (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x);
  return (side(c, d, a) > 0) !== (side(c, d, b) > 0) && (side(a, b, c) > 0) !== (side(a, b, d) > 0);
}

export function crossings(scribble, stroke) {
  if (stroke.length < 2 || scribble.length < 2) return 0;
  const reach = inset(boundsOf(stroke), -2);
  let count = 0;
  for (let i = 1; i < scribble.length; i++) {
    const a = scribble[i - 1], b = scribble[i];
    if (Math.max(a.x, b.x) < reach.minX || Math.min(a.x, b.x) > reach.maxX || Math.max(a.y, b.y) < reach.minY || Math.min(a.y, b.y) > reach.maxY) continue;
    for (let j = 1; j < stroke.length; j++) if (segmentsCross(a, b, stroke[j - 1], stroke[j])) count++;
  }
  return count;
}

export function touchingPasses(scribble, stroke) {
  if (!scribble.length || !stroke.length) return 0;
  const reach = inset(boundsOf(stroke), -5);
  const sb = boundsOf(scribble);
  const axis = sb.height >= sb.width ? "y" : "x";
  const touches = (p) => (stroke.length === 1 ? dist(p, stroke[0]) <= 5 : stroke.some((q, i) => i > 0 && distToSegment(p, stroke[i - 1], q) <= 5));
  let count = 0, touching = false, direction = 0, anchor = scribble[0][axis];
  for (const p of scribble) {
    const delta = p[axis] - anchor;
    if (Math.abs(delta) >= 6) {
      if (direction !== 0 && Math.sign(delta) !== Math.sign(direction)) touching = false;
      direction = delta;
      anchor = p[axis];
    }
    if (touching || !contains(reach, p) || !touches(p)) continue;
    touching = true;
    count++;
  }
  return count;
}

const contacts = (scribble, stroke) => Math.max(crossings(scribble, stroke), touchingPasses(scribble, stroke) - 1);

function isShaded(outline, scribble) {
  const pts = outline.points;
  if (pts.length < 6 || !scribble.length) return false;
  const b = outline.bounds;
  if (dist(pts[0], pts[pts.length - 1]) > Math.max(16, Math.min(b.width, b.height) * 0.3)) return false;
  return scribble.filter((p) => encloses(pts, p)).length >= scribble.length * 0.75;
}

export function strokesScribbled(scribble, content) {
  const area = inset(boundsOf(scribble), -8);
  const out = new Set();
  for (const stroke of content) {
    if (!stroke.points.length || !intersects(stroke.bounds, area)) continue;
    const inside = stroke.points.filter((p) => contains(area, p)).length;
    if (inside / stroke.points.length < 0.5) continue;
    const reach = inset(stroke.bounds, -14);
    const near = scribble.filter((p) => contains(reach, p));
    if (stroke.points.some((p) => near.some((q) => dist(p, q) <= 14))) out.add(stroke.id);
  }
  return out;
}

function coveredInk(scribble, content) {
  const scribbled = strokesScribbled(scribble, content);
  return content.filter((s) => scribbled.has(s.id) && !isShaded(s, scribble));
}

const unionBounds = (records) => boundsOf(records.flatMap((r) => [{ x: r.bounds.minX, y: r.bounds.minY }, { x: r.bounds.maxX, y: r.bounds.maxY }]));

function spans(area, bounds) {
  return bounds.width <= bounds.height
    ? area.minX <= bounds.minX - 4 && area.maxX >= bounds.maxX + 4
    : area.minY <= bounds.minY - 4 && area.maxY >= bounds.maxY + 4;
}

function runsAcross(covered, bounds, scribble) {
  if (!scribble.length) return false;
  const reaches = covered.map((r) => inset(r.bounds, -14));
  const over = scribble.filter((p) => covered.some((r, i) => contains(reaches[i], p) && r.points.some((q) => dist(q, p) <= 14))).length;
  if (over < scribble.length * 0.4) return false;
  return spans(boundsOf(scribble), bounds);
}

export function scratchedOut(scribble, content, { minimumCrossings = 2, crossingIsEnough = false } = {}) {
  const covered = coveredInk(scribble, content);
  if (!covered.length) return new Set();
  const total = covered.reduce((sum, r) => sum + contacts(scribble, r.points), 0);
  if (total < minimumCrossings) return new Set();
  const area = boundsOf(scribble);
  const cb = unionBounds(covered);
  const ox = Math.max(0, Math.min(cb.maxX, area.maxX) - Math.max(cb.minX, area.minX));
  const oy = Math.max(0, Math.min(cb.maxY, area.maxY) - Math.max(cb.minY, area.minY));
  const fills = ox * oy >= area.width * area.height * 0.4;
  if (!(fills || runsAcross(covered, cb, scribble) || (crossingIsEnough && spans(area, cb)))) return new Set();
  return new Set(covered.map((r) => r.id));
}

export function loopedOut(loops, content) {
  const covered = coveredInk(loops, content);
  if (!covered.length) return new Set();
  const counts = covered.map((r) => crossings(loops, r.points));
  const total = counts.reduce((a, b) => a + b, 0);
  const crossedShare = counts.filter((c) => c > 0).length / covered.length;
  const inkPoints = covered.flatMap((r) => r.points);
  const near = inkPoints.filter((p) => loops.some((q) => dist(q, p) <= 10)).length / Math.max(inkPoints.length, 1);
  const crossesIt = total >= 3 && crossedShare >= 0.5;
  const sitsOnIt = near >= 0.8 && total >= 1;
  if (!((near >= 0.6 || scratchedOut(loops, covered, { minimumCrossings: 0 }).size > 0) && (crossesIt || sitsOnIt))) return new Set();
  return new Set(covered.map((r) => r.id));
}

// What a scratch over `content` erases; `hand` is the same stroke at the tuned zoom.
export function scratchOut(points, hand, content, { held = false, quick = false, zigzag = false } = {}) {
  const pl = pathLength(points);
  const scale = pl > 0 ? pathLength(hand) / pl : 1;
  const zoomedIn = scale > 1.001;
  const scribble = zoomedIn ? hand : points;
  const ink = zoomedIn ? content.map((r) => record(r.id, r.points.map((p) => ({ x: p.x * scale, y: p.y * scale })), r.beganAt, r.endedAt)) : content;
  if (isLoopScratch(hand)) {
    const covered = loopedOut(scribble, ink);
    if (covered.size) return covered;
  }
  if (!(isDenseScribble(hand) || (held && isScribble(hand)) || quick)) return new Set();
  return scratchedOut(scribble, ink, { minimumCrossings: held ? 2 : 3, crossingIsEnough: zigzag });
}

// Circle-and-line dial.
const distToLine = (p, a, b) => {
  const len = dist(a, b);
  if (len === 0) return dist(p, a);
  return Math.abs((b.x - a.x) * (a.y - p.y) - (a.x - p.x) * (b.y - a.y)) / len;
};

export function straightLine(points, minimumLength) {
  if (points.length < 2) return null;
  const first = points[0], last = points[points.length - 1];
  const chord = dist(first, last);
  if (chord < minimumLength || pathLength(points) > chord * 1.2) return null;
  if (!points.every((p) => distToLine(p, first, last) <= Math.max(6, chord * 0.07))) return null;
  return { start: first, end: last };
}

export function radialSpread(points, b = boundsOf(points)) {
  const rx = Math.max(b.width / 2, 1), ry = Math.max(b.height / 2, 1);
  const radii = points.map((p) => Math.hypot((p.x - b.midX) / rx, (p.y - b.midY) / ry));
  const mean = radii.reduce((a, c) => a + c, 0) / radii.length;
  return Math.sqrt(radii.reduce((a, c) => a + (c - mean) ** 2, 0) / radii.length);
}

export function isControlCircle(points) {
  if (points.length < 8) return false;
  const b = boundsOf(points);
  const small = Math.min(b.width, b.height);
  if (small < 36 || Math.max(b.width, b.height) / small > 1.9) return false;
  if (dist(points[0], points[points.length - 1]) > Math.max(24, small * 0.4)) return false;
  if (pathLength(points) < (b.width + b.height) * 1.2) return false;
  const spread = radialSpread(points, b);
  if (spread > 0.075 && [3, 4].includes(closedCorners(points, Math.max(b.width, b.height) * 0.1).length)) return false;
  return spread <= 0.12;
}

export function circleControl(loop, line) {
  if (!isControlCircle(loop)) return null;
  const b = boundsOf(loop);
  const diameter = (b.width + b.height) / 2;
  const segment = straightLine(line, diameter * 0.55);
  if (!segment || dist(segment.start, segment.end) > diameter * 2.2) return null;
  const middle = { x: (segment.start.x + segment.end.x) / 2, y: (segment.start.y + segment.end.y) / 2 };
  if (dist(middle, { x: b.midX, y: b.midY }) > diameter * 0.35) return null;
  const degrees = (((Math.atan2(segment.end.y - segment.start.y, segment.end.x - segment.start.x) * 180) / Math.PI) + 360) % 180;
  if (degrees < 22.5 || degrees >= 157.5) return "pen";
  if (degrees < 67.5) return "eraser";
  if (degrees < 112.5) return "highlighter";
  return "undo";
}

// Ramer-Douglas-Peucker.
export function simplify(points, tolerance) {
  if (points.length < 3) return points.slice();
  let index = 0, max = 0;
  const first = points[0], last = points[points.length - 1];
  for (let i = 1; i < points.length - 1; i++) {
    const d = distToSegment(points[i], first, last);
    if (d > max) { max = d; index = i; }
  }
  if (max <= tolerance) return [first, last];
  const left = simplify(points.slice(0, index + 1), tolerance);
  return [...left.slice(0, -1), ...simplify(points.slice(index), tolerance)];
}

export function closedCorners(points, tolerance) {
  const start = points[0];
  let pivot = 0;
  points.forEach((p, i) => { if (dist(p, start) > dist(points[pivot], start)) pivot = i; });
  const rotated = [...points.slice(pivot), ...points.slice(0, pivot), points[pivot]];
  const corners = simplify(rotated, tolerance);
  corners.pop();
  let changed = true;
  while (changed && corners.length > 3) {
    changed = false;
    for (let i = 0; i < corners.length; i++) {
      const prev = corners[(i + corners.length - 1) % corners.length], next = corners[(i + 1) % corners.length];
      if (distToLine(corners[i], prev, next) < tolerance * 0.9) {
        corners.splice(i, 1);
        changed = true;
        break;
      }
    }
  }
  return corners;
}

// Hold to snap (InkShapeRecognizer.shape(for:)): a line magnetized to 45 degrees, a triangle, a rectangle or
// quadrilateral, or an ellipse/circle. Returns the clean shape's points, closed shapes ending where they began.
export function snapShape(points) {
  if (points.length < 4) return null;
  const first = points[0], last = points[points.length - 1];
  const b = boundsOf(points);
  const size = Math.max(b.width, b.height);
  if (size < 40) return null;
  const chord = dist(first, last);
  if (chord >= 40 && pathLength(points) <= chord * 1.2 && points.every((p) => distToLine(p, first, last) <= Math.max(5, chord * 0.07))) {
    const angle = Math.atan2(last.y - first.y, last.x - first.x);
    const snapped = Math.round(angle / (Math.PI / 4)) * (Math.PI / 4);
    const end = Math.abs(angle - snapped) <= Math.PI / 36 ? { x: first.x + Math.cos(snapped) * chord, y: first.y + Math.sin(snapped) * chord } : last;
    return { kind: "line", points: resampled([first, end], 24) };
  }
  if (chord > Math.max(16, (b.width + b.height) * 0.18)) return null;
  if (Math.min(b.width, b.height) < 20) return null;
  const spread = radialSpread(points, b);
  const corners = closedCorners(points, size * 0.1);
  if (spread > 0.075 && corners.length === 3) return { kind: "triangle", points: resampled([...corners, corners[0]], 120) };
  if (spread > 0.075 && corners.length === 4) {
    const axisAligned = corners.every((c, i) => {
      const n = corners[(i + 1) % 4];
      const a = Math.abs(Math.atan2(n.y - c.y, n.x - c.x)) % (Math.PI / 2);
      return Math.min(a, Math.PI / 2 - a) <= Math.PI / 15;
    });
    const quad = axisAligned
      ? [{ x: b.minX, y: b.minY }, { x: b.maxX, y: b.minY }, { x: b.maxX, y: b.maxY }, { x: b.minX, y: b.maxY }]
      : corners;
    return { kind: axisAligned ? "rectangle" : "quadrilateral", points: resampled([...quad, quad[0]], 120) };
  }
  if (spread > 0.12) return null;
  let rx = b.width / 2, ry = b.height / 2;
  const aspect = rx / Math.max(ry, 1);
  if (aspect > 0.85 && aspect < 1.18) rx = ry = (rx + ry) / 2;
  const ring = Array.from({ length: 121 }, (_, i) => {
    const a = (i / 120) * Math.PI * 2 - Math.PI / 2;
    return { x: b.midX + Math.cos(a) * rx, y: b.midY + Math.sin(a) * ry };
  });
  return { kind: rx === ry ? "circle" : "ellipse", points: ring };
}

// Ink an object can be: past this, a stroke beside a held one isn't a letter (InkGestureSession.objectSize).
export const objectSize = 48;

// A held stroke the size of the writing on its line is a letter, not a shape (InkGestureSession.isWritingSized).
// `held` and each of `others` are { x, y, width, height } on the page.
export function isWritingSized(held, others) {
  const height = Math.max(held.height, 1);
  const line = { minX: held.x - height * 1.5, maxX: held.x + held.width + height * 1.5, minY: held.y, maxY: held.y + held.height };
  return others.some((r) => {
    const box = { minX: r.x, maxX: r.x + r.width, minY: r.y, maxY: r.y + r.height };
    const inside = box.minX >= held.x && box.maxX <= held.x + held.width && box.minY >= held.y && box.maxY <= held.y + held.height;
    if (!intersects(box, line) || inside) return false;
    if (!(r.width < objectSize && r.height < Math.max(objectSize, height * 0.9))) return false;
    const overlap = Math.min(box.maxY, line.maxY) - Math.max(box.minY, line.minY);
    return overlap >= r.height * 0.5 && r.height * 1.5 > height;
  });
}

// Within 5 degrees of level, upright or a diagonal, a followed line settles on it; a closed shape settles unturned.
const followMagnet = Math.PI / 36;

function magnetized(end, start) {
  const length = dist(start, end);
  if (length < 1) return end;
  const angle = Math.atan2(end.y - start.y, end.x - start.x);
  const snapped = Math.round(angle / (Math.PI / 4)) * (Math.PI / 4);
  if (Math.abs(angle - snapped) > followMagnet) return end;
  return { x: start.x + Math.cos(snapped) * length, y: start.y + Math.sin(snapped) * length };
}

// A snapped shape kept under the still-moving tip (InkShapeFollow): a line's end follows it; a closed shape scales
// and turns about its center as the tip moves from where the hold happened (`anchor`).
export function followShape(shape, anchor, tip) {
  if (shape.kind === "line") {
    const start = shape.points[0];
    return { kind: "line", points: resampled([start, magnetized(tip, start)], 24) };
  }
  const b = boundsOf(shape.points);
  const pivot = { x: b.midX, y: b.midY };
  const from = dist(anchor, pivot), to = dist(tip, pivot);
  if (from < 12 || to < 1) return shape;
  let turn = Math.atan2(tip.y - pivot.y, tip.x - pivot.x) - Math.atan2(anchor.y - pivot.y, anchor.x - pivot.x);
  turn = Math.atan2(Math.sin(turn), Math.cos(turn));
  if (Math.abs(turn) <= followMagnet) turn = 0;
  const k = Math.min(Math.max(to / from, 0.05), 40);
  const cos = Math.cos(turn) * k, sin = Math.sin(turn) * k;
  return {
    kind: shape.kind,
    points: shape.points.map((p) => ({ x: pivot.x + (p.x - pivot.x) * cos - (p.y - pivot.y) * sin, y: pivot.y + (p.x - pivot.x) * sin + (p.y - pivot.y) * cos })),
  };
}
