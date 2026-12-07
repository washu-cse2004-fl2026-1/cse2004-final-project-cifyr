import { describe, expect, it, vi } from "vitest";
import { palette } from "../src/graphite/palette.js";
import {
  enclosure, isColorCycleMark, isControlCircle, isDenseScribble, isFlatLine, isLoopScratch, isQuickWiggle, isQuickZigzag,
  isTapMark, circleControl, record, scratchOut, snapShape,
} from "../src/gestures/recognize.js";
import { GestureSession, gestureScale, strokeRecord } from "../src/gestures/session.js";
import { circle, durationOf, line, loopAround, stroke, tap, writing, zigzag } from "./support/synth.js";

const rec = (s, at = 0) => strokeRecord(s, at, at + durationOf(s));
const pts = (s) => rec(s).points;

describe("the classifiers", () => {
  it("reads a loop around ink as a selection of that ink and nothing else", () => {
    const word = writing(200, 300, 120);
    const other = writing(200, 500, 120);
    const loop = loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 });
    const result = enclosure([rec(loop)], [rec(word), rec(other)]);
    expect(result.match.selected).toEqual(new Set([word.id]));
  });

  it("turns away an open loop, a tiny one and one around nothing", () => {
    const word = writing(200, 300, 120);
    expect(enclosure([rec(loopAround({ x: 200, y: 285, width: 120, height: 30 }, { gapFraction: 0.4 }))], [rec(word)]).rejection).toBe("loop open");
    expect(enclosure([rec(loopAround({ x: 0, y: 0, width: 4, height: 4 }, { padding: 4 }))], [rec(word)]).rejection).toBe("too small");
    expect(enclosure([rec(loopAround({ x: 600, y: 600, width: 80, height: 40 }))], [rec(word)]).rejection).toBe("no ink inside");
  });

  it("sees a quick zigzag over a word as a scratch-out, and leaves writing beside it alone", () => {
    const word = writing(200, 300, 120);
    const beside = writing(500, 300, 120);
    const scratch = zigzag({ x: 190, y: 285, width: 140, height: 34 }, 9, { duration: 0.6 });
    const p = pts(scratch);
    expect(isQuickWiggle(p, durationOf(scratch)) || isQuickZigzag(p, durationOf(scratch))).toBe(true);
    const erased = scratchOut(p, p, [rec(word), rec(beside)], { quick: true });
    expect(erased).toEqual(new Set([word.id]));
  });

  it("needs a slow zigzag to be dense, and a pile of loops to turn 540 degrees", () => {
    const slow = zigzag({ x: 0, y: 0, width: 60, height: 40 }, 12, { duration: 3 });
    expect(isQuickWiggle(pts(slow), 3)).toBe(false);
    expect(isDenseScribble(pts(slow))).toBe(true);
    const loops = stroke(Array.from({ length: 120 }, (_, i) => ({ x: 100 + Math.cos(i / 6) * 20 + i * 0.1, y: 100 + Math.sin(i / 6) * 14 })));
    expect(isLoopScratch(pts(loops))).toBe(true);
  });

  it("knows the menu line, the bars of ||, the tip tap and the dial", () => {
    expect(isFlatLine(rec(line({ x: 100, y: 400 }, { x: 400, y: 404 })))).toBe(true);
    expect(isFlatLine(rec(line({ x: 100, y: 400 }, { x: 200, y: 480 })))).toBe(false);
    const a = line({ x: 300, y: 300 }, { x: 302, y: 350 }, { start: 0 });
    const b = line({ x: 330, y: 300 }, { x: 332, y: 350 }, { start: 0.3 });
    expect(isColorCycleMark([rec(a, 0), rec(b, 0.3)])).toBe(true);
    expect(isColorCycleMark([rec(a, 0), rec(line({ x: 330, y: 300 }, { x: 360, y: 350 }), 0.3)])).toBe(false);
    expect(isTapMark(rec(tap(10, 10)))).toBe(true);
    const ring = circle(500, 500, 40);
    expect(isControlCircle(pts(ring))).toBe(true);
    expect(circleControl(pts(ring), pts(line({ x: 450, y: 500 }, { x: 550, y: 500 })))).toBe("pen");
    expect(circleControl(pts(ring), pts(line({ x: 500, y: 450 }, { x: 500, y: 550 })))).toBe("highlighter");
    expect(circleControl(pts(ring), pts(line({ x: 465, y: 465 }, { x: 535, y: 535 })))).toBe("eraser");
    expect(circleControl(pts(ring), pts(line({ x: 465, y: 535 }, { x: 535, y: 465 })))).toBe("undo");
  });

  it("snaps a held rough box, circle and line to clean shapes", () => {
    const box = [{ x: 100, y: 100 }, { x: 203, y: 98 }, { x: 201, y: 180 }, { x: 99, y: 182 }, { x: 101, y: 102 }];
    const rough = [];
    for (let i = 0; i < box.length - 1; i++) for (let k = 0; k < 10; k++) rough.push({ x: box[i].x + ((box[i + 1].x - box[i].x) * k) / 10, y: box[i].y + ((box[i + 1].y - box[i].y) * k) / 10 });
    rough.push(box[box.length - 1]);
    expect(snapShape(rough).kind).toBe("rectangle");
    expect(snapShape(pts(circle(300, 300, 50))).kind).toBe("circle");
    const l = snapShape(pts(line({ x: 0, y: 0 }, { x: 100, y: 3 })));
    expect(l.kind).toBe("line");
    expect(l.points[l.points.length - 1].y).toBeCloseTo(0, 5);
  });

  it("scales hand thresholds with zoom around the tuned 0.5", () => {
    expect(gestureScale(0.5)).toBe(1);
    expect(gestureScale(2)).toBe(4);
    expect(gestureScale(100)).toBe(8);
  });

  it("works out a stroke's untimed record once, and a timed one fresh each time", () => {
    const word = writing(200, 300, 120);
    const once = strokeRecord(word);
    expect(strokeRecord(word)).toBe(once);
    expect([once.beganAt, once.endedAt]).toEqual([0, 0]);
    expect(once.points).toEqual(rec(word).points);
    const timed = strokeRecord(word, 2, 3);
    expect(timed).not.toBe(once);
    expect([timed.beganAt, timed.endedAt]).toEqual([2, 3]);
    expect(strokeRecord(word, 2, 3)).not.toBe(timed);
    expect(strokeRecord({ ...word }), "a changed stroke is a new object, read anew").not.toBe(once);
  });
});

