// InkGestureSession on the web: every stroke is ink first; afterwards it may be offered as a gesture (marching
// dashes and a label scrap) that a tap confirms. Scratch-outs and tip taps act at once, as on the iPad.
// Thresholds and windows are the iPad's (InkGestureSession.swift: barPairWindow 700 ms, barWindow 420 ms,
// menuLineWindow 180 ms, deferWindow 560 ms, controlPairWindow 1300 ms).

import { cycledColor, fanInks, inkWidths, widthLabel } from "../graphite/palette.js";
import { makeStroke, newID } from "../ink.js";
import { layText, textPaths, timedPoints } from "../editor/handwriting.js";
import { penPointSize, placed } from "../editor/inkRender.js";
import {
  barLean, boundsOf, circleControl, dist, enclosure, inset, isColorCycleMark, isControlCircle, isFlatLine, isQuickWiggle,
  isQuickZigzag, isTapMark, record, scratchOut, straightLine,
} from "./recognize.js";
import { Store } from "../store.js";

export const windows = { barPair: 700, bar: 420, menuLine: 180, defer: 560, controlPair: 1300, recentLine: 5000 };

// A held line (or arrow, polyline, arc, curve) was asked to be that shape: not a menu bar or half a two-stroke
// command (InkGestureSession.isSettledByHold). A held closed shape still reads as a loop.
export function isSettledByHold(kind) {
  return kind === "line" || kind === "arrow" || kind === "polyline" || kind === "arc" || kind === "curve";
}
export const tunedZoom = 0.5;
export const gestureScale = (zoom) => Math.min(8, Math.max(0.1, zoom / tunedZoom));

const clipboardKey = "etch.clipboard";

// A stroke's points on the page, as the classifiers read them. Untimed records are kept per stroke, as placed() keeps
// its points, since every pen-up reads every other stroke on the page.
const untimed = new WeakMap();
export function strokeRecord(stroke, beganAt, endedAt = beganAt) {
  if (beganAt === undefined && untimed.has(stroke)) return untimed.get(stroke);
  const pts = placed(stroke).list.map((p) => ({ x: p.x, y: p.y }));
  const rec = record(stroke.id, pts, beganAt ?? 0, endedAt ?? 0);
  if (beganAt === undefined) untimed.set(stroke, rec);
  return rec;
}

const scaled = (rec, k) => record(rec.id, rec.points.map((p) => ({ x: p.x * k, y: p.y * k })), rec.beganAt, rec.endedAt);

function translated(stroke, dx, dy) {
  const t = stroke.transform ?? [1, 0, 0, 1, 0, 0];
  return { ...stroke, transform: [t[0], t[1], t[2], t[3], Math.round((t[4] + dx) * 100) / 100, Math.round((t[5] + dy) * 100) / 100] };
}

const median = (values) => {
  const s = [...values].sort((a, b) => a - b);
  return s.length ? s[Math.floor(s.length / 2)] : 0;
};

export class GestureSession extends Store {
  constructor({ notebook, getTools, setTools, showStatus, openMenu, now = () => performance.now() / 1000, schedule = (fn, ms) => setTimeout(fn, ms), cancel = (timer) => clearTimeout(timer) }) {
    super({ proposal: null, selection: null, drag: null, hidden: new Map(), canPaste: GestureSession.hasClipboard() });
    this.notebook = notebook;
    this.getTools = getTools;
    this.setTools = setTools;
    this.showStatus = showStatus;
    this.openMenu = openMenu;
    this.now = now;
    this.schedule = schedule;
    this.cancel = cancel;
    this.deferred = null;
    this.taps = [];
    this.eraserTaps = [];
    this.recentLine = null;
  }

  static hasClipboard() {
    try {
      return !!globalThis.localStorage?.getItem(clipboardKey);
    } catch {
      return false;
    }
  }

  strokes(pageID) {
    return this.notebook.pageState(pageID).strokes;
  }

  hide(pageID, ids) {
    const hidden = new Map(this.state.hidden);
    if (ids?.size) hidden.set(pageID, ids);
    else hidden.delete(pageID);
    return hidden;
  }

