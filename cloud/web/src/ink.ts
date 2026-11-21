// Etch's open ink format (etch.ink, version 1), as the iPad writes it from PencilKit (Etch/Sync/PortableInk.swift).
// The web app reads and edits pages through this; anything it writes back must still parse on the iPad.

export type Channel = number | number[];

export interface InkPoints {
  count: number;
  x: Channel;
  y: Channel;
  t: Channel;
  width: Channel;
  height: Channel;
  opacity: Channel;
  force: Channel;
  azimuth: Channel;
  altitude: Channel;
  secondaryScale: Channel;
}

export type PathCommand = [string, ...number[]];

export interface InkStroke {
  id: string;
  ink: string;
  color: [number, number, number, number];
  created: number;
  transform?: [number, number, number, number, number, number];
  seed?: number;
  mask?: PathCommand[];
  points: InkPoints;
}

export interface InkPage {
  format: "etch.ink";
  version: number;
  strokes: InkStroke[];
}

export interface Point {
  x: number;
  y: number;
  t: number;
  width: number;
  height: number;
  opacity: number;
  force: number;
}

export class InkFormatError extends Error {}

export const supportedVersion = 1;
// Far past any stroke PencilKit records; a count past it is damage, and expanding it would hang the tab.
export const maximumPoints = 100_000;
const channels = ["x", "y", "t", "width", "height", "opacity", "force", "azimuth", "altitude", "secondaryScale"] as const;
const pathArity: Record<string, number> = { M: 2, L: 2, Q: 4, C: 6, Z: 0 };

// Checks everything the iPad checks before it rebuilds strokes, with the stroke and channel named on failure.
export function parseInk(json: unknown): InkPage {
  const page = json as Partial<InkPage>;
  if (page?.format !== "etch.ink") throw new InkFormatError(`Not Etch ink: format is ${JSON.stringify(page?.format)}`);
  if (typeof page.version !== "number" || page.version > supportedVersion) {
    throw new InkFormatError(`Etch ink version ${page.version} is newer than this web app reads (${supportedVersion})`);
  }
  if (!Array.isArray(page.strokes)) throw new InkFormatError("Etch ink has no strokes list");
  for (const stroke of page.strokes as unknown[] as InkStroke[]) {
    if (typeof stroke !== "object" || stroke === null) throw new InkFormatError(`A stroke is ${JSON.stringify(stroke)}, not an object`);
    const count = stroke.points?.count;
    if (typeof count !== "number" || !Number.isInteger(count) || count < 0) throw new InkFormatError(`Stroke ${stroke.id} has no point count`);
    if (count > maximumPoints) throw new InkFormatError(`Stroke ${stroke.id} has ${count} points, over the ${maximumPoints} a stroke can hold`);
    for (const name of channels) {
      const channel = stroke.points[name];
      if (typeof channel === "number" && Number.isFinite(channel)) continue;
      if (!Array.isArray(channel) || channel.length !== count) {
        throw new InkFormatError(`Stroke ${stroke.id} has ${Array.isArray(channel) ? channel.length : "no"} values of ${name} for ${count} points`);
      }
      if (!channel.every((v) => typeof v === "number" && Number.isFinite(v))) throw new InkFormatError(`Stroke ${stroke.id} has a value of ${name} that isn't a number`);
    }
    const numbers = (list: unknown[]) => list.every((v) => typeof v === "number" && Number.isFinite(v));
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
  return page as InkPage;
}

function value(channel: Channel, index: number): number {
  return typeof channel === "number" ? channel : channel[index];
}

// A stroke's points one by one, with steady channels filled in.
export function points(stroke: InkStroke): Point[] {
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

export interface Rect {
  x: number;
  y: number;
  width: number;
  height: number;
}

// Where a stroke's ink lies on the page: its points through its transform, grown by half the widest pen.
export function strokeBounds(stroke: InkStroke): Rect {
  const all = points(stroke);
  if (all.length === 0) return { x: 0, y: 0, width: 0, height: 0 };
  const [a, b, c, d, tx, ty] = stroke.transform ?? [1, 0, 0, 1, 0, 0];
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

export function pageBounds(page: InkPage): Rect | null {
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
export function cssColor(stroke: InkStroke): string {
  const [r, g, b, a] = stroke.color;
  return `rgba(${Math.round(r * 255)}, ${Math.round(g * 255)}, ${Math.round(b * 255)}, ${a})`;
}

// The page as JSON the iPad reads back: key order and steady channels as the iPad writes them.
export function serializeInk(page: InkPage): string {
  return JSON.stringify(parseInk(page));
}
