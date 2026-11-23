import { describe, expect, it } from "vitest";
import { groups, matchScore, notebookDetail } from "../src/binderIndex.js";
import { fanIndexAt, fanPosition, islandCenter, makeFan, menuBeside, menuNear, throwIsland } from "../src/editor/fan.js";
import { bspline, inkWidth, markerPointSize, markerStamps, penPointSize } from "../src/editor/inkRender.js";
import { pointerRole, shortcut, touchTap } from "../src/editor/input.js";
import { patternOpacity, pixelScale } from "../src/editor/paper.js";
import { clampView, fitZoom, layoutPages, pageAt, settleZoom, zoomAbout, zoomLimits } from "../src/editor/viewport.js";
import { launchTarget } from "../src/launch.js";

describe("ink as PencilKit draws it", () => {
  it("lays a pen down 2 x size - 4 wide and a pencil 1.6 x size + 0.6, whatever the force", () => {
    expect(inkWidth("pen", { width: 3.5, force: 0.2 })).toBeCloseTo(3);
    expect(inkWidth("pen", { width: 12, force: 3 })).toBeCloseTo(20);
    expect(inkWidth("monoline", { width: 3 })).toBeCloseTo(2);
    expect(inkWidth("pencil", { width: 4 })).toBeCloseTo(7);
    expect(inkWidth("marker", { width: 12.25 })).toBeCloseTo(12);
  });

  it("stores the point sizes the iPad stores for each menu width", () => {
    expect([2, 3.5, 6, 12].map(penPointSize)).toEqual([2.79, 3.23, 3.84, 4.96]);
    expect(penPointSize(8)).toBeGreaterThan(3.84);
    expect(markerPointSize(12.25)).toBe(30.18);
  });

  it("follows its points as a clamped B-spline: ends on the ends, near the middle points", () => {
    const pts = [{ x: 60, y: 520 }, { x: 250, y: 610 }, { x: 440, y: 520 }];
    const curve = bspline(pts, 2);
    expect(curve[0].x).toBeCloseTo(60);
    expect(curve[0].y).toBeCloseTo(520);
    expect(curve[curve.length - 1]).toMatchObject({ x: 440, y: 520 });
    const deepest = Math.max(...curve.map((p) => p.y));
    expect(deepest).toBeCloseTo(580, 0);
    for (let i = 1; i < curve.length; i++) expect(Math.hypot(curve[i].x - curve[i - 1].x, curve[i].y - curve[i - 1].y)).toBeLessThan(6);
  });
});

describe("sparse marker strokes", () => {
  // A regression: straight highlights (two or three points) drew as two pills at their ends.
  const covers = (list, label) => {
    const stamps = markerStamps(list);
    const minor = 0.47 * Math.min(...list.map((p) => p.width));
    for (let i = 1; i < stamps.length; i++) {
      expect(Math.hypot(stamps[i].x - stamps[i - 1].x, stamps[i].y - stamps[i - 1].y), label).toBeLessThanOrEqual(minor / 2);
    }
    expect(stamps[0].x).toBeCloseTo(list[0].x);
    expect(stamps[stamps.length - 1].x).toBeCloseTo(list[list.length - 1].x);
    // Every point along the straight path has a stamp within half the nib's short side.
    const a = list[0], b = list[list.length - 1];
    for (let k = 0; k <= 50; k++) {
      const q = { x: a.x + ((b.x - a.x) * k) / 50, y: a.y + ((b.y - a.y) * k) / 50 };
      const nearest = Math.min(...stamps.map((p) => Math.hypot(p.x - q.x, p.y - q.y)));
      expect(nearest, `${label} at ${k}/50`).toBeLessThanOrEqual(minor / 2);
    }
  };

  it("stamps a two-point straight marker along its whole length", () => {
    covers([{ x: 60, y: 600, width: 30.18, azimuth: 0 }, { x: 440, y: 560, width: 30.18, azimuth: 0 }], "two points");
    covers([{ x: 60, y: 600, width: 4, azimuth: 0 }, { x: 440, y: 560, width: 4, azimuth: 0 }], "a narrow marker");
  });

  it("stamps a three-point straight marker along its whole length", () => {
    covers([{ x: 60, y: 520, width: 12.25, azimuth: 0 }, { x: 250, y: 565, width: 12.25, azimuth: 0 }, { x: 440, y: 610, width: 12.25, azimuth: 0 }], "three points");
  });
});

