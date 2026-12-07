// Typed text written as pencil strokes: Etch's own hand (InkGestureSynthesizer.swift's glyphs) laid out and wrapped
// as HandwrittenText.swift does. Glyphs are in x-height units with y up from the baseline; page points have y down.

export const linePitch = 3.4;
export const neatStyle = { xHeight: 22, slant: 0.12, jitter: 0.035, letterSpacing: 0.28, pointsPerSecond: 340, strokeGap: 0.09, seed: 1 };
// What a missing character and a space between words take, in x-heights.
const gap = 0.7;

const p = (x, y) => ({ x, y });

function arc(cx, cy, rx, ry, from, to) {
  const steps = Math.max(6, Math.trunc(Math.abs(to - from) / 12));
  const out = [];
  for (let i = 0; i <= steps; i++) {
    const r = ((from + ((to - from) * i) / steps) * Math.PI) / 180;
    out.push(p(cx + Math.cos(r) * rx, cy + Math.sin(r) * ry));
  }
  return out;
}

// A point just either side of each corner keeps a "V" sharp once the stroke is smoothed.
function sharp(corners, inset = 0.06) {
  const out = [];
  for (let i = 0; i < corners.length - 1; i++) {
    const a = corners[i], b = corners[i + 1];
    const length = Math.hypot(b.x - a.x, b.y - a.y);
    const t = length > 0 ? Math.min(inset / length, 0.3) : 0;
    out.push(a, p(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t), p(b.x - (b.x - a.x) * t, b.y - (b.y - a.y) * t));
  }
  if (corners.length) out.push(corners[corners.length - 1]);
  return out;
}

const dot = (x, y) => [p(x, y), p(x + 0.03, y - 0.03)];
const wave = (y) => Array.from({ length: 13 }, (_, i) => p(0.05 + 0.6 * (i / 12), y + 0.09 * Math.sin((i / 12) * 2 * Math.PI)));
const bowl = arc(0.42, 0.5, 0.42, 0.5, 0, 360);
const brace = [...arc(0.45, 1.25, 0.2, 0.2, 90, 180), ...arc(0.05, 0.82, 0.2, 0.2, 0, -90), ...arc(0.05, 0.42, 0.2, 0.2, 90, 0), ...arc(0.45, 0.0, 0.2, 0.2, 180, 270)];
const g = (advance, strokes) => ({ advance, strokes });

