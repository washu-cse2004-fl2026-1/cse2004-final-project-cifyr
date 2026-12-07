// GraphiteMotion.swift: easing tokens, the dry-brush wipe's teeth and the reveal's tilt; and InkblotMath from
// InkblotTransition.swift, the timing the inkblot shader is driven by.

import { SketchRNG } from "./rng.js";

// A CSS cubic-bezier as a function of t, solved for x with Newton steps then bisection.
export function cubicBezier(x1, y1, x2, y2) {
  const bx = (u) => 3 * (1 - u) * (1 - u) * u * x1 + 3 * (1 - u) * u * u * x2 + u * u * u;
  const by = (u) => 3 * (1 - u) * (1 - u) * u * y1 + 3 * (1 - u) * u * u * y2 + u * u * u;
  const dx = (u) => 3 * (1 - u) * (1 - u) * x1 + 6 * (1 - u) * u * (x2 - x1) + 3 * u * u * (1 - x2);
  return (t) => {
    const x = Math.min(Math.max(t, 0), 1);
    let u = x;
    for (let i = 0; i < 8; i++) {
      const d = dx(u);
      if (Math.abs(d) < 1e-6) break;
      u = Math.min(Math.max(u - (bx(u) - x) / d, 0), 1);
    }
    if (Math.abs(bx(u) - x) > 1e-5) {
      let lo = 0, hi = 1;
      for (let i = 0; i < 30; i++) {
        u = (lo + hi) / 2;
        if (bx(u) < x) lo = u;
        else hi = u;
      }
    }
    return by(u);
  };
}

export const easings = {
  sketch: cubicBezier(0.22, 0.75, 0.3, 1),
  quick: cubicBezier(0.22, 0.75, 0.3, 1),
  lift: cubicBezier(0, 0, 0.58, 1),
  settle: cubicBezier(0.2, 0.7, 0.25, 1),
};

export const overhang = 40;
export const feather = 18;

export function reducedMotion() {
  return typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
}

export function tilt(seed) {
  return new SketchRNG(`${seed}:tilt`).jitter(0.9);
}

export function teeth(seed, count) {
  const rng = new SketchRNG(`${seed}:teeth`);
  const phase = rng.unit() * 6;
  const out = [];
  for (let index = 0; index < Math.max(count, 2); index++) {
    const wave = (Math.sin(index * 0.55 + phase) + 1) / 2;
    out.push(Math.min(1, Math.max(0, 0.55 * wave + 0.45 * rng.unit())));
  }
  return out;
}

// DryBrushWipe.path as a CSS polygon() in the element's own box. Edge: top, bottom, leading, trailing.
export function dryBrushPolygon(width, height, progress, edge, seed) {
  const ax = -overhang, ay = -overhang, aw = width + 2 * overhang, ah = height + 2 * overhang;
  const across = edge === "leading" || edge === "trailing";
  const length = across ? aw : ah;
  const breadth = across ? ah : aw;
  const front = Math.min(Math.max(progress, 0), 1) * (length + feather);
  if (front <= 0) return "polygon(0 0, 0 0, 0 0)";
  const depths = teeth(seed, Math.max(2, Math.floor(breadth / 6)));
  const point = (along, side) => {
    switch (edge) {
      case "top": return [ax + side, ay + along];
      case "bottom": return [ax + side, ay + ah - along];
      case "leading": return [ax + along, ay + side];
      default: return [ax + aw - along, ay + side];
    }
  };
  const pts = [point(0, 0)];
  depths.forEach((depth, index) => {
    const side = (breadth * index) / (depths.length - 1);
    pts.push(point(Math.max(0, front - feather * depth), side));
  });
  pts.push(point(0, breadth));
  return `polygon(${pts.map(([x, y]) => `${x.toFixed(1)}px ${y.toFixed(1)}px`).join(", ")})`;
}

// GraphiteReveal's other effects at a given progress: blur, tilt and drift from the edge.
export function revealStyle(progress, edge, seed) {
  const rest = 1 - Math.min(Math.max(progress, 0), 1);
  const d = rest * 6;
  const [x, y] = edge === "top" ? [0, -d] : edge === "bottom" ? [0, d] : edge === "leading" ? [-d, 0] : [d, 0];
  return {
    filter: rest > 0.001 ? `blur(${(rest * 1.6).toFixed(2)}px)` : "",
    transform: rest > 0.001 ? `translate(${x.toFixed(2)}px, ${y.toFixed(2)}px) rotate(${(rest * tilt(seed)).toFixed(3)}deg)` : "",
  };
}

const smoothstep = (a, b, x) => {
  const t = Math.min(Math.max((x - a) / (b - a), 0), 1);
  return t * t * (3 - 2 * t);
};

export const inkblot = {
  duration: 240,
  reducedDuration: 120,
  warp: 0.05,
  band: 0.2,
  margin: 0.02,
  holdFront: -0.09,
  solidRelease: 40,
  swapTimeout: 3000,
  eased: cubicBezier(0.2, 0, 0.35, 1),
  bandAt(progress) {
    const p = Math.min(Math.max(progress, 0), 1);
    return this.band * (0.75 + 0.25 * smoothstep(0, 0.3, p)) * (1 - 0.3 * smoothstep(0.7, 1, p));
  },
  tideAt(progress) {
    return 1 - smoothstep(0.75, 0.95, Math.min(Math.max(progress, 0), 1));
  },
  frontAt(progress) {
    const start = -(this.bandAt(0) + this.warp + this.margin);
    const end = 1 + this.warp + this.margin;
    return start + (end - start) * this.eased(progress);
  },
};

function bisect(test) {
  let low = 0, high = 1;
  for (let i = 0; i < 40; i++) {
    const mid = (low + high) / 2;
    if (test(mid)) low = mid;
    else high = mid;
  }
  return low;
}

inkblot.holdProgress = bisect((p) => inkblot.frontAt(p) < inkblot.holdFront);
inkblot.entryProgress = bisect((p) => inkblot.frontAt(p) + inkblot.bandAt(p) * 0.8 < 0);
