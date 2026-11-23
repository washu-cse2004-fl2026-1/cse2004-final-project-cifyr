import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import { PointerInput, useSize } from "../hooks.js";
import { loopD, rng } from "../sketch.js";
import { palette, tools } from "../tools.js";
import PageCanvas from "./PageCanvas.jsx";
import { Icon, Loop, PillArt, SheetArt, Underline } from "./Sketch.jsx";

const minZoom = 0.5;
const maxZoom = 3;
const clampZoom = (z) => Math.min(maxZoom, Math.max(minZoom, z));

function Swatch({ rgb, seed, size = 22 }) {
  const d = useMemo(() => loopD(12, 12, 5, 4.6, rng(`dot:${seed}`), { turns: 2.7 }), [seed]);
  const css = `rgb(${rgb.map((c) => Math.round(c * 255)).join(",")})`;
  return (
    <svg viewBox="0 0 24 24" width={size} height={size} aria-hidden="true" className="swatch">
      <path d={d} fill="none" stroke={css} strokeWidth="5.2" strokeLinecap="round" />
    </svg>
  );
}

function SaveStatus({ snapshot, readOnly, sharedBy }) {
  if (readOnly) {
    return (
      <span className="save-status view-only">
        <Icon name="lock" size={18} /> view only{sharedBy ? ` · shared by ${sharedBy}` : ""}
      </span>
    );
  }
  if (snapshot.error) return <span className="save-status failed" role="alert">{snapshot.error}</span>;
  return (
    <span className="save-status" aria-live="polite">
      {snapshot.saving ? "saving…" : "saved"}
      {sharedBy ? ` · shared by ${sharedBy}` : ""}
    </span>
  );
}

