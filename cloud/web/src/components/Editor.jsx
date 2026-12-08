// The notebook editor (NotebookEditorView.swift): the pages full-bleed on the desk, the island under the free hand,
// the binder title and dog-ear, the status pill, the index over a wash, and on a phone the iPhone's bars instead.

import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { makeStroke } from "../ink.js";
import { graphite, widthLabel } from "../graphite/palette.js";
import { dpr as devicePixelRatio, toothedBackground } from "../graphite/texture.js";
import { fanIndexAt, makeFan } from "../editor/fan.js";
import { drawStroke, hitsStroke, pixelBox, placed, scratchFor, strokeBox } from "../editor/inkRender.js";
import { carryPressure, holdArms, isPalm, markIsTap, pens, pointerRole, shortcut, tapTravel, touchTap, wheelZoom } from "../editor/input.js";
import { highlighterScale, loadTools, pressedSize, setting, strokeStyle, toolTitles, withInk, withTool, withWidth } from "../editor/tools.js";
import { hexOf } from "../live.js";
import {
  activePage, clampView, fitZoom, layoutPages, pageAt, recenterView, settleZoom, toContent, visibleFrames, zoomAbout, zoomLimits,
} from "../editor/viewport.js";
import { animate } from "../ui/support.js";
import { easings } from "../graphite/motion.js";
import { Presence, SketchIn } from "../ui/graphite.jsx";
import CanvasSurface from "./CanvasSurface.jsx";
import { BinderTitle, DogEar, HandQuestion, InkFan, Island, LivePresence, StatusPill } from "./Chrome.jsx";
import LiveInk from "./LiveInk.jsx";
import InkMenu from "./InkMenu.jsx";
import PageView from "./PageView.jsx";
import { PhoneComposer } from "./PhoneChrome.jsx";
import { deliverFile, fileName, notebookPDF } from "../editor/exportPDF.js";
import Switcher from "./Switcher.jsx";
import GestureLayer from "./GestureLayer.jsx";
import { GestureSession, gestureScale, selectionFrame } from "../gestures/session.js";
import { boundsOf, followShape, isScribble, isWritingSized, snapShape } from "../gestures/recognize.js";
import { closePDFs } from "../editor/paper.js";
import { lookUp, questionIn } from "../editor/lookup.js";

const phoneWidth = 600;
const eraserRadius = 6;
const emptyPage = { status: "idle", strokes: [], error: null };

function useViewSize() {
  const ref = useRef(null);
  const [size, setSize] = useState({ width: typeof window === "undefined" ? 1024 : window.innerWidth, height: typeof window === "undefined" ? 768 : window.innerHeight });
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    const measure = () => {
      const r = node.getBoundingClientRect();
      if (r.width > 0 && r.height > 0) setSize((old) => (old.width === r.width && old.height === r.height ? old : { width: r.width, height: r.height }));
    };
    measure();
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return [ref, size];
}

function savedView(id) {
  try {
    const v = JSON.parse(setting.read(`viewport.${id}`) ?? "null");
    return v && v.zoom > 0 ? v : null;
  } catch {
    return null;
  }
}