export const glyphs = {
  a: g(0.9, [[...arc(0.42, 0.5, 0.42, 0.5, 20, 380), p(0.86, 1), p(0.86, 0)]]),
  b: g(0.85, [[p(0, 1.6), p(0, 0)], arc(0.42, 0.5, 0.42, 0.5, 180, 540)]),
  c: g(0.8, [arc(0.45, 0.5, 0.45, 0.5, 45, 315)]),
  d: g(0.9, [arc(0.42, 0.5, 0.42, 0.5, 0, 360), [p(0.86, 1.6), p(0.86, 0)]]),
  e: g(0.9, [[p(0.04, 0.5), p(0.9, 0.5), ...arc(0.47, 0.5, 0.45, 0.5, 0, 320)]]),
  f: g(0.6, [[...arc(0.55, 1.3, 0.25, 0.25, 30, 180), p(0.3, 0)], [p(0.05, 1), p(0.6, 1)]]),
  g: g(0.9, [bowl, [p(0.86, 1), p(0.86, -0.3), ...arc(0.46, -0.3, 0.4, 0.32, 0, -170)]]),
  h: g(0.85, [[p(0, 1.6), p(0, 0)], [...arc(0.4, 0.6, 0.4, 0.4, 180, 0), p(0.8, 0)]]),
  i: g(0.25, [[p(0.1, 1), p(0.1, 0)], dot(0.1, 1.38)]),
  j: g(0.5, [[p(0.4, 1), ...arc(0.15, -0.3, 0.25, 0.3, 0, -180)], dot(0.4, 1.38)]),
  k: g(0.8, [[p(0, 1.6), p(0, 0)], [p(0.7, 1), p(0.02, 0.42), p(0.75, 0)]]),
  l: g(0.2, [[p(0, 1.6), p(0, 0)]]),
  m: g(1.25, [[p(0, 1), p(0, 0)], [...arc(0.3, 0.65, 0.3, 0.35, 180, 0), p(0.6, 0)], [...arc(0.9, 0.65, 0.3, 0.35, 180, 0), p(1.2, 0)]]),
  n: g(0.85, [[p(0, 1), p(0, 0)], [...arc(0.4, 0.6, 0.4, 0.4, 180, 0), p(0.8, 0)]]),
  o: g(0.9, [arc(0.44, 0.5, 0.44, 0.5, 90, 450)]),
  p: g(0.9, [[p(0, 1), p(0, -0.6)], arc(0.42, 0.5, 0.42, 0.5, 180, 540)]),
  q: g(0.9, [bowl, [p(0.86, 1), p(0.86, -0.6)]]),
  r: g(0.65, [[p(0, 1), p(0, 0)], arc(0.4, 0.55, 0.4, 0.42, 180, 60)]),
  s: g(0.75, [[...arc(0.38, 0.75, 0.3, 0.25, 30, 270), ...arc(0.38, 0.25, 0.3, 0.25, 90, -150)]]),
  t: g(0.6, [[p(0.25, 1.45), p(0.25, 0.15), ...arc(0.45, 0.15, 0.2, 0.15, 180, 300)], [p(0, 1), p(0.6, 1)]]),
  u: g(0.85, [[p(0, 1), ...arc(0.4, 0.4, 0.4, 0.4, 180, 360), p(0.8, 1)], [p(0.8, 1), p(0.8, 0)]]),
  v: g(0.85, [[p(0, 1), p(0.4, 0), p(0.8, 1)]]),
  w: g(1.25, [[p(0, 1), p(0.3, 0), p(0.6, 0.8), p(0.9, 0), p(1.2, 1)]]),
  x: g(0.85, [[p(0, 1), p(0.8, 0)], [p(0.8, 1), p(0, 0)]]),
  y: g(0.85, [[p(0, 1), p(0.4, 0)], [p(0.8, 1), p(0.15, -0.6)]]),
  z: g(0.85, [[p(0, 1), p(0.8, 1), p(0, 0), p(0.8, 0)]]),
  0: g(0.9, [arc(0.42, 0.7, 0.4, 0.7, 90, 450)]),
  1: g(0.55, [[p(0.1, 1.1), p(0.42, 1.4), p(0.42, 0)]]),
  2: g(0.85, [[...arc(0.4, 1.02, 0.38, 0.38, 160, -20), p(0, 0), p(0.82, 0)]]),
  3: g(0.8, [[...arc(0.36, 1.05, 0.34, 0.35, 150, -90), ...arc(0.36, 0.35, 0.38, 0.35, 90, -150)]]),
  4: g(0.9, [[p(0.6, 0), p(0.6, 1.4), p(0, 0.45), p(0.85, 0.45)]]),
  5: g(0.85, [[p(0.75, 1.4), p(0.12, 1.4), p(0.06, 0.8), ...arc(0.4, 0.45, 0.42, 0.45, 130, -140)]]),
  6: g(0.9, [[p(0.7, 1.4), p(0.03, 0.45), ...arc(0.44, 0.42, 0.41, 0.42, 180, 540)]]),
  7: g(0.85, [[p(0, 1.4), p(0.8, 1.4), p(0.25, 0)]]),
  8: g(0.85, [arc(0.4, 1.05, 0.32, 0.33, 270, 630), arc(0.4, 0.37, 0.38, 0.37, 90, 450)]),
  9: g(0.85, [[...arc(0.4, 1.0, 0.38, 0.38, 0, 360), p(0.7, 0)]]),
  ".": g(0.25, [dot(0.05, 0.03)]),
  ";": g(0.3, [dot(0.1, 0.75), [p(0.12, 0.1), p(0.02, -0.25)]]),
  ":": g(0.3, [dot(0.1, 0.75), dot(0.1, 0.05)]),
  "=": g(0.75, [[p(0.05, 0.68), p(0.6, 0.68)], [p(0.05, 0.32), p(0.6, 0.32)]]),
  "≈": g(0.75, [wave(0.7), wave(0.34)]),
  "~": g(0.75, [wave(0.5)]),
  "+": g(0.8, [[p(0.05, 0.5), p(0.65, 0.5)], [p(0.35, 0.8), p(0.35, 0.2)]]),
  "-": g(0.7, [[p(0.05, 0.5), p(0.55, 0.5)]]),
  "*": g(0.7, [[p(0.05, 0.75), p(0.55, 0.25)], [p(0.55, 0.75), p(0.05, 0.25)]]),
  "/": g(0.6, [[p(0.5, 1.2), p(0.05, -0.1)]]),
  "(": g(0.45, [arc(0.5, 0.62, 0.42, 0.88, 118, 242)]),
  ")": g(0.45, [arc(-0.1, 0.62, 0.42, 0.88, 62, -62)]),
  "[": g(0.45, [sharp([p(0.32, 1.45), p(0.05, 1.45), p(0.05, -0.2), p(0.32, -0.2)])]),
  "]": g(0.45, [sharp([p(0, 1.45), p(0.27, 1.45), p(0.27, -0.2), p(0, -0.2)])]),
  "{": g(0.55, [brace]),
  "}": g(0.55, [brace.map((q) => p(0.5 - q.x, q.y))]),
  "|": g(0.3, [[p(0.1, 1.5), p(0.1, -0.25)]]),
  ",": g(0.3, [sharp([p(0.12, 0.1), p(0.13, 0.02), p(0.02, -0.25)])]),
  "'": g(0.25, [[p(0.14, 1.5), p(0.06, 1.1)]]),
  "!": g(0.3, [[p(0.1, 1.45), p(0.1, 0.4)], dot(0.1, 0.03)]),
  "%": g(1.0, [arc(0.22, 1.18, 0.17, 0.24, 90, 450), [p(0.9, 1.45), p(0.1, -0.05)], arc(0.78, 0.25, 0.17, 0.24, 90, 450)]),
  "°": g(0.45, [arc(0.2, 1.3, 0.16, 0.16, 90, 450)]),
  "?": g(0.65, [[...arc(0.3, 1.2, 0.27, 0.25, 160, -60), p(0.3, 0.75), p(0.3, 0.45)], dot(0.3, 0.03)]),
  "<": g(0.75, [sharp([p(0.6, 0.9), p(0.05, 0.5), p(0.6, 0.1)])]),
  ">": g(0.75, [sharp([p(0.05, 0.9), p(0.6, 0.5), p(0.05, 0.1)])]),
  "√": g(1.3, [sharp([p(0, 0.5), p(0.14, 0.6), p(0.36, -0.1), p(0.64, 1.3), p(1.3, 1.3)])]),
  "π": g(1.0, [sharp([p(0, 0.82), p(0.12, 0.96), p(0.95, 0.98)]), sharp([p(0.28, 0.97), p(0.24, 0.35), p(0.1, 0)]), [p(0.68, 0.97), p(0.66, 0.15), ...arc(0.8, 0.15, 0.14, 0.15, 180, 330)]]),
  "∂": g(0.85, [[...arc(0.38, 0.38, 0.34, 0.36, 20, 380), ...arc(0.25, 0.75, 0.55, 0.75, 0, 110)]]),
  "Σ": g(0.95, [sharp([p(0.85, 1.4), p(0.05, 1.4), p(0.5, 0.7), p(0.05, 0), p(0.85, 0)])]),
  "∞": g(1.2, [[...arc(0.3, 0.5, 0.27, 0.25, 0, 360), ...arc(0.84, 0.5, 0.27, 0.25, 180, -180)]]),
  "→": g(1.0, [[p(0.05, 0.5), p(0.85, 0.5)], sharp([p(0.62, 0.7), p(0.88, 0.5), p(0.62, 0.3)])]),
  "θ": g(0.75, [arc(0.33, 0.7, 0.3, 0.7, 90, 450), [p(0.06, 0.7), p(0.6, 0.7)]]),
  "×": g(0.7, [[p(0.08, 0.8), p(0.55, 0.2)], [p(0.55, 0.8), p(0.08, 0.2)]]),
  "·": g(0.35, [dot(0.12, 0.5)]),
  "∫": g(0.75, [[...arc(0.55, 1.5, 0.16, 0.16, 20, 180), p(0.35, -0.3), ...arc(0.19, -0.3, 0.16, 0.16, 0, -160)]]),
  A: g(1.0, [sharp([p(0, 0), p(0.45, 1.4), p(0.9, 0)]), [p(0.18, 0.55), p(0.72, 0.55)]]),
  B: g(0.95, [[p(0, 1.4), p(0, 0)], [p(0, 1.4), ...arc(0.42, 1.05, 0.33, 0.35, 90, -90), ...arc(0.45, 0.35, 0.38, 0.35, 90, -90), p(0, 0)]]),
  C: g(1.1, [arc(0.65, 0.7, 0.62, 0.7, 50, 310)]),
  D: g(1.0, [[p(0, 1.4), p(0, 0)], [p(0, 1.4), p(0.25, 1.4), ...arc(0.25, 0.7, 0.62, 0.7, 90, -90), p(0, 0)]]),
  E: g(0.9, [sharp([p(0.75, 1.4), p(0, 1.4), p(0, 0), p(0.75, 0)]), [p(0, 0.72), p(0.6, 0.72)]]),
  F: g(0.85, [sharp([p(0.75, 1.4), p(0, 1.4), p(0, 0)]), [p(0, 0.72), p(0.6, 0.72)]]),
  G: g(1.3, [[...arc(0.65, 0.7, 0.62, 0.7, 45, 355), p(0.85, 0.64)]]),
  H: g(1.05, [[p(0, 1.4), p(0, 0)], [p(0.85, 1.4), p(0.85, 0)], [p(0, 0.72), p(0.85, 0.72)]]),
  I: g(0.6, [[p(0, 1.4), p(0.4, 1.4)], [p(0.2, 1.4), p(0.2, 0)], [p(0, 0), p(0.4, 0)]]),
  J: g(0.95, [[p(0.75, 1.4), p(0.75, 0.35), ...arc(0.4, 0.35, 0.35, 0.35, 0, -180)]]),
  K: g(0.95, [[p(0, 1.4), p(0, 0)], sharp([p(0.8, 1.4), p(0.02, 0.6), p(0.85, 0)])]),
  L: g(0.85, [sharp([p(0, 1.4), p(0, 0), p(0.7, 0)])]),
  M: g(1.3, [sharp([p(0, 0), p(0.05, 1.4), p(0.55, 0.4), p(1.05, 1.4), p(1.1, 0)])]),
  N: g(1.05, [sharp([p(0, 0), p(0, 1.4), p(0.85, 0), p(0.85, 1.4)])]),
  O: g(1.3, [arc(0.6, 0.7, 0.6, 0.7, 90, 450)]),
  P: g(0.95, [[p(0, 1.4), p(0, 0)], [p(0, 1.4), ...arc(0.4, 1.05, 0.35, 0.35, 90, -90), p(0, 0.7)]]),
  Q: g(1.3, [arc(0.6, 0.7, 0.6, 0.7, 90, 450), [p(0.75, 0.3), p(1.15, -0.1)]]),
  R: g(1.0, [[p(0, 1.4), p(0, 0)], [p(0, 1.4), ...arc(0.4, 1.05, 0.35, 0.35, 90, -90), p(0, 0.7)], [p(0.35, 0.7), p(0.85, 0)]]),
  S: g(0.95, [[...arc(0.45, 1.05, 0.38, 0.35, 30, 270), ...arc(0.45, 0.35, 0.4, 0.35, 90, -150)]]),
  T: g(1.0, [[p(0, 1.4), p(0.9, 1.4)], [p(0.45, 1.4), p(0.45, 0)]]),
  U: g(1.05, [[p(0, 1.4), p(0, 0.45), ...arc(0.42, 0.45, 0.42, 0.45, 180, 360), p(0.84, 1.4)]]),
  V: g(1.05, [sharp([p(0, 1.4), p(0.45, 0), p(0.9, 1.4)])]),
  W: g(1.45, [sharp([p(0, 1.4), p(0.3, 0), p(0.65, 1.1), p(1.0, 0), p(1.3, 1.4)])]),
  X: g(1.0, [[p(0, 1.4), p(0.85, 0)], [p(0.85, 1.4), p(0, 0)]]),
  Y: g(1.05, [[p(0, 1.4), p(0.45, 0.7)], sharp([p(0.9, 1.4), p(0.45, 0.7), p(0.45, 0)])]),
  Z: g(1.0, [sharp([p(0, 1.4), p(0.85, 1.4), p(0, 0), p(0.85, 0)])]),
};

