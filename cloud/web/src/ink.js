// Etch's open ink format (etch.ink, version 1), as the iPad writes it from PencilKit (Etch/Sync/PortableInk.swift).
// The web app reads and edits pages through this; anything it writes back must still parse on the iPad.

/** @typedef {number | number[]} Channel */
/**
 * @typedef {{ count: number, x: Channel, y: Channel, t: Channel, width: Channel, height: Channel, opacity: Channel,
 *   force: Channel, azimuth: Channel, altitude: Channel, secondaryScale: Channel }} InkPoints
 */
/** @typedef {[string, ...number[]]} PathCommand */
/**
 * @typedef {{ id: string, ink: string, color: number[], created: number, transform?: number[], seed?: number,
 *   mask?: PathCommand[], points: InkPoints }} InkStroke
 */
/** @typedef {{ format: "etch.ink", version: number, strokes: InkStroke[] }} InkPage */
/** @typedef {{ x: number, y: number, t: number, width: number, height: number, opacity: number, force: number }} Point */
/** @typedef {{ x: number, y: number, width: number, height: number }} Rect */

import { sortedJSON } from "./json.js";

export class InkFormatError extends Error {}

export const supportedVersion = 1;
// Far past any stroke PencilKit records; a count past it is damage, and expanding it would hang the tab.
export const maximumPoints = 100_000;
export const channels = ["x", "y", "t", "width", "height", "opacity", "force", "azimuth", "altitude", "secondaryScale"];
// The inks PortableInk names; anything else draws as pen on the iPad.
export const inkNames = ["pen", "pencil", "marker", "monoline", "fountainPen", "watercolor", "crayon"];
const pathArity = { M: 2, L: 2, Q: 4, C: 6, Z: 0 };

const isNumber = (v) => typeof v === "number" && Number.isFinite(v);
const numbers = (list) => list.every(isNumber);

// Checks everything the iPad checks before it rebuilds strokes, with the stroke and channel named on failure.
/** @returns {InkPage} */
export function parseInk(json) {
  const page = json;
  if (page?.format !== "etch.ink") throw new InkFormatError(`Not Etch ink: format is ${JSON.stringify(page?.format)}`);
  if (typeof page.version !== "number" || page.version > supportedVersion) {
    throw new InkFormatError(`Etch ink version ${page.version} is newer than this web app reads (${supportedVersion})`);
  }
  if (!Array.isArray(page.strokes)) throw new InkFormatError("Etch ink has no strokes list");
  for (const stroke of page.strokes) {
    if (typeof stroke !== "object" || stroke === null) throw new InkFormatError(`A stroke is ${JSON.stringify(stroke)}, not an object`);
    const count = stroke.points?.count;
    if (typeof count !== "number" || !Number.isInteger(count) || count < 0) throw new InkFormatError(`Stroke ${stroke.id} has no point count`);
    if (count > maximumPoints) throw new InkFormatError(`Stroke ${stroke.id} has ${count} points, over the ${maximumPoints} a stroke can hold`);
    for (const name of channels) {
      const channel = stroke.points[name];
      if (isNumber(channel)) continue;
      if (!Array.isArray(channel) || channel.length !== count) {
        throw new InkFormatError(`Stroke ${stroke.id} has ${Array.isArray(channel) ? channel.length : "no"} values of ${name} for ${count} points`);
      }
      if (!numbers(channel)) throw new InkFormatError(`Stroke ${stroke.id} has a value of ${name} that isn't a number`);
    }
    if (!Array.isArray(stroke.color) || stroke.color.length !== 4 || !numbers(stroke.color)) throw new InkFormatError(`Stroke ${stroke.id} has no RGBA color`);
    if (stroke.transform !== undefined && (!Array.isArray(stroke.transform) || stroke.transform.length !== 6 || !numbers(stroke.transform))) {
      throw new InkFormatError(`Stroke ${stroke.id} has a transform that isn't 6 numbers`);
    }
    if (stroke.mask !== undefined && !Array.isArray(stroke.mask)) throw new InkFormatError(`Stroke ${stroke.id}'s mask isn't a list`);
    for (const command of stroke.mask ?? []) {
      if (!Array.isArray(command)) throw new InkFormatError(`Stroke ${stroke.id}'s mask has ${JSON.stringify(command)}, not a command`);
      const [op, ...values] = command;
      if (pathArity[op] !== values.length || !numbers(values)) throw new InkFormatError(`Stroke ${stroke.id}'s mask has ${op} with ${values.length} values`);
    }
  }
  return page;
}

function value(channel, index) {
  return typeof channel === "number" ? channel : channel[index];
}

