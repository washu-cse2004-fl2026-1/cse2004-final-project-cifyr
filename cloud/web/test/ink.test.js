import { describe, expect, it } from "vitest";
import realPage from "../../fixtures/ipad-attempt-24.ink.json";
import sample from "../../fixtures/sample.ink.json";
import { channels, cssColor, InkFormatError, inkPage, makeStroke, pageBounds, parseInk, points, serializeInk, strokeBounds } from "../src/ink.js";

// The web app reads pages the iPad wrote: the fixtures come from Etch's Swift tests (PortableInkTests), so a change to
// the format on either side breaks here first.

describe("reading the iPad's ink", () => {
  it("reads a real page", () => {
    const page = parseInk(realPage);
    expect(page.strokes.length).toBeGreaterThan(5);
    for (const stroke of page.strokes) expect(points(stroke)).toHaveLength(stroke.points.count);
    const bounds = pageBounds(page);
    expect(bounds.width).toBeGreaterThan(20);
    expect(bounds.height).toBeGreaterThan(20);
  });

  it("fills in steady channels", () => {
    const page = parseInk(sample);
    const first = points(page.strokes[0]);
    expect(first.every((p) => p.opacity === 1)).toBe(true);
    expect(first[3].x).toBeCloseTo(61.9, 5);
  });

  it("knows each ink and color", () => {
    const page = parseInk(sample);
    expect(page.strokes.map((s) => s.ink)).toEqual(["pen", "pencil", "marker", "monoline", "pen"]);
    expect(cssColor(page.strokes[1])).toBe("rgba(33, 140, 33, 1)");
    expect(page.strokes[4].mask?.[0][0]).toBe("M");
  });

  it("places a transformed stroke where it's drawn", () => {
    const page = parseInk(sample);
    const turned = page.strokes[3];
    expect(turned.transform).toBeDefined();
    const plain = { ...turned, transform: undefined };
    expect(strokeBounds(turned)).not.toEqual(strokeBounds(plain));
  });

  it("writes back exactly what it read", () => {
    const page = parseInk(sample);
    expect(JSON.parse(serializeInk(page))).toEqual(sample);
  });

  it.each([
    ["another format", { ...sample, format: "svg" }, "Not Etch ink"],
    ["a newer version", { ...sample, version: 2 }, "newer than this web app"],
    ["a short channel", { ...sample, strokes: [{ ...sample.strokes[0], points: { ...sample.strokes[0].points, x: [1, 2] } }] }, "values of x"],
    // Found in review: these threw TypeErrors or hung the tab instead of naming the damage.
    ["a null stroke", { ...sample, strokes: [null] }, "not an object"],
    ["a billion steady points", { ...sample, strokes: [{ ...sample.strokes[0], points: { count: 1e9, x: 1, y: 1, t: 0, width: 1, height: 1, opacity: 1, force: 1, azimuth: 0, altitude: 1, secondaryScale: 1 } }] }, "over the"],
    ["a fractional count", { ...sample, strokes: [{ ...sample.strokes[0], points: { ...sample.strokes[0].points, count: 2.5 } }] }, "no point count"],
    ["a mask that isn't a list", { ...sample, strokes: [{ ...sample.strokes[0], mask: "M 0 0" }] }, "mask isn't a list"],
    ["a color with a string", { ...sample, strokes: [{ ...sample.strokes[0], color: [0, 0, 0, "1); background: url(x"] }] }, "no RGBA color"],
  ])("names what's wrong with %s", (_, json, message) => {
    expect(() => parseInk(json)).toThrow(InkFormatError);
    expect(() => parseInk(json)).toThrow(message);
  });
});

// The editor's behavior lives beside the code that does it: pointer drawing, pressure, touch and the eraser in
// components.test.jsx; undo, redo, If-Match saves and conflict merges in sync.test.js and merge.test.js. These are the
// format-level promises, and what isn't built yet.
describe("editing a page in the browser", () => {
  const drawn = () => makeStroke({
    ink: "pen",
    color: [0.07, 0.07, 0.07, 1],
    created: 1_800_000_000.25,
    points: [
      { x: 10.123, y: 20.456, t: 0, width: 3.5, force: 0.5 },
      { x: 30.001, y: 40.009, t: 0.01666, width: 3.5, force: 0.8 },
    ],
  });

  it("writes a drawn stroke the way PortableInk writes one: every channel, steady ones as one number", () => {
    const stroke = drawn();
    expect(stroke.id).toMatch(/^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/);
    expect(stroke.transform).toBeUndefined();
    expect(stroke.points).toEqual({
      count: 2, x: [10.12, 30], y: [20.46, 40.01], t: [0, 0.0167], width: 3.5, height: 3.5, opacity: 1,
      force: [0.5, 0.8], azimuth: 0, altitude: 1.571, secondaryScale: 1,
    });
    expect(Object.keys(stroke.points).sort()).toEqual([...channels, "count"].sort());
  });

  it("serializes a page with a new stroke that reads back unchanged", () => {
    const page = inkPage([...parseInk(structuredClone(sample)).strokes, drawn()]);
    const back = parseInk(JSON.parse(serializeInk(page)));
    expect(back).toEqual(page);
  });

  it("only writes inks the iPad knows", () => {
    expect(() => makeStroke({ ink: "laser", color: [0, 0, 0, 1], points: [] })).toThrow("can't write ink");
  });

  it("keeps stroke ids, so the iPad's merge sees an edit, not a delete and a new stroke", () => {
    const original = parseInk(structuredClone(sample));
    const back = parseInk(JSON.parse(serializeInk(original)));
    expect(back.strokes.map((s) => s.id)).toEqual(original.strokes.map((s) => s.id));
  });

  it("keeps strokes the browser can't edit (masked by the pixel eraser) exactly as they were", () => {
    const original = parseInk(structuredClone(sample));
    const masked = original.strokes.find((s) => s.mask);
    const page = inkPage([...original.strokes, drawn()]);
    const back = JSON.parse(serializeInk(page)).strokes.find((s) => s.id === masked.id);
    expect(back).toEqual(sample.strokes.find((s) => s.id === masked.id));
  });

  it.todo("ignores a resting palm while a pen writes");
  it.todo("selects strokes with a lasso and moves them, writing the move as a transform");
  it.todo("recolors and reweights selected strokes");
  it.todo("renders each ink (pen, pencil, marker, monoline) close enough to the iPad's PencilKit picture");
});