// Capitals fall back to lowercase where there's no capital, as the iPad's glyph(for:) does; curly quotes read straight.
export function glyphFor(character) {
  const c = character === "’" || character === "‘" ? "'" : character;
  return glyphs[c] ?? glyphs[c.toLowerCase()] ?? null;
}

// xorshift, seeded, so the same text laid in the same place wobbles the same way each time.
function seeded(seed) {
  let state = (Math.imul(seed >>> 0, 0x9e3779b9) | 1) >>> 0;
  return () => {
    state ^= state << 13; state >>>= 0;
    state ^= state >>> 17;
    state ^= state << 5; state >>>= 0;
    return state / 0x100000000;
  };
}

// `cursor`: { left, baseline, right, bottom, xHeight } in page points. Whole words wrap at `right`; a word longer than
// a line breaks where the line ends; lines stop once a baseline would pass `bottom` and what's left comes back.
export function layText(text, cursor, style = neatStyle) {
  const size = cursor.xHeight;
  const limit = Math.max((cursor.right - cursor.left) / size, 4);
  const marks = [];
  let x = 0, baseline = 0, lines = 0, placed = 0;
  const canAddLine = (n) => cursor.baseline + n * linePitch * size <= cursor.bottom;
  const words = text.split(/\s+/).filter(Boolean);
  wordLoop: for (const word of words) {
    const before = { marks: marks.length, x, baseline, lines };
    const chars = [...word].map((c) => [c, glyphFor(c)]);
    const space = x > 0 ? gap : 0;
    const width = chars.reduce((sum, [, glyph]) => sum + (glyph?.advance ?? gap) + style.letterSpacing, 0);
    if (x > 0 && x + space + width > limit) {
      if (!canAddLine(lines + 1)) break;
      lines += 1; baseline -= linePitch; x = 0;
    } else {
      x += space;
    }
    for (const [character, glyph] of chars) {
      const advance = (glyph?.advance ?? gap) + style.letterSpacing;
      if (x > 0 && x + advance > limit && width > limit) {
        if (!canAddLine(lines + 1)) {
          marks.length = before.marks;
          ({ x, baseline, lines } = before);
          break wordLoop;
        }
        lines += 1; baseline -= linePitch; x = 0;
      }
      if (glyph) marks.push({ strokes: glyph.strokes, x, baseline, slantOrigin: baseline });
      else console.debug("no glyph for a typed character; leaving a gap", { character });
      x += advance;
    }
    placed += 1;
  }
  const leftOver = words.slice(placed).join(" ");
  const seed = (style.seed + text.length + Math.max(0, Math.round(cursor.baseline))) >>> 0;
  return { marks, style: { ...style, xHeight: size }, seed, origin: { x: cursor.left, y: cursor.baseline }, lines: lines + 1, leftOver };
}