describe("the paper", () => {
  it("fades its pattern out when a square is under 8 screen points", () => {
    expect(patternOpacity(1)).toBe(1);
    expect(patternOpacity(0.1)).toBe(0);
    expect(patternOpacity((8 + 3) / 54)).toBeCloseTo(0.5);
  });

  it("keeps a page canvas under Safari's pixel limit", () => {
    expect(pixelScale(1536, 2048, 0.5, 2)).toBe(1);
    expect(1536 * 2048 * pixelScale(1536, 2048, 3, 2) ** 2).toBeLessThanOrEqual(16_000_001);
  });
});

describe("the view over the pages", () => {
  it("stacks pages 20 apart from 36, 14 in from the sides, and fits the first one", () => {
    const { frames, width, height } = layoutPages([{ id: "a" }, { id: "b", size: { width: 1224, height: 1584 } }]);
    expect(frames[0]).toEqual({ id: "a", x: 14, y: 36, width: 1536, height: 2048 });
    expect(frames[1].y).toBe(36 + 2048 + 20);
    expect(frames[1].x).toBe((1564 - 1224) / 2);
    expect(width).toBe(1564);
    expect(height).toBe(36 + 2048 + 20 + 1584 + 36);
    // An 820 x 1180 iPad Air in portrait fits at about 0.516.
    expect(fitZoom(820, 1180)).toBeCloseTo(0.5156, 3);
    expect(zoomLimits("pages", 0.5)).toEqual({ min: 0.15, max: 3 });
    expect(zoomLimits("canvas", 0.5)).toEqual({ min: 0.25, max: 4 });
  });

  it("centers content narrower than the view and keeps it from scrolling off", () => {
    const layout = layoutPages([{ id: "a" }]);
    const v = clampView({ zoom: 0.4, tx: -500, ty: 300 }, layout, 1280, 820);
    expect(v.tx).toBeCloseTo((1280 - 1564 * 0.4) / 2);
    expect(v.ty).toBe(0);
    // A phone fits the page to its width, and the page sits in the middle of the screen's height.
    const phone = clampView({ zoom: (414 - 28) / 1536, tx: 0, ty: 0 }, layout, 414, 900);
    expect(phone.ty).toBeCloseTo((900 - layout.height * phone.zoom) / 2);
    const deep = clampView({ zoom: 0.4, tx: 0, ty: -99999 }, layout, 1280, 820);
    expect(deep.ty).toBeCloseTo(820 - layout.height * 0.4);
  });

  it("zooms about the point under the fingers and settles near fit onto fit", () => {
    const v = zoomAbout({ zoom: 1, tx: 0, ty: 0 }, 2, 100, 50);
    expect(v).toEqual({ zoom: 2, tx: -100, ty: -50 });
    expect(settleZoom(0.52, 0.5)).toBe(0.5);
    expect(settleZoom(0.6, 0.5)).toBe(0.6);
    const { frames } = layoutPages([{ id: "a" }]);
    expect(pageAt(frames, 20, 40)).toMatchObject({ point: { x: 6, y: 4 } });
    expect(pageAt(frames, 5, 5)).toBeNull();
  });
});

