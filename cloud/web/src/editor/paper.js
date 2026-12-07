// The page's paper as PaperBackgroundView.swift draws it: paper color, the grain tile (256 page points, 0.4), rules,
// grid or dots every 54 points fading out when zoomed far out, then a PDF page (fit and centered) or a picture.

import { graphite } from "../graphite/palette.js";
import { defaultGrain, paperGrainTile } from "../graphite/texture.js";

export const paperColor = graphite.paper;

// Mobile Safari refuses canvases past about 16.7 million pixels; a zoomed page renders a little softer instead.
const maxCanvasPixels = 16_000_000;

export function pixelScale(width, height, renderZoom, dpr) {
  return Math.max(0.05, Math.min(renderZoom * dpr, Math.sqrt(maxCanvasPixels / Math.max(1, width * height))));
}
export const lineColor = "rgb(218, 222, 225)";
export const dotColor = "rgb(201, 205, 209)";
export const spacing = 54;

// clamp((54 * zoom - 8) / 6, 0, 1): gone when a square is under 8 screen points.
export const patternOpacity = (zoom) => Math.min(1, Math.max(0, (spacing * zoom - 8) / 6));

// A page draws its rect from the origin; an endless canvas passes the visible rect and draws past the page's edges.
export function drawPattern(ctx, paper, width, height, { left = 0, top = 0, endless = false } = {}) {
  ctx.save();
  const from = (start, min) => (endless ? Math.ceil(start / spacing) * spacing : Math.max(min, Math.ceil(start / spacing) * spacing));
  if (paper === "ruled") {
    ctx.fillStyle = lineColor;
    for (let y = from(top, spacing * 2); y <= top + height; y += spacing) ctx.fillRect(left, y - 0.7, width, 1.4);
  } else if (paper === "grid") {
    ctx.fillStyle = lineColor;
    for (let x = from(left, spacing); x < left + width; x += spacing) ctx.fillRect(x - 0.7, top, 1.4, height);
    for (let y = from(top, spacing); y < top + height; y += spacing) ctx.fillRect(left, y - 0.7, width, 1.4);
  } else if (paper === "dotted") {
    ctx.fillStyle = dotColor;
    ctx.beginPath();
    for (let y = from(top, spacing); y < top + height; y += spacing) {
      for (let x = from(left, spacing); x < left + width; x += spacing) {
        ctx.moveTo(x + 1.8, y);
        ctx.arc(x, y, 1.8, 0, Math.PI * 2);
      }
    }
    ctx.fill();
  }
  ctx.restore();
}

// The grain tile shrunk to the pixels it will cover: a pattern fill doesn't mipmap, so a 512 px tile laid over
// 100 screen pixels sparkles instead of averaging out the way the iPad's GPU does.
const shrunk = new Map();
function grainAt(pixels) {
  const tile = paperGrainTile();
  if (!tile) return null;
  const size = Math.max(16, Math.min(512, Math.round(pixels)));
  if (size >= 512) return { canvas: tile, size: 512 };
  if (!shrunk.has(size)) {
    let source = tile, current = 512;
    while (current / 2 >= size) {
      const half = document.createElement("canvas");
      half.width = half.height = current / 2;
      const c = half.getContext("2d");
      c.imageSmoothingQuality = "high";
      c.drawImage(source, 0, 0, current / 2, current / 2);
      source = half;
      current /= 2;
    }
    const out = document.createElement("canvas");
    out.width = out.height = size;
    const c = out.getContext("2d");
    c.imageSmoothingQuality = "high";
    c.drawImage(source, 0, 0, size, size);
    if (shrunk.size > 24) shrunk.clear();
    shrunk.set(size, out);
  }
  return { canvas: shrunk.get(size), size };
}

// Paper color and tooth over a rect in page points. The 512 px tile covers 256 points, as on the iPad.
export function drawPaper(ctx, x, y, width, height) {
  ctx.fillStyle = paperColor;
  ctx.fillRect(x, y, width, height);
  const pixelsPerPoint = Math.hypot(ctx.getTransform?.().a ?? 2, ctx.getTransform?.().b ?? 0);
  const grain = grainAt(256 * pixelsPerPoint);
  if (!grain) return;
  const pattern = ctx.createPattern(grain.canvas, "repeat");
  if (!pattern) return;
  if (typeof DOMMatrix !== "undefined") pattern.setTransform(new DOMMatrix().scale(256 / grain.size));
  ctx.save();
  ctx.globalAlpha = defaultGrain;
  ctx.fillStyle = pattern;
  ctx.fillRect(x, y, width, height);
  ctx.restore();
}

// A PDF page is fit and centered on the paper; a picture is stretched to the page.
export function drawBackground(ctx, image, kind, width, height) {
  if (!image) return;
  const iw = image.naturalWidth ?? image.width, ih = image.naturalHeight ?? image.height;
  if (!iw || !ih) return;
  if (kind === "pdf") {
    const scale = Math.min(width / iw, height / ih);
    ctx.drawImage(image, (width - iw * scale) / 2, (height - ih * scale) / 2, iw * scale, ih * scale);
  } else {
    ctx.drawImage(image, 0, 0, width, height);
  }
}

