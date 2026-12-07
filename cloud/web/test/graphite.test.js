import { describe, expect, it } from "vitest";
import { glyphKinds, glyphPasses, iconNames, iconPasses, iconViewBox, sheetArt, swatchPasses } from "../src/graphite/icons.js";
import { cubicBezier, dryBrushPolygon, inkblot, teeth } from "../src/graphite/motion.js";
import { colorNamed, customColor, cycledColor, fanInks, palette, widthLabel } from "../src/graphite/palette.js";
import { SketchRNG, fnv1a64 } from "../src/graphite/rng.js";
import { geometryPasses } from "../src/graphite/sketch.js";
import { grainTilePixels, inkTilePixels } from "../src/graphite/texture.js";
import swift from "./fixtures/swift-sketch-passes.json";

const hex = ([hi, lo]) => hi.toString(16).padStart(8, "0") + lo.toString(16).padStart(8, "0");

describe("SketchRNG", () => {
  // Printed by the Swift SketchRNG (GraphiteSketch.swift) compiled on macOS.
  const reference = {
    paper: ["1e2fe8a7ac3fb5f9", [0.80699614041661005, 0.041614684582221839, 0.49234074256755245, 0.39117975078105627]],
    "island:pencil": ["bca621d2c15bc9b7", [0.34510314267963194, 0.48726458975216347, 0.13079440685765009, 0.62877366792072675]],
    "dog-ëar": ["37d56046320d9bd1", [0.46381158476582973, 0.12582479550850889, 0.15402480300569876, 0.45759038774359795]],
    "": ["cbf29ce484222325", [0.76369452509574731, 0.062696139503474635, 0.33111032329630807, 0.17342484163636518]],
  };

  it.each(Object.entries(reference))("draws the same numbers as the iPad for seed %j", (seed, [fnv, units]) => {
    expect(hex(fnv1a64(seed))).toBe(fnv);
    const rng = new SketchRNG(seed);
    for (const value of units) expect(rng.unit()).toBe(value);
  });

  it("keeps jitter inside its amount", () => {
    const rng = new SketchRNG("jitter");
    for (let i = 0; i < 1000; i++) expect(Math.abs(rng.jitter(2))).toBeLessThan(2);
  });
});

describe("the sketch engine", () => {
  const close = (mine, theirs, label) => {
    expect(mine.length, `${label} pass count`).toBe(theirs.length);
    mine.forEach((pass, i) => {
      expect(pass.width).toBeCloseTo(theirs[i].width, 9);
      expect(pass.opacity).toBe(theirs[i].opacity);
      expect(pass.points.length).toBe(theirs[i].points.length);
      pass.points.forEach(([x, y], j) => {
        expect(Math.abs(x - theirs[i].points[j][0])).toBeLessThan(2e-6);
        expect(Math.abs(y - theirs[i].points[j][1])).toBeLessThan(2e-6);
      });
    });
  };

  it.each(["pencil", "undo", "sync", "more"])("draws the %s icon exactly as GraphiteIcons.swift", (name) => {
    close(iconPasses(name, { accent: name === "pencil" ? "pencilBlue" : null, seed: "x" }), swift.sections[name], name);
  });

  it("outlines a capsule and an ellipse exactly as GraphiteSketch.swift", () => {
    close(geometryPasses({ kind: "capsule" }, { x: 0, y: 0, width: 58, height: 220 }, "island", 1.5, 1), swift.sections.capsule, "capsule");
    close(geometryPasses({ kind: "ellipse" }, { x: 0, y: 0, width: 40, height: 40 }, "fan-edge-black", 1.3, 1), swift.sections.ellipse, "ellipse");
  });

  it("has all 24 icons, in their view boxes, with weights capped at 2.2", () => {
    expect(iconNames).toHaveLength(24);
    for (const name of iconNames) {
      const passes = iconPasses(name);
      expect(passes.length, name).toBeGreaterThan(0);
      for (const pass of passes) expect(pass.width).toBeLessThanOrEqual(2.2);
      const box = iconViewBox(name);
      for (const pass of passes) for (const [x, y] of pass.points) {
        expect(x).toBeGreaterThan(-8);
        expect(y).toBeLessThan(box + 8);
      }
    }
    expect(iconViewBox("back")).toBe(22);
    expect(iconViewBox("search")).toBe(26);
    expect(iconViewBox("pencil")).toBe(30);
  });

  it("returns the same drawing for the same seed and a different one for another", () => {
    expect(iconPasses("plus", { seed: "a" })).toBe(iconPasses("plus", { seed: "a" }));
    expect(iconPasses("plus", { seed: "a" })[0].points).not.toEqual(iconPasses("plus", { seed: "b" })[0].points);
  });

  it("draws every chrome glyph and a hatched swatch with a rim", () => {
    for (const kind of glyphKinds) expect(glyphPasses(kind, 28, kind).length, kind).toBeGreaterThan(0);
    const [fill, rim] = swatchPasses([15, 15], 11, "menu-ink-black");
    expect(fill.opacity).toBe(0.85);
    expect(rim.width).toBe(1.6);
  });

  it("tears a sheet with tape and a folded corner", () => {
    const art = sheetArt(500, 400, "binder-index");
    expect(art.body.length).toBeGreaterThan(50);
    expect(art.flap).toHaveLength(3);
    expect(art.tape.angle).toBeGreaterThan(-4);
    expect(art.tape.angle).toBeLessThan(-2);
    expect(sheetArt(10, 10, "tiny")).toBeNull();
  });
});

