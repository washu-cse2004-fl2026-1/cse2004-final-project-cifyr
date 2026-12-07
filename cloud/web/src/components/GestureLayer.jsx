// What the ink gestures draw over the page (InkGestureOverlay.swift): marching dashes over an offer's marks with a
// label scrap saying what a tap does, the selection's dashed loop and action bar, and ink lifted by a drag.

import { useLayoutEffect, useRef } from "react";
import { cssOf } from "../graphite/palette.js";
import { widthStrokeWeight } from "../graphite/icons.js";
import { drawStroke, scratchFor, strokeBox } from "../editor/inkRender.js";
import { dpr } from "../graphite/texture.js";
import { selectionInks } from "../gestures/session.js";
import { ChromeButton, ChromeGlyph, CircleMark, Floating, GraphiteIcon, PencilSwatch, PencilWidthStroke, SketchIn, SketchLine, SketchOutline } from "../ui/graphite.jsx";

const tints = { action: "#3E5F8C", selection: "#3E5F8C", destructive: "#9A4431" };

const toScreen = (view, frame, p) => ({ x: (frame.x + p.x) * view.zoom + view.tx, y: (frame.y + p.y) * view.zoom + view.ty });

function pathOf(points) {
  return points.map((p, i) => `${i ? "L" : "M"}${p.x.toFixed(1)} ${p.y.toFixed(1)}`).join("");
}

// MarchingInkView: the marks as dashed pencil-blue lines with a fainter offset second pass, marching every 0.8 s.
export function MarchingInk({ paths, tint, width, marches = true }) {
  const dash = Math.max(7, 3 * width);
  const d = paths.map(pathOf).join("");
  return (
    <svg className="gesture-overlay" aria-hidden="true">
      <path d={d} fill="none" stroke={tint} strokeWidth={width} strokeLinecap="round" strokeLinejoin="round"
        strokeDasharray={`${dash} ${dash * 0.8}`} className={marches ? "march" : ""} style={{ "--dash": `${dash}px` }} />
      <path d={d} fill="none" stroke={tint} strokeWidth={width * 0.6} strokeOpacity={0.42} strokeLinecap="round" strokeLinejoin="round"
        transform="translate(0.7 0.55)" strokeDasharray={`${dash * 0.7} ${dash * 1.1}`} strokeDashoffset={-0.15 * dash} className={marches ? "march" : ""} style={{ "--dash": `${dash}px` }} />
    </svg>
  );
}

// ProposalScrap: the label on a torn paper scrap, tilted -0.8 degrees, in the offer's tint.
function ProposalScrap({ label, tint, x, y, onTap }) {
  return (
    <SketchIn edge="leading" seed="proposal" className="proposal-place" style={{ position: "absolute", left: x, top: y, transform: "translate(-50%, -50%)", zIndex: 3 }}>
      <button type="button" className="proposal-scrap" onClick={onTap} data-testid="ink-proposal" aria-label={label}>
        <span className="proposal-scrap-face" style={{ color: tint }}>
          <span className="scrap-fill" />
          <SketchLine className="weight-line" seed="scrap-weight" lineWidth={1} ink="faint" roughness={0.4} />
          <SketchOutline geometry={{ kind: "roundedRect", cornerRadius: 3 }} seed="proposal-scrap" lineWidth={1.1} ink="graphiteSoft" />
          {label}
        </span>
      </button>
    </SketchIn>
  );
}

function BarButton({ label, caption, onTap, red = false, children, testID }) {
  return (
    <ChromeButton className="selection-button" label={label} name={label} onTap={onTap} circled={false} testID={testID}>
      <span className="selection-face">
        <span className="selection-glyph">{children}</span>
        <span className={`selection-caption ${red ? "is-red" : ""}`}>{caption}</span>
      </span>
    </ChromeButton>
  );
}

