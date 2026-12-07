// A canvas notebook: one endless page, its paper and ink drawn for the part on screen whenever the view moves
// (the iPad regenerates the pattern around the visible area too). No edge, no shadow.

import { useEffect, useRef } from "react";
import { drawStroke, placed, scratchFor } from "../editor/inkRender.js";
import { drawPaper, drawPattern, patternOpacity } from "../editor/paper.js";
import { dpr } from "../graphite/texture.js";

export default function CanvasSurface({ view, size, page, state, session, hidden, density = 1 }) {
  const ref = useRef(null);
  useEffect(() => {
    if (state.status === "idle") session.loadPage(page.id);
  }, [state.status, session, page.id]);

  useEffect(() => {
    const canvas = ref.current;
    const ctx = canvas?.getContext?.("2d");
    if (!ctx) return;
    const scale = dpr();
    const pw = Math.round(size.width * scale), ph = Math.round(size.height * scale);
    if (canvas.width !== pw) canvas.width = pw;
    if (canvas.height !== ph) canvas.height = ph;
    const left = -view.tx / view.zoom, top = -view.ty / view.zoom;
    const width = size.width / view.zoom, height = size.height / view.zoom;
    ctx.setTransform(view.zoom * scale, 0, 0, view.zoom * scale, view.tx * scale, view.ty * scale);
    drawPaper(ctx, left, top, width, height);
    const opacity = patternOpacity(view.zoom);
    if (opacity > 0) {
      ctx.globalAlpha = opacity;
      drawPattern(ctx, page.paper, width, height, { left, top, endless: true });
      ctx.globalAlpha = 1;
    }
    const scratch = scratchFor(canvas);
    for (const stroke of state.strokes) {
      if (hidden?.has(stroke.id)) continue;
      const b = placed(stroke).bounds;
      if (b.x > left + width || b.y > top + height || b.x + b.width < left || b.y + b.height < top) continue;
      try {
        drawStroke(ctx, stroke, { scratch });
      } catch (err) {
        console.error("couldn't draw a stroke", { pageID: page.id, strokeID: stroke.id, err });
      }
    }
    // `density` is read through dpr(); it's here so a move to another screen redraws.
  }, [view, size.width, size.height, page.paper, page.id, state.strokes, hidden, density]);

  return (
    <canvas ref={ref} className="canvas-surface" role="img" aria-label={`Canvas, ${state.strokes.length} strokes`} data-page-id={page.id} data-status={state.status} />
  );
}