// A stand-in NotebookSession: one page, the same edit calls.
function notebookWith(strokes) {
  const page = { strokes: [...strokes] };
  const steps = [];
  return {
    page,
    steps,
    pageState: () => page,
    editable: () => true,
    applyEdit: vi.fn((pageID, after, name) => { steps.push(name); page.strokes = after; return true; }),
    retract: vi.fn((pageID, ids) => { page.strokes = page.strokes.filter((s) => !ids.has(s.id)); }),
    undo: vi.fn(),
    undoName: "Write",
  };
}

function sessionFor(notebook, tools = { tool: "pen", ink: palette[0], penWidth: 3.5, recent: [] }) {
  let current = tools;
  const timers = [];
  const statuses = [];
  const menus = [];
  let clock = 0;
  const gestures = new GestureSession({
    notebook,
    getTools: () => current,
    setTools: (change) => { current = change(current); },
    showStatus: (m) => statuses.push(m),
    openMenu: (at) => menus.push(at),
    now: () => clock,
    schedule: (fn, ms) => { const t = { fn, at: clock + ms / 1000 }; timers.push(t); return t; },
    cancel: (t) => { const i = timers.indexOf(t); if (i >= 0) timers.splice(i, 1); },
  });
  const advance = (seconds) => {
    clock += seconds;
    for (const t of [...timers].sort((a, b) => a.at - b.at)) {
      if (t.at <= clock) {
        timers.splice(timers.indexOf(t), 1);
        t.fn();
      }
    }
  };
  const write = (s, { tool = "pen", zoom = 0.5 } = {}) => {
    notebook.page.strokes.push(s);
    clock += durationOf(s);
    gestures.strokeCommitted({ pageID: "P", stroke: s, tool, zoom, duration: durationOf(s) });
  };
  return { gestures, statuses, menus, advance, write, tools: () => current };
}