// SelectionActionBar: copy, duplicate, delete, then the four inks to recolor, then thinner and thicker.
function SelectionBar({ x, y, phone, current, onCopy, onDuplicate, onDelete, onRecolor, onWeight }) {
  return (
    <div className="selection-bar-place" style={{ left: x, top: y }}>
      <SketchIn edge="top" seed="selection-palette">
        <Floating shape="card" seed="selection-bar" className={`selection-bar ${phone ? "is-phone" : ""}`} data-testid="selection-bar">
          <div className="selection-row">
            <BarButton label="Copy" caption="copy" onTap={onCopy} testID="selection-copy">
              <ChromeGlyph kind="copy" size={24} seed="selection-copy" />
            </BarButton>
            <BarButton label="Duplicate" caption="duplicate" onTap={onDuplicate} testID="selection-duplicate">
              <span className="fan-specks" aria-hidden="true"><i /><i /><i /></span>
              <ChromeGlyph kind="duplicate" size={24} seed="selection-duplicate" />
            </BarButton>
            <BarButton label="Delete" caption="delete" red onTap={onDelete} testID="selection-delete">
              <GraphiteIcon name="trash" size={24} ink="pencilRed" seed="selection-delete" />
            </BarButton>
            {!phone && <SketchLine className="selection-divider" from={[0.5, 0]} to={[0.5, 1]} seed="selection-divider-restyle" lineWidth={1} ink="faint" roughness={0.4} />}
          </div>
          <div className="selection-row">
            {selectionInks.map((ink) => (
              <ChromeButton key={ink.key} className="selection-ink" label={`Recolor ${ink.title.toLowerCase()}`} name={`Recolor ${ink.title.toLowerCase()}`} onTap={() => onRecolor(ink)} circled={false}>
                <PencilSwatch color={cssOf(ink)} seed={`selection-ink-${ink.key}`} diameter={18} />
                {current?.key === ink.key && <CircleMark seed={`selection-ink-current-${ink.key}`} lineWidth={1.6} inset="2px -1px" />}
              </ChromeButton>
            ))}
            {!phone && (
              <>
                <ChromeButton className="selection-weight" label="Thinner" name="Thinner" onTap={() => onWeight(-1)} circled={false}>
                  <PencilWidthStroke color="#3A3A3A" weight={widthStrokeWeight(0.5)} seed="selection-thinner" width={28} height={22} />
                </ChromeButton>
                <ChromeButton className="selection-weight" label="Thicker" name="Thicker" onTap={() => onWeight(1)} circled={false}>
                  <PencilWidthStroke color="#3A3A3A" weight={9} seed="selection-thicker" width={28} height={22} />
                </ChromeButton>
              </>
            )}
          </div>
        </Floating>
      </SketchIn>
    </div>
  );
}

// Whether the strokes, nibs and all, sit wholly on screen.
function onScreen(strokes, view, frame, size) {
  return strokes.every((s) => {
    const b = strokeBox(s);
    const x = (frame.x + b.x) * view.zoom + view.tx, y = (frame.y + b.y) * view.zoom + view.ty;
    return x >= 0 && y >= 0 && x + b.width * view.zoom <= size.width && y + b.height * view.zoom <= size.height;
  });
}

// Ink lifted off the page while a finger drags it. Drawn once and slid with a transform when it's all on screen;
// otherwise redrawn as it moves, since ink that started off screen has nothing drawn to slide.
export function LiftedInk({ view, frame, strokes, drag, size }) {
  const ref = useRef(null);
  const drawn = useRef(null);
  const slides = onScreen(strokes, view, frame, size);
  const offset = slides ? { dx: 0, dy: 0 } : drag;
  useLayoutEffect(() => {
    const c = ref.current;
    const ctx = c?.getContext?.("2d");
    if (!ctx) return;
    const scale = dpr();
    const width = Math.round(size.width * scale), height = Math.round(size.height * scale);
    const key = [width, height, view.zoom, view.tx, view.ty, frame.x, frame.y, offset.dx, offset.dy];
    const last = drawn.current;
    if (last && last.key.every((v, i) => v === key[i]) && last.strokes.length === strokes.length && last.strokes.every((s, i) => s === strokes[i])) return;
    // Setting a canvas's size reallocates it, so only a new size does.
    if (c.width !== width) c.width = width;
    if (c.height !== height) c.height = height;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, width, height);
    ctx.setTransform(view.zoom * scale, 0, 0, view.zoom * scale, (view.tx + (frame.x + offset.dx) * view.zoom) * scale, (view.ty + (frame.y + offset.dy) * view.zoom) * scale);
    const scratch = scratchFor(c);
    for (const s of strokes) drawStroke(ctx, s, { scratch });
    drawn.current = { key, strokes };
  });
  const style = slides ? { transform: `translate(${drag.dx * view.zoom}px, ${drag.dy * view.zoom}px)` } : undefined;
  return <canvas ref={ref} className="live-ink" style={style} aria-hidden="true" />;
}