  // A proposal's trigger strokes leave the page and show as dashes; dismissed, they stay as ink.
  propose(proposal) {
    console.info("offering an ink gesture", { kind: proposal.kind, label: proposal.label, strokes: proposal.strokeIDs.size });
    this.set({ proposal, hidden: this.hide(proposal.pageID, proposal.strokeIDs) });
  }

  dismissProposal() {
    const p = this.state.proposal;
    if (!p) return;
    this.set({ proposal: null, selection: this.state.selection?.pending ? null : this.state.selection, hidden: this.hide(p.pageID, null) });
  }

  clearDeferred() {
    if (this.deferred) this.cancel(this.deferred.timer);
    this.deferred = null;
  }

  // Everything waiting goes away: the index opening, Escape, leaving.
  settle() {
    this.clearDeferred();
    this.dismissProposal();
    this.endSelection();
  }

  get pending() {
    return !!this.deferred;
  }

  // A new stroke starting: an offer is dismissed (its marks stay ink); a selection ends.
  strokeBegan() {
    if (this.state.proposal && !this.state.proposal.waitsForMore) this.dismissProposal();
    if (this.state.selection && !this.state.selection.pending) this.endSelection();
  }

  // Whether a tap-sized mark here answers something instead of being ink. A line written last answers only a tap
  // near it, and only for 5 s (InkGestureSession.openMenuFromRecentLine).
  tapAnswers(pageID, point = null) {
    if (this.state.proposal || this.state.selection) return true;
    return this.nearRecentLine(pageID, point);
  }

  nearRecentLine(pageID, point) {
    const line = this.recentLine;
    if (!line || line.pageID !== pageID) return false;
    if (this.now() - line.at > windows.recentLine / 1000) {
      this.recentLine = null;
      return false;
    }
    if (!point) return true;
    const reach = inset(line.page.bounds, -16);
    return point.x >= reach.minX && point.x <= reach.maxX && point.y >= reach.minY && point.y <= reach.maxY;
  }

  // Removes gesture marks from the page without leaving their "Write" in the history.
  retract(pageID, ids) {
    this.notebook.retract?.(pageID, ids);
  }