export default function Editor({
  session, notebookID, title, section, readOnly = false, layoutMode = "pages", library, account,
  onOpenNotebook, onQuickNotes, onCreateNotebook, onCreateFolder, onUpdateNotebook, onUpdateFolder, onSignOut,
  onImportPDF = null, onAppendPDF = null, sharing = null,
  inkblot = null, liveWriting = null,
}) {
  const snapshot = useSyncExternalStore(session.subscribe, session.getSnapshot);
  const { pages } = snapshot;
  const canvasMode = layoutMode === "canvas";
  const shownPages = useMemo(() => (canvasMode ? pages.slice(0, 1) : pages), [pages, canvasMode]);
  const [rootRef, size] = useViewSize();
  const phone = size.width < phoneWidth;
  const layout = useMemo(() => layoutPages(shownPages), [shownPages]);
  const fit = fitZoom(size.width, size.height, layout.frames[0] ?? undefined);
  const limits = zoomLimits(layoutMode, fit);

  // The view: content points to screen by zoom and translation. Kept in a ref for pointer math, mirrored to state.
  const viewRef = useRef(null);
  const [view, setViewState] = useState(null);
  const [renderZoom, setRenderZoom] = useState(null);
  const raf = useRef(0);
  const settleTimer = useRef(null);
  const setView = useCallback((next, { clamp = true } = {}) => {
    const v = clamp ? clampView(next, layout, size.width, size.height, layoutMode) : next;
    viewRef.current = v;
    cancelAnimationFrame(raf.current);
    raf.current = requestAnimationFrame(() => setViewState(viewRef.current));
    clearTimeout(settleTimer.current);
    settleTimer.current = setTimeout(() => {
      setRenderZoom(viewRef.current.zoom);
      setting.write(`viewport.${notebookID}`, JSON.stringify(viewRef.current));
    }, 140);
  }, [layout, size.width, size.height, layoutMode, notebookID]);

  // The first view: where this notebook was left, else the page fit to the screen (a canvas: its ink).
  useLayoutEffect(() => {
    if (viewRef.current || !(size.width > 0)) return;
    const saved = savedView(notebookID);
    let v;
    if (saved) v = saved;
    else if (canvasMode) v = recenterView(null, size.width, size.height);
    else v = { zoom: fit, tx: 0, ty: 0 };
    v = clampView(v, layout, size.width, size.height, layoutMode);
    viewRef.current = v;
    setViewState(v);
    setRenderZoom(v.zoom);
  }, [size.width, size.height, fit, layout, layoutMode, canvasMode, notebookID]);

  // A resize keeps the view inside the content.
  useEffect(() => {
    if (viewRef.current) setView(viewRef.current);
  }, [size.width, size.height, setView]);

  useEffect(() => () => {
    cancelAnimationFrame(raf.current);
    clearTimeout(settleTimer.current);
  }, []);

  // Moving the window to a screen of another density redraws every canvas at the new resolution.
  const [density, setDensity] = useState(() => devicePixelRatio());
  useEffect(() => {
    if (typeof matchMedia !== "function") return undefined;
    const query = matchMedia(`(resolution: ${density}dppx)`);
    const onChange = () => {
      const next = devicePixelRatio();
      console.info("the display's pixel density changed; redrawing", { from: density, to: next });
      setDensity(next);
    };
    query.addEventListener?.("change", onChange);
    return () => query.removeEventListener?.("change", onChange);
  }, [density]);

  // Tools, hand, island dock.
  const [tools, setTools] = useState(loadTools);
  const [hand, setHand] = useState(() => setting.read("writingHand"));
  const railOnLeft = hand !== "left";
  const [dock, setDock] = useState(() => {
    const edge = setting.read("islandEdge");
    return edge ? { edge, along: Number(setting.read("islandPosition")) || 0.42 } : null;
  });
  const islandEdge = dock?.edge ?? (railOnLeft ? "left" : "right");
  const islandAlong = dock ? dock.along : 0.42;
  const islandVertical = islandEdge === "left" || islandEdge === "right";

  const [switcher, setSwitcher] = useState(null);
  const [status, setStatus] = useState(null);
  const statusTimer = useRef(null);
  const showStatus = useCallback((message) => {
    clearTimeout(statusTimer.current);
    setStatus({ id: `${Date.now()}-${message}`, message });
    statusTimer.current = setTimeout(() => setStatus(null), 1600);
  }, []);
  useEffect(() => () => clearTimeout(statusTimer.current), []);

  const [menu, setMenu] = useState(null);
  const [fan, setFan] = useState(null);
  const [typing, setTyping] = useState(false);
  // A lookup answered after this editor closed writes nowhere.
  const mounted = useRef(true);
  useEffect(() => {
    mounted.current = true;
    return () => { mounted.current = false; };
  }, []);
  const [phoneText, setPhoneText] = useState("");
  const toolButtonRef = useRef(null);

  // The ink gestures: write first, then an offer a tap confirms (InkGestureSession).
  const toolsRef = useRef(tools);
  const gestureHooks = useRef({});
  useLayoutEffect(() => {
    toolsRef.current = tools;
  });
  // The editor is keyed by notebook, so its session never changes under it.
  const [gestures] = useState(() => new GestureSession({
    notebook: session,
    getTools: () => toolsRef.current,
    setTools: (change) => setTools((t) => {
      const next = change(t);
      return next.ink !== t.ink ? withInk(next, next.ink) : next;
    }),
    showStatus: (message) => gestureHooks.current.showStatus?.(message),
    openMenu: (at) => gestureHooks.current.openMenu?.(at),
  }));
  const gestureState = useSyncExternalStore(gestures.subscribe, gestures.getSnapshot);
  useEffect(() => () => gestures.settle(), [gestures]);
  // Leaving the notebook lets go of its PDFs.
  useEffect(() => () => {
    closePDFs(`${notebookID}/`).catch((err) => console.error("couldn't close the notebook's PDFs", { notebookID, err }));
  }, [notebookID]);

  const pageOf = useCallback((pageID) => session.pageState(pageID) ?? emptyPage, [session]);
  const frames = layout.frames;
  const frameOf = (pageID) => frames.find((f) => f.id === pageID);
  const current = view && frames.length ? activePage(frames, view, size.height) : frames[0];
  const currentPage = shownPages.find((p) => p.id === current?.id) ?? shownPages[0];
  const currentID = current?.id ?? null;
  useEffect(() => {
    if (currentID) liveWriting?.pageShown(currentID);
  }, [liveWriting, currentID]);

  const undo = useCallback(() => {
    gestures.settle();
    const name = session.undoName;
    if (!snapshot.canUndo) return;
    session.undo();
    return name;
  }, [session, snapshot.canUndo, gestures]);
  const redo = useCallback(() => {
    const name = session.redoName;
    if (!snapshot.canRedo) return;
    session.redo();
    return name;
  }, [session, snapshot.canRedo]);
  const islandUndo = () => {
    const name = undo();
    showStatus(name ? `Undid ${name.toLowerCase()}` : "Undone");
  };
  const islandRedo = () => {
    const name = redo();
    showStatus(name ? `Redid ${name.toLowerCase()}` : "Redone");
  };

  const openSwitcher = useCallback((visible, fromKeyboard = false) => {
    setMenu(null);
    gestures.settle();
    setSwitcher(visible ? { fromKeyboard } : null);
  }, [gestures]);

  // Menu picks (InkGestureSession+Actions.performMenuAction).
  // A PDF's pages added to this notebook go through its session, so they show at once; another notebook's through the
  // library, and then it opens.
  const appendPDF = useCallback(async (spec) => {
    if (spec.notebookID.toUpperCase() === notebookID.toUpperCase()) {
      const pages = await session.appendPDF(spec.bytes, { sizes: spec.sizes });
      showStatus(pages.length === 1 ? "Added 1 page" : `Added ${pages.length} pages`);
      return;
    }
    if (!onAppendPDF) throw new Error("Adding pages isn't available here");
    await onAppendPDF(spec);
  }, [notebookID, session, showStatus, onAppendPDF]);

  // The open notebook as a PDF, to the share sheet or a download (the index's "send a pdf copy").
  const exportPDF = useCallback(async () => {
    const blob = await notebookPDF(session, shownPages, {
      name: title, canvasMode, onProgress: (done, total) => total > 2 && showStatus(`Preparing page ${done} of ${total}`),
    });
    const how = await deliverFile(blob, fileName(title, "pdf"));
    console.info("PDF export finished", { notebookID, pages: shownPages.length, bytes: blob.size, how });
    if (how === "downloaded") showStatus("PDF downloaded");
  }, [session, shownPages, title, canvasMode, showStatus, notebookID]);

  // The typed words written in pencil on the page in view, over the part of it on screen.
  const writeTyped = useCallback(() => {
    const v = viewRef.current;
    const frame = frames.find((f) => f.id === currentPage?.id);
    if (!v || !frame) {
      showStatus("Open a page to write on first");
      return;
    }
    const toPage = (sx, sy) => ({ x: (sx - v.tx) / v.zoom - frame.x, y: (sy - v.ty) / v.zoom - frame.y });
    const a = toPage(0, 0), b = toPage(size.width, size.height);
    const area = canvasMode
      ? { minX: a.x, minY: a.y, maxX: b.x, maxY: b.y }
      : { minX: Math.max(0, a.x), minY: Math.max(0, a.y), maxX: Math.min(frame.width, b.x), maxY: Math.min(frame.height, b.y) };
    if (area.maxX - area.minX < 60 || area.maxY - area.minY < 40) {
      showStatus("Scroll a page into view to write on it");
      return;
    }
    const style = strokeStyle({ ...tools, tool: "pen" });
    const written = gestures.writeTyped(currentPage.id, phoneText, { area, zoom: v.zoom, style });
    if (!written) return;
    setPhoneText("");
    setTyping(false);
    const term = questionIn(phoneText);
    if (!term) return;
    // A question is answered under itself, running on down the page past the part on screen.
    const pageID = currentPage.id;
    showStatus(`Looking up ${term} on Wikipedia`);
    lookUp(term)
      .then(({ title, answer }) => {
        if (!mounted.current) return;
        const below = { ...area, minY: written.bounds.maxY, maxY: canvasMode ? written.bounds.maxY + 4000 : frame.height };
        if (gestures.writeTyped(pageID, `${answer} (Wikipedia)`, { area: below, zoom: v.zoom, style, fromTop: true })) {
          showStatus(`From Wikipedia: ${title}`);
        }
      })
      .catch((err) => {
        console.error("the typed question went unanswered", { term, err });
        if (mounted.current) showStatus(err.message);
      });
  }, [frames, currentPage, size.width, size.height, canvasMode, gestures, phoneText, tools, showStatus]);

  const menuAction = useCallback(async (action) => {
    console.info("ink menu pick", { action: action.kind });
    switch (action.kind) {
      case "tool":
        setTools((t) => withTool(t, action.tool));
        showStatus(toolTitles[action.tool]);
        break;
      case "color":
        setTools((t) => withTool(withInk(t, action.ink), t.tool === "eraser" ? "pen" : t.tool));
        showStatus(action.ink.title);
        break;
      case "width":
        setTools((t) => withWidth(t, action.width));
        showStatus(`${widthLabel(action.width)} point`);
        break;
      case "paper": {
        if (!currentPage) break;
        setMenu(null);
        const ok = await session.updatePage(currentPage.id, { paper: action.paper });
        if (ok) showStatus(action.paper[0].toUpperCase() + action.paper.slice(1));
        break;
      }
      case "newPage": {
        setMenu(null);
        if (canvasMode) {
          showStatus("A canvas has no pages to add");
          break;
        }
        const page = await session.addPage();
        if (page) showStatus("New page");
        break;
      }
      case "pages":
        setMenu(null);
        showStatus(canvasMode ? "A canvas is one endless page" : "The page editor is on the iPad for now");
        break;
      case "paste": {
        setMenu(null);
        const v = viewRef.current;
        const frame = frames.find((f) => f.id === currentPage?.id);
        const center = v && frame ? { x: (size.width / 2 - v.tx) / v.zoom - frame.x, y: (size.height / 2 - v.ty) / v.zoom - frame.y } : null;
        gestures.paste(currentPage?.id, center);
        break;
      }
      default:
        break;
    }
  }, [session, currentPage, canvasMode, showStatus, gestures, frames, size.width, size.height]);

  const toggleToolMenu = () => {
    if (menu?.beside) {
      setMenu(null);
      return;
    }
    const rect = toolButtonRef.current?.getBoundingClientRect();
    const root = rootRef.current?.getBoundingClientRect();
    if (!rect || !root) return;
    gestures.settle();
    setMenu({ beside: true, anchor: { x: rect.left - root.left, y: rect.top - root.top, width: rect.width, height: rect.height } });
  };

  // Press on the tool button and slide: the ink fan.
  const chromeArea = { x: 12, y: 12, width: size.width - 24, height: size.height - 24 };
  const toolSlide = useMemo(() => ({
    began: () => {
      const rect = toolButtonRef.current?.getBoundingClientRect();
      const root = rootRef.current?.getBoundingClientRect();
      if (!rect || !root) return;
      const center = { x: rect.left - root.left + rect.width / 2 - 12, y: rect.top - root.top + rect.height / 2 - 12 };
      setMenu(null);
      setFan(makeFan(center, { x: 0, y: 0, width: size.width - 24, height: size.height - 24 }, tools.tool));
    },
    moved: (p) => {
      const root = rootRef.current?.getBoundingClientRect();
      if (!root) return;
      setFan((f) => (f ? { ...f, highlighted: fanIndexAt(f, { x: p.x - root.left - 12, y: p.y - root.top - 12 }) } : f));
    },
    ended: (p) => {
      setFan((f) => {
        if (f && p) {
          const root = rootRef.current?.getBoundingClientRect();
          const index = root ? fanIndexAt(f, { x: p.x - root.left - 12, y: p.y - root.top - 12 }) : null;
          const slot = index === null ? null : f.slots[index];
          if (slot?.kind === "ink") queueMicrotask(() => menuAction({ kind: "color", ink: slot.ink }));
          if (slot?.kind === "tool") queueMicrotask(() => menuAction({ kind: "tool", tool: slot.tool }));
        }
        return null;
      });
    },
  }), [size.width, size.height, tools.tool, menuAction, rootRef]);

  // Live writing: points in page coordinates, drawn on a screen-space canvas until the stroke lands.
  const liveRef = useRef(null);
  const live = useRef(null);
  const pointers = useRef(new Map());
  const nav = useRef(null);

  // Ink from the others waits while a stroke is being written here, and goes on the page when it lifts.
  useEffect(() => {
    if (!liveWriting) return undefined;
    liveWriting.setBusy(() => live.current !== null);
    return () => liveWriting.setBusy(null);
  }, [liveWriting]);

  const clearLive = () => {
    const c = liveRef.current;
    const ctx = c?.getContext?.("2d");
    if (ctx) {
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, c.width, c.height);
    }
  };

  const drawLive = () => {
    const s = live.current;
    const c = liveRef.current;
    const ctx = c?.getContext?.("2d");
    if (!s || !ctx || s.points.length === 0) return;
    const scale = devicePixelRatio();
    if (c.width !== Math.round(size.width * scale)) c.width = Math.round(size.width * scale);
    if (c.height !== Math.round(size.height * scale)) c.height = Math.round(size.height * scale);
    const v = viewRef.current;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    // Only the last frame's ink is wiped; the rest of this canvas is already clear.
    if (s.drawnBox) ctx.clearRect(s.drawnBox.x, s.drawnBox.y, s.drawnBox.width, s.drawnBox.height);
    s.drawnBox = null;
    ctx.setTransform(v.zoom * scale, 0, 0, v.zoom * scale, (v.tx + s.frame.x * v.zoom) * scale, (v.ty + s.frame.y * v.zoom) * scale);
    try {
      const stroke = makeStroke({ ink: s.style.ink, color: s.style.color, points: s.points, id: "live" });
      const m = ctx.getTransform();
      s.drawnBox = pixelBox(m, strokeBox(stroke), Math.hypot(m.a, m.b) * 3 + 2, c.width, c.height);
      drawStroke(ctx, stroke, { scratch: s.scratch });
    } catch (err) {
      console.error("couldn't draw the live stroke", { err });
    }
  };

  const pagePointFromEvent = (event, frame, root = rootRef.current.getBoundingClientRect()) => {
    const v = viewRef.current;
    const p = toContent(v, event.clientX - root.left, event.clientY - root.top);
    return { x: p.x - frame.x, y: p.y - frame.y };
  };

  const eraseAlong = (s, to) => {
    const strokes = pageOf(s.pageID).strokes;
    const radius = eraserRadius / viewRef.current.zoom;
    const from = s.last ?? to;
    const steps = Math.max(1, Math.ceil(Math.hypot(to.x - from.x, to.y - from.y) / radius));
    const hit = new Set();
    for (const stroke of strokes) {
      for (let i = 0; i <= steps; i++) {
        const k = i / steps;
        if (hitsStroke(stroke, from.x + (to.x - from.x) * k, from.y + (to.y - from.y) * k, radius)) {
          hit.add(stroke.id);
          break;
        }
      }
    }
    s.last = to;
    if (hit.size) session.erase(s.pageID, hit);
  };

  const beginWrite = (event) => {
    const root = rootRef.current.getBoundingClientRect();
    const v = viewRef.current;
    const p = toContent(v, event.clientX - root.left, event.clientY - root.top);
    const hit = canvasMode ? { frame: frames[0] } : pageAt(frames, p.x, p.y);
    if (!hit) return false;
    const pageID = hit.frame.id;
    if (!session.editable(pageID)) {
      if (pageOf(pageID).status !== "ready" && !readOnly) showStatus("This page is still opening");
      return false;
    }
    const erasing = tools.tool === "eraser" || (event.buttons & 32) === 32;
    const s = {
      id: event.pointerId, pageID, frame: hit.frame, start: event.timeStamp, pen: event.pointerType === "pen", type: event.pointerType,
      erasing, style: strokeStyle(tools), points: [], startX: event.clientX, startY: event.clientY, travel: 0, scratch: liveRef.current ? scratchFor(liveRef.current) : null,
      // What the others see while it's drawn: the ink's color and the tool's width, as the iPad sends them.
      liveStyle: { color: hexOf([tools.ink.red, tools.ink.green, tools.ink.blue]), width: tools.tool === "highlighter" ? tools.penWidth * highlighterScale : tools.penWidth },
      holdArmed: holdArms(event.pointerType, { fingerWrites: phone }),
    };
    live.current = s;
    // Whatever waits for a tap (an offer, the menu, a selection) waits until this is clearly a stroke, not a tap.
    if (erasing) beginStroke(s);
    if (erasing) {
      session.beginErase(pageID);
      eraseAlong(s, pagePointFromEvent(event, hit.frame, root));
    } else {
      addPoint(event, root);
    }
    return true;
  };

  const addPoint = (event, root) => {
    const s = live.current;
    const p = pagePointFromEvent(event, s.frame, root);
    s.travel = Math.max(s.travel, Math.hypot(event.clientX - s.startX, event.clientY - s.startY));
    if (s.travel >= tapTravel) beginStroke(s);
    if (s.erasing) {
      eraseAlong(s, p);
      return;
    }
    const last = s.points[s.points.length - 1];
    if (last && Math.hypot(p.x - last.x, p.y - last.y) < 0.4) return;
    watchHold(s, event);
    liveWriting?.points(s.pageID, [p], s.liveStyle);
    const pressured = s.pen && event.pressure > 0;
    const point = {
      x: p.x,
      y: p.y,
      t: Math.max(0, (event.timeStamp - s.start) / 1000),
      // A pen's pressure 0.5 is force 1, what a finger gives on the iPad; harder presses widen the point a little.
      force: pressured ? Math.max(0.05, event.pressure * 2) : 1,
      width: pressedSize(s.style.width, pressured ? event.pressure * 2 : 1, s.style.ink),
      azimuth: typeof event.azimuthAngle === "number" ? event.azimuthAngle : 0,
      altitude: typeof event.altitudeAngle === "number" ? event.altitudeAngle : Math.PI / 2,
    };
    if (s.pen && !pressured) point.unpressed = true;
    else if (pressured) carryPressure(s.points, point);
    s.points.push(point);
  };

  // Hold to snap: the Pencil (or a phone's finger) resting within 4 points for 0.25 s after 20 points of travel cleans
  // the stroke into the shape it was going for (InkShapeRecognizer), with the accent ring; the shape then follows the
  // tip until it lifts, and lifting writes it. Never a scribble, and never a stroke the size of the writing beside it.
  const [holdRing, setHoldRing] = useState(null);
  const shapePoints = (s, shape) =>
    shape.points.map((q, i) => ({ ...s.snapBase, x: q.x, y: q.y, t: (s.snapT * i) / Math.max(1, shape.points.length - 1) }));
  const watchHold = (s, event) => {
    if (s.snapped || s.erasing || !s.holdArmed) return;
    const here = { x: event.clientX, y: event.clientY };
    if (s.rest && Math.hypot(here.x - s.rest.x, here.y - s.rest.y) < 4) return;
    s.rest = here;
    clearTimeout(s.holdTimer);
    s.holdTimer = setTimeout(() => {
      if (live.current !== s || s.travel < 20 || s.points.length === 0) return;
      const rough = s.points.map((q) => ({ x: q.x, y: q.y }));
      const root = rootRef.current?.getBoundingClientRect();
      if (root) setHoldRing({ id: Date.now(), x: here.x - root.left, y: here.y - root.top });
      const scale = gestureScale(viewRef.current?.zoom ?? 0.5);
      if (isScribble(rough.map((q) => ({ x: q.x * scale, y: q.y * scale })))) {
        console.info("held stroke is a scribble; no shape", { pageID: s.pageID, points: rough.length });
        return;
      }
      const held = boundsOf(rough);
      if (isWritingSized(held, pageOf(s.pageID).strokes.map((x) => placed(x).bounds))) {
        console.info("held stroke is the size of the writing beside it; keeping it as a letter", { pageID: s.pageID, width: held.width, height: held.height });
        return;
      }
      const shape = snapShape(rough);
      if (!shape) return;
      s.snapped = true;
      s.snapBase = { ...s.points[0] };
      delete s.snapBase.unpressed;
      s.snapT = s.points[s.points.length - 1].t;
      s.snapShape = shape;
      s.shapeKind = shape.kind;
      s.anchor = rough[rough.length - 1];
      s.points = shapePoints(s, shape);
      console.info("held stroke snapped to a shape", { kind: shape.kind, pageID: s.pageID });
      drawLive();
    }, 250);
  };

  // After a snap the shape's end (or a closed shape's size and turn) follows the tip, as the iPad's moveLiveShape.
  const followTip = (event) => {
    const s = live.current;
    const tip = pagePointFromEvent(event, s.frame);
    const shape = followShape(s.snapShape, s.anchor, tip);
    s.points = shapePoints(s, shape);
    cancelAnimationFrame(s.raf);
    s.raf = requestAnimationFrame(drawLive);
  };

  // The stroke is real ink from here: offers and the menu step aside, as a new stroke dismisses them on the iPad.
  const lastHandledTap = useRef(-Infinity);
  const beginStroke = (s) => {
    if (s.begun) return;
    s.begun = true;
    setMenu(null);
    gestures.strokeBegan(s.pageID);
  };

  // `cancelled`: the browser took the pointer (pointercancel, a lost capture, a lift never heard). A pen or mouse
  // stroke that clearly was one is kept as ink, without reading it as a gesture; a finger's goes.
  const finishWrite = (event, cancelled) => {
    const s = live.current;
    live.current = null;
    if (!s) return;
    if (!s.erasing) liveWriting?.endStroke();
    liveWriting?.applyQueued();
    clearTimeout(s.holdTimer);
    cancelAnimationFrame(s.raf);
    if (s.erasing) {
      const before = session.undoName === "Erase" ? session.undoStack.length : -1;
      session.endErase();
      // Two quick eraser taps go back to the tool before, and bring back what they erased. A mouse double-click isn't.
      if (!cancelled && s.type !== "mouse" && s.travel < 12 && event.timeStamp - s.start < 300) {
        gestures.eraserTap({ at: event.timeStamp / 1000, point: s.last ?? { x: 0, y: 0 }, pageID: s.pageID, erasedStep: session.undoStack.length > before && session.undoName === "Erase" });
      }
      return;
    }
    clearLive();
    if (s.points.length === 0) return;
    if (cancelled) {
      if (s.type === "touch" || s.travel < tapTravel) {
        console.info("a cancelled stroke was dropped", { pageID: s.pageID, type: s.type, travel: s.travel });
        return;
      }
      beginStroke(s);
      const kept = makeStroke({ ink: s.style.ink, color: s.style.color, points: s.points, seed: Math.floor(Math.random() * 2 ** 32) });
      session.addStroke(s.pageID, kept);
      console.info("kept a cancelled stroke as ink", { pageID: s.pageID, type: s.type, points: s.points.length });
      return;
    }
    // A tap of the mouse or Pencil while something waits for a tap answers it, as a finger would, and leaves no dot.
    const waiting = !!menu || gestures.tapAnswers(s.pageID, s.points[0]);
    if (markIsTap({ travel: s.travel, duration: event.timeStamp - s.start, waiting, sinceHandledTap: event.timeStamp - lastHandledTap.current })) {
      lastHandledTap.current = event.timeStamp;
      if (menu) setMenu(null);
      else gestures.fingerTap(s.pageID, s.points[0]);
      return;
    }
    beginStroke(s);
    const stroke = makeStroke({ ink: s.style.ink, color: s.style.color, points: s.points, seed: Math.floor(Math.random() * 2 ** 32) });
    session.addStroke(s.pageID, stroke);
    gestures.setZoom(viewRef.current.zoom);
    gestures.strokeCommitted({
      pageID: s.pageID, stroke, tool: tools.tool, zoom: viewRef.current.zoom, duration: (event.timeStamp - s.start) / 1000,
      shape: s.snapped ? s.shapeKind : null, pointerType: s.type,
    });
  };

  // Inertia after a finger lets go, at UIScrollView's normal deceleration.
  const coast = useRef(null);
  const startCoast = (vx, vy) => {
    cancelAnimationFrame(coast.current);
    let last = performance.now();
    const step = (now) => {
      const dt = Math.min(32, now - last);
      last = now;
      const decay = 0.998 ** dt;
      vx *= decay;
      vy *= decay;
      if (Math.hypot(vx, vy) < 0.02) return;
      const v = viewRef.current;
      setView({ ...v, tx: v.tx + vx * dt, ty: v.ty + vy * dt });
      coast.current = requestAnimationFrame(step);
    };
    coast.current = requestAnimationFrame(step);
  };

  // The pen's last lift, for palm rejection a moment after it.
  const penUpAt = useRef(-Infinity);

  // Escape, a lost lift or a pen landing on a finger's stroke: the stroke in progress goes without becoming ink.
  const dropStroke = (reason) => {
    const s = live.current;
    if (!s) return false;
    live.current = null;
    pointers.current.delete(s.id);
    clearTimeout(s.holdTimer);
    cancelAnimationFrame(s.raf);
    if (s.erasing) session.endErase();
    else liveWriting?.endStroke();
    clearLive();
    liveWriting?.applyQueued();
    console.info("dropped the stroke in progress", { reason, pageID: s.pageID, type: s.type, points: s.points.length });
    return true;
  };

  // Whether a press at (x, y) on screen lands on the selection's own ink.
  const onSelectedInk = (sel, frame, x, y) => {
    const v = viewRef.current;
    const p = toContent(v, x, y);
    const at = { x: p.x - frame.x, y: p.y - frame.y };
    const radius = 8 / v.zoom;
    return pageOf(sel.pageID).strokes.some((stroke) => sel.ids.has(stroke.id) && hitsStroke(stroke, at.x, at.y, radius));
  };

  const onPointerDown = (event) => {
    if (!viewRef.current) return;
    // The label scrap and the selection bar take their own taps; they never start ink under them.
    if (event.target.closest?.(".proposal-place, .selection-bar-place, button")) return;
    const penDown = [...pointers.current.values()].some((p) => p.type === "pen");
    if (isPalm(event.pointerType, { penDown, penUpAt: penUpAt.current, now: event.timeStamp })) {
      console.info("a touch while the pen writes is the palm; ignored", { pointerId: event.pointerId });
      return;
    }
    // A stroke whose lift was never heard (a lost pointerup) is finished before anything new starts.
    const stale = live.current;
    if (stale && (!pointers.current.has(stale.id) || (event.pointerType === stale.type && stale.type !== "touch" && event.pointerId !== stale.id))) {
      console.error("a stroke never heard its lift; finishing it", { pageID: stale.pageID, type: stale.type, pointerId: stale.id, next: event.pointerId });
      pointers.current.delete(stale.id);
      finishWrite(event, true);
    }
    if (event.pointerType === "pen") {
      inkblot?.cancel();
      // The pen lands: fingers resting or scrolling are the hand, and a finger's stroke under way was the palm.
      if (live.current?.type === "touch") dropStroke("the pen landed");
      for (const [id, p] of pointers.current) if (p.type === "touch") pointers.current.delete(id);
      nav.current = null;
    }
    cancelAnimationFrame(coast.current);
    if (event.pointerType === "pen" && !pens.seen) {
      pens.seen = true;
      console.info("a pen is in use; fingers navigate now");
    }
    // A finger on the selection grabs it, and the mouse when it presses the selected ink itself; the Pencil writes
    // past it. Only the primary button drags.
    const sel = gestures.getSnapshot().selection;
    if (sel && event.pointerType !== "pen" && pointers.current.size === 0 && (event.button ?? 0) === 0) {
      const frame = frames.find((f) => f.id === sel.pageID);
      const root = rootRef.current.getBoundingClientRect();
      const box = frame && selectionFrame(viewRef.current, frame, sel.bounds);
      const x = event.clientX - root.left, y = event.clientY - root.top;
      const inside = box && x >= box.left && x <= box.right && y >= box.top && y <= box.bottom;
      const grabs = inside && (event.pointerType !== "mouse" || (!sel.pending && onSelectedInk(sel, frame, x, y)));
      if (grabs) {
        event.currentTarget.setPointerCapture?.(event.pointerId);
        event.preventDefault();
        pointers.current.set(event.pointerId, { type: event.pointerType, role: "drag", button: event.button ?? 0, x: event.clientX, y: event.clientY, x0: event.clientX, y0: event.clientY, moved: false });
        return;
      }
    }
    const touchesDown = [...pointers.current.values()].filter((p) => p.type === "touch").length;
    const role = live.current ? "navigate" : pointerRole(event, { penSeen: pens.seen, fingerWrites: phone, readOnly, touchesDown });
    if (role === "ignore") return;
    event.currentTarget.setPointerCapture?.(event.pointerId);
    event.preventDefault();
    const at = { x: event.clientX, y: event.clientY, x0: event.clientX, y0: event.clientY };
    if (role === "write" && beginWrite(event)) {
      pointers.current.set(event.pointerId, { type: event.pointerType, role: "write", button: event.button ?? 0, ...at });
      return;
    }
    // A second finger while a finger was writing: that stroke goes, the fingers navigate from where they are.
    if (live.current && live.current.type === "touch" && event.pointerType === "touch") {
      const writerID = live.current.id;
      const writer = pointers.current.get(writerID);
      dropStroke("a second finger landed");
      if (writer) {
        // Its travel counts from here, so the pinch starts from where both fingers are now.
        pointers.current.set(writerID, { ...writer, role: "navigate", x0: writer.x, y0: writer.y });
      }
    }
    pointers.current.set(event.pointerId, { type: event.pointerType, role: "navigate", button: event.button ?? 0, ...at });
    const touching = [...pointers.current.values()].filter((p) => p.role === "navigate");
    if (!nav.current) nav.current = { t0: event.timeStamp, fingers: 0, travel: 0, samples: [], edge: event.clientX - (rootRef.current?.getBoundingClientRect().left ?? 0) < 20 };
    nav.current.fingers = Math.max(nav.current.fingers, touching.length);
    nav.current.pinch = null;
  };

  const onPointerMove = (event) => {
    const p = pointers.current.get(event.pointerId);
    if (!p) return;
    if (p.role === "drag") {
      const travel = Math.hypot(event.clientX - p.x0, event.clientY - p.y0);
      // A waiting loop needs 10 points before a drag adopts it; a selection moves after 3.
      const needs = gestures.getSnapshot().selection?.pending ? 10 : 3;
      if (!p.moved && travel < needs) return;
      const z = viewRef.current.zoom;
      gestures.dragBy((event.clientX - p.x) / z, (event.clientY - p.y) / z);
      p.moved = true;
      p.x = event.clientX;
      p.y = event.clientY;
      return;
    }
    if (p.role === "write") {
      p.x = event.clientX;
      p.y = event.clientY;
      if (!live.current || live.current.id !== event.pointerId) return;
      if (live.current.snapped) {
        followTip(event);
        return;
      }
      const events = event.nativeEvent?.getCoalescedEvents?.() ?? [];
      // One layout read per move, not one per coalesced sample.
      const root = rootRef.current.getBoundingClientRect();
      for (const e of events.length ? events : [event]) addPoint(e, root);
      cancelAnimationFrame(live.current.raf);
      live.current.raf = requestAnimationFrame(drawLive);
      return;
    }
    const prev = { x: p.x, y: p.y };
    p.x = event.clientX;
    p.y = event.clientY;
    const n = nav.current;
    if (!n) return;
    n.travel = Math.max(n.travel, Math.hypot(p.x - p.x0, p.y - p.y0));
    const touching = [...pointers.current.values()].filter((q) => q.role === "navigate");
    const v = viewRef.current;
    const root = rootRef.current.getBoundingClientRect();
    if (n.edge && touching.length === 1 && p.x - p.x0 > 40 && Math.abs(p.y - p.y0) < 60 && (canvasMode || v.tx >= 0)) {
      n.edge = false;
      n.used = true;
      openSwitcher(true);
      return;
    }
    if (touching.length >= 2) {
      const [a, b] = touching;
      const mid = { x: (a.x + b.x) / 2 - root.left, y: (a.y + b.y) / 2 - root.top };
      const dist = Math.max(12, Math.hypot(a.x - b.x, a.y - b.y));
      if (!n.pinch) {
        n.pinch = { dist, mid, zoom: v.zoom };
        return;
      }
      const zoom = Math.min(limits.max, Math.max(limits.min, (n.pinch.zoom * dist) / n.pinch.dist));
      const zoomed = zoomAbout(v, zoom, n.pinch.mid.x, n.pinch.mid.y);
      setView({ ...zoomed, tx: zoomed.tx + (mid.x - n.pinch.mid.x), ty: zoomed.ty + (mid.y - n.pinch.mid.y) });
      n.pinch = { ...n.pinch, mid, zoom, dist };
      return;
    }
    if (n.travel < 3 && touching.length === 1) return;
    setView({ ...v, tx: v.tx + (p.x - prev.x), ty: v.ty + (p.y - prev.y) });
    n.samples.push({ x: p.x, y: p.y, t: event.timeStamp });
    n.samples = n.samples.filter((s) => event.timeStamp - s.t < 80);
  };

  const onPointerUp = (event, cancelled = false) => {
    if (event.pointerType === "pen") penUpAt.current = event.timeStamp;
    const p = pointers.current.get(event.pointerId);
    if (!p) return;
    pointers.current.delete(event.pointerId);
    if (p.role === "write") {
      finishWrite(event, cancelled);
      return;
    }
    if (p.role === "drag") {
      if (p.moved) gestures.dragEnd();
      else if (gestures.getSnapshot().selection?.pending) gestures.confirm();
      // A still click on the selection (not a drag) is done with it, as a click beside it is.
      else if (p.type === "mouse" && !cancelled) gestures.endSelection();
      return;
    }
    const n = nav.current;
    if (!n) return;
    if ([...pointers.current.values()].some((q) => q.role === "navigate")) {
      n.pinch = null;
      return;
    }
    nav.current = null;
    if (cancelled || n.used) return;
    // A right or middle drag scrolls; its click is no tap.
    if (p.type === "mouse" && p.button !== 0) return;
    const v = viewRef.current;
    if (n.fingers >= 2 && !canvasMode) {
      const settled = settleZoom(v.zoom, fit);
      if (settled !== v.zoom) setView(zoomAbout(v, settled, size.width / 2, size.height / 2));
    }
    const kind = touchTap({ fingers: n.fingers, duration: event.timeStamp - n.t0, travel: n.travel });
    if (kind === "undo") {
      console.info("two-finger tap: undo");
      undo();
      return;
    }
    if (kind === "redo") {
      console.info("three-finger tap: redo");
      redo();
      return;
    }
    if (kind === "tap") {
      fingerTap(event);
      return;
    }
    if (n.fingers === 1 && n.samples.length >= 2) {
      const a = n.samples[0], b = n.samples[n.samples.length - 1];
      const dt = Math.max(1, b.t - a.t);
      if (event.timeStamp - b.t < 60) startCoast((b.x - a.x) / dt, (b.y - a.y) / dt);
    }
  };

  const fingerTap = (event) => {
    lastHandledTap.current = event.timeStamp;
    if (menu) {
      setMenu(null);
      return;
    }
    const root = rootRef.current.getBoundingClientRect();
    const p = toContent(viewRef.current, event.clientX - root.left, event.clientY - root.top);
    const hit = canvasMode ? { frame: frames[0], point: { x: p.x - frames[0].x, y: p.y - frames[0].y } } : pageAt(frames, p.x, p.y);
    if (hit) gestures.fingerTap(hit.frame.id, hit.point);
    else gestures.settle();
  };

  // Zoom to `zoom` (within the layout's limits) about a point on screen.
  const zoomTo = (zoom, x, y) => {
    const v = viewRef.current;
    if (!v || !Number.isFinite(zoom)) return;
    setView(zoomAbout(v, Math.min(limits.max, Math.max(limits.min, zoom)), x, y));
  };

  const onWheel = (event) => {
    if (!viewRef.current) return;
    cancelAnimationFrame(coast.current);
    const v = viewRef.current;
    const root = rootRef.current.getBoundingClientRect();
    if (event.ctrlKey || event.metaKey) {
      zoomTo(v.zoom * wheelZoom(event, size.height), event.clientX - root.left, event.clientY - root.top);
      return;
    }
    const scale = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? size.height : 1;
    setView({ ...v, tx: v.tx - event.deltaX * scale, ty: v.ty - event.deltaY * scale });
  };

  // The latest handlers, for listeners attached once.
  const onWheelRef = useRef(null);
  const zoomRef = useRef(null);
  const undoRef = useRef(null);
  const redoRef = useRef(null);
  const keyActions = useRef({});
  useLayoutEffect(() => {
    onWheelRef.current = onWheel;
    zoomRef.current = zoomTo;
    undoRef.current = undo;
    redoRef.current = redo;
    keyActions.current = { paste: () => menuAction({ kind: "paste" }), dropStroke };
  });

  // Wheel events must not be passive so a pinch on a trackpad doesn't zoom the browser, over the chrome too.
  // Safari's trackpad pinch comes as gesture events instead; on a touch screen the pointers already pinch.
  useEffect(() => {
    const node = rootRef.current;
    if (!node) return undefined;
    const handler = (e) => {
      if (e.target.closest?.(".chrome-layer, .switcher, .sheet-scrim")) {
        if (e.ctrlKey || e.metaKey) e.preventDefault();
        return;
      }
      e.preventDefault();
      onWheelRef.current(e);
    };
    let pinch = null;
    const touching = () => [...pointers.current.values()].some((p) => p.type === "touch");
    const onGestureStart = (e) => {
      e.preventDefault();
      pinch = touching() || !viewRef.current ? null : { zoom: viewRef.current.zoom };
    };
    const onGestureChange = (e) => {
      e.preventDefault();
      if (!pinch || touching() || !(e.scale > 0)) return;
      const root = node.getBoundingClientRect();
      const x = Number.isFinite(e.clientX) ? e.clientX - root.left : root.width / 2;
      const y = Number.isFinite(e.clientY) ? e.clientY - root.top : root.height / 2;
      zoomRef.current(pinch.zoom * e.scale, x, y);
    };
    const onGestureEnd = (e) => {
      e.preventDefault();
      pinch = null;
    };
    node.addEventListener("wheel", handler, { passive: false });
    node.addEventListener("gesturestart", onGestureStart, { passive: false });
    node.addEventListener("gesturechange", onGestureChange, { passive: false });
    node.addEventListener("gestureend", onGestureEnd, { passive: false });
    return () => {
      node.removeEventListener("wheel", handler);
      node.removeEventListener("gesturestart", onGestureStart);
      node.removeEventListener("gesturechange", onGestureChange);
      node.removeEventListener("gestureend", onGestureEnd);
    };
  }, [rootRef]);

  // Cmd/Ctrl-Z, Shift-Cmd/Ctrl-Z, Cmd-K, Shift-Cmd-0, Cmd-C/V/D, Delete, Escape.
  useEffect(() => {
    const onKey = (event) => {
      const action = shortcut(event);
      if (!action) return;
      const typing = event.target?.closest?.("input, textarea, select, [contenteditable]");
      if (typing && action !== "escape" && action !== "index" && action !== "quickNotes") return;
      if (action === "escape") {
        // A stroke or a drag in progress is called off first.
        if (keyActions.current.dropStroke?.("Escape")) return;
        const dragging = [...pointers.current].find(([, p]) => p.role === "drag");
        if (dragging) {
          pointers.current.delete(dragging[0]);
          gestures.cancelDrag();
          return;
        }
        if (menu) setMenu(null);
        else if (switcher && !typing) openSwitcher(false);
        else gestures.settle();
        return;
      }
      const selected = !!gestures.getSnapshot().selection;
      if ((action === "delete" || action === "copy") && !selected) return;
      event.preventDefault();
      console.info("keyboard shortcut", { action, selected });
      if (action === "undo") undoRef.current();
      else if (action === "redo") redoRef.current();
      else if (action === "index") openSwitcher(!switcher, true);
      else if (action === "quickNotes") onQuickNotes?.();
      else if (action === "delete") gestures.deleteSelection();
      else if (action === "copy") gestures.copySelection();
      else if (action === "paste") keyActions.current.paste?.();
      else if (action === "duplicate" && selected) gestures.duplicateSelection();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [menu, switcher, openSwitcher, onQuickNotes, gestures]);

  const recenter = () => {
    const page = frames[0];
    if (!page) return;
    const strokes = pageOf(page.id).strokes;
    let bounds = null;
    for (const s of strokes) {
      const b = placed(s).bounds;
      bounds = bounds ? {
        x: Math.min(bounds.x, b.x), y: Math.min(bounds.y, b.y),
        width: Math.max(bounds.x + bounds.width, b.x + b.width) - Math.min(bounds.x, b.x),
        height: Math.max(bounds.y + bounds.height, b.y + b.height) - Math.min(bounds.y, b.y),
      } : b;
    }
    const target = recenterView(bounds && { ...bounds, x: bounds.x + page.x, y: bounds.y + page.y }, size.width, size.height);
    const from = viewRef.current;
    // Log-space zoom, so the flight doesn't rush the far end.
    animate(450, easings.settle, (t) => {
      const zoom = Math.exp(Math.log(from.zoom) + (Math.log(target.zoom) - Math.log(from.zoom)) * t);
      setView({ zoom, tx: from.tx + (target.tx - from.tx) * t, ty: from.ty + (target.ty - from.ty) * t }, { clamp: false });
    });
  };

  const pickHand = (picked) => {
    setting.write("writingHand", picked);
    setHand(picked);
    setDock(null);
    setting.write("islandEdge", "");
    console.info("writing hand chosen", { hand: picked });
  };

  // The inkblot's canvas sits between the pages and the chrome; this editor lets it go once its page has drawn.
  const inkblotHost = useRef(null);
  useLayoutEffect(() => {
    if (inkblot?.canvas && inkblotHost.current) inkblotHost.current.appendChild(inkblot.canvas);
  }, [inkblot]);
  const firstStatus = (snapshot.ink[current?.id ?? ""] ?? emptyPage).status;
  useEffect(() => {
    if (!inkblot?.active || !view) return undefined;
    if (firstStatus === "ready" || firstStatus === "awaiting" || firstStatus === "error") {
      const raf = requestAnimationFrame(() => inkblot.swapDone());
      return () => cancelAnimationFrame(raf);
    }
    return undefined;
  }, [inkblot, view, firstStatus]);

  const dpr = devicePixelRatio();
  const visible = view ? new Set(visibleFrames(frames, view, size.width, size.height).map((f) => f.id)) : new Set();
  const hiddenByPage = gestureState.hidden;
  const hooks = {
    showStatus,
    // A drawn line or circled "menu": the menu stands at the line, above it if there's room.
    openMenu: ({ pageID, bounds }) => {
      const frame = frames.find((f) => f.id === pageID);
      const v = viewRef.current;
      if (!frame || !v) return;
      setMenu({ beside: false, pageID, anchor: { x: (frame.x + bounds.minX) * v.zoom + v.tx, y: (frame.y + bounds.minY) * v.zoom + v.ty, width: bounds.width * v.zoom, height: Math.max(1, bounds.height * v.zoom) } });
    },
  };
  useLayoutEffect(() => {
    gestureHooks.current = hooks;
  });
  const statusBottom = phone && typing ? 150 : 24;
  const canWrite = !readOnly;

  return (
    <div
      ref={rootRef}
      className={`editor ${phone ? "is-phone" : ""} ${switcher ? "has-index" : ""}`}
      style={{ background: toothedBackground(graphite.shell) }}
      data-testid={canvasMode ? "notebook-canvas-workspace" : "notebook-pages-workspace"}
    >
      <div
        className="workspace"
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={(e) => onPointerUp(e)}
        onPointerCancel={(e) => onPointerUp(e, true)}
        onLostPointerCapture={(e) => {
          if (!pointers.current.has(e.pointerId)) return;
          console.error("a pointer lost its capture before it lifted; finishing it", { pointerId: e.pointerId, type: e.pointerType });
          onPointerUp(e, true);
        }}
        onContextMenu={(e) => e.preventDefault()}
        role="application"
        aria-roledescription="notebook"
        aria-label={`${title}, page ${Math.max(1, frames.findIndex((f) => f.id === current?.id) + 1)} of ${frames.length}`}
      >
        {view && canvasMode && frames[0] && (
          <CanvasSurface view={view} size={size} page={shownPages[0]} state={pageOf(frames[0].id)} session={session} hidden={hiddenByPage?.get(frames[0].id)} density={density} />
        )}
        {view && !canvasMode && (
          <div className="desk" style={{ transform: `translate(${view.tx}px, ${view.ty}px) scale(${view.zoom})`, width: layout.width, height: layout.height }}>
            {shownPages.map((page) => {
              const frame = frameOf(page.id);
              return (
                <PageView
                  key={page.id}
                  session={session}
                  page={page}
                  frame={frame}
                  state={snapshot.ink[page.id] ?? emptyPage}
                  renderZoom={renderZoom ?? view.zoom}
                  dpr={dpr}
                  visible={visible.has(page.id)}
                  hidden={hiddenByPage?.get(page.id)}
                />
              );
            })}
          </div>
        )}
        <GestureLayer
          state={gestureState}
          gestures={gestures}
          view={view}
          frames={frames}
          size={size}
          phone={phone}
          lefty={hand === "left"}
          strokesOf={(pageID) => pageOf(pageID).strokes}
        />
        <canvas ref={liveRef} className="live-ink" aria-hidden="true" />
        {liveWriting && view && <LiveInk room={liveWriting.room} view={view} frames={frames} size={size} canvasMode={canvasMode} />}
        {holdRing && <span key={holdRing.id} className="hold-ring" style={{ left: holdRing.x, top: holdRing.y }} onAnimationEnd={() => setHoldRing(null)} />}
      </div>

      <div className="inkblot-host" ref={inkblotHost} />
      <div className="chrome-layer">
        {view && !(phone && switcher) && (
          <div className="island-area">
            <Island
              area={{ width: chromeArea.width, height: chromeArea.height }}
              edge={islandEdge}
              along={islandAlong}
              onDock={(d) => {
                setDock(d);
                setting.write("islandEdge", d.edge);
                setting.write("islandPosition", String(d.along));
                if (menu?.beside) setMenu(null);
              }}
              tools={tools}
              canUndo={snapshot.canUndo || gestures.pending}
              canRedo={snapshot.canRedo}
              onUndo={islandUndo}
              onRedo={islandRedo}
              menuOpen={!!menu?.beside}
              onToolTap={toggleToolMenu}
              toolSlide={canWrite ? toolSlide : null}
              canvasMode={canvasMode}
              onRecenter={recenter}
              toolButtonRef={toolButtonRef}
              onType={canWrite ? () => { gestures.settle(); setTyping(true); } : null}
            />
            {fan && <InkFan fan={fan} current={tools.ink} />}
          </div>
        )}
        {menu && (
          <InkMenu
            menu={menu}
            tools={tools}
            paper={currentPage?.paper}
            showsPages={!canvasMode}
            canPaste={gestureState.canPaste}
            viewport={size}
            islandVertical={islandVertical}
            lefty={hand === "left"}
            onAction={menuAction}
          />
        )}
        <StatusPill status={status ?? (snapshot.saveProblem ? { id: "not-saved", message: `Not saved: ${snapshot.saveProblem}` } : null)} bottom={statusBottom} />
        <BinderTitle section={section} title={title} indexOpen={!!switcher} onOpen={() => openSwitcher(true)} />
        {typing && canWrite && (
          <div className="phone-bottom">
            <PhoneComposer
              text={phoneText}
              onChange={setPhoneText}
              onCancel={() => { setPhoneText(""); setTyping(false); }}
              onWrite={writeTyped}
            />
          </div>
        )}
        <Presence show={!!switcher}>
          {(leaving) => (
            <>
              <div className={`wash ${leaving ? "is-leaving" : ""}`} onPointerDown={() => openSwitcher(false)} />
              <div className={`switcher-place ${leaving ? "is-leaving" : ""}`}>
                <SketchIn edge="top" seed="switcher">
                  <Switcher
                    library={library}
                    currentID={notebookID}
                    phone={phone}
                    maxListHeight={Math.max(200, size.height - 260)}
                    account={account}
                    focusSearch={!!switcher?.fromKeyboard}
                    onOpen={(n) => { openSwitcher(false); onOpenNotebook(n); }}
                    onClose={() => openSwitcher(false)}
                    onCreateNotebook={async (spec) => { openSwitcher(false); await onCreateNotebook(spec); }}
                    onCreateFolder={onCreateFolder}
                    onUpdateNotebook={onUpdateNotebook}
                    onUpdateFolder={onUpdateFolder}
                    onImportPDF={onImportPDF}
                    onAppendPDF={appendPDF}
                    onExportPDF={exportPDF}
                    sharing={sharing}
                    showStatus={showStatus}
                    onSignOut={onSignOut}
                  />
                </SketchIn>
              </div>
            </>
          )}
        </Presence>
        {liveWriting && <LivePresence room={liveWriting.room} hidden={!!switcher} />}
        <DogEar indexOpen={!!switcher} onToggle={() => openSwitcher(!switcher)} />
        {!phone && !hand && <HandQuestion onPick={pickHand} />}
      </div>
    </div>
  );
}


