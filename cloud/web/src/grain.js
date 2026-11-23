// The paper's tooth, rendered once to two small tiles. The prototype's feTurbulence SVG looked the same but was
// re-rasterized at device pixel ratio on every sheet, which stalled painting for seconds on 2x screens.

import { rng } from "./sketch.js";

function tile(size, paint) {
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = size;
  const ctx = canvas.getContext("2d");
  if (!ctx) return null;
  const image = ctx.createImageData(size, size);
  paint(image.data, size);
  ctx.putImageData(image, 0, 0);
  return canvas.toDataURL("image/png");
}

// Fine tooth: sparse specks, as feColorMatrix's alpha = 1.25n - 0.6 leaves them.
function tooth(data, size) {
  const r = rng("grain:tooth");
  for (let i = 0; i < size * size; i++) {
    const n = (r() + r() + r()) / 3;
    const a = Math.max(0, Math.min(1, (n - 0.56) * 1.5));
    data[i * 4] = 51;
    data[i * 4 + 1] = 54;
    data[i * 4 + 2] = 61;
    data[i * 4 + 3] = Math.round(a * 255);
  }
}

// Cloudy mottling: low-frequency value noise that wraps, so the tile repeats without a seam.
function mottle(data, size) {
  const r = rng("grain:mottle");
  const octaves = [8, 16, 32, 64].map((cells) => ({ cells, grid: Array.from({ length: cells * cells }, () => r()) }));
  const smooth = (t) => t * t * (3 - 2 * t);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      let n = 0, weight = 0, amp = 1;
      for (const { cells, grid } of octaves) {
        const fx = (x / size) * cells, fy = (y / size) * cells;
        const x0 = Math.floor(fx), y0 = Math.floor(fy);
        const tx = smooth(fx - x0), ty = smooth(fy - y0);
        const at = (i, j) => grid[((j % cells) * cells) + (i % cells)];
        const top = at(x0, y0) * (1 - tx) + at(x0 + 1, y0) * tx;
        const bottom = at(x0, y0 + 1) * (1 - tx) + at(x0 + 1, y0 + 1) * tx;
        n += (top * (1 - ty) + bottom * ty) * amp;
        weight += amp;
        amp /= 2;
      }
      const p = (y * size + x) * 4;
      data[p] = 77;
      data[p + 1] = 82;
      data[p + 2] = 89;
      data[p + 3] = Math.round((n / weight) * 0.05 * 255);
    }
  }
}

export function installGrain(root = document.documentElement) {
  try {
    const a = tile(220, tooth);
    const b = tile(256, mottle);
    if (!a || !b) return;
    root.style.setProperty("--grain-a", `url("${a}")`);
    root.style.setProperty("--grain-b", `url("${b}")`);
  } catch (err) {
    console.error("couldn't draw the paper grain; pages stay plain", { err });
  }
}