// Page points for every stroke, with the hand's slant, size wobble and point jitter, in drawing order.
export function textPaths(laid) {
  const { style, origin } = laid;
  const random = seeded(laid.seed);
  const jitter = () => (random() * 2 - 1) * style.jitter;
  const paths = [];
  for (const mark of laid.marks) {
    const scale = 1 + jitter() * 2;
    for (const stroke of mark.strokes) {
      paths.push(stroke.map((q) => {
        const wx = jitter(), wy = jitter();
        const x = mark.x + (q.x + wx) * scale + (q.y + mark.baseline - mark.slantOrigin) * style.slant;
        const y = mark.baseline + (q.y + wy) * scale;
        return { x: origin.x + x * style.xHeight, y: origin.y - y * style.xHeight };
      }));
    }
  }
  return paths;
}

// Each path as timed points for makeStroke, drawn at the hand's speed with a short lift between strokes.
export function timedPoints(paths, { width, style = neatStyle }) {
  let t = 0;
  return paths.map((path) => {
    const points = path.map((q, i) => {
      if (i > 0) t += Math.hypot(q.x - path[i - 1].x, q.y - path[i - 1].y) / style.pointsPerSecond;
      return { x: q.x, y: q.y, t, width, force: 1, azimuth: 0, altitude: Math.PI / 2 };
    });
    t += style.strokeGap;
    const start = points[0]?.t ?? 0;
    return points.map((q) => ({ ...q, t: q.t - start }));
  });
}
