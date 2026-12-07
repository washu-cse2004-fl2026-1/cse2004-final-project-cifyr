// The others' strokes while their pencils are down, in their ink with their initial at the tip, fading once the
// real stroke is on the page (LiveInkOverlay in LiveWriting.swift).

import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { initialOf, overlayOpacity } from "../live.js";
import { dpr as devicePixelRatio } from "../graphite/texture.js";

// A canvas notebook draws its ink at page points as they are; a page sits at its frame on the desk.
function originOf(pageID, frames, canvasMode) {
  if (canvasMode) return { x: 0, y: 0 };
  const frame = frames.find((f) => f.id === pageID);
  return frame ? { x: frame.x, y: frame.y } : null;
}

export default function LiveInk({ room, view, frames, size, canvasMode = false }) {
  const state = useSyncExternalStore(room.subscribe, room.getSnapshot);
  const ref = useRef(null);
  const [tick, setTick] = useState(0);
  const strokes = Object.values(state.drawing);
  const fading = strokes.some((s) => s.ended || s.fadeFrom !== null);
  const quiet = strokes.length > 0;

  // Whether the canvas holds anything, so a room with nobody writing never clears an empty canvas.
  const drew = useRef(false);
  // `tick` is a dependency because a fade's alpha goes by the clock.
  useEffect(() => {
    const c = ref.current;
    const ctx = c?.getContext?.("2d");
    if (!ctx) return;
    const scale = devicePixelRatio();
    if (c.width !== Math.round(size.width * scale)) c.width = Math.round(size.width * scale);
    if (c.height !== Math.round(size.height * scale)) c.height = Math.round(size.height * scale);
    const drawing = Object.values(state.drawing);
    if (!drew.current && drawing.length === 0) return;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, c.width, c.height);
    drew.current = drawing.length > 0;
    const now = Date.now();
    for (const stroke of drawing) {
      const at = originOf(stroke.pageID, frames, canvasMode);
      const alpha = overlayOpacity(stroke, now);
      if (!at || alpha <= 0 || stroke.points.length === 0) continue;
      ctx.setTransform(view.zoom * scale, 0, 0, view.zoom * scale, (view.tx + at.x * view.zoom) * scale, (view.ty + at.y * view.zoom) * scale);
      ctx.globalAlpha = alpha;
      ctx.strokeStyle = stroke.color;
      ctx.fillStyle = stroke.color;
      ctx.lineWidth = stroke.width;
      ctx.lineCap = "round";
      ctx.lineJoin = "round";
      if (stroke.points.length === 1) {
        const [p] = stroke.points;
        ctx.beginPath();
        ctx.arc(p.x, p.y, stroke.width / 2, 0, Math.PI * 2);
        ctx.fill();
        continue;
      }
      ctx.beginPath();
      ctx.moveTo(stroke.points[0].x, stroke.points[0].y);
      for (let i = 1; i < stroke.points.length; i++) ctx.lineTo(stroke.points[i].x, stroke.points[i].y);
      ctx.stroke();
    }
    ctx.globalAlpha = 1;
  }, [state, tick, view, frames, size, canvasMode]);

  // While anything fades (or might go quiet), the overlay redraws and lets go of what's done.
  useEffect(() => {
    if (!quiet) return undefined;
    const timer = setTimeout(() => {
      room.settle();
      setTick((t) => t + 1);
    }, fading ? 1000 / 30 : 500);
    return () => clearTimeout(timer);
  }, [room, quiet, fading, tick, state]);

  return (
    <>
      <canvas ref={ref} className="live-ink live-others" aria-hidden="true" />
      {strokes.filter((s) => !s.ended && s.points.length).map((stroke) => {
        const at = originOf(stroke.pageID, frames, canvasMode);
        const peer = state.peers.find((p) => p.id === stroke.peerID);
        if (!at || !peer) return null;
        const tip = stroke.points[stroke.points.length - 1];
        const x = (at.x + tip.x) * view.zoom + view.tx, y = (at.y + tip.y) * view.zoom + view.ty;
        return (
          <span key={stroke.key} className="peer-badge is-tip" style={{ left: x + 14, top: y - 14, background: peer.color }} aria-hidden="true">
            {initialOf(peer)}
          </span>
        );
      })}
    </>
  );
}
