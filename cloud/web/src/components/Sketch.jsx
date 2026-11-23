import { useMemo } from "react";
import { useSize } from "../hooks.js";
import { iconStrokes, loopD, pillStrokes, rng, sheetArt, underline } from "../sketch.js";

export function Strokes({ strokes, color = "currentColor" }) {
  return strokes.map((s, i) => (
    <path key={i} d={s.d} fill="none" stroke={color} strokeWidth={s.w} strokeOpacity={s.o} strokeLinecap="round" strokeLinejoin="round" />
  ));
}

export function Icon({ name, size = 28, seed = "", className = "" }) {
  const strokes = useMemo(() => iconStrokes(name, seed), [name, seed]);
  return (
    <svg className={`icon ${className}`} viewBox="0 0 30 30" width={size} height={size} aria-hidden="true" focusable="false">
      <Strokes strokes={strokes} />
    </svg>
  );
}

export function Underline({ seed = "", className = "" }) {
  const strokes = useMemo(() => underline(100, seed), [seed]);
  return (
    <svg className={`underline ${className}`} viewBox="0 0 100 8" preserveAspectRatio="none" aria-hidden="true">
      {strokes.map((s, i) => (
        <path key={i} d={s.d} fill="none" stroke="currentColor" strokeWidth={s.w} strokeOpacity={s.o} strokeLinecap="round" vectorEffect="non-scaling-stroke" />
      ))}
    </svg>
  );
}

// The blue Col-Erase loop that circles the chosen thing; it draws itself in when it appears.
export function Loop({ seed = "", className = "" }) {
  const d = useMemo(() => loopD(50, 20, 47, 16, rng(`loop:${seed}`), { turns: 1.08, sq: 0.6 }), [seed]);
  return (
    <svg className={`loop ${className}`} viewBox="0 0 100 40" preserveAspectRatio="none" aria-hidden="true">
      <path d={d} pathLength="1" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

export function PillArt({ seed = "island" }) {
  const [ref, { width, height }] = useSize();
  const art = useMemo(() => (width > 20 && height > 20 ? pillStrokes(width, height, seed) : null), [width, height, seed]);
  return (
    <svg ref={ref} className="pill-art" aria-hidden="true" viewBox={art ? `0 0 ${width} ${height}` : undefined}>
      {art && (
        <>
          <path d={art.fill} className="pill-fill" />
          <Strokes strokes={art.strokes} />
        </>
      )}
    </svg>
  );
}

// A sheet torn from a pad and taped down: the library's paper and the color picker's.
export function SheetArt({ seed = "sheet", fold = true, tape = true }) {
  const [ref, { width, height }] = useSize();
  const art = useMemo(() => (width > 40 && height > 40 ? sheetArt(width, height, seed, { fold, tape }) : null), [width, height, seed, fold, tape]);
  return (
    <svg ref={ref} className="sheet-art" aria-hidden="true" viewBox={art ? `0 0 ${width} ${height}` : undefined}>
      {art && (
        <>
          <path d={art.fill} className="sheet-fill" />
          {art.foldPath && <path d={art.foldPath} className="sheet-fold" />}
          <Strokes strokes={art.strokes} />
          {art.tape && <path d={art.tape.d} className="sheet-tape" transform={`translate(${art.tape.x} ${art.tape.y}) rotate(${art.tape.angle})`} />}
        </>
      )}
    </svg>
  );
}
