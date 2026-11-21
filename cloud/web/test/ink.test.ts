import { describe, expect, it } from "vitest";
import realPage from "../../fixtures/ipad-attempt-24.ink.json";
import sample from "../../fixtures/sample.ink.json";
import { cssColor, InkFormatError, pageBounds, parseInk, points, serializeInk, strokeBounds, type InkPage } from "../src/ink";

// The web app reads pages the iPad wrote: the fixtures come from Etch's Swift tests (PortableInkTests), so a change to
// the format on either side breaks here first.

describe("reading the iPad's ink", () => {
  it("reads a real page", () => {
    const page = parseInk(realPage);
    expect(page.strokes.length).toBeGreaterThan(5);
    for (const stroke of page.strokes) expect(points(stroke)).toHaveLength(stroke.points.count);
    const bounds = pageBounds(page)!;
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
    ["a short channel", { ...sample, strokes: [{ ...(sample as InkPage).strokes[0], points: { ...(sample as InkPage).strokes[0].points, x: [1, 2] } }] }, "values of x"],
    // Found in review: these threw TypeErrors or hung the tab instead of naming the damage.
    ["a null stroke", { ...sample, strokes: [null] }, "not an object"],
    ["a billion steady points", { ...sample, strokes: [{ ...(sample as InkPage).strokes[0], points: { count: 1e9, x: 1, y: 1, t: 0, width: 1, height: 1, opacity: 1, force: 1, azimuth: 0, altitude: 1, secondaryScale: 1 } }] }, "over the"],
    ["a fractional count", { ...sample, strokes: [{ ...(sample as InkPage).strokes[0], points: { ...(sample as InkPage).strokes[0].points, count: 2.5 } }] }, "no point count"],
    ["a mask that isn't a list", { ...sample, strokes: [{ ...(sample as InkPage).strokes[0], mask: "M 0 0" }] }, "mask isn't a list"],
    ["a color with a string", { ...sample, strokes: [{ ...(sample as InkPage).strokes[0], color: [0, 0, 0, "1); background: url(x"] }] }, "no RGBA color"],
  ])("names what's wrong with %s", (_, json, message) => {
    expect(() => parseInk(json)).toThrow(InkFormatError);
    expect(() => parseInk(json)).toThrow(message);
  });
});

// The editor isn't built yet. These are what it must do; each becomes a real test as the editor is written.
describe("editing a page in the browser", () => {
  it.todo("draws a pen stroke from pointer events with pressure as force, and the iPad reads it back");
  it.todo("draws with mouse, finger or stylus, ignoring a resting palm");
  it.todo("erases whole strokes the eraser passes over");
  it.todo("selects strokes with a lasso and moves them, writing the move as a transform");
  it.todo("recolors and reweights selected strokes");
  it.todo("undoes and redoes each edit");
  it.todo("keeps stroke ids, so the iPad's merge sees an edit, not a delete and a new stroke");
  it.todo("saves with If-Match, and shows both versions when the iPad changed the page meanwhile");
  it.todo("renders each ink (pen, pencil, marker, monoline) close enough to the iPad's PencilKit picture");
  it.todo("keeps strokes the browser can't edit (masked by the pixel eraser) exactly as they were");
});
