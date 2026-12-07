import { describe, expect, it } from "vitest";
import { glyphFor, glyphs, layText, linePitch, textPaths, timedPoints } from "../src/editor/handwriting.js";
import { boundsOf } from "../src/gestures/recognize.js";
import { makeStroke } from "../src/ink.js";

const cursor = (over = {}) => ({ left: 100, baseline: 200, right: 700, bottom: 2000, xHeight: 20, ...over });

describe("Etch's hand on the web", () => {
  it("has a glyph for every letter, digit and common mark, and falls back from capitals it lacks", () => {
    for (const c of "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,;:!?'()+-=/%") {
      expect(glyphFor(c), c).not.toBeNull();
    }
    expect(glyphFor("’")).toBe(glyphs["'"]);
    expect(glyphFor("@")).toBeNull();
  });

  it("writes one stroke per glyph stroke, left to right on the baseline", () => {
    const laid = layText("hi", cursor());
    const paths = textPaths(laid);
    // h: 2 strokes, i: stem and dot.
    expect(paths).toHaveLength(4);
    const box = boundsOf(paths.flat());
    expect(box.minX).toBeGreaterThan(95);
    expect(box.maxY).toBeLessThan(205);
    expect(box.minY).toBeGreaterThan(200 - 20 * 1.8);
    expect(laid.lines).toBe(1);
    expect(laid.leftOver).toBe("");
  });

  it("wraps whole words at the right margin, one line pitch down", () => {
    const text = "the quick brown fox jumps over the lazy dog again and again";
    const laid = layText(text, cursor({ right: 400 }));
    expect(laid.lines).toBeGreaterThan(1);
    const box = boundsOf(textPaths(laid).flat());
    expect(box.maxX).toBeLessThanOrEqual(400 + 20 * 0.5);
    expect(box.maxY).toBeGreaterThan(200 + (laid.lines - 1) * linePitch * 20 - 20);
  });

  it("stops at the bottom and hands back the words that didn't fit", () => {
    const laid = layText("one two three four five six seven eight nine ten", cursor({ right: 260, bottom: 200 + linePitch * 20 }));
    expect(laid.lines).toBe(2);
    expect(laid.leftOver.length).toBeGreaterThan(0);
    expect("one two three four five six seven eight nine ten".endsWith(laid.leftOver)).toBe(true);
  });

  it("wobbles the same way for the same text in the same place", () => {
    expect(textPaths(layText("same", cursor()))).toEqual(textPaths(layText("same", cursor())));
    expect(textPaths(layText("same", cursor()))).not.toEqual(textPaths(layText("same", cursor({ baseline: 260 }))));
  });

  it("makes strokes the ink format accepts, each timed from its own start", () => {
    const timed = timedPoints(textPaths(layText("ok", cursor())), { width: 2.8 });
    for (const points of timed) {
      expect(points[0].t).toBe(0);
      for (let i = 1; i < points.length; i++) expect(points[i].t).toBeGreaterThanOrEqual(points[i - 1].t);
      const stroke = makeStroke({ ink: "pen", color: [0.1, 0.1, 0.1, 1], points });
      expect(stroke.points.count).toBe(points.length);
    }
  });
});