export default function NotebookView({ session, folderName, readOnly = false, sharedBy = null, onBack }) {
  const snapshot = useSyncExternalStore(session.subscribe, session.getSnapshot);
  const { pages, doc } = snapshot;
  const [tool, setTool] = useState("pen");
  const [colorIndex, setColorIndex] = useState(0);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [zoom, setZoom] = useState(1);
  const [penMode, setPenMode] = useState(false);
  const [current, setCurrent] = useState(0);
  const [scrollerRef, scrollerSize] = useSize();
  const zoomRef = useRef(zoom);
  // Shared with every page: whether a pen has been seen, and the two-finger gesture in progress.
  const [input] = useState(() => new PointerInput());
  useLayoutEffect(() => {
    zoomRef.current = zoom;
  }, [zoom]);

  const narrow = scrollerSize.width > 0 && scrollerSize.width < 600;
  const gutter = narrow ? 12 : 40;
  const fitWidth = Math.max(240, Math.min((scrollerSize.width || 900) - gutter * 2, 900));
  const cssWidth = Math.round(fitWidth * zoom);
  const color = palette[colorIndex].rgb;

  const onPenSeen = useCallback(() => {
    if (!input.markPen()) return;
    setPenMode(true);
    console.info("a pen is in use; fingers scroll now");
  }, [input]);

  // Zooms keeping the point under (clientX, clientY) where it is.
  const zoomTo = useCallback((next, clientX, clientY) => {
    const scroller = scrollerRef.current;
    const old = zoomRef.current;
    const target = clampZoom(next);
    if (!scroller || Math.abs(target - old) < 0.001) return;
    const rect = scroller.getBoundingClientRect();
    const ax = (clientX ?? rect.left + rect.width / 2) - rect.left;
    const ay = (clientY ?? rect.top + rect.height / 2) - rect.top;
    const ratio = target / old;
    const left = (scroller.scrollLeft + ax) * ratio - ax;
    const top = (scroller.scrollTop + ay) * ratio - ay;
    zoomRef.current = target;
    setZoom(target);
    requestAnimationFrame(() => {
      scroller.scrollLeft = left;
      scroller.scrollTop = top;
    });
  }, [scrollerRef]);

  // Ctrl-wheel (and a trackpad pinch, which browsers send as one), Safari's gesture events, two-finger touch.
  useEffect(() => {
    const scroller = scrollerRef.current;
    if (!scroller) return undefined;
    const onWheel = (e) => {
      if (!e.ctrlKey && !e.metaKey) return;
      e.preventDefault();
      zoomTo(zoomRef.current * Math.exp(-e.deltaY * 0.01), e.clientX, e.clientY);
    };
    let gestureStart = 1;
    const onGestureStart = (e) => {
      e.preventDefault();
      gestureStart = zoomRef.current;
    };
    const onGestureChange = (e) => {
      e.preventDefault();
      zoomTo(gestureStart * e.scale, e.clientX, e.clientY);
    };
    const touchMid = () => {
      const [a, b] = [...input.touches.values()];
      return { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, d: Math.hypot(a.x - b.x, a.y - b.y) };
    };
    const onDown = (e) => {
      if (e.pointerType !== "touch") return;
      input.touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
      if (input.touches.size === 2) {
        for (const cancel of input.cancels) cancel();
        const mid = touchMid();
        input.gesture = { mid, zoom: zoomRef.current };
      }
    };
    const onMove = (e) => {
      if (e.pointerType !== "touch" || !input.touches.has(e.pointerId)) return;
      input.touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
      const g = input.gesture;
      if (!g || input.touches.size < 2) return;
      const mid = touchMid();
      scroller.scrollLeft -= mid.x - g.mid.x;
      scroller.scrollTop -= mid.y - g.mid.y;
      if (g.mid.d > 20) zoomTo(g.zoom * (mid.d / g.mid.d), mid.x, mid.y);
      g.mid = { ...mid, d: g.mid.d };
    };
    const onUp = (e) => {
      if (e.pointerType !== "touch") return;
      input.touches.delete(e.pointerId);
      if (input.touches.size < 2) input.gesture = null;
    };
    scroller.addEventListener("wheel", onWheel, { passive: false });
    scroller.addEventListener("gesturestart", onGestureStart);
    scroller.addEventListener("gesturechange", onGestureChange);
    scroller.addEventListener("pointerdown", onDown, true);
    scroller.addEventListener("pointermove", onMove, true);
    scroller.addEventListener("pointerup", onUp, true);
    scroller.addEventListener("pointercancel", onUp, true);
    // iPad Safari: the Pencil never scrolls, while fingers still do.
    const stylusGuard = (e) => {
      for (const t of e.touches) if (t.touchType === "stylus") return e.preventDefault();
    };
    scroller.addEventListener("touchstart", stylusGuard, { passive: false });
    scroller.addEventListener("touchmove", stylusGuard, { passive: false });
    return () => {
      scroller.removeEventListener("wheel", onWheel);
      scroller.removeEventListener("gesturestart", onGestureStart);
      scroller.removeEventListener("gesturechange", onGestureChange);
      scroller.removeEventListener("pointerdown", onDown, true);
      scroller.removeEventListener("pointermove", onMove, true);
      scroller.removeEventListener("pointerup", onUp, true);
      scroller.removeEventListener("pointercancel", onUp, true);
      scroller.removeEventListener("touchstart", stylusGuard);
      scroller.removeEventListener("touchmove", stylusGuard);
    };
  }, [scrollerRef, zoomTo, input]);

  // Which page is in the middle of the screen, for the page number.
  useEffect(() => {
    const scroller = scrollerRef.current;
    if (!scroller) return undefined;
    let frame = 0;
    const onScroll = () => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        const middle = scroller.scrollTop + scroller.clientHeight / 2;
        const nodes = scroller.querySelectorAll(".page");
        let index = 0;
        nodes.forEach((node, i) => {
          if (node.offsetTop <= middle) index = i;
        });
        setCurrent(index);
      });
    };
    scroller.addEventListener("scroll", onScroll, { passive: true });
    return () => {
      scroller.removeEventListener("scroll", onScroll);
      cancelAnimationFrame(frame);
    };
  }, [scrollerRef]);

  useEffect(() => {
    const onKey = (e) => {
      if (e.target instanceof HTMLInputElement || e.target instanceof HTMLTextAreaElement) return;
      const mod = e.metaKey || e.ctrlKey;
      if (mod && e.key.toLowerCase() === "z") {
        e.preventDefault();
        if (e.shiftKey) session.redo();
        else session.undo();
      } else if (mod && e.key.toLowerCase() === "y") {
        e.preventDefault();
        session.redo();
      } else if (mod && (e.key === "=" || e.key === "+")) {
        e.preventDefault();
        zoomTo(zoomRef.current * 1.2);
      } else if (mod && e.key === "-") {
        e.preventDefault();
        zoomTo(zoomRef.current / 1.2);
      } else if (mod && e.key === "0") {
        e.preventDefault();
        zoomTo(1);
      } else if (!mod && !e.altKey) {
        const picked = tools.find((t) => t.key === e.key.toLowerCase());
        if (picked && !readOnly) setTool(picked.id);
        if (e.key === "Escape") setPaletteOpen(false);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [session, zoomTo, readOnly]);

  const addPage = async () => {
    const page = await session.addPage();
    if (!page) return;
    requestAnimationFrame(() => {
      const node = scrollerRef.current?.querySelector(`[data-page-id="${page.id}"]`);
      node?.scrollIntoView?.({ behavior: "smooth", block: "start" });
    });
  };

  const name = doc.notebook.isQuickNote ? "Quick Notes" : doc.notebook.name;

  return (
    <div className={`notebook ${penMode ? "pen-mode" : ""}`}>
      <header className="nb-title">
        <button type="button" className="title-button" onClick={onBack} aria-label={`Back to the library from ${name}`}>
          {folderName && <span className="crumb">{folderName}</span>}
          <span className="nb-name">
            {name}
            <Underline seed={`title:${doc.notebook.id}`} />
          </span>
        </button>
        <SaveStatus snapshot={snapshot} readOnly={readOnly} sharedBy={sharedBy} />
      </header>

      <button type="button" className="dogear" onClick={onBack} aria-label="Library">
        <svg viewBox="0 0 96 96" aria-hidden="true">
          <path d="M40 0L96 0L96 56Z" className="dogear-under" />
          <path d="M40 0L96 56L50 48Z" className="dogear-face" />
          <path d="M40.5 0.4L50.2 47.6L95.6 56" className="dogear-line" />
        </svg>
        <span className="dogear-label">library</span>
      </button>

      <div className="scroller" ref={scrollerRef}>
        <div className={`pages ${doc.notebook.layoutMode === "canvas" ? "canvas-layout" : ""}`} style={{ "--gutter": `${gutter}px` }}>
          {pages.map((page) => (
            <PageCanvas
              key={page.id}
              session={session}
              page={page}
              state={snapshot.ink[page.id] ?? session.pageState(page.id)}
              cssWidth={cssWidth}
              tool={tool}
              color={color}
              readOnly={readOnly}
              input={input}
              penMode={penMode}
              onPenSeen={onPenSeen}
            />
          ))}
          {!readOnly && (
            <button type="button" className="add-page-tail" onClick={addPage} style={{ width: cssWidth }}>
              <Icon name="addPage" size={26} /> add a page
            </button>
          )}
        </div>
      </div>

      <nav className="island" aria-label="Tools">
        <PillArt seed={readOnly ? "island-ro" : "island"} />
        <button type="button" className="island-button wide-only" onClick={onBack} aria-label="Library" title="Library">
          <Icon name="stack" />
        </button>
        {!readOnly && (
          <>
            <span className="island-sep wide-only" aria-hidden="true" />
            {tools.map((t) => (
              <button key={t.id} type="button" className={`island-button ${tool === t.id ? "active" : ""}`} aria-pressed={tool === t.id}
                aria-label={t.label} title={`${t.label} (${t.key.toUpperCase()})`} onClick={() => setTool(t.id)}>
                <Icon name={t.icon} />
                {tool === t.id && <Loop seed={`tool:${t.id}`} />}
              </button>
            ))}
            <button type="button" className="island-button" aria-label={`Ink color: ${palette[colorIndex].name}`} aria-expanded={paletteOpen}
              title="Ink color" onClick={() => setPaletteOpen((o) => !o)}>
              <Swatch rgb={color} seed={palette[colorIndex].name} size={26} />
            </button>
            <span className="island-sep" aria-hidden="true" />
            <button type="button" className="island-button" aria-label="Undo" title="Undo (Cmd+Z)" disabled={!snapshot.canUndo} onClick={() => session.undo()}>
              <Icon name="undo" />
            </button>
            <button type="button" className="island-button" aria-label="Redo" title="Redo (Shift+Cmd+Z)" disabled={!snapshot.canRedo} onClick={() => session.redo()}>
              <Icon name="redo" />
            </button>
            <button type="button" className="island-button wide-only" aria-label="Add a page" title="Add a page at the end" onClick={addPage}>
              <Icon name="addPage" />
            </button>
          </>
        )}
        {readOnly && <span className="island-note"><Icon name="lock" size={22} /> view only</span>}
      </nav>

      {paletteOpen && !readOnly && (
        <div className="palette sheet" role="dialog" aria-label="Ink colors">
          <SheetArt seed="palette" fold={false} tape={false} />
          <div className="sheet-in palette-in">
            {palette.map((p, i) => (
              <button key={p.name} type="button" className={`palette-swatch ${i === colorIndex ? "active" : ""}`} aria-label={p.name} aria-pressed={i === colorIndex}
                onClick={() => { setColorIndex(i); setPaletteOpen(false); }}>
                <Swatch rgb={p.rgb} seed={p.name} size={30} />
                {i === colorIndex && <Loop seed={`swatch:${p.name}`} />}
              </button>
            ))}
          </div>
        </div>
      )}

      <div className="pageno" aria-live="polite">
        <span>{pages.length ? `${Math.min(current + 1, pages.length)} / ${pages.length}` : "no pages"}</span>
        <svg viewBox="0 0 84 12" aria-hidden="true">
          <path d="M2 8C30 7.4 56 7.6 82 7" className="ruler" />
          {pages.length > 1 && <path d={`M${4 + (current / (pages.length - 1)) * 76} 1L${4 + (current / (pages.length - 1)) * 76} 12`} className="tick" />}
        </svg>
      </div>

      <div className="zoom" role="group" aria-label="Zoom">
        <button type="button" className="island-button small" aria-label="Zoom out" onClick={() => zoomTo(zoom / 1.2)} disabled={zoom <= minZoom}>
          <Icon name="zoomOut" size={22} />
        </button>
        <button type="button" className="zoom-level" onClick={() => zoomTo(1)} title="Fit the page to the window">
          {Math.round(zoom * 100)}%
        </button>
        <button type="button" className="island-button small" aria-label="Zoom in" onClick={() => zoomTo(zoom * 1.2)} disabled={zoom >= maxZoom}>
          <Icon name="zoomIn" size={22} />
        </button>
      </div>
    </div>
  );
}