  // `shape`: the kind a hold snapped the stroke to, if it did. `pointerType`: what wrote it.
  strokeCommitted({ pageID, stroke, tool, zoom = tunedZoom, duration = 0, shape = null, pointerType = "pen" }) {
    // A tap on a line opens the menu only while that line is the last thing written.
    this.recentLine = null;
    if (tool !== "pen" || stroke.ink !== "pen") {
      this.clearDeferred();
      return;
    }
    if (isSettledByHold(shape)) {
      console.info("a held shape settles as ink, not a command", { pageID, shape });
      this.taps = [];
      const waiting = this.deferred;
      if (waiting) {
        this.clearDeferred();
        waiting.resolve?.();
        this.set({});
      }
      return;
    }
    const at = this.now();
    const scale = gestureScale(zoom);
    const page = strokeRecord(stroke, at - duration, at);
    const hand = scaled(page, scale);
    const others = this.strokes(pageID).filter((s) => s.id !== stroke.id).map((s) => strokeRecord(s));

    // Pencil tip taps: three quick ones on one spot take the eraser. A mouse's double and triple clicks are dots.
    if (isTapMark(hand)) {
      if (pointerType === "mouse") {
        this.taps = [];
        return;
      }
      const reach = Math.min(10, 8 / Math.max(zoom, 0.01));
      const last = this.taps[this.taps.length - 1];
      const gap = last ? at - last.at : Infinity;
      if (!last || last.pageID !== pageID || gap < 0.05 || gap > 0.35 || dist(this.taps[0].point, page.points[0]) > reach) this.taps = [];
      this.taps.push({ pageID, at, point: page.points[0], id: stroke.id });
      if (this.taps.length >= 3) {
        const ids = new Set(this.taps.map((t) => t.id));
        this.taps = [];
        this.retract(pageID, ids);
        this.switchTool("eraser");
      }
      return;
    }
    this.taps = [];

    // Two strokes read together: "||", a circle and a line, a loop drawn in two halves.
    const waiting = this.deferred;
    if (waiting && waiting.pageID === pageID) {
      this.clearDeferred();
      if (this.pairUp(waiting, { page, hand, stroke, others, zoom, scale, pageID })) return;
      waiting.resolve?.();
    }

    // Scratch-out, at once.
    const quick = isQuickWiggle(hand.points, duration) || isQuickZigzag(hand.points, duration);
    const erased = scratchOut(page.points, hand.points, others, { quick, zigzag: isQuickZigzag(hand.points, duration) });
    if (erased.size) {
      erased.add(stroke.id);
      const after = this.strokes(pageID).filter((s) => !erased.has(s.id));
      this.retract(pageID, new Set([stroke.id]));
      this.notebook.applyEdit(pageID, after, "Scratch out");
      console.info("scratched out", { pageID, strokes: erased.size - 1 });
      this.showStatus("Erased");
      return;
    }

    // A loop around ink: selected right away, offered as "Tap to select".
    const loop = enclosure([hand], others.map((r) => scaled(r, scale)), { scale });
    if (loop.match) {
      this.offerSelection(pageID, [page], loop.match.selected);
      return;
    }

    // Waits for a partner: a bar for "||", a circle or a line for the dial, half a loop for its other half.
    if (barLean(hand) !== null) {
      this.defer({ pageID, page, hand, stroke, kind: "bar" }, windows.barPair);
      return;
    }
    if (isControlCircle(hand.points) && !this.inkNear(page, others)) {
      this.defer({ pageID, page, hand, stroke, kind: "circle" }, windows.controlPair);
      return;
    }

    // A long flat line in open space: "Tap for menu" after a beat.
    if (isFlatLine(hand) && page.bounds.width >= 100) {
      const clear = !others.some((r) => intersectsRect(r.bounds, inset(page.bounds, -8, -32)));
      if (clear) {
        this.defer({ pageID, page, hand, stroke, kind: "menuLine", resolve: () => this.offerMenu(pageID, page) }, windows.menuLine);
        return;
      }
      this.recentLine = { pageID, page, at, stroke };
    }
    if (straightLine(hand.points, 36)) {
      this.defer({ pageID, page, hand, stroke, kind: "line" }, windows.controlPair);
      return;
    }
    if (loop.rejection === "loop open") this.defer({ pageID, page, hand, stroke, kind: "halfLoop" }, windows.defer);
  }

  inkNear(page, others) {
    const area = inset(page.bounds, -8);
    return others.some((r) => intersectsRect(r.bounds, area));
  }

  defer(entry, ms) {
    this.clearDeferred();
    const timer = this.schedule(() => {
      if (this.deferred?.timer !== timer) return;
      this.deferred = null;
      entry.resolve?.();
      this.set({});
    }, ms);
    this.deferred = { ...entry, timer, at: this.now() };
    this.set({});
  }

  pairUp(waiting, next) {
    const { pageID, page, hand, stroke, others, scale } = next;
    const gap = page.beganAt - waiting.page.endedAt;
    // "||": wait a beat for a third bar, which turns it back a color.
    if (waiting.kind === "bar" && barLean(hand) !== null && isColorCycleMark([waiting.hand, hand], { scale })) {
      const pair = [waiting.page, page];
      const bounds = boundsOf(pair.flatMap((r) => r.points));
      const clear = !others.filter((r) => r.id !== waiting.stroke.id).some((r) => intersectsRect(r.bounds, inset(bounds, -Math.max(10, bounds.height / 2), -6)));
      if (!clear) return false;
      this.defer({
        pageID, page, hand, stroke, kind: "bars", pair: [waiting, { page, hand, stroke }],
        resolve: () => this.offerColor(pageID, pair, 1),
      }, windows.bar);
      return true;
    }
    if (waiting.kind === "bars" && barLean(hand) !== null) {
      const trio = [...waiting.pair.map((w) => w.page), page];
      this.offerColor(pageID, trio, -1);
      return true;
    }
    // Circle then line, or line then circle, up to 1.3 s apart.
    if (gap <= windows.controlPair / 1000 + 0.05) {
      const circle = waiting.kind === "circle" ? waiting : isControlCircle(hand.points) ? { page, hand } : null;
      const line = waiting.kind === "circle" ? { page, hand } : waiting.kind === "line" ? waiting : null;
      if (circle && line) {
        const control = circleControl(circle.hand.points, line.hand.points);
        if (control) {
          this.offerDial(pageID, [waiting.page, page], control);
          return true;
        }
      }
    }
    // A loop drawn in two strokes.
    if (waiting.kind === "halfLoop" || waiting.kind === "line" || waiting.kind === "circle") {
      const loop = enclosure([waiting.hand, hand], others.filter((r) => r.id !== waiting.stroke.id).map((r) => scaled(r, scale)), { scale });
      if (loop.match) {
        this.offerSelection(pageID, [waiting.page, page], loop.match.selected);
        return true;
      }
    }
    return false;
  }

