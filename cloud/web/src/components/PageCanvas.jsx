import { memo, useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { makeStroke } from "../ink.js";
import { inks } from "../tools.js";
import { drawBackground, drawPaperPattern, drawStroke, frameRect, hitsStroke, thickness } from "../render.js";

// Mobile Safari refuses canvases past about 16.7 million pixels; zoomed pages render a little softer instead.
const maxCanvasPixels = 16_000_000;
const eraserRadiusCSS = 9;

function useVisible(ref) {
  const [visible, setVisible] = useState(typeof IntersectionObserver === "undefined");
  useEffect(() => {
    const node = ref.current;
    if (!node || typeof IntersectionObserver === "undefined") return undefined;
    const observer = new IntersectionObserver(([entry]) => setVisible(entry.isIntersecting), { rootMargin: "600px 0px" });
    observer.observe(node);
    return () => observer.disconnect();
  }, [ref]);
  return visible;
}

// A picture from the notebook's assets, decoded once it's wanted.
function useAssetImage(session, filename, wanted) {
  const [image, setImage] = useState(null);
  useEffect(() => {
    if (!filename || !wanted) return undefined;
    let cancelled = false;
    let url = null;
    session.asset(filename).then((blob) => {
      if (cancelled || !blob || typeof Image === "undefined" || typeof URL.createObjectURL !== "function") return;
      url = URL.createObjectURL(blob);
      const img = new Image();
      img.onload = () => !cancelled && setImage(img);
      img.onerror = (err) => console.error("couldn't decode an asset", { filename, err });
      img.src = url;
    });
    return () => {
      cancelled = true;
      if (url) URL.revokeObjectURL(url);
    };
  }, [session, filename, wanted]);
  return image;
}

function PlacedImages({ session, page, visible, onReady }) {
  const images = page.images ?? [];
  return images.map((img) => <PlacedImage key={img.id} session={session} image={img} visible={visible} onReady={onReady} />);
}

function PlacedImage({ session, image, visible, onReady }) {
  const loaded = useAssetImage(session, image.filename, visible);
  useEffect(() => {
    if (loaded) onReady(image.id, loaded);
  }, [loaded, image.id, onReady]);
  return null;
}

function PageCanvas({ session, page, state, cssWidth, tool, color, readOnly, input, penMode, onPenSeen }) {
  const wrapRef = useRef(null);
  const baseRef = useRef(null);
  const liveRef = useRef(null);
  const scratchRef = useRef(null);
  const liveStroke = useRef(null);
  const placed = useRef(new Map());
  const [placedVersion, setPlacedVersion] = useState(0);
  const visible = useVisible(wrapRef);
  const size = page.size ?? { width: 1536, height: 2048 };
  const cssHeight = (cssWidth * size.height) / size.width;
  const background = page.backgroundAsset;
  const bgImage = useAssetImage(session, background?.kind === "image" ? background.filename : null, visible);
  const status = state.status;
  const strokes = state.strokes;

  useEffect(() => {
    if (visible && status === "idle") session.loadPage(page.id);
  }, [visible, status, session, page.id]);

  const onPlacedReady = useCallback((id, img) => {
    placed.current.set(id, img);
    setPlacedVersion((v) => v + 1);
  }, []);

  const dpr = typeof window === "undefined" ? 1 : window.devicePixelRatio || 1;
  const pixelScale = Math.min(dpr, Math.sqrt(maxCanvasPixels / Math.max(1, cssWidth * cssHeight)));
  const pixelWidth = Math.max(1, Math.round(cssWidth * pixelScale));
  const pixelHeight = Math.max(1, Math.round(cssHeight * pixelScale));
  const toPixels = pixelWidth / size.width;

  const scratch = useCallback(() => {
    if (typeof document === "undefined") return null;
    if (!scratchRef.current) scratchRef.current = document.createElement("canvas");
    const c = scratchRef.current;
    if (c.width !== pixelWidth || c.height !== pixelHeight) {
      c.width = pixelWidth;
      c.height = pixelHeight;
    }
    return c.getContext("2d");
  }, [pixelWidth, pixelHeight]);

  // The whole page, repainted when its ink, size or pictures change; only while on screen.
  useLayoutEffect(() => {
    const canvas = baseRef.current;
    if (!canvas || !visible) return;
    const ctx = canvas.getContext?.("2d");
    if (!ctx) return;
    if (canvas.width !== pixelWidth) canvas.width = pixelWidth;
    if (canvas.height !== pixelHeight) canvas.height = pixelHeight;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, pixelWidth, pixelHeight);
    ctx.setTransform(toPixels, 0, 0, toPixels, 0, 0);
    if (background) drawBackground(ctx, bgImage, background.kind, size.width, size.height);
    else drawPaperPattern(ctx, page.paper, size.width, size.height);
    for (const img of page.images ?? []) {
      const loaded = placed.current.get(img.id);
      if (!loaded) continue;
      const r = frameRect(img.frame);
      ctx.drawImage(loaded, r.x, r.y, r.width, r.height);
    }
    for (const stroke of strokes) {
      try {
        drawStroke(ctx, stroke, { scratch });
      } catch (err) {
        console.error("couldn't draw a stroke", { pageID: page.id, strokeID: stroke.id, err });
      }
    }
  }, [visible, strokes, pixelWidth, pixelHeight, toPixels, page.paper, page.images, page.id, background, bgImage, size.width, size.height, scratch, placedVersion]);

  const editable = !readOnly && status === "ready";

  const pagePoint = (event, rect) => ({
    x: ((event.clientX - rect.left) / rect.width) * size.width,
    y: ((event.clientY - rect.top) / rect.height) * size.height,
  });

  const clearLive = () => {
    const live = liveRef.current;
    const ctx = live?.getContext?.("2d");
    if (ctx) {
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      ctx.clearRect(0, 0, live.width, live.height);
    }
  };

  // Set by a second finger: the half-drawn stroke goes, and the fingers pan and pinch instead.
  useEffect(() => {
    if (!input) return undefined;
    const cancel = () => {
      if (liveStroke.current?.mode === "draw") {
        liveStroke.current = null;
        clearLive();
      }
    };
    input.cancels.add(cancel);
    return () => input.cancels.delete(cancel);
  }, [input]);

  const onPointerDown = (event) => {
    if (event.pointerType === "pen") onPenSeen?.();
    if (!editable || liveStroke.current) return;
    if (event.pointerType === "touch" && (input?.penSeen || input?.gesture)) return;
    if (event.pointerType === "mouse" && event.button !== 0) return;
    const live = liveRef.current;
    const rect = live.getBoundingClientRect();
    if (!rect.width) return;
    // A pen's eraser end (buttons bit 32) erases whatever tool is chosen.
    const erasing = tool === "eraser" || (event.buttons & 32) === 32;
    event.preventDefault();
    live.setPointerCapture?.(event.pointerId);
    const p = pagePoint(event, rect);
    if (erasing) {
      liveStroke.current = { mode: "erase", id: event.pointerId, last: p, rect };
      session.beginErase(page.id);
      eraseAt(p, p, rect);
      return;
    }
    const style = inks[tool] ?? inks.pen;
    if (live.width !== pixelWidth) live.width = pixelWidth;
    if (live.height !== pixelHeight) live.height = pixelHeight;
    live.style.opacity = String(style.alpha);
    liveStroke.current = { mode: "draw", id: event.pointerId, start: event.timeStamp, rect, style, points: [], pen: event.pointerType === "pen" };
    addPoint(event);
  };

  const addPoint = (event) => {
    const s = liveStroke.current;
    const p = pagePoint(event, s.rect);
    const last = s.points[s.points.length - 1];
    if (last && Math.hypot(p.x - last.x, p.y - last.y) < 0.8) return;
    const point = {
      x: p.x,
      y: p.y,
      t: Math.max(0, (event.timeStamp - s.start) / 1000),
      width: s.style.width,
      // Pressure 0.5 (a mouse, or a pen's default) is force 1, what a finger gives on the iPad.
      force: s.pen && event.pressure > 0 ? Math.max(0.05, event.pressure * 2) : 1,
      azimuth: typeof event.azimuthAngle === "number" ? event.azimuthAngle : 0,
      altitude: typeof event.altitudeAngle === "number" ? event.altitudeAngle : Math.PI / 2,
    };
    s.points.push(point);
    const ctx = liveRef.current.getContext?.("2d");
    if (!ctx) return;
    ctx.setTransform(toPixels, 0, 0, toPixels, 0, 0);
    ctx.strokeStyle = ctx.fillStyle = `rgb(${color.map((c) => Math.round(c * 255)).join(",")})`;
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    const from = last ?? point;
    ctx.lineWidth = thickness(s.style.ink, point);
    ctx.beginPath();
    ctx.moveTo(from.x, from.y);
    ctx.lineTo(point.x, point.y);
    ctx.stroke();
  };

  const eraseAt = (from, to, rect) => {
    const radius = (eraserRadiusCSS / rect.width) * size.width;
    const steps = Math.max(1, Math.ceil(Math.hypot(to.x - from.x, to.y - from.y) / radius));
    const hit = new Set();
    for (const stroke of session.pageState(page.id).strokes) {
      for (let i = 0; i <= steps; i++) {
        const k = i / steps;
        if (hitsStroke(stroke, from.x + (to.x - from.x) * k, from.y + (to.y - from.y) * k, radius)) {
          hit.add(stroke.id);
          break;
        }
      }
    }
    if (hit.size) session.erase(page.id, hit);
  };

  const onPointerMove = (event) => {
    const s = liveStroke.current;
    if (!s || s.id !== event.pointerId) return;
    event.preventDefault();
    const events = event.nativeEvent?.getCoalescedEvents?.() ?? [];
    if (s.mode === "erase") {
      const p = pagePoint(event, s.rect);
      eraseAt(s.last, p, s.rect);
      s.last = p;
      return;
    }
    for (const e of events.length ? events : [event]) addPoint(e);
  };

  const finish = (event) => {
    const s = liveStroke.current;
    if (!s || s.id !== event.pointerId) return;
    liveStroke.current = null;
    if (s.mode === "erase") {
      session.endErase();
      return;
    }
    if (event.type === "pointercancel" || s.points.length === 0) {
      clearLive();
      return;
    }
    const stroke = makeStroke({ ink: s.style.ink, color: [...color, s.style.alpha], points: s.points, seed: Math.floor(Math.random() * 2 ** 32) });
    // Drawn onto the page right away, so lifting the pen never flickers.
    const ctx = baseRef.current?.getContext?.("2d");
    if (ctx) {
      ctx.setTransform(toPixels, 0, 0, toPixels, 0, 0);
      drawStroke(ctx, stroke, { scratch });
    }
    clearLive();
    session.addStroke(page.id, stroke);
  };

  const touchAction = penMode || readOnly || !editable ? "pan-x pan-y" : "none";

  return (
    <div className="page" ref={wrapRef} style={{ width: cssWidth, height: cssHeight }} data-page-id={page.id} data-status={status}>
      <canvas ref={baseRef} className="page-ink" aria-hidden="true" />
      <canvas
        ref={liveRef}
        className={`page-live tool-${tool}`}
        style={{ touchAction }}
        role="img"
        aria-label={`${page.title || "Page"}${status === "awaiting" ? ", ink still on its way from the iPad" : `, ${strokes.length} strokes`}`}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={finish}
        onPointerCancel={finish}
      />
      <PlacedImages session={session} page={page} visible={visible} onReady={onPlacedReady} />
      {background?.kind === "pdf" && (
        <div className="page-note pdf-note">
          <p>PDF page {(background.pageIndex ?? 0) + 1} of <em>{background.filename}</em></p>
          <p className="quiet">The printed page shows on the iPad; your writing on it is here.</p>
        </div>
      )}
      {status === "awaiting" && (
        <div className="page-note awaiting">
          <p>This page&rsquo;s ink is still on its way from the iPad.</p>
          <p className="quiet">Open the notebook on the iPad once and it will follow.</p>
        </div>
      )}
      {status === "loading" && <div className="page-note loading">reading the ink&hellip;</div>}
      {status === "error" && (
        <div className="page-note error">
          <p>{state.error}</p>
        </div>
      )}
    </div>
  );
}

export default memo(PageCanvas);
