import { describe, expect, it } from "vitest";
import sample from "../../fixtures/sample.ink.json";
import { parseInk } from "../src/ink.js";
import { fingerprint, fingerprints, mergeInk, replay, sameInk } from "../src/merge.js";

const strokes = parseInk(structuredClone(sample)).strokes;
const [a, b, c, d, e] = strokes;
const ids = (list) => list.map((s) => s.id);
const moved = (stroke) => ({ ...stroke, transform: [1, 0, 0, 1, 40, 0] });

describe("merging a page stroke by stroke (InkMerge.swift)", () => {
  it("keeps strokes both sides added, the other side's after the stroke they followed there", () => {
    const base = fingerprints([a, b]);
    const { strokes: merged } = mergeInk(base, [a, b, c], [a, d, b]);
    expect(ids(merged)).toEqual(ids([a, d, b, c]));
  });

  it("takes a stroke erased on either side off both", () => {
    const base = fingerprints([a, b, c]);
    expect(ids(mergeInk(base, [a, c], [a, b, c]).strokes)).toEqual(ids([a, c]));
    expect(ids(mergeInk(base, [a, b, c], [b, c]).strokes)).toEqual(ids([b, c]));
  });

  it("keeps a stroke one side erased if the other side changed it meanwhile", () => {
    const base = fingerprints([a, b]);
    const { strokes: merged } = mergeInk(base, [a], [a, moved(b)]);
    expect(merged.map((s) => s.transform)).toEqual([undefined, [1, 0, 0, 1, 40, 0]]);
  });

  it("takes whichever side changed a stroke, this side when both did", () => {
    const base = fingerprints([a]);
    expect(mergeInk(base, [a], [moved(a)]).strokes[0].transform).toEqual([1, 0, 0, 1, 40, 0]);
    const mine = { ...a, transform: [1, 0, 0, 1, 0, 9] };
    expect(mergeInk(base, [mine], [moved(a)]).strokes[0].transform).toEqual([1, 0, 0, 1, 0, 9]);
  });

  it("erases nothing without a base", () => {
    expect(ids(mergeInk(null, [a], [b, c]).strokes).sort()).toEqual(ids([a, b, c]).sort());
  });

  it("fingerprints a pixel-erased stroke differently from the whole one", () => {
    const masked = e;
    const whole = { ...e, mask: undefined };
    expect(fingerprint(masked)).not.toBe(fingerprint(whole));
    expect(fingerprint({ ...a })).toBe(fingerprint(a));
  });
});

describe("undo and redo on a page others write on (InkMerge.replay)", () => {
  it("undoes a stroke without taking back one written since", () => {
    const before = [a], after = [a, b];
    const current = [a, b, c];
    expect(ids(replay(before, after, current))).toEqual(ids([a, c]));
    expect(ids(replay(after, before, [a, c]))).toEqual(ids([a, b, c]));
  });

  it("puts an erased stroke back where it was", () => {
    const before = [a, b, c], after = [a, c];
    expect(ids(replay(before, after, [a, c, d]))).toEqual(ids([a, b, c, d]));
  });

  it("knows when nothing changed", () => {
    expect(sameInk([a, b], [a, { ...b }])).toBe(true);
    expect(sameInk([a, b], [b, a])).toBe(false);
  });
});