describe("textures", () => {
  it("grains the paper exactly as GraphitePaper.makeGrainTile", () => {
    const data = grainTilePixels();
    const alphaAt = (i, j) => data[(j * 512 + i) * 4 + 3];
    // Alpha bytes printed by the Swift tile builder.
    expect([0, 1, 2, 3, 4, 5].map((i) => alphaAt(i, 0))).toEqual([5, 21, 5, 10, 22, 5]);
    expect([200, 201, 202, 203, 204, 205].map((i) => alphaAt(i, 300))).toEqual([44, 9, 67, 36, 53, 46]);
  });

  it("speckles an ink tile between 85% and 95% alpha in the ink's color", () => {
    const data = inkTilePixels("pencilBlue", "ink:3");
    for (let p = 0; p < data.length; p += 4) {
      expect([data[p], data[p + 1], data[p + 2]]).toEqual([62, 95, 140]);
      expect(data[p + 3]).toBeGreaterThanOrEqual(217);
      expect(data[p + 3]).toBeLessThanOrEqual(243);
    }
  });
});

describe("motion", () => {
  it("eases like CSS cubic-bezier and matches InkblotMath", () => {
    const ease = cubicBezier(0.22, 0.75, 0.3, 1);
    expect(ease(0)).toBe(0);
    expect(ease(1)).toBe(1);
    expect(ease(0.5)).toBeGreaterThan(0.8);
    // From InkblotMath in Swift.
    expect(inkblot.eased(0.3)).toBeCloseTo(0.44417333510530166, 9);
    expect(inkblot.frontAt(0.5)).toBeCloseTo(0.7411473371332625, 9);
    expect(inkblot.holdProgress).toBeCloseTo(0.11635334205584513, 9);
    expect(inkblot.entryProgress).toBeCloseTo(0.09550242979366885, 9);
  });

  it("cuts a dry-brush edge that sweeps from nothing to past the far side", () => {
    expect(dryBrushPolygon(100, 40, 0, "top", "s")).toBe("polygon(0 0, 0 0, 0 0)");
    const full = dryBrushPolygon(100, 40, 1, "top", "s");
    expect(full.startsWith("polygon(")).toBe(true);
    expect(teeth("s", 30).every((d) => d >= 0 && d <= 1)).toBe(true);
  });
});

describe("inks", () => {
  it("names colors as the iPad's catalog does", () => {
    expect(colorNamed("Forest Green").title).toBe("Forest green");
    expect(colorNamed("grey").key).toBe("gray");
    expect(colorNamed("#2A7F62").name).toBe("sea green");
    expect(colorNamed("blue")).toBe(palette[2]);
    expect(customColor(0.07, 0.07, 0.07)).toBe(palette[0]);
    expect(fanInks.map((c) => c.key)).toEqual(["black", "blue", "red", "forestgreen"]);
  });

  it("cycles black, red, blue with a color outside them before black", () => {
    expect(cycledColor(palette[0], 1).key).toBe("red");
    expect(cycledColor(palette[2], 1).key).toBe("black");
    expect(cycledColor(palette[0], -1).key).toBe("blue");
    expect(cycledColor(colorNamed("teal"), 1).key).toBe("black");
    expect(cycledColor(colorNamed("teal"), -1).key).toBe("blue");
    expect(widthLabel(3.5)).toBe("3.5");
    expect(widthLabel(12)).toBe("12");
  });
});
