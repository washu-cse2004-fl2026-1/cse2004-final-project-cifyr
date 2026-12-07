// The Graphite chrome as React: every mark is drawn by the seeded sketch engine into a small canvas, the way the
// iPad's GraphiteStroke / GraphiteIcon / GraphiteSketchView Canvases draw it.

import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { animate, drawSheet, unitPoint, useBoxSize } from "./support.js";
import { dogEarPasses, glyphPasses, iconPasses, iconViewBox, plusSwatchPasses, swatchPasses, widthStrokePasses } from "../graphite/icons.js";
import { dryBrushPolygon, easings, reducedMotion, revealStyle } from "../graphite/motion.js";
import { graphite } from "../graphite/palette.js";
import { circleMarkPoints, geometryPasses, svgPath } from "../graphite/sketch.js";
import { dpr, drawColoredPencil, drawSketch, inkColor } from "../graphite/texture.js";

// A canvas `width` x `height` (CSS px) that overhangs its box by `bleed` on every side, so overshoot isn't clipped.
export function SketchCanvas({ width, height, bleed = 0, draw, drawKey, className = "", style }) {
  const ref = useRef(null);
  useLayoutEffect(() => {
    const canvas = ref.current;
    if (!canvas || width <= 0 || height <= 0) return;
    const scale = dpr();
    const pw = Math.ceil((width + 2 * bleed) * scale), ph = Math.ceil((height + 2 * bleed) * scale);
    if (canvas.width !== pw) canvas.width = pw;
    if (canvas.height !== ph) canvas.height = ph;
    const ctx = canvas.getContext?.("2d");
    if (!ctx) return;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, pw, ph);
    ctx.setTransform(scale, 0, 0, scale, bleed * scale, bleed * scale);
    try {
      draw(ctx, width, height);
    } catch (err) {
      console.error("couldn't sketch a chrome mark", { drawKey, err });
    }
    // drawKey names everything the drawing depends on.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [width, height, bleed, drawKey]);
  return (
    <canvas
      ref={ref}
      aria-hidden="true"
      className={`sketch-canvas ${className}`}
      style={{ position: "absolute", left: -bleed, top: -bleed, width: width + 2 * bleed, height: height + 2 * bleed, pointerEvents: "none", ...style }}
    />
  );
}

export function GraphiteIcon({ name, size = 30, ink = "graphite", accent = null, seed = "", className = "", flip = false }) {
  const passes = useMemo(() => iconPasses(name, { accent, seed }), [name, accent, seed]);
  const scale = size / iconViewBox(name);
  return (
    <span className={`g-icon ${className}`} style={{ width: size, height: size, transform: flip ? "scaleX(-1)" : undefined }} aria-hidden="true">
      <SketchCanvas
        width={size}
        height={size}
        bleed={6}
        drawKey={`${name}|${ink}|${accent}|${seed}|${size}`}
        draw={(ctx) => {
          ctx.scale(scale, scale);
          drawSketch(ctx, passes, ink);
        }}
      />
    </span>
  );
}

// GraphiteStroke filling its parent: the geometry is sketched on the parent's frame, overshoot unclipped.
export function SketchOutline({ geometry, seed, lineWidth = 1.5, ink = "graphite", roughness = 1, className = "" }) {
  const [ref, { width, height }] = useBoxSize();
  const key = JSON.stringify(geometry);
  return (
    <span ref={ref} className={`g-fill ${className}`} aria-hidden="true">
      {width > 0 && height > 0 && (
        <SketchCanvas
          width={width}
          height={height}
          bleed={10}
          drawKey={`${key}|${seed}|${lineWidth}|${ink}|${roughness}`}
          draw={(ctx, w, h) => drawSketch(ctx, geometryPasses(geometry, { x: 0, y: 0, width: w, height: h }, seed, lineWidth, roughness), ink)}
        />
      )}
    </span>
  );
}

// SketchLine: default width 1.2, roughness 0.5, leading to trailing.
export function SketchLine({ from = unitPoint.leading, to = unitPoint.trailing, seed, lineWidth = 1.2, ink = "graphite", roughness = 0.5, className = "", style }) {
  return (
    <span className={`g-line ${className}`} style={style} aria-hidden="true">
      <SketchOutline geometry={{ kind: "line", from, to }} seed={seed} lineWidth={lineWidth} ink={ink} roughness={roughness} />
    </span>
  );
}

// etchFloating: a scrap of sheet paper with a pencil outline, and a weight line under it instead of a shadow.
export function Floating({ as: Tag = "div", shape = "capsule", seed = "floating", weightLine = true, className = "", style, children, ...rest }) {
  const geometry = shape === "capsule" ? { kind: "capsule" } : { kind: "roundedRect", cornerRadius: 22 };
  return (
    <Tag className={`floating floating-${shape} ${className}`} style={style} {...rest}>
      {weightLine && <SketchLine className="weight-line" seed={`${seed}-weight`} lineWidth={1.4} ink="faint" roughness={0.4} />}
      <span className="floating-fill" aria-hidden="true" />
      <SketchOutline geometry={geometry} seed={seed} lineWidth={1.5} ink="graphiteSoft" />
      {children}
    </Tag>
  );
}

// The blue pencil loop that draws itself around a chosen thing in 150 ms (GraphiteCircleMark).
export function CircleMark({ drawn = true, seed, lineWidth = 1.9, ink = "pencilBlue", inset = "-5px -8px", className = "" }) {
  const [ref, { width, height }] = useBoxSize();
  const d = useMemo(() => (width > 0 && height > 0 ? svgPath(circleMarkPoints(width, height, seed)) : ""), [width, height, seed]);
  return (
    <span ref={ref} className={`circle-mark ${className}`} style={{ inset }} aria-hidden="true">
      {drawn && d && (
        <svg width={width} height={height} viewBox={`0 0 ${width} ${height}`} overflow="visible">
          <path d={d} pathLength="1" className="circle-mark-path" stroke={inkColor(ink)} strokeWidth={lineWidth} fill="none" strokeLinecap="round" strokeLinejoin="round" />
        </svg>
      )}
    </span>
  );
}

export function PencilSwatch({ color, seed, diameter, fillOpacity = 0.85, className = "" }) {
  const size = diameter + 8;
  return (
    <span className={`g-swatch ${className}`} style={{ width: size, height: size }} aria-hidden="true">
      <SketchCanvas
        width={size}
        height={size}
        drawKey={`${color}|${seed}|${diameter}|${fillOpacity}`}
        draw={(ctx) => drawColoredPencil(ctx, swatchPasses([size / 2, size / 2], diameter / 2, seed, fillOpacity), color, size, size)}
      />
    </span>
  );
}

export function PencilPlusSwatch({ seed, diameter }) {
  const size = diameter + 8;
  return (
    <span className="g-swatch" style={{ width: size, height: size }} aria-hidden="true">
      <SketchCanvas width={size} height={size} bleed={10} drawKey={`${seed}|${diameter}`} draw={(ctx) => drawSketch(ctx, plusSwatchPasses(diameter, seed), "graphiteSoft")} />
    </span>
  );
}

export function PencilWidthStroke({ color, weight, seed, width = 28, height = 22 }) {
  return (
    <span className="g-width" style={{ width, height }} aria-hidden="true">
      <SketchCanvas
        width={width}
        height={height}
        drawKey={`${color}|${weight}|${seed}`}
        draw={(ctx, w, h) => drawColoredPencil(ctx, widthStrokePasses(w, h, weight, seed), color, w, h)}
      />
    </span>
  );
}

export function ChromeGlyph({ kind, size = 28, ink = "graphite", seed }) {
  return (
    <span className="g-icon" style={{ width: size, height: size }} aria-hidden="true">
      <SketchCanvas width={size} height={size} bleed={10} drawKey={`${kind}|${size}|${ink}|${seed}`} draw={(ctx) => drawSketch(ctx, glyphPasses(kind, size, seed), ink)} />
    </span>
  );
}

// DogEarCorner: the desk showing through the missing corner, the folded flap, its outline and two hatch lines.
export function DogEarCorner({ size = 46 }) {
  return (
    <span className="dog-ear-corner" style={{ width: size, height: size }} aria-hidden="true">
      <SketchCanvas
        width={size}
        height={size}
        bleed={10}
        drawKey={`dog-ear|${size}`}
        draw={(ctx, w, h) => {
          ctx.fillStyle = graphite.paperShade;
          ctx.beginPath();
          ctx.moveTo(0, 0); ctx.lineTo(w, 0); ctx.lineTo(w, h); ctx.closePath();
          ctx.fill();
          ctx.fillStyle = graphite.sheet;
          ctx.beginPath();
          ctx.moveTo(0, 0); ctx.lineTo(w * 0.17, h * 0.87); ctx.lineTo(w, h); ctx.closePath();
          ctx.fill();
          drawSketch(ctx, dogEarPasses(w, h), "graphite");
        }}
      />
    </span>
  );
}

export function SheetBackground({ seed, tape = true, fold = true }) {
  const [ref, { width, height }] = useBoxSize();
  return (
    <span ref={ref} className="g-fill sheet-bg" aria-hidden="true">
      {width > 20 && height > 20 && (
        <SketchCanvas width={width} height={height} bleed={30} drawKey={`${seed}|${tape}|${fold}`} draw={(ctx, w, h) => drawSheet(ctx, w, h, seed, { tape, fold })} />
      )}
    </span>
  );
}

// GraphiteSheet: content on a torn, taped pad sheet, tilted a touch.
export function GraphiteSheet({ seed = "sheet", tape = true, fold = true, tilt = -0.5, padding = [34, 30, 18, 30], className = "", style, children, ...rest }) {
  const [t, l, b, r] = padding;
  return (
    <div className={`graphite-sheet ${className}`} style={{ padding: `${t}px ${r}px ${b}px ${l}px`, transform: `rotate(${tilt}deg)`, ...style }} {...rest}>
      <SheetBackground seed={seed} tape={tape} fold={fold} />
      {children}
    </div>
  );
}

// graphiteSketchIn: uncovered from `edge` by a dry-brush wipe, soft and tilted until it lands (220 ms).
export function SketchIn({ edge = "leading", seed, delay = 0, duration = 220, className = "", style, children, as: Tag = "div", ...rest }) {
  const ref = useRef(null);
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    const w = node.offsetWidth, h = node.offsetHeight;
    const apply = (p) => {
      if (p >= 1) {
        node.style.clipPath = "";
        node.style.filter = "";
        node.style.transform = "";
        return;
      }
      const look = revealStyle(p, edge, seed);
      node.style.clipPath = dryBrushPolygon(w, h, p, edge, seed);
      node.style.filter = look.filter;
      node.style.transform = look.transform;
    };
    if (reducedMotion()) return undefined;
    apply(0);
    return animate(duration, easings.sketch, apply, { delay });
  }, [edge, seed, delay, duration]);
  return (
    <Tag ref={ref} className={className} style={style} {...rest}>
      {children}
    </Tag>
  );
}