describe("the island and its fan", () => {
  const area = { width: 1000, height: 700 };

  it("docks on an edge at 42% until thrown, staying fully inside", () => {
    expect(islandCenter(area, { width: 58, height: 220 }, "left", 0.42)).toEqual({ x: 29, y: 294 });
    expect(islandCenter(area, { width: 58, height: 220 }, "right", 0.99)).toEqual({ x: 971, y: 590 });
    expect(islandCenter(area, { width: 220, height: 58 }, "top", 0.5)).toEqual({ x: 500, y: 29 });
  });

  it("lands a throw on the nearest edge, at least 8% in from its ends", () => {
    expect(throwIsland({ x: 990, y: 300 }, area)).toEqual({ edge: "right", along: 300 / 700 });
    expect(throwIsland({ x: 500, y: 690 }, area)).toEqual({ edge: "bottom", along: 0.5 });
    expect(throwIsland({ x: 2, y: 2 }, area).along).toBe(0.08);
  });

  it("fans four inks and two tools toward the middle, and picks by angle past the dead zone", () => {
    const fan = makeFan({ x: 29, y: 294 }, { x: 0, y: 0, ...area }, "pen");
    expect(fan.slots.map((s) => s.ink?.key ?? s.tool)).toEqual(["black", "blue", "red", "forestgreen", "highlighter", "eraser"]);
    expect(fan.radius).toBe(120);
    const third = fanPosition(fan, 2);
    expect(fanIndexAt(fan, third)).toBe(2);
    expect(fanIndexAt(fan, { x: 40, y: 300 })).toBeNull();
    // In a corner it turns or reaches further so every swatch stays on screen.
    const corner = makeFan({ x: 29, y: 29 }, { x: 0, y: 0, ...area }, "eraser");
    for (let i = 0; i < corner.slots.length; i++) {
      const p = fanPosition(corner, i);
      expect(p.x).toBeGreaterThanOrEqual(20 - 1e-9);
      expect(p.y).toBeGreaterThanOrEqual(20 - 1e-9);
    }
  });

  it("places the ink menu beside a side island, or above a drawn line", () => {
    const viewport = { width: 1000, height: 700 };
    const beside = menuBeside({ x: 17, y: 280, width: 48, height: 48 }, { width: 120, height: 480 }, viewport, true);
    expect(beside.x).toBe(17 + 48 + 17 + 60);
    expect(beside.y).toBe(90 + 240);
    const near = menuNear({ x: 400, y: 400, width: 200, height: 4 }, { width: 480, height: 120 }, viewport, false);
    expect(near.y).toBe(400 - 14 - 60);
  });
});

describe("input", () => {
  it("lets the pen write, fingers navigate once a pen is seen, and the mouse write", () => {
    expect(pointerRole({ pointerType: "pen" }, { penSeen: false })).toBe("write");
    expect(pointerRole({ pointerType: "touch" }, { penSeen: false })).toBe("write");
    expect(pointerRole({ pointerType: "touch" }, { penSeen: true })).toBe("navigate");
    expect(pointerRole({ pointerType: "touch" }, { penSeen: false, touchesDown: 1 })).toBe("navigate");
    expect(pointerRole({ pointerType: "mouse" }, { penSeen: true })).toBe("write");
    expect(pointerRole({ pointerType: "mouse", button: 2 }, { penSeen: false })).toBe("navigate");
    expect(pointerRole({ pointerType: "touch", width: 120, height: 120 }, { penSeen: false })).toBe("ignore");
    // The iPhone: one finger always writes, a second one scrolls.
    expect(pointerRole({ pointerType: "touch" }, { penSeen: true, fingerWrites: true })).toBe("write");
    expect(pointerRole({ pointerType: "touch" }, { penSeen: true, fingerWrites: true, touchesDown: 1 })).toBe("navigate");
    expect(pointerRole({ pointerType: "pen" }, { penSeen: true, readOnly: true })).toBe("navigate");
  });

  it("reads three-finger taps as undo and four as redo, and the keyboard's shortcuts", () => {
    expect(touchTap({ fingers: 3, duration: 120, travel: 2 })).toBe("undo");
    expect(touchTap({ fingers: 4, duration: 120, travel: 2 })).toBe("redo");
    expect(touchTap({ fingers: 2, duration: 120, travel: 2 })).toBeNull();
    expect(touchTap({ fingers: 3, duration: 900, travel: 2 })).toBeNull();
    expect(shortcut({ key: "z", metaKey: true })).toBe("undo");
    expect(shortcut({ key: "Z", ctrlKey: true, shiftKey: true })).toBe("redo");
    expect(shortcut({ key: "k", metaKey: true })).toBe("index");
    expect(shortcut({ key: "0", metaKey: true })).toBe("quickNotes");
  });
});

