// Helpers the Graphite components share: measuring, eased animation, and the torn sheet's drawing.

import { useLayoutEffect, useRef, useState } from "react";
import { sheetArt } from "../graphite/icons.js";
import { reducedMotion } from "../graphite/motion.js";
import { graphite } from "../graphite/palette.js";
import { defaultGrain, drawSketch, paperGrainTile } from "../graphite/texture.js";

// An element's size, kept current.
export function useBoxSize() {
  const ref = useRef(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    const measure = () => {
      const width = node.offsetWidth, height = node.offsetHeight;
      setSize((old) => (Math.abs(old.width - width) < 0.5 && Math.abs(old.height - height) < 0.5 ? old : { width, height }));
    };
    measure();
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return [ref, size];
}

export const unitPoint = { leading: [0, 0.5], trailing: [1, 0.5], top: [0.5, 0], bottom: [0.5, 1] };

function fillPolygon(ctx, points) {
  ctx.beginPath();
  ctx.moveTo(points[0][0], points[0][1]);
  for (let i = 1; i < points.length; i++) ctx.lineTo(points[i][0], points[i][1]);
  ctx.closePath();
}

// GraphiteSheetArt drawn behind a box: torn top, grain, edges, weight lines, folded corner and tape.
export function drawSheet(ctx, w, h, seed, { tape = true, fold = true, grain = defaultGrain } = {}) {
  const art = sheetArt(w, h, seed, { tape, fold });
  if (!art) return;
  fillPolygon(ctx, art.body);
  ctx.fillStyle = graphite.sheet;
  ctx.fill();
  const tile = paperGrainTile();
  if (tile) {
    ctx.save();
    ctx.clip();
    ctx.globalAlpha = grain;
    const pattern = ctx.createPattern(tile, "repeat");
    if (pattern) {
      ctx.fillStyle = pattern;
      ctx.fillRect(0, 0, w, h);
    }
    ctx.restore();
  }
  if (art.flap) {
    fillPolygon(ctx, art.flap);
    ctx.fillStyle = graphite.fold;
    ctx.fill();
  }
  drawSketch(ctx, art.passes, "graphite");
  if (art.tape) {
    ctx.save();
    ctx.translate(art.tape.x, art.tape.y);
    ctx.rotate((art.tape.angle * Math.PI) / 180);
    fillPolygon(ctx, art.tape.points);
    ctx.fillStyle = graphite.tape;
    ctx.fill();
    drawSketch(ctx, art.tape.edges, "graphite");
    ctx.restore();
  }
}

// Runs `frame(t)` with eased t from 0 to 1 over `duration` ms, after `delay`; returns a cancel function.
export function animate(duration, easing, frame, { delay = 0, done } = {}) {
  if (reducedMotion() || duration <= 0 || typeof requestAnimationFrame === "undefined") {
    frame(1);
    done?.();
    return () => {};
  }
  let raf = 0, start = null, cancelled = false;
  const tick = (now) => {
    if (cancelled) return;
    if (start === null) start = now + delay;
    const t = Math.min(1, Math.max(0, (now - start) / duration));
    frame(easing(t));
    if (t < 1) raf = requestAnimationFrame(tick);
    else done?.();
  };
  raf = requestAnimationFrame(tick);
  return () => {
    cancelled = true;
    cancelAnimationFrame(raf);
  };
}

