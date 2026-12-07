// A notebook as a PDF, made in the browser (ExportService.notebookPDF on the iPad): each page drawn as PageView
// draws it (paper, PDF or picture, placed images, ink) and written into a small PDF as one JPEG per page.

import { drawStroke, scratchFor, strokeBox } from "./inkRender.js";
import { drawBackground, drawPaper, drawPattern, frameRect, renderPDFPage } from "./paper.js";
import { pageSize } from "./viewport.js";

// 2 pixels per point is 144 dpi: sharp handwriting, a few hundred KB a page.
export const exportScale = 2;
const maxPixels = 4096;
const canvasMargin = 36;

async function decodeImage(blob) {
  if (!blob) return null;
  if (typeof createImageBitmap === "function") return createImageBitmap(blob);
  const url = URL.createObjectURL(blob);
  try {
    const img = new Image();
    await new Promise((resolve, reject) => { img.onload = resolve; img.onerror = reject; img.src = url; });
    return img;
  } finally {
    URL.revokeObjectURL(url);
  }
}

// The part of an endless canvas worth printing: its ink, with a margin.
function inkArea(strokes) {
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const s of strokes) {
    const b = strokeBox(s);
    minX = Math.min(minX, b.x); minY = Math.min(minY, b.y);
    maxX = Math.max(maxX, b.x + b.width); maxY = Math.max(maxY, b.y + b.height);
  }
  if (!Number.isFinite(minX)) return { x: 0, y: 0, width: 612, height: 792 };
  return { x: minX - canvasMargin, y: minY - canvasMargin, width: maxX - minX + 2 * canvasMargin, height: maxY - minY + 2 * canvasMargin };
}