describe("the gesture session", () => {
  it("offers a loop around ink as a selection, which a tap confirms, and deletes it from the bar", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write, statuses } = sessionFor(nb);
    const loop = loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 });
    write(loop);
    const state = gestures.getSnapshot();
    expect(state.proposal).toMatchObject({ kind: "selection", label: "Tap to select", tint: "selection" });
    expect(state.selection.pending).toBe(true);
    expect(state.hidden.get("P")).toEqual(new Set([loop.id]));
    gestures.fingerTap("P", { x: 250, y: 300 });
    expect(gestures.getSnapshot().selection).toMatchObject({ pending: false });
    expect(nb.page.strokes.map((s) => s.id)).toEqual([word.id]);
    gestures.deleteSelection();
    expect(nb.page.strokes).toEqual([]);
    expect(nb.steps).toEqual(["Delete"]);
    expect(statuses).toContain("Deleted");
  });

  it("leaves the loop as ink when a tap lands elsewhere", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write } = sessionFor(nb);
    write(loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 }));
    gestures.fingerTap("P", { x: 900, y: 900 });
    expect(gestures.getSnapshot().proposal).toBeNull();
    expect(nb.page.strokes).toHaveLength(2);
  });

  it("scratches out at once, as one undo step, saying Erased", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { write, statuses } = sessionFor(nb);
    write(zigzag({ x: 190, y: 285, width: 140, height: 34 }, 9, { duration: 0.6 }));
    expect(nb.page.strokes).toEqual([]);
    expect(nb.steps).toEqual(["Scratch out"]);
    expect(statuses).toEqual(["Erased"]);
  });

  it("offers the next color for || after a beat, and the one before for |||", () => {
    const nb = notebookWith([]);
    const { gestures, write, advance, tools, statuses } = sessionFor(nb);
    write(line({ x: 300, y: 300 }, { x: 302, y: 350 }));
    advance(0.2);
    write(line({ x: 330, y: 300 }, { x: 332, y: 350 }));
    expect(gestures.getSnapshot().proposal).toBeNull();
    advance(0.45);
    expect(gestures.getSnapshot().proposal).toMatchObject({ kind: "cycleColor", label: "Tap for red" });
    gestures.fingerTap("P", { x: 315, y: 325 });
    expect(tools().ink.key).toBe("red");
    expect(statuses).toEqual(["Red"]);
    expect(nb.page.strokes).toEqual([]);

    write(line({ x: 300, y: 500 }, { x: 302, y: 550 }));
    advance(0.2);
    write(line({ x: 330, y: 500 }, { x: 332, y: 550 }));
    advance(0.2);
    write(line({ x: 360, y: 500 }, { x: 362, y: 550 }));
    expect(gestures.getSnapshot().proposal).toMatchObject({ kind: "previousColor", label: "Tap for black" });
  });

  it("offers the menu for a long flat line in open space, opening it at the line", () => {
    const nb = notebookWith([]);
    const { gestures, write, advance, menus } = sessionFor(nb);
    const l = line({ x: 100, y: 600 }, { x: 500, y: 603 });
    write(l);
    advance(0.2);
    expect(gestures.getSnapshot().proposal).toMatchObject({ kind: "menu", label: "Tap for menu" });
    gestures.fingerTap("P", { x: 300, y: 601 });
    expect(menus).toHaveLength(1);
    expect(menus[0].bounds.width).toBeGreaterThan(390);
    expect(nb.page.strokes).toEqual([]);
  });

  it("switches tools with a circle-and-line dial", () => {
    const nb = notebookWith([]);
    const { gestures, write, advance, tools } = sessionFor(nb);
    write(circle(500, 500, 40));
    advance(0.3);
    write(line({ x: 500, y: 450 }, { x: 500, y: 550 }));
    expect(gestures.getSnapshot().proposal).toMatchObject({ kind: "dial", label: "Tap for highlighter" });
    gestures.fingerTap("P", { x: 500, y: 500 });
    expect(tools().tool).toBe("highlighter");
  });

  it("takes the eraser on three quick tip taps on one spot, removing the taps", () => {
    const nb = notebookWith([]);
    const { write, advance, tools, statuses } = sessionFor(nb);
    for (let i = 0; i < 3; i++) {
      write(tap(400, 400));
      advance(0.15);
    }
    expect(tools().tool).toBe("eraser");
    expect(nb.page.strokes).toEqual([]);
    expect(statuses).toEqual(["Eraser"]);
  });

  it("goes back to the pen on two quick eraser taps, bringing back what they erased", () => {
    const nb = notebookWith([]);
    const { gestures, tools } = sessionFor(nb, { tool: "eraser", previousTool: "pen", ink: palette[0], penWidth: 3.5, recent: [] });
    expect(gestures.eraserTap({ at: 1, point: { x: 10, y: 10 }, pageID: "P", erasedStep: true })).toBe(false);
    expect(gestures.eraserTap({ at: 1.2, point: { x: 12, y: 10 }, pageID: "P", erasedStep: false })).toBe(true);
    expect(tools().tool).toBe("pen");
    expect(nb.undo).toHaveBeenCalledTimes(1);
  });

  it("only reads gestures from the pen", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write } = sessionFor(nb);
    write(loopAround({ x: 200, y: 285, width: 120, height: 30 }), { tool: "highlighter" });
    expect(gestures.getSnapshot().proposal).toBeNull();
  });

  it("moves, recolors and thickens a selection, each one undo step", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write, statuses } = sessionFor(nb);
    write(loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 }));
    gestures.dragBy(10, 0);
    gestures.dragBy(30, 20);
    gestures.dragEnd();
    expect(nb.page.strokes[0].transform).toEqual([1, 0, 0, 1, 40, 20]);
    gestures.recolorSelection(palette[2]);
    expect(nb.page.strokes[0].color.slice(0, 3)).toEqual([0.12, 0.33, 0.72]);
    gestures.reweightSelection(1);
    expect(nb.page.strokes[0].points.width).toBeCloseTo(3.84);
    expect(nb.steps).toEqual(["Move", "Recolor", "Resize"]);
    expect(statuses).toEqual(["Blue", "6 point"]);
  });

  it("copies and pastes ink through the browser's storage", () => {
    localStorage.clear();
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write, statuses } = sessionFor(nb);
    write(loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 }));
    gestures.copySelection();
    expect(gestures.getSnapshot().canPaste).toBe(true);
    gestures.endSelection();
    gestures.paste("P", { x: 700, y: 700 });
    expect(nb.page.strokes).toHaveLength(2);
    expect(statuses).toEqual(["Copied", "Pasted"]);
    expect(record("x", [{ x: 0, y: 0 }]).bounds.width).toBe(0);
  });
});