// The selection's ink when every stroke shares one of the bar's inks, circled among the swatches as on the iPad.
function sharedInk(strokes) {
  const key = (c) => c.slice(0, 3).map((v) => Math.round(v * 255)).join(",");
  const first = strokes[0] ? key(strokes[0].color) : null;
  if (!first || strokes.some((s) => key(s.color) !== first)) return null;
  return selectionInks.find((ink) => key([ink.red, ink.green, ink.blue]) === first) ?? null;
}

export default function GestureLayer({ state, gestures, view, frames, size, phone, lefty, strokesOf }) {
  if (!view) return null;
  const frameOf = (pageID) => frames.find((f) => f.id === pageID);
  const out = [];
  const p = state.proposal;
  const sel = state.selection;
  if (p) {
    const frame = frameOf(p.pageID);
    if (frame) {
      const paths = p.outline.map((pts) => pts.map((q) => toScreen(view, frame, q)));
      const medianWidth = 2.5;
      out.push(<MarchingInk key={`march-${p.kind}`} paths={paths} tint={tints[p.tint]} width={Math.max(2.5, medianWidth * view.zoom)} />);
      if (!(p.kind === "selection" && sel?.pending)) {
        const tl = toScreen(view, frame, { x: p.bounds.minX, y: p.bounds.minY });
        const br = toScreen(view, frame, { x: p.bounds.maxX, y: p.bounds.maxY });
        const x = Math.min(Math.max((tl.x + br.x) / 2, 170), Math.max(170, size.width - 170));
        const y = Math.max(92, tl.y - 25);
        out.push(<ProposalScrap key={`scrap-${p.kind}`} label={p.label} tint={tints[p.tint]} x={x} y={y} onTap={() => gestures.confirm()} />);
      }
    }
  }
  if (sel) {
    const frame = frameOf(sel.pageID);
    if (frame) {
      const d = state.drag ?? { dx: 0, dy: 0 };
      if (!sel.pending) {
        const box = sel.outline.length >= 3 ? [...sel.outline, sel.outline[0]] : (() => {
          const b = sel.bounds;
          return [{ x: b.minX - 10, y: b.minY - 10 }, { x: b.maxX + 10, y: b.minY - 10 }, { x: b.maxX + 10, y: b.maxY + 10 }, { x: b.minX - 10, y: b.maxY + 10 }, { x: b.minX - 10, y: b.minY - 10 }];
        })();
        out.push(<MarchingInk key="selection-loop" paths={[box.map((q) => toScreen(view, frame, { x: q.x + d.dx, y: q.y + d.dy }))]} tint={tints.selection} width={2} />);
      }
      if (state.drag) {
        const strokes = strokesOf(sel.pageID).filter((s) => sel.ids.has(s.id));
        out.push(<LiftedInk key="lifted" view={view} frame={frame} strokes={strokes} drag={d} size={size} />);
      } else {
        // InkGestureOverlay.palettePosition: above the selection, below when there's no room, clear of the island.
        const tl = toScreen(view, frame, { x: sel.bounds.minX - 14, y: sel.bounds.minY - 14 });
        const br = toScreen(view, frame, { x: sel.bounds.maxX + 14, y: sel.bounds.maxY + 14 });
        const width = phone ? 16 + Math.max(3 * 60 + 4, 4 * 34) : 16 + 3 * 60 + 4 + 13 + 4 * 34 + 72;
        const height = phone ? 108 : 64;
        const rail = phone ? 12 : 82;
        const minX = (lefty ? 16 : rail) + width / 2, maxX = size.width - (lefty ? rail : 16) - width / 2;
        const x = Math.min(Math.max((tl.x + br.x) / 2, minX), Math.max(minX, maxX));
        const top = phone ? 130 : 72, bottom = phone ? 130 : 40;
        const above = tl.y - 58;
        const y = above - height / 2 >= top ? above : Math.min(br.y + 58, size.height - bottom);
        out.push(
          <SelectionBar
            key="bar"
            x={x}
            y={y}
            phone={phone}
            current={sharedInk(strokesOf(sel.pageID).filter((s) => sel.ids.has(s.id)))}
            onCopy={() => gestures.copySelection()}
            onDuplicate={() => gestures.duplicateSelection()}
            onDelete={() => gestures.deleteSelection()}
            onRecolor={(ink) => gestures.recolorSelection(ink)}
            onWeight={(step) => gestures.reweightSelection(step)}
          />,
        );
      }
    }
  }
  return out;
}