  offerColor(pageID, marks, step) {
    const target = cycledColor(this.getTools().ink, step);
    this.propose({
      kind: step > 0 ? "cycleColor" : "previousColor", pageID, label: `Tap for ${target.title.toLowerCase()}`, tint: "action",
      strokeIDs: new Set(marks.map((r) => r.id)), outline: marks.map((r) => r.points), bounds: boundsOf(marks.flatMap((r) => r.points)),
      act: () => {
        this.setTools((t) => ({ ...t, ink: target, tool: t.tool === "eraser" ? "pen" : t.tool }), target);
        this.showStatus(target.title);
      },
    });
  }

  offerDial(pageID, marks, control) {
    const label = control === "undo" ? "Tap to undo" : `Tap for ${control}`;
    this.propose({
      kind: "dial", pageID, label, tint: "action", strokeIDs: new Set(marks.map((r) => r.id)), outline: marks.map((r) => r.points),
      bounds: boundsOf(marks.flatMap((r) => r.points)),
      act: () => {
        if (control === "undo") {
          const name = this.notebook.undoName;
          this.notebook.undo();
          this.showStatus(name ? `Undid ${name.toLowerCase()}` : "Undone");
        } else {
          this.switchTool(control);
        }
      },
    });
  }

  offerMenu(pageID, line) {
    this.propose({
      kind: "menu", pageID, label: "Tap for menu", tint: "action", strokeIDs: new Set([line.id]), outline: [line.points], bounds: line.bounds,
      act: () => this.openMenu({ pageID, bounds: line.bounds }),
    });
  }

  offerSelection(pageID, loops, ids) {
    const strokes = this.strokes(pageID).filter((s) => ids.has(s.id));
    const bounds = unionStrokeBounds(strokes);
    const outline = loops.flatMap((r) => r.points);
    const selection = { pageID, ids, bounds, outline, pending: true, loopIDs: new Set(loops.map((r) => r.id)) };
    this.set({ selection });
    this.propose({
      kind: "selection", pageID, label: "Tap to select", tint: "selection", strokeIDs: selection.loopIDs, outline: loops.map((r) => r.points), bounds: boundsOf(outline),
      act: () => this.adoptSelection(),
    });
  }

  // The waiting loop becomes the selection: its marks leave the page, its dashes stay as the selection's.
  adoptSelection() {
    const s = this.state.selection;
    if (!s?.pending) return s;
    this.retract(s.pageID, s.loopIDs);
    const selection = { ...s, pending: false };
    const p = this.state.proposal;
    this.set({ selection, proposal: p?.kind === "selection" ? null : p, hidden: this.hide(s.pageID, null) });
    console.info("selected ink", { pageID: s.pageID, strokes: s.ids.size });
    return selection;
  }

  endSelection() {
    const s = this.state.selection;
    if (!s) return;
    this.set({ selection: null, drag: null, hidden: this.state.proposal?.pageID === s.pageID ? this.state.hidden : this.hide(s.pageID, null) });
  }