describe("typed text", () => {
  const style = { ink: "pen", color: [0.2, 0.2, 0.2, 1], width: 2.8 };

  it("writes typed words in pencil, centered in view, as one undo step that's picked up", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, statuses } = sessionFor(nb);
    const area = { minX: 0, minY: 0, maxX: 800, maxY: 600 };
    const written = gestures.writeTyped("P", "  hello there  ", { area, zoom: 1, style });
    expect(written.strokes.length).toBeGreaterThan(5);
    expect(nb.page.strokes).toHaveLength(1 + written.strokes.length);
    expect(nb.steps).toEqual(["Type"]);
    const selection = gestures.getSnapshot().selection;
    expect(selection.ids).toEqual(new Set(written.strokes.map((s) => s.id)));
    expect(Math.abs((selection.bounds.minX + selection.bounds.maxX) / 2 - 400)).toBeLessThan(2);
    expect(Math.abs((selection.bounds.minY + selection.bounds.maxY) / 2 - 300)).toBeLessThan(2);
    expect(statuses).toEqual(["Drag it where you want it"]);
  });

  it("writes nothing for blank text or a page that's still opening", () => {
    const nb = notebookWith([]);
    const { gestures, statuses } = sessionFor(nb);
    const area = { minX: 0, minY: 0, maxX: 800, maxY: 600 };
    expect(gestures.writeTyped("P", "   ", { area, style })).toBeNull();
    nb.editable = () => false;
    expect(gestures.writeTyped("P", "hi", { area, style })).toBeNull();
    expect(nb.steps).toEqual([]);
    expect(statuses).toEqual(["This page is still opening"]);
  });
});

