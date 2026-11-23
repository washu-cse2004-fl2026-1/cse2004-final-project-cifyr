// One page on the desk: paper (color, grain, pattern, PDF or picture, placed images) and its ink, each a canvas at
// a resolution matched to the zoom (redrawn once a zoom settles, like the iPad's redraw cover), page points inside.

import { memo, useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { boxesMeet, drawStroke, pixelBox, repaintPlan, scratchFor, strokeBox } from "../editor/inkRender.js";
import { drawBackground, drawPaper, drawPattern, frameRect, patternOpacity, pixelScale, renderPDFPage } from "../editor/paper.js";


function sizeCanvas(canvas, width, height, scale) {
  const pw = Math.max(1, Math.round(width * scale)), ph = Math.max(1, Math.round(height * scale));
  if (canvas.width !== pw) canvas.width = pw;
  if (canvas.height !== ph) canvas.height = ph;
  return [pw, ph];
}

// A notebook asset decoded as an image once it's wanted.
function useAssetImage(session, filename, wanted) {
  const [image, setImage] = useState(null);
  useEffect(() => {
    if (!filename || !wanted || typeof Image === "undefined") return undefined;
    let cancelled = false;
    let url = null;
    session.asset(filename).then((blob) => {
      if (cancelled || !blob || typeof URL.createObjectURL !== "function") return;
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

function PlacedImage({ session, image, wanted, onReady }) {
  const loaded = useAssetImage(session, image.filename, wanted);
  useEffect(() => {
    if (loaded) onReady(image.id, loaded);
  }, [loaded, image.id, onReady]);
  return null;
}

function PageView({ session, page, frame, state, renderZoom, dpr, visible, hidden, chrome = true }) {
  const paperRef = useRef(null);
  const inkRef = useRef(null);
  const drawn = useRef({ shown: null, scale: 0 });
  const [images, setImages] = useState(() => new Map());
  const [pdfCanvas, setPDFCanvas] = useState(null);
  const background = page.backgroundAsset;
  const bgImage = useAssetImage(session, background?.kind === "image" ? background.filename : null, visible);
  const scale = pixelScale(frame.width, frame.height, renderZoom, dpr);
  const status = state.status;
  const strokes = state.strokes;

  useEffect(() => {
    if (visible && status === "idle") session.loadPage(page.id);
  }, [visible, status, session, page.id]);

  // PDF pages render through pdf.js at the zoom's resolution, a size step at a time.
  useEffect(() => {
    if (!visible || background?.kind !== "pdf") return undefined;
    let cancelled = false;
    renderPDFPage(`${session.notebookID}/${background.filename}`, () => session.asset(background.filename), background.pageIndex ?? 0, scale)
      .then((canvas) => !cancelled && canvas && setPDFCanvas(canvas));
    return () => {
      cancelled = true;
    };
  }, [visible, background?.kind, background?.filename, background?.pageIndex, scale, session]);

  const onImage = useCallback((id, img) => setImages((old) => new Map(old).set(id, img)), []);

  useLayoutEffect(() => {
    const canvas = paperRef.current;
    if (!canvas || !visible) return;
    const ctx = canvas.getContext?.("2d");
    if (!ctx) return;
    sizeCanvas(canvas, frame.width, frame.height, scale);
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    drawPaper(ctx, 0, 0, frame.width, frame.height);
    if (background) {
      drawBackground(ctx, background.kind === "pdf" ? pdfCanvas : bgImage, background.kind, frame.width, frame.height);
    } else {
      const opacity = patternOpacity(renderZoom);
      if (opacity > 0) {
        ctx.globalAlpha = opacity;
        drawPattern(ctx, page.paper, frame.width, frame.height);
        ctx.globalAlpha = 1;
      }
    }
    for (const img of page.images ?? []) {
      const loaded = images.get(img.id);
      if (!loaded) continue;
      const r = frameRect(img.frame);
      ctx.drawImage(loaded, r.x, r.y, r.width, r.height);
    }
  }, [visible, scale, frame.width, frame.height, page.paper, page.images, background, bgImage, pdfCanvas, images, renderZoom]);

  useLayoutEffect(() => {
    const canvas = inkRef.current;
    if (!canvas || !visible) return;
    const ctx = canvas.getContext?.("2d");
    if (!ctx) return;
    const before = drawn.current;
    const [pw, ph] = sizeCanvas(canvas, frame.width, frame.height, scale);
    const scratch = scratchFor(canvas);
    const shown = hidden?.size ? strokes.filter((s) => !hidden.has(s.id)) : strokes;
    // New strokes go on top; an erase, undo or move repaints only the box around what changed.
    // A canvas that was remounted (the page scrolled back into view) or resized starts blank: it's painted whole.
    const same = before.canvas === canvas && before.scale === scale && before.pw === pw && before.ph === ph && before.shown;
    const plan = same ? repaintPlan(before.shown, shown, frame.width * frame.height) : { kind: "full" };
    const draw = (stroke) => {
      try {
        drawStroke(ctx, stroke, { scratch });
      } catch (err) {
        console.error("couldn't draw a stroke", { pageID: page.id, strokeID: stroke.id, err });
      }
    };
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    if (plan.kind === "full") {
      ctx.clearRect(0, 0, pw, ph);
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
      shown.forEach(draw);
    } else if (plan.kind === "append") {
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
      for (let i = plan.from; i < shown.length; i++) draw(shown[i]);
    } else if (plan.rect) {
      const box = pixelBox(new DOMMatrix([scale, 0, 0, scale, 0, 0]), plan.rect, 1, pw, ph);
      if (box) {
        ctx.save();
        ctx.clearRect(box.x, box.y, box.width, box.height);
        ctx.beginPath();
        ctx.rect(box.x, box.y, box.width, box.height);
        ctx.clip();
        ctx.setTransform(scale, 0, 0, scale, 0, 0);
        const area = { x: box.x / scale, y: box.y / scale, width: box.width / scale, height: box.height / scale };
        for (const stroke of shown) if (boxesMeet(strokeBox(stroke), area)) draw(stroke);
        ctx.restore();
      }
    }
    drawn.current = { shown, scale, canvas, pw, ph };
  }, [visible, strokes, scale, hidden, frame.width, frame.height, page.id]);

  return (
    <div
      className={`page ${chrome ? "has-chrome" : ""}`}
      style={{ left: frame.x, top: frame.y, width: frame.width, height: frame.height }}
      data-page-id={page.id}
      data-status={status}
      role="img"
      aria-label={`${page.title || "Page"}${status === "awaiting" ? ", ink still on its way from the iPad" : `, ${strokes.length} strokes`}`}
    >
      {visible && <canvas ref={paperRef} className="page-paper" aria-hidden="true" />}
      {visible && <canvas ref={inkRef} className="page-ink" aria-hidden="true" />}
      {(page.images ?? []).map((img) => <PlacedImage key={img.id} session={session} image={img} wanted={visible} onReady={onImage} />)}
      {status === "awaiting" && <p className="page-note">This page&rsquo;s ink is still on its way from the iPad.</p>}
      {status === "error" && <p className="page-note is-error" role="alert">{state.error}</p>}
    </div>
  );
}

export default memo(PageView);