describe("the binder index", () => {
  const n = (id, name, extra = {}) => ({ id, name, folderID: null, isQuickNote: false, layoutMode: "pages", pageCount: 1, pdf: false, updatedAt: "2026-11-01T00:00:00Z", lastOpenedAt: null, isShared: false, sharedFrom: null, ...extra });
  const library = {
    folders: [{ id: "F1", name: "MTX" }, { id: "F2", name: "Lectures", parentID: "F1" }, { id: "F3", name: "ACCT", inkKey: "teal" }],
    notebooks: [
      n("Q", "Quick Notes", { isQuickNote: true }),
      n("A", "Question Bank", { folderID: "F1", lastOpenedAt: 5, pageCount: 12 }),
      n("B", "Ortho lecture", { folderID: "F2", lastOpenedAt: 9, layoutMode: "canvas" }),
      n("C", "Groceries", { lastOpenedAt: 1 }),
      n("D", "Lab", { sharedFrom: { ownerEmail: "sam@x.com", role: "view" } }),
    ],
  };

  it("fronts Quick Notes, recent notebooks, shared ones and the sections", () => {
    const g = groups(library, { current: "C" });
    expect(g.map((x) => x.title)).toEqual([null, "Recent", "Shared with you", "Sections"]);
    expect(g[1].rows.map((r) => r.notebook.id)).toEqual(["B", "A"]);
    expect(g[3].rows.map((r) => r.title ?? r.kind)).toEqual(["ACCT", "MTX", "Loose sheets", "newNotebook"]);
  });

  it("lists a section's subfolders, notebooks and a new-notebook row", () => {
    const g = groups(library, { place: { kind: "folder", folderID: "F1" } });
    expect(g[0].title).toBe("In this section");
    expect(g[0].rows.map((r) => r.kind)).toEqual(["folder", "notebook", "newNotebook"]);
  });

  it("searches like a command bar, best match first, and offers to make what it can't find", () => {
    expect(matchScore("que", "Question Bank")).toBe(400);
    expect(matchScore("bank", "Question Bank")).toBe(300);
    expect(matchScore("qb", "Question Bank")).toBe(250);
    expect(matchScore("mtx ortho", "Ortho lecture", "MTX / Lectures")).toBe(100);
    expect(matchScore("zz", "Question Bank")).toBeNull();
    expect(groups(library, { query: "ortho" })[0].rows[0].notebook.id).toBe("B");
    expect(groups(library, { query: "Chemistry" })).toEqual([{ title: "Nothing called “Chemistry” yet", rows: [{ kind: "newNamed", id: "new-named-Chemistry", name: "Chemistry" }] }]);
  });

  it("details a notebook the way the iPad's index does", () => {
    expect(notebookDetail(library.notebooks[1], library)).toBe("MTX · 12 pp");
    expect(notebookDetail(library.notebooks[2], library)).toBe("MTX / Lectures · canvas");
    expect(notebookDetail(library.notebooks[4], library)).toBe("from sam · view");
    expect(notebookDetail(library.notebooks[1], library, { place: { kind: "folder", folderID: "F1" } })).toBe("12 pp");
  });
});

describe("launching", () => {
  const state = {
    folders: [],
    shared: [],
    notebooks: [
      { notebook: { id: "q1", name: "Quick Notes", isQuickNote: true, pages: [{}] } },
      { notebook: { id: "n2", name: "Bio", pages: [{}] } },
    ],
  };

  it("opens the notebook open last, else the newest opened, else Quick Notes", () => {
    expect(launchTarget(state, "own::N2", {}).notebookID).toBe("N2");
    expect(launchTarget(state, null, { "own:N2": 10 }).notebookID).toBe("N2");
    expect(launchTarget(state, null, {}).notebookID).toBe("Q1");
    expect(launchTarget({ ...state, notebooks: [] }, null, {})).toBeNull();
  });
});