describe("taps after a line, held shapes and mouse clicks", () => {
  it("lets a tap near a line written last open the menu, but only right after it and only near it", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write, advance } = sessionFor(nb);
    // A flat line under writing: no menu offer (ink is near), but a tap on it within 5 s opens the menu.
    write(line({ x: 190, y: 330 }, { x: 420, y: 332 }));
    advance(2);
    expect(gestures.tapAnswers("P", { x: 300, y: 331 })).toBe(true);
    expect(gestures.tapAnswers("P", { x: 300, y: 700 }), "a dot far from the line is ink").toBe(false);
    advance(3.5);
    expect(gestures.tapAnswers("P", { x: 300, y: 331 }), "past 5 s it's ink").toBe(false);
  });

  it("forgets the line once anything else is written, so i-dots after it stay ink", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write } = sessionFor(nb);
    write(line({ x: 190, y: 330 }, { x: 420, y: 332 }));
    expect(gestures.tapAnswers("P", { x: 300, y: 331 })).toBe(true);
    write(writing(430, 300, 40));
    expect(gestures.tapAnswers("P", { x: 300, y: 331 })).toBe(false);
  });

  it("keeps a held line as a line: no menu offer, no dial half", () => {
    const nb = notebookWith([]);
    const { gestures, advance } = sessionFor(nb);
    const held = line({ x: 100, y: 600 }, { x: 500, y: 603 });
    nb.page.strokes.push(held);
    gestures.strokeCommitted({ pageID: "P", stroke: held, tool: "pen", zoom: 0.5, duration: durationOf(held), shape: "line" });
    advance(2);
    expect(gestures.getSnapshot().proposal).toBeNull();
    expect(gestures.pending).toBe(false);
    expect(nb.page.strokes).toEqual([held]);
  });

  it("still reads a held closed shape around ink as a loop", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures } = sessionFor(nb);
    const ring = loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 });
    nb.page.strokes.push(ring);
    gestures.strokeCommitted({ pageID: "P", stroke: ring, tool: "pen", zoom: 0.5, duration: durationOf(ring), shape: "ellipse" });
    expect(gestures.getSnapshot().proposal?.kind).toBe("selection");
  });

  it("doesn't count a mouse's quick clicks as Pencil tip taps", () => {
    const nb = notebookWith([]);
    const { gestures, advance, tools } = sessionFor(nb);
    for (let i = 0; i < 3; i++) {
      const dot = tap(400, 400);
      nb.page.strokes.push(dot);
      gestures.strokeCommitted({ pageID: "P", stroke: dot, tool: "pen", zoom: 0.5, duration: durationOf(dot), pointerType: "mouse" });
      advance(0.15);
    }
    expect(tools().tool).toBe("pen");
    expect(nb.page.strokes, "the dots stay").toHaveLength(3);
  });

  it("puts a dragged selection back on Escape", () => {
    const word = writing(200, 300, 120);
    const nb = notebookWith([word]);
    const { gestures, write } = sessionFor(nb);
    write(loopAround({ x: 200, y: 285, width: 120, height: 30 }, { padding: 18 }));
    gestures.confirm();
    gestures.dragBy(40, 0);
    expect(gestures.getSnapshot().hidden.get("P")).toBeTruthy();
    gestures.cancelDrag();
    expect(gestures.getSnapshot().drag).toBeNull();
    expect(gestures.getSnapshot().hidden.has("P")).toBe(false);
    gestures.dragEnd();
    expect(nb.steps).not.toContain("Move");
  });
});