  switchTool(tool) {
    this.setTools((t) => (t.tool === tool ? t : { ...t, previousTool: t.tool, tool }));
    this.showStatus(tool[0].toUpperCase() + tool.slice(1));
  }

  // The zoom taps are judged at: a tap within 24 screen points of an offer takes it.
  setZoom(zoom) {
    this.lastZoom = zoom;
  }

  // A finger (or a tap of the mouse or Pencil): confirms or dismisses an offer, ends a selection, opens a menu line.
  fingerTap(pageID, point) {
    const p = this.state.proposal;
    if (p) {
      const pad = 24 / Math.max(this.lastZoom ?? tunedZoom, 0.01);
      const hit = p.pageID === pageID && point.x >= p.bounds.minX - pad && point.x <= p.bounds.maxX + pad && point.y >= p.bounds.minY - pad && point.y <= p.bounds.maxY + pad;
      if (hit) this.confirm();
      else this.dismissProposal();
      return true;
    }
    if (this.state.selection) {
      this.endSelection();
      return true;
    }
    const line = this.recentLine;
    if (this.nearRecentLine(pageID, point)) {
      this.recentLine = null;
      this.openMenu({ pageID, bounds: line.page.bounds });
      return true;
    }
    return false;
  }

  confirm() {
    const p = this.state.proposal;
    if (!p) return;
    console.info("confirmed an ink gesture", { kind: p.kind });
    if (p.kind === "selection") {
      this.adoptSelection();
      return;
    }
    this.retract(p.pageID, p.strokeIDs);
    this.set({ proposal: null, hidden: this.hide(p.pageID, null) });
    p.act();
  }

  // Eraser taps: two quick ones go back to the tool before, bringing back what those taps erased.
  eraserTap({ at, point, pageID, erasedStep }) {
    this.eraserTaps = this.eraserTaps.filter((t) => at - t.at <= 0.5 && t.pageID === pageID && dist(t.point, point) <= 32);
    this.eraserTaps.push({ at, point, pageID, erasedStep });
    if (this.eraserTaps.length < 2 || at - this.eraserTaps[0].at < 0.05) return false;
    const steps = this.eraserTaps.filter((t) => t.erasedStep).length;
    this.eraserTaps = [];
    for (let i = 0; i < steps; i++) this.notebook.undo();
    this.setTools((t) => ({ ...t, tool: t.previousTool && t.previousTool !== "eraser" ? t.previousTool : "pen", previousTool: "eraser" }));
    const tool = this.getTools().previousTool;
    this.showStatus(tool && tool !== "eraser" ? tool[0].toUpperCase() + tool.slice(1) : "Pen");
    return true;
  }

  // Selection editing (SelectionActionBar).
  selected() {
    const s = this.adoptSelection();
    if (!s) return { s: null, strokes: [] };
    return { s, strokes: this.strokes(s.pageID).filter((x) => s.ids.has(x.id)) };
  }

  deleteSelection() {
    const { s } = this.selected();
    if (!s) return;
    this.notebook.applyEdit(s.pageID, this.strokes(s.pageID).filter((x) => !s.ids.has(x.id)), "Delete");
    this.set({ selection: null });
    this.showStatus("Deleted");
  }

  copySelection() {
    const { s, strokes } = this.selected();
    if (!s) return;
    try {
      globalThis.localStorage?.setItem(clipboardKey, JSON.stringify({ strokes, bounds: s.bounds }));
      this.set({ canPaste: true });
      this.showStatus("Copied");
    } catch (err) {
      console.error("couldn't copy the selection", { strokes: strokes.length, err });
    }
  }

  duplicateSelection() {
    const { s, strokes } = this.selected();
    if (!s) return;
    const copies = strokes.map((x) => translated({ ...x, id: newID() }, 24, 24));
    this.notebook.applyEdit(s.pageID, [...this.strokes(s.pageID), ...copies], "Duplicate");
    const ids = new Set(copies.map((c) => c.id));
    this.set({ selection: { ...s, ids, bounds: shift(s.bounds, 24, 24), outline: s.outline.map((p) => ({ x: p.x + 24, y: p.y + 24 })) } });
    this.showStatus("Duplicated");
  }

