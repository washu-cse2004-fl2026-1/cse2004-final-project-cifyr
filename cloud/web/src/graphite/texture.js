// The grained textures (GraphitePalette.swift GraphiteTexture, GraphitePaper.swift makeGrainTile), each built once
// per page load and reused as canvas patterns and CSS backgrounds.

import { graphite, graphiteInks } from "./palette.js";
import { SketchRNG } from "./rng.js";

export const inkTileSize = 128;
export const grainTileSize = 512;
export const defaultGrain = 0.4;

function makeCanvas(width, height) {
  if (typeof document === "undefined") return null;
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  return canvas;
}

// Straight RGBA pixels for an ink tile: alpha 0.855 to 0.95 speckle along a diagonal streak.
export function inkTilePixels(ink, seed) {
  const rng = new SketchRNG(seed);
  const [r, g, b] = graphiteInks[ink].texture;
  const size = inkTileSize;
  const data = new Uint8ClampedArray(size * size * 4);
  for (let j = 0; j < size; j++) {
    for (let i = 0; i < size; i++) {
      const n = rng.unit();
      const streak = 0.5 + 0.5 * Math.sin(i * 0.9 + j * 0.45 + rng.unit() * 1.2);
      const a = 0.95 * (0.9 + 0.06 * n + 0.04 * streak);
      const p = (j * size + i) * 4;
      data[p] = r;
      data[p + 1] = g;
      data[p + 2] = b;
      data[p + 3] = Math.min(255, Math.round(a * 255));
    }
  }
  return data;
}

// Bilinear value noise on a wrapping lattice (GraphitePaper.ValueNoise).
class ValueNoise {
  constructor(cells, rng) {
    this.cells = cells;
    this.values = new Float64Array(cells * cells);
    for (let i = 0; i < this.values.length; i++) this.values[i] = rng.unit();
  }

  sample(u, v) {
    const cells = this.cells;
    const x = u * cells, y = v * cells;
    const x0 = Math.trunc(x) % cells, y0 = Math.trunc(y) % cells;
    const x1 = (x0 + 1) % cells, y1 = (y0 + 1) % cells;
    const fx = x - Math.floor(x), fy = y - Math.floor(y);
    const sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy);
    const vals = this.values;
    const top = vals[y0 * cells + x0] * (1 - sx) + vals[y0 * cells + x1] * sx;
    const bottom = vals[y1 * cells + x0] * (1 - sx) + vals[y1 * cells + x1] * sx;
    return top * (1 - sy) + bottom * sy;
  }
}

// Straight RGBA for the paper's tooth: fine grain over a faint mottle, tileable.
export function grainTilePixels(size = grainTileSize, seed = "paper") {
  const rng = new SketchRNG(seed);
  const fine2 = new ValueNoise(size / 2, rng);
  const mottle128 = new ValueNoise(Math.max(1, size / 128), rng);
  const mottle64 = new ValueNoise(Math.max(1, size / 64), rng);
  const data = new Uint8ClampedArray(size * size * 4);
  for (let j = 0; j < size; j++) {
    for (let i = 0; i < size; i++) {
      const u = i / size, v = j / size;
      const n = 0.75 * rng.unit() + 0.25 * fine2.sample(u, v);
      const fineA = Math.max(0, Math.min(1, 1.25 * n - 0.6)) * 0.45;
      const mottleA = (0.6 * mottle128.sample(u, v) + 0.4 * mottle64.sample(u, v)) * 0.05;
      const outA = fineA + mottleA * (1 - fineA);
      const p = (j * size + i) * 4;
      if (outA <= 0) continue;
      // The Swift tile is premultiplied; canvas pixels are straight, so divide back out.
      data[p] = (fineA * 51 + mottleA * 77 * (1 - fineA)) / outA;
      data[p + 1] = (fineA * 54 + mottleA * 82 * (1 - fineA)) / outA;
      data[p + 2] = (fineA * 61 + mottleA * 89 * (1 - fineA)) / outA;
      data[p + 3] = Math.min(255, Math.round(outA * 255));
    }
  }
  return data;
}

function canvasFrom(data, size) {
  const canvas = makeCanvas(size, size);
  const ctx = canvas?.getContext?.("2d");
  if (!ctx || typeof ImageData === "undefined") return null;
  ctx.putImageData(new ImageData(data, size, size), 0, 0);
  return canvas;
}

const inkTiles = new Map();
let grainTile;

export function inkTile(ink) {
  if (!inkTiles.has(ink)) {
    let tile = null;
    try {
      tile = canvasFrom(inkTilePixels(ink, `ink:${graphiteInks[ink].index}`), inkTileSize);
    } catch (err) {
      console.error("couldn't build a graphite ink texture; strokes fall back to flat color", { ink, err });
    }
    inkTiles.set(ink, tile);
  }
  return inkTiles.get(ink);
}