// A stroke's points one by one, with steady channels filled in.
/** @param {InkStroke} stroke @returns {Point[]} */
export function points(stroke) {
  const p = stroke.points;
  return Array.from({ length: p.count }, (_, i) => ({
    x: value(p.x, i),
    y: value(p.y, i),
    t: value(p.t, i),
    width: value(p.width, i),
    height: value(p.height, i),
    opacity: value(p.opacity, i),
    force: value(p.force, i),
  }));
}

const identity = [1, 0, 0, 1, 0, 0];

// Where a stroke's ink lies on the page: its points through its transform, grown by half the widest pen.
/** @param {InkStroke} stroke @returns {Rect} */
export function strokeBounds(stroke) {
  const all = points(stroke);
  if (all.length === 0) return { x: 0, y: 0, width: 0, height: 0 };
  const [a, b, c, d, tx, ty] = stroke.transform ?? identity;
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity, pen = 0;
  for (const point of all) {
    const x = a * point.x + c * point.y + tx, y = b * point.x + d * point.y + ty;
    minX = Math.min(minX, x); maxX = Math.max(maxX, x);
    minY = Math.min(minY, y); maxY = Math.max(maxY, y);
    pen = Math.max(pen, point.width, point.height);
  }
  const half = (pen * Math.max(Math.hypot(a, b), Math.hypot(c, d))) / 2;
  return { x: minX - half, y: minY - half, width: maxX - minX + half * 2, height: maxY - minY + half * 2 };
}

/** @param {InkPage} page @returns {Rect | null} */
export function pageBounds(page) {
  const rects = page.strokes.map(strokeBounds).filter((r) => r.width > 0 || r.height > 0);
  if (rects.length === 0) return null;
  // A loop, not Math.min(...rects): spreading tens of thousands of strokes overflows the call stack.
  let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (const r of rects) {
    minX = Math.min(minX, r.x); minY = Math.min(minY, r.y);
    maxX = Math.max(maxX, r.x + r.width); maxY = Math.max(maxY, r.y + r.height);
  }
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
}

// CSS for a stroke's color, as it looks on light paper.
/** @param {InkStroke} stroke */
export function cssColor(stroke) {
  const [r, g, b, a] = stroke.color;
  return `rgba(${Math.round(r * 255)}, ${Math.round(g * 255)}, ${Math.round(b * 255)}, ${a})`;
}

// The page as JSON the iPad reads back: key order and steady channels as the iPad writes them.
/** @param {InkPage} page */
export function serializeInk(page) {
  return sortedJSON(parseInk(page));
}

// PortableInk.Channel.of: rounded to `places`, and one number when every value rounds the same.
/** @param {number[]} values @param {number} places @returns {Channel} */
export function channelOf(values, places) {
  const factor = 10 ** places;
  const rounded = values.map((v) => Math.round(v * factor) / factor);
  if (rounded.length > 0 && rounded.every((v) => v === rounded[0])) return rounded[0];
  return rounded;
}

// Same as the iPad: uppercase, so ids compare equal across both sides.
export function newID() {
  return crypto.randomUUID().toUpperCase();
}

/**
 * A stroke drawn in the browser, rounded as the iPad rounds its own.
 * @param {{ ink: string, color: number[], created?: number, id?: string, seed?: number,
 *   points: { x: number, y: number, t: number, width: number, force: number, azimuth?: number, altitude?: number }[] }} drawn
 * @returns {InkStroke}
 */
export function makeStroke(drawn) {
  if (!inkNames.includes(drawn.ink)) throw new InkFormatError(`The web app can't write ink ${JSON.stringify(drawn.ink)}`);
  const list = drawn.points;
  const pick = (name, fallback) => list.map((p) => p[name] ?? fallback);
  const stroke = {
    id: drawn.id ?? newID(),
    ink: drawn.ink,
    color: drawn.color.map((c) => Math.round(Math.min(1, Math.max(0, c)) * 10_000) / 10_000),
    created: drawn.created ?? Date.now() / 1000,
    points: {
      count: list.length,
      x: channelOf(pick("x"), 2),
      y: channelOf(pick("y"), 2),
      t: channelOf(pick("t"), 4),
      width: channelOf(pick("width"), 2),
      height: channelOf(pick("width"), 2),
      opacity: channelOf(list.map(() => 1), 3),
      force: channelOf(pick("force", 1), 3),
      azimuth: channelOf(pick("azimuth", 0), 3),
      altitude: channelOf(pick("altitude", Math.PI / 2), 3),
      secondaryScale: channelOf(list.map(() => 1), 3),
    },
  };
  if (drawn.seed !== undefined) stroke.seed = drawn.seed >>> 0;
  return stroke;
}

/** @param {InkStroke[]} strokes @returns {InkPage} */
export function inkPage(strokes) {
  return { format: "etch.ink", version: supportedVersion, strokes };
}