// CGRect's Codable form: [[x, y], [width, height]].
export function frameRect(frame) {
  if (Array.isArray(frame) && Array.isArray(frame[0]) && Array.isArray(frame[1])) {
    return { x: frame[0][0], y: frame[0][1], width: frame[1][0], height: frame[1][1] };
  }
  if (frame && typeof frame === "object") return { x: frame.x ?? 0, y: frame.y ?? 0, width: frame.width ?? 0, height: frame.height ?? 0 };
  return { x: 0, y: 0, width: 0, height: 0 };
}

// A map that forgets the least recently used entries past `limit`, handing each to `evict`.
export class LRU {
  constructor(limit, evict = () => {}) {
    this.limit = limit;
    this.evict = evict;
    this.map = new Map();
  }
  get(key) {
    if (!this.map.has(key)) return undefined;
    const value = this.map.get(key);
    this.map.delete(key);
    this.map.set(key, value);
    return value;
  }
  has(key) {
    return this.map.has(key);
  }
  set(key, value) {
    this.map.delete(key);
    this.map.set(key, value);
    while (this.map.size > this.limit) {
      const [oldest, old] = this.map.entries().next().value;
      this.map.delete(oldest);
      this.evict(old, oldest);
    }
  }
  delete(key) {
    return this.map.delete(key);
  }
  keys() {
    return [...this.map.keys()];
  }
  get size() {
    return this.map.size;
  }
}

// PDF documents opened with pdf.js, one per notebook asset (keyed "<notebookID>/<filename>"), destroyed when the
// notebook closes; rendered pages kept for the few most recently drawn, their bitmaps released when they go.
const renderedPages = 8;
const documents = new Map();
const renders = new LRU(renderedPages, (render, key) => {
  render.then((canvas) => {
    if (canvas) canvas.width = canvas.height = 0;
  });
  console.info("let go of a rendered PDF page", { key });
});
export const pdfCaches = { documents, renders };

async function loadPDFJS() {
  const pdfjs = await import("pdfjs-dist");
  if (!pdfjs.GlobalWorkerOptions.workerSrc) {
    pdfjs.GlobalWorkerOptions.workerSrc = new URL("pdfjs-dist/build/pdf.worker.min.mjs", import.meta.url).toString();
  }
  return pdfjs;
}

// Each page's size in points as shown (rotation applied), for an import; a copy of the bytes goes to pdf.js, which
// takes ownership of what it's given.
export async function pdfPageSizes(bytes) {
  const pdfjs = await loadPDFJS();
  // This pdf.js lets go of a document through its loading task; the document itself has no destroy().
  const task = pdfjs.getDocument({ data: bytes.slice() });
  const doc = await task.promise;
  try {
    const sizes = [];
    for (let i = 1; i <= doc.numPages; i++) {
      const page = await doc.getPage(i);
      const viewport = page.getViewport({ scale: 1 });
      sizes.push({ width: Math.round(viewport.width * 100) / 100, height: Math.round(viewport.height * 100) / 100 });
      page.cleanup?.();
    }
    return sizes;
  } finally {
    await task.destroy();
  }
}

export function openPDF(key, readBlob) {
  if (!documents.has(key)) {
    documents.set(key, (async () => {
      const blob = await readBlob();
      if (!blob) return null;
      const pdfjs = await loadPDFJS();
      const data = new Uint8Array(await blob.arrayBuffer());
      const doc = await pdfjs.getDocument({ data }).promise;
      console.info("opened a PDF background", { key, pages: doc.numPages });
      return doc;
    })().catch((err) => {
      console.error("couldn't open a PDF background", { key, err });
      documents.delete(key);
      return null;
    }));
  }
  return documents.get(key);
}

// Every PDF a notebook opened (keys starting with `prefix`): its documents destroyed, its renders dropped.
export async function closePDFs(prefix) {
  for (const key of renders.keys()) {
    if (!key.startsWith(prefix)) continue;
    const render = renders.get(key);
    renders.delete(key);
    render?.then((canvas) => {
      if (canvas) canvas.width = canvas.height = 0;
    });
  }
  const closing = [...documents.keys()].filter((key) => key.startsWith(prefix));
  await Promise.all(closing.map(async (key) => {
    const doc = await documents.get(key);
    documents.delete(key);
    try {
      await doc?.destroy?.();
      console.info("closed a PDF background", { key });
    } catch (err) {
      console.error("couldn't close a PDF background", { key, err });
    }
  }));
}

// One PDF page rendered at `pixelsPerPoint` of its own size (crop box, rotation honored by pdf.js's viewport).
export function renderPDFPage(key, readBlob, pageIndex, pixelsPerPoint) {
  const scale = Math.max(0.25, Math.min(3, Math.round(pixelsPerPoint * 4) / 4));
  const renderKey = `${key}|${pageIndex}|${scale}`;
  const cached = renders.get(renderKey);
  if (cached) return cached;
  const render = (async () => {
    const doc = await openPDF(key, readBlob);
    if (!doc || pageIndex >= doc.numPages) return null;
    const page = await doc.getPage(pageIndex + 1);
    const viewport = page.getViewport({ scale });
    const canvas = document.createElement("canvas");
    canvas.width = Math.ceil(viewport.width);
    canvas.height = Math.ceil(viewport.height);
    await page.render({ canvas, canvasContext: canvas.getContext("2d"), viewport }).promise;
    page.cleanup?.();
    return canvas;
  })().catch((err) => {
    console.error("couldn't render a PDF page", { key, pageIndex, scale, err });
    renders.delete(renderKey);
    return null;
  });
  renders.set(renderKey, render);
  return render;
}