  recolorSelection(ink) {
    const { s } = this.selected();
    if (!s) return;
    const rgb = [ink.red, ink.green, ink.blue].map((v) => Math.round(v * 10_000) / 10_000);
    this.notebook.applyEdit(s.pageID, this.strokes(s.pageID).map((x) => (s.ids.has(x.id) ? { ...x, color: [...rgb, x.color[3]] } : x)), "Recolor");
    this.showStatus(ink.title);
  }

  // Steps the selection's pen width through 2, 3.5, 6, 12.
  reweightSelection(step) {
    const { s, strokes } = this.selected();
    if (!s || !strokes.length) return;
    const sizes = strokes.flatMap((x) => (Array.isArray(x.points.width) ? x.points.width : [x.points.width]));
    const current = median(sizes);
    const levels = inkWidths.map(penPointSize);
    let index = levels.findIndex((l) => l >= current - 0.05);
    if (index < 0) index = levels.length - 1;
    const target = step > 0 ? (levels[index] > current + 0.05 ? index : index + 1) : index - 1;
    if (target >= levels.length) return this.showStatus("Already the thickest");
    if (target < 0) return this.showStatus("Already the thinnest");
    const k = levels[target] / Math.max(current, 0.01);
    const resize = (w) => (Array.isArray(w) ? w.map((v) => Math.round(v * k * 100) / 100) : Math.round(w * k * 100) / 100);
    this.notebook.applyEdit(s.pageID, this.strokes(s.pageID).map((x) => (s.ids.has(x.id) ? { ...x, points: { ...x.points, width: resize(x.points.width), height: resize(x.points.height) } } : x)), "Resize");
    this.showStatus(`${widthLabel(inkWidths[target])} point`);
  }

  // The selection follows a finger; the strokes come back moved, as one undo step.
  dragBy(dx, dy) {
    const s = this.adoptSelection();
    if (!s) return;
    const drag = this.state.drag ?? { dx: 0, dy: 0 };
    this.set({ drag: { dx: drag.dx + dx, dy: drag.dy + dy }, hidden: this.hide(s.pageID, s.ids) });
  }

  // Escape mid-drag: the selection goes back where it was.
  cancelDrag() {
    const s = this.state.selection;
    if (!this.state.drag) return;
    this.set({ drag: null, hidden: s ? this.hide(s.pageID, null) : this.state.hidden });
    console.info("cancelled moving the selection", { pageID: s?.pageID });
  }

  dragEnd() {
    const s = this.state.selection, d = this.state.drag;
    if (!s || !d) return;
    const moved = this.strokes(s.pageID).map((x) => (s.ids.has(x.id) ? translated(x, d.dx, d.dy) : x));
    this.notebook.applyEdit(s.pageID, moved, "Move");
    this.set({
      drag: null,
      hidden: this.hide(s.pageID, null),
      selection: { ...s, bounds: shift(s.bounds, d.dx, d.dy), outline: s.outline.map((p) => ({ x: p.x + d.dx, y: p.y + d.dy })) },
    });
  }

  paste(pageID, center) {
    let clip = null;
    try {
      clip = JSON.parse(globalThis.localStorage?.getItem(clipboardKey) ?? "null");
    } catch (err) {
      console.error("couldn't read copied ink", { err });
      this.showStatus("Paste failed: copied ink is unreadable");
      return;
    }
    if (!clip?.strokes?.length || !pageID) {
      this.showStatus("Nothing to paste");
      return;
    }
    if (!this.notebook.editable(pageID)) {
      this.showStatus("This page is still opening");
      return;
    }
    const b = clip.bounds;
    const dx = center ? center.x - (b.minX + b.width / 2) : 24, dy = center ? center.y - (b.minY + b.height / 2) : 24;
    const copies = clip.strokes.map((x) => translated({ ...x, id: newID() }, dx, dy));
    this.notebook.applyEdit(pageID, [...this.strokes(pageID), ...copies], "Paste ink");
    this.set({ selection: { pageID, ids: new Set(copies.map((c) => c.id)), bounds: shift(b, dx, dy), outline: [], pending: false } });
    this.showStatus("Pasted");
  }