// One page drawn onto a new canvas; `area` is the page-point rectangle shown, the whole page unless it's a canvas.
export async function renderPage(session, page, { canvasMode = false } = {}) {
  await session.loadPage(page.id);
  const state = session.pageState(page.id);
  if (state.status !== "ready") throw new Error(`page ${page.id} isn't readable here yet (${state.status})`);
  const strokes = state.strokes;
  const size = pageSize(page);
  const area = canvasMode ? inkArea(strokes) : { x: 0, y: 0, width: size.width, height: size.height };
  const scale = Math.min(exportScale, maxPixels / Math.max(area.width, area.height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(area.width * scale));
  canvas.height = Math.max(1, Math.round(area.height * scale));
  const ctx = canvas.getContext("2d");
  ctx.setTransform(scale, 0, 0, scale, -area.x * scale, -area.y * scale);
  drawPaper(ctx, area.x, area.y, area.width, area.height);
  const background = page.backgroundAsset;
  if (background?.kind === "pdf") {
    const rendered = await renderPDFPage(`${session.notebookID}/${background.filename}`, () => session.asset(background.filename), background.pageIndex ?? 0, scale);
    drawBackground(ctx, rendered, "pdf", size.width, size.height);
  } else if (background?.kind === "image") {
    drawBackground(ctx, await decodeImage(await session.asset(background.filename)), "image", size.width, size.height);
  } else {
    drawPattern(ctx, page.paper, canvasMode ? area.width : size.width, canvasMode ? area.height : size.height,
      canvasMode ? { left: area.x, top: area.y, endless: true } : {});
  }
  for (const img of page.images ?? []) {
    const decoded = await decodeImage(await session.asset(img.filename)).catch((err) => {
      console.error("couldn't decode a placed image for export", { pageID: page.id, filename: img.filename, err });
      return null;
    });
    if (!decoded) continue;
    const r = frameRect(img.frame);
    ctx.drawImage(decoded, r.x, r.y, r.width, r.height);
  }
  const scratch = scratchFor(canvas);
  for (const stroke of strokes) drawStroke(ctx, stroke, { scratch });
  return { canvas, width: area.width, height: area.height };
}

const encoder = new TextEncoder();

function jpegBytes(canvas, quality = 0.88) {
  return new Promise((resolve, reject) => {
    canvas.toBlob((blob) => (blob ? blob.arrayBuffer().then((b) => resolve(new Uint8Array(b)), reject) : reject(new Error("the page couldn't be encoded as JPEG"))), "image/jpeg", quality);
  });
}

// A PDF of full-page JPEGs: [{ jpeg: Uint8Array, pixelWidth, pixelHeight, width, height }] with sizes in points.
export function pdfOfImages(pages, { title = "Etch notebook" } = {}) {
  const chunks = [];
  const offsets = [];
  let length = 0;
  const push = (part) => {
    const bytes = typeof part === "string" ? encoder.encode(part) : part;
    chunks.push(bytes);
    length += bytes.length;
  };
  const object = (id, body, stream = null) => {
    offsets[id] = length;
    push(`${id} 0 obj\n${body}\n`);
    if (stream) {
      push("stream\n");
      push(stream);
      push("\nendstream\n");
    }
    push("endobj\n");
  };
  push("%PDF-1.4\n%\u00e2\u00e3\u00cf\u00d3\n");
  const kids = pages.map((_, i) => `${4 + i * 3} 0 R`).join(" ");
  const safeTitle = title.replace(/[\\()]/g, "\\$&").replace(/[^\x20-\x7e]/g, "?");
  object(1, "<< /Type /Catalog /Pages 2 0 R >>");
  object(2, `<< /Type /Pages /Kids [${kids}] /Count ${pages.length} >>`);
  object(3, `<< /Title (${safeTitle}) /Producer (Etch web) >>`);
  pages.forEach((p, i) => {
    const pageID = 4 + i * 3, imageID = pageID + 1, contentID = pageID + 2;
    const w = +p.width.toFixed(2), h = +p.height.toFixed(2);
    object(pageID, `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${w} ${h}] /Resources << /XObject << /Im${i} ${imageID} 0 R >> >> /Contents ${contentID} 0 R >>`);
    object(imageID, `<< /Type /XObject /Subtype /Image /Width ${p.pixelWidth} /Height ${p.pixelHeight} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${p.jpeg.length} >>`, p.jpeg);
    const content = encoder.encode(`q ${w} 0 0 ${h} 0 0 cm /Im${i} Do Q`);
    object(contentID, `<< /Length ${content.length} >>`, content);
  });
  const count = 4 + pages.length * 3;
  const xref = length;
  push(`xref\n0 ${count}\n0000000000 65535 f \n`);
  for (let id = 1; id < count; id++) push(`${String(offsets[id]).padStart(10, "0")} 00000 n \n`);
  push(`trailer\n<< /Size ${count} /Root 1 0 R /Info 3 0 R >>\nstartxref\n${xref}\n%%EOF\n`);
  return new Blob(chunks, { type: "application/pdf" });
}

// Every page of the open notebook, in order. `onProgress(done, total)` follows along.
export async function notebookPDF(session, pages, { name, canvasMode = false, onProgress = () => {} } = {}) {
  console.info("exporting a notebook as PDF", { notebookID: session.notebookID, pages: pages.length, canvasMode });
  const out = [];
  for (const [i, page] of pages.entries()) {
    const { canvas, width, height } = await renderPage(session, page, { canvasMode });
    out.push({ jpeg: await jpegBytes(canvas), pixelWidth: canvas.width, pixelHeight: canvas.height, width, height });
    onProgress(i + 1, pages.length);
  }
  return pdfOfImages(out, { title: name });
}

// A file name a download or a share sheet will take: no slashes or colons, never empty.
export function fileName(name, extension) {
  const base = (name ?? "").replace(/[\\/:*?"<>|]+/g, " ").replace(/\s+/g, " ").trim() || "Etch notebook";
  return `${base}.${extension}`;
}

// The share sheet where the browser has one for files (Safari, phones), else a download.
export async function deliverFile(blob, filename) {
  const file = typeof File === "function" ? new File([blob], filename, { type: blob.type }) : null;
  if (file && navigator.canShare?.({ files: [file] })) {
    try {
      await navigator.share({ files: [file], title: filename });
      return "shared";
    } catch (err) {
      if (err?.name === "AbortError") return "cancelled";
      console.error("the share sheet failed; downloading instead", { filename, err });
    }
  }
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  document.body.appendChild(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
  return "downloaded";
}