// Keeps `children` mounted for the smudge out (140 ms) after `show` turns false.
export function Presence({ show, exit = 140, children }) {
  const [rendered, setRendered] = useState(show);
  if (show && !rendered) setRendered(true);
  useEffect(() => {
    if (show || !rendered) return undefined;
    const timer = setTimeout(() => setRendered(false), reducedMotion() ? 0 : exit);
    return () => clearTimeout(timer);
  }, [show, rendered, exit]);
  if (!rendered && !show) return null;
  return children(!show);
}

const now = () => (typeof performance === "undefined" ? Date.now() : performance.now());

// FingerOnlyButton: a press that lifts inside (inset -12), within 0.5 s and 10 pt of travel, is a tap; holding
// 400 ms shows the name; with `pressSlide`, sliding past 6 pt hands the finger to it instead.
export function ChromeButton({ label, name, onTap, disabled = false, selected = false, pressSlide, className = "", style, children, testID, circled = true, circleSeed = "rail-selected", circleWidth = 1.6, ...rest }) {
  const [pressed, setPressed] = useState(false);
  const [showName, setShowName] = useState(false);
  const press = useRef(null);
  const end = () => {
    clearTimeout(press.current?.timer);
    press.current = null;
    setPressed(false);
    setShowName(false);
  };
  const onPointerDown = (event) => {
    if (event.button !== undefined && event.button !== 0) return;
    event.stopPropagation();
    event.currentTarget.setPointerCapture?.(event.pointerId);
    const timer = name && !pressSlide ? setTimeout(() => setShowName(true), 400) : null;
    press.current = { id: event.pointerId, x: event.clientX, y: event.clientY, at: now(), timer, sliding: false, moved: 0 };
    setPressed(true);
  };
  const onPointerMove = (event) => {
    const p = press.current;
    if (!p || p.id !== event.pointerId) return;
    const travel = Math.hypot(event.clientX - p.x, event.clientY - p.y);
    p.moved = Math.max(p.moved, travel);
    if (pressSlide && !p.sliding && travel >= 6 && !disabled) {
      p.sliding = true;
      clearTimeout(p.timer);
      pressSlide.began?.({ x: p.x, y: p.y });
    }
    if (p.sliding) pressSlide.moved?.({ x: event.clientX, y: event.clientY });
  };
  const onPointerUp = (event) => {
    const p = press.current;
    if (!p || p.id !== event.pointerId) return;
    if (p.sliding) {
      pressSlide.ended?.({ x: event.clientX, y: event.clientY });
      end();
      return;
    }
    const rect = event.currentTarget.getBoundingClientRect();
    const inside = event.clientX >= rect.left - 12 && event.clientX <= rect.right + 12 && event.clientY >= rect.top - 12 && event.clientY <= rect.bottom + 12;
    const quick = now() - p.at < 500 || !showName;
    end();
    if (!disabled && inside && p.moved < 10 && quick) onTap?.(event);
  };
  const onPointerCancel = () => {
    if (press.current?.sliding) pressSlide.ended?.(null);
    end();
  };
  const onKeyDown = (event) => {
    if ((event.key === "Enter" || event.key === " ") && !disabled) {
      event.preventDefault();
      onTap?.(event);
    }
  };
  return (
    <button
      type="button"
      className={`chrome-button ${pressed ? "is-pressed" : ""} ${disabled ? "is-disabled" : ""} ${className}`}
      style={style}
      aria-label={label}
      aria-disabled={disabled || undefined}
      aria-pressed={selected || undefined}
      data-testid={testID}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={onPointerUp}
      onPointerCancel={onPointerCancel}
      onClick={(event) => {
        // Pointer handlers decide taps; a click without a pointer (keyboard, assistive tech) still acts.
        if (event.detail === 0 && !disabled) onTap?.(event);
      }}
      onKeyDown={onKeyDown}
      {...rest}
    >
      {children}
      {circled && <CircleMark drawn={selected || pressed} seed={circleSeed} lineWidth={circleWidth} />}
      {showName && name && <span className="held-name">{name}</span>}
    </button>
  );
}
