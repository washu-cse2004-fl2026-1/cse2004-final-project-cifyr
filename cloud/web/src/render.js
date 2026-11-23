// Draws a page on a 2D canvas the way the iPad shows it: paper pattern (PaperBackgroundView.swift), background
// picture, placed images, then each stroke. Coordinates are page points; the caller sets the scale.

import { points } from "./ink.js";

export const paperColor = "#F8F9F9";
export const lineColor = "rgb(218, 222, 225)";
export const dotColor = "rgb(201, 205, 209)";
export const spacing = 54;

/** @param {CanvasRenderingContext2D} ctx */
export function drawPaperPattern(ctx, paper, width, height) {
  ctx.save();
  if (paper === "ruled") {
    ctx.fillStyle = lineColor;
    for (let y = spacing * 2; y <= height; y += spacing) ctx.fillRect(0, y - 0.7, width, 1.4);
  } else if (paper === "grid") {
    ctx.fillStyle = lineColor;
    for (let x = spacing; x < width; x += spacing) ctx.fillRect(x - 0.7, 0, 1.4, height);
    for (let y = spacing; y < height; y += spacing) ctx.fillRect(0, y - 0.7, width, 1.4);
  } else if (paper === "dotted") {
    ctx.fillStyle = dotColor;
    ctx.beginPath();
    for (let y = spacing; y < height; y += spacing) {
      for (let x = spacing; x < width; x += spacing) {
        ctx.moveTo(x + 1.8, y);
        ctx.arc(x, y, 1.8, 0, Math.PI * 2);
      }
    }
    ctx.fill();
  }
  ctx.restore();
}

// A PDF page is fit and centered, as the iPad draws it; a picture fills the page.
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

const rgba = (color, alpha = color[3]) =>
  `rgba(${Math.round(color[0] * 255)}, ${Math.round(color[1] * 255)}, ${Math.round(color[2] * 255)}, ${alpha})`;

// How wide each ink lays down at a point. PencilKit's pen thins and swells with force; the others hold their width.
export function thickness(ink, point) {
  const size = Math.max(point.width, 0.5);
  if (ink === "pen" || ink === "fountainPen") return size * Math.min(1.4, Math.max(0.55, 0.55 + 0.45 * point.force));
  if (ink === "pencil" || ink === "crayon") return size * 0.9;
  return size;
}

// Translucent inks (a marker) are drawn whole into a scratch canvas, then laid down once, so a stroke crossing
// itself doesn't darken where its round caps overlap.
const translucent = (stroke) => stroke.ink === "marker" || stroke.ink === "watercolor" || stroke.color[3] < 0.999;

function tracePath(ctx, stroke, list) {
  const ink = stroke.ink;
  if (list.length === 1) {
    const p = list[0];
    ctx.beginPath();
    ctx.arc(p.x, p.y, thickness(ink, p) / 2, 0, Math.PI * 2);
    ctx.fill();
    return;
  }
  const steady = ink === "marker" || ink === "monoline" || ink === "watercolor";
  if (steady) {
    ctx.lineWidth = thickness(ink, list[0]);
    ctx.beginPath();
    ctx.moveTo(list[0].x, list[0].y);
    for (let i = 1; i < list.length - 1; i++) {
      const mx = (list[i].x + list[i + 1].x) / 2, my = (list[i].y + list[i + 1].y) / 2;
      ctx.quadraticCurveTo(list[i].x, list[i].y, mx, my);
    }
    ctx.lineTo(list[list.length - 1].x, list[list.length - 1].y);
    ctx.stroke();
    return;
  }
  for (let i = 1; i < list.length; i++) {
    const a = list[i - 1], b = list[i];
    ctx.lineWidth = (thickness(ink, a) + thickness(ink, b)) / 2;
    ctx.beginPath();
    ctx.moveTo(a.x, a.y);
    ctx.lineTo(b.x, b.y);
    ctx.stroke();
  }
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

/**
 * @param {CanvasRenderingContext2D} ctx
 * @param {import("./ink.js").InkStroke} stroke
 * @param {{ scratch?: () => CanvasRenderingContext2D | null }} [options]
 */
export function drawStroke(ctx, stroke, options = {}) {
  const list = points(stroke);
  if (list.length === 0) return;
  const see = translucent(stroke);
  const target = see && options.scratch ? options.scratch() : null;
  const draw = target ?? ctx;
  draw.save();
  if (target) {
    draw.setTransform(ctx.getTransform());
  }
  const t = stroke.transform;
  if (t) draw.transform(t[0], t[1], t[2], t[3], t[4], t[5]);
  if (stroke.mask?.length) draw.clip(maskPath(stroke.mask));
  const opacity = list.reduce((sum, p) => sum + p.opacity, 0) / list.length;
  const color = target ? rgba(stroke.color, 1) : rgba(stroke.color, stroke.color[3] * Math.min(1, opacity));
  draw.strokeStyle = color;
  draw.fillStyle = color;
  draw.lineCap = "round";
  draw.lineJoin = "round";
  // A pencil's grain reads as slightly lighter graphite.
  if (stroke.ink === "pencil" && !target) draw.globalAlpha = 0.88;
  tracePath(draw, stroke, list);
  draw.restore();
  if (target) {
    ctx.save();
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = stroke.color[3] * Math.min(1, opacity);
    ctx.drawImage(target.canvas, 0, 0);
    ctx.restore();
    target.save();
    target.setTransform(1, 0, 0, 1, 0, 0);
    target.clearRect(0, 0, target.canvas.width, target.canvas.height);
    target.restore();
  }
}

// Strokes are never changed in place, so each one's placed points are worked out once.
const placedCache = new WeakMap();

function placed(stroke) {
  let found = placedCache.get(stroke);
  if (found) return found;
  const [a, b, c, d, tx, ty] = stroke.transform ?? [1, 0, 0, 1, 0, 0];
  const list = points(stroke).map((p) => ({ x: a * p.x + c * p.y + tx, y: b * p.x + d * p.y + ty, w: p.width }));
  const box = { minX: Infinity, minY: Infinity, maxX: -Infinity, maxY: -Infinity };
  let widest = 0;
  for (const p of list) {
    box.minX = Math.min(box.minX, p.x); box.maxX = Math.max(box.maxX, p.x);
    box.minY = Math.min(box.minY, p.y); box.maxY = Math.max(box.maxY, p.y);
    widest = Math.max(widest, p.w);
  }
  const scale = Math.max(Math.hypot(a, b), 1e-6);
  const pad = (widest * scale) / 2;
  box.minX -= pad; box.minY -= pad; box.maxX += pad; box.maxY += pad;
  found = { list, box, scale };
  placedCache.set(stroke, found);
  return found;
}

// Whether the eraser at (x, y) with `radius` touches the stroke, in page points.
export function hitsStroke(stroke, x, y, radius) {
  const { list, box, scale } = placed(stroke);
  if (list.length === 0) return false;
  if (x < box.minX - radius || x > box.maxX + radius || y < box.minY - radius || y > box.maxY + radius) return false;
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