  // Typed text written on the page in pencil (InkGestureSession+Phone layTyped/placeTyped): wrapped to the part of the
  // page in view, centered there, one undo step, and picked up so it can be dragged straight away.
  // `fromTop` writes from the area's top edge instead of centering, for words that follow others.
  writeTyped(pageID, text, { area, zoom = 1, style, fromTop = false }) {
    const words = (text ?? "").trim();
    if (!words || !pageID || !area) return null;
    if (!this.notebook.editable(pageID)) {
      this.showStatus("This page is still opening");
      return null;
    }
    const xHeight = typedXHeight(zoom);
    const margin = Math.max(16, xHeight * 2);
    const cursor = {
      left: area.minX + margin, right: Math.max(area.minX + margin + xHeight * 8, area.maxX - margin),
      baseline: area.minY + margin + xHeight * 1.6, bottom: area.maxY - xHeight * 2, xHeight,
    };
    const laid = layText(words, cursor);
    const paths = textPaths(laid);
    if (!paths.length) {
      this.showStatus("Nothing to write");
      return null;
    }
    const block = boundsOf(paths.flat());
    const dx = (area.minX + area.maxX) / 2 - (block.minX + block.width / 2);
    const dy = fromTop ? 0 : Math.max(0, (area.minY + area.maxY) / 2 - (block.minY + block.height / 2));
    const moved = paths.map((path) => path.map((q) => ({ x: q.x + dx, y: q.y + dy })));
    const strokes = timedPoints(moved, { width: style.width }).map((points) =>
      makeStroke({ ink: style.ink, color: style.color, points, seed: Math.floor(Math.random() * 2 ** 32) }));
    this.notebook.applyEdit(pageID, [...this.strokes(pageID), ...strokes], "Type");
    const bounds = shift(block, dx, dy);
    this.set({ selection: { pageID, ids: new Set(strokes.map((x) => x.id)), bounds, outline: [], pending: false } });
    console.info("wrote typed text", { pageID, characters: words.length, strokes: strokes.length, xHeight, lines: laid.lines, leftOver: laid.leftOver.length });
    this.showStatus(laid.leftOver ? "Some words didn't fit here" : "Drag it where you want it");
    return { strokes, leftOver: laid.leftOver, bounds };
  }
}

// TypedXHeight on the iPad: readable at the zoom it's written at, never tiny or huge on the page.
export function typedXHeight(zoom) {
  return Math.min(Math.max(11 / Math.max(zoom, 0.05), 12), 32);
}

function intersectsRect(a, b) {
  return a.minX <= b.maxX && a.maxX >= b.minX && a.minY <= b.maxY && a.maxY >= b.minY;
}

function shift(b, dx, dy) {
  return boundsOf([{ x: b.minX + dx, y: b.minY + dy }, { x: b.maxX + dx, y: b.maxY + dy }]);
}

export function unionStrokeBounds(strokes) {
  const pts = [];
  for (const s of strokes) {
    const b = placed(s).bounds;
    pts.push({ x: b.x, y: b.y }, { x: b.x + b.width, y: b.y + b.height });
  }
  return boundsOf(pts);
}

export const selectionInks = fanInks;

// The selection's box in screen points, 14 clear of the ink and never under a fingertip's 44.
export function selectionFrame(view, frame, bounds) {
  const toScreen = (q) => ({ x: (frame.x + q.x) * view.zoom + view.tx, y: (frame.y + q.y) * view.zoom + view.ty });
  const tl = toScreen({ x: bounds.minX, y: bounds.minY });
  const br = toScreen({ x: bounds.maxX, y: bounds.maxY });
  const cx = (tl.x + br.x) / 2, cy = (tl.y + br.y) / 2;
  const w = Math.max(44, br.x - tl.x + 28), h = Math.max(44, br.y - tl.y + 28);
  return { left: cx - w / 2, top: cy - h / 2, right: cx + w / 2, bottom: cy + h / 2 };
}