export function paperGrainTile() {
  if (grainTile === undefined) {
    const started = performance.now();
    try {
      grainTile = canvasFrom(grainTilePixels(), grainTileSize);
      if (grainTile) console.info("built the paper grain tile", { size: grainTileSize, ms: Math.round(performance.now() - started) });
    } catch (err) {
      console.error("couldn't build the paper grain; paper stays flat", { err });
      grainTile = null;
    }
  }
  return grainTile;
}

const hexCSS = (rgb) => `rgb(${rgb[0]}, ${rgb[1]}, ${rgb[2]})`;
export const inkColor = (ink) => hexCSS(graphiteInks[ink]?.rgb ?? graphiteInks.graphite.rgb);

// A pattern for strokes in `ink`, its 128 px tile laid at 64 user units (Swift draws it at scale 2).
export function inkStyle(ctx, ink) {
  const tile = inkTile(ink);
  if (!tile) return inkColor(ink);
  const pattern = ctx.createPattern(tile, "repeat");
  if (!pattern) return inkColor(ink);
  if (typeof DOMMatrix !== "undefined") pattern.setTransform(new DOMMatrix().scale(0.5));
  return pattern;
}

function tracePolyline(ctx, points) {
  ctx.beginPath();
  ctx.moveTo(points[0][0], points[0][1]);
  for (let i = 1; i < points.length; i++) ctx.lineTo(points[i][0], points[i][1]);
}

// GraphicsContext.drawSketch: each pass at its own weight and darkness, in the ink's grained texture.
export function drawSketch(ctx, passes, ink = "graphite", scale = 1) {
  const styles = new Map();
  ctx.save();
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  const base = ctx.globalAlpha;
  for (const pass of passes) {
    if (pass.points.length < 2) continue;
    const which = pass.ink ?? ink;
    if (!styles.has(which)) styles.set(which, inkStyle(ctx, which));
    ctx.strokeStyle = styles.get(which);
    ctx.globalAlpha = base * pass.opacity;
    ctx.lineWidth = pass.width * scale;
    tracePolyline(ctx, pass.points);
    ctx.stroke();
  }
  ctx.restore();
}

// drawColoredPencil: passes in a flat color, then the graphite grain knocked out of them.
export function drawColoredPencil(ctx, passes, cssColor, width, height) {
  const layer = makeCanvas(Math.ceil(width * dpr()), Math.ceil(height * dpr()));
  const lctx = layer?.getContext?.("2d");
  if (!lctx) return;
  lctx.scale(dpr(), dpr());
  lctx.lineCap = "round";
  lctx.lineJoin = "round";
  lctx.strokeStyle = cssColor;
  for (const pass of passes) {
    if (pass.points.length < 2) continue;
    lctx.globalAlpha = pass.opacity;
    lctx.lineWidth = pass.width;
    tracePolyline(lctx, pass.points);
    lctx.stroke();
  }
  lctx.globalAlpha = 1;
  lctx.globalCompositeOperation = "destination-in";
  lctx.fillStyle = inkStyle(lctx, "graphite");
  lctx.fillRect(0, 0, width, height);
  ctx.drawImage(layer, 0, 0, width, height);
}

export const dpr = () => (typeof window === "undefined" ? 1 : window.devicePixelRatio || 1);

// toothedColor: a CSS background of `base` with the grain baked in at 0.4, as a 256 px tile (512 px source).
const toothed = new Map();
export function toothedBackground(base = graphite.shell, grain = defaultGrain) {
  const key = `${base}|${grain}`;
  if (toothed.has(key)) return toothed.get(key);
  let css = base;
  const tile = paperGrainTile();
  const canvas = tile && makeCanvas(grainTileSize, grainTileSize);
  const ctx = canvas?.getContext?.("2d");
  if (ctx) {
    ctx.fillStyle = base;
    ctx.fillRect(0, 0, grainTileSize, grainTileSize);
    ctx.globalAlpha = grain;
    ctx.drawImage(tile, 0, 0);
    try {
      css = `${base} url("${canvas.toDataURL("image/png")}") 0 0 / 256px 256px repeat`;
    } catch (err) {
      console.error("couldn't encode the toothed background", { base, err });
    }
  }
  toothed.set(key, css);
  return css;
}

// The grain alone as a CSS image (for sheets drawn in SVG/CSS), 512 px laid at `cssSize`.
let grainURL;
export function grainImageURL() {
  if (grainURL === undefined) {
    const tile = paperGrainTile();
    try {
      grainURL = tile ? `url("${tile.toDataURL("image/png")}")` : null;
    } catch (err) {
      console.error("couldn't encode the grain tile", { err });
      grainURL = null;
    }
  }
  return grainURL;
}
