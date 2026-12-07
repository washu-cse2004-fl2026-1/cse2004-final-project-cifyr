// The iPad editor's chrome over the page: the throwable island (NotebookEditorView.minimalChrome), its ink fan
// (IslandInkFan.swift), the binder title and dog-ear (BinderMarks.swift), the status pill and the hand question.

import { useLayoutEffect, useRef, useState, useSyncExternalStore } from "react";
import { cssOf, colorNamed } from "../graphite/palette.js";
import { fanPosition, fanSwatch, islandCenter, revealEdge, throwIsland } from "../editor/fan.js";
import { toolIcons, toolTitles } from "../editor/tools.js";
import { initialOf } from "../live.js";
import { ChromeButton, CircleMark, DogEarCorner, Floating, GraphiteIcon, PencilSwatch, Presence, SketchIn, SketchLine, SketchOutline } from "../ui/graphite.jsx";

export function Island({ area, edge, along, onDock, tools, canUndo, canRedo, onUndo, onRedo, menuOpen, onToolTap, toolSlide, canvasMode, onRecenter, toolButtonRef, onType = null }) {
  const ref = useRef(null);
  const [size, setSize] = useState({ width: 58, height: 220 });
  const [drag, setDrag] = useState(null);
  const vertical = edge === "left" || edge === "right";
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node || typeof ResizeObserver === "undefined") return undefined;
    const measure = () => {
      const next = { width: node.offsetWidth, height: node.offsetHeight };
      if (next.width) setSize((old) => (Math.abs(next.width - old.width) > 0.5 || Math.abs(next.height - old.height) > 0.5 ? next : old));
    };
    measure();
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  const center = islandCenter(area, size, edge, along);
  const x = center.x + (drag?.dx ?? 0), y = center.y + (drag?.dy ?? 0);

  // Only the divider carries the island; on release the flick's heading picks the edge.
  const handle = {
    onPointerDown(event) {
      event.stopPropagation();
      event.currentTarget.setPointerCapture?.(event.pointerId);
      setDrag({ id: event.pointerId, x0: event.clientX, y0: event.clientY, dx: 0, dy: 0, moving: false, samples: [{ x: event.clientX, y: event.clientY, t: event.timeStamp }] });
    },
    onPointerMove(event) {
      setDrag((d) => {
        if (!d || d.id !== event.pointerId) return d;
        const dx = event.clientX - d.x0, dy = event.clientY - d.y0;
        const moving = d.moving || Math.hypot(dx, dy) >= 6;
        const samples = [...d.samples, { x: event.clientX, y: event.clientY, t: event.timeStamp }].filter((s) => event.timeStamp - s.t < 100);
        return { ...d, dx: moving ? dx : 0, dy: moving ? dy : 0, moving, samples };
      });
    },
    onPointerUp(event) {
      const d = drag;
      setDrag(null);
      if (!d?.moving) return;
      const first = d.samples[0], dt = Math.max(1, event.timeStamp - first.t);
      const vx = (event.clientX - first.x) / dt, vy = (event.clientY - first.y) / dt;
      // About where a flick would coast to, as SwiftUI's predicted end translation does.
      const landing = { x: center.x + (event.clientX - d.x0) + vx * 200, y: center.y + (event.clientY - d.y0) + vy * 200 };
      const docked = throwIsland(landing, area);
      console.info("island thrown", { ...docked });
      onDock(docked);
    },
    onPointerCancel() {
      setDrag(null);
    },
  };

  const inkCSS = cssOf(tools.ink);
  return (
    <div
      ref={ref}
      className={`island ${vertical ? "is-vertical" : "is-horizontal"} ${drag?.moving ? "is-dragging" : ""}`}
      style={{ left: x - size.width / 2, top: y - size.height / 2 }}
      role="toolbar"
      aria-label="Tools"
      data-testid="tool-rail"
      data-edge={edge}
    >
      <Floating shape="capsule" seed="island" weightLine={false} className="island-capsule">
        <ChromeButton
          ref={toolButtonRef}
          className="rail-button"
          label="Writing controls"
          aria-description={`${toolTitles[tools.tool]}, ${tools.ink.title}, ${tools.penWidth} point`}
          name="Pens and paper"
          selected={menuOpen}
          onTap={onToolTap}
          pressSlide={toolSlide}
          testID="island-tool"
        >
          <span className="tool-glyph">
            <SketchIn key={tools.tool} edge="leading" seed="island-tool">
              <GraphiteIcon name={toolIcons[tools.tool]} size={30} seed={`island-tool-${tools.tool}`} />
            </SketchIn>
            <span className="ink-dot" style={{ background: inkCSS }} />
          </span>
        </ChromeButton>
        {onType && (
          <ChromeButton className="rail-button" label="Type text" name="Type" onTap={onType} testID="phone-type">
            <span className="island-aa">Aa</span>
          </ChromeButton>
        )}
        {canvasMode && (
          <ChromeButton className="rail-button" label="Recenter" name="Recenter" onTap={onRecenter}>
            <GraphiteIcon name="recenter" size={30} seed="island-recenter" />
          </ChromeButton>
        )}
        <span className="island-handle" {...handle} aria-hidden="true">
          <SketchLine
            className="island-divider"
            from={vertical ? [0, 0.5] : [0.5, 0]}
            to={vertical ? [1, 0.5] : [0.5, 1]}
            seed="island-divider"
            lineWidth={1}
            ink="faint"
            roughness={0.4}
          />
        </span>
        <ChromeButton className="rail-button" label="Undo" name="Undo" disabled={!canUndo} onTap={onUndo} testID="undo">
          <GraphiteIcon name="undo" size={30} seed="island-undo" />
        </ChromeButton>
        {canRedo && (
          <SketchIn edge={vertical ? "top" : "leading"} seed="island-redo">
            <ChromeButton className="rail-button" label="Redo" name="Redo" onTap={onRedo} testID="redo">
              <GraphiteIcon name="redo" size={30} seed="island-redo" />
            </ChromeButton>
          </SketchIn>
        )}
      </Floating>
    </div>
  );
}

export function InkFan({ fan, current }) {
  const [shown, setShown] = useState(false);
  useLayoutEffect(() => {
    const raf = requestAnimationFrame(() => setShown(true));
    return () => cancelAnimationFrame(raf);
  }, []);
  return (
    <div className="ink-fan" aria-hidden="true">
      {fan.slots.map((slot, i) => {
        const at = shown ? fanPosition(fan, i) : fan.center;
        const lit = fan.highlighted === i;
        return (
          <div
            key={i}
            className={`fan-bubble ${lit ? "is-lit" : ""}`}
            style={{ left: at.x - fanSwatch / 2, top: at.y - fanSwatch / 2, transitionDelay: `${i * 18}ms` }}
            data-testid={slot.kind === "ink" ? `ink-fan-${slot.ink.key}` : `ink-fan-tool-${slot.tool}`}
          >
            <SketchIn edge={revealEdge(fan, i)} seed={`fan-reveal-${i}`} delay={i * 18} className="fan-bubble-in">
              {slot.kind === "ink" ? (
                <>
                  <PencilSwatch color={cssOf(slot.ink)} seed={`fan-${slot.ink.key}`} diameter={fanSwatch - 16} />
                  <SketchOutline geometry={{ kind: "ellipse" }} seed={`fan-edge-${slot.ink.key}`} lineWidth={lit ? 1.6 : 1.3} ink={lit ? "graphite" : "graphiteSoft"} />
                  {current?.key === slot.ink.key && <CircleMark seed={`fan-current-${slot.ink.key}`} lineWidth={1.7} />}
                </>
              ) : (
                <>
                  <GraphiteIcon name={toolIcons[slot.tool]} size={fanSwatch - 14} seed={`fan-tool-${slot.tool}`} />
                  <SketchOutline geometry={{ kind: "ellipse" }} seed={`fan-edge-${slot.tool}`} lineWidth={lit ? 1.6 : 1.3} ink={lit ? "graphite" : "graphiteSoft"} />
                </>
              )}
            </SketchIn>
          </div>
        );
      })}
    </div>
  );
}

// The short confirmation after an action, lettered on a paper scrap; a color name shows its ink.
export function StatusPill({ status, bottom = 24 }) {
  const [last, setLast] = useState(status);
  if (status && status !== last) setLast(status);
  const shown = status ?? last;
  const color = shown ? colorNamed(shown.message) : null;
  return (
    <Presence show={!!status}>
      {(leaving) => (
        <div className={`status-wrap ${leaving ? "is-leaving" : ""}`} style={{ bottom }} role="status" aria-live="polite">
          <SketchIn key={shown.id} edge="leading" seed="status" className="status-in">
            <Floating shape="capsule" seed="status-pill" className="status-pill">
              {color && <PencilSwatch color={cssOf(color)} seed={`status-${color.key}`} diameter={13} className="status-swatch" />}
              <span>{shown.message}</span>
            </Floating>
          </SketchIn>
        </div>
      )}
    </Presence>
  );
}

export function BinderTitle({ section, title, indexOpen, onOpen }) {
  return (
    <div className="binder-marks" style={{ opacity: indexOpen ? 0 : 1 }}>
      <button type="button" className="binder-title" onClick={onOpen} aria-label={`${title}. Open the notebook index`} data-testid="binder-title">
        {section && <span className="binder-section">{section}</span>}
        <span className="binder-name">{title}</span>
      </button>
    </div>
  );
}

// Who else has the notebook open, beside the dog-ear (LivePresenceBar): their initials in their colors, and a word
// when live writing isn't carrying ink. Nothing at all when it's just this browser, writing live.
const liveWords = { offline: "live offline", paused: "live paused" };
export function LivePresence({ room, hidden = false }) {
  const { status, peers, role, reason } = useSyncExternalStore(room.subscribe, room.getSnapshot);
  const word = status === "closed" ? reason : status === "live" && role === "view" ? "view only" : liveWords[status] ?? null;
  if (peers.length === 0 && !word) return null;
  return (
    <div className="live-presence" style={{ opacity: hidden ? 0 : 1 }} data-testid="live-presence">
      {peers.map((peer) => (
        <span
          key={peer.id}
          className="peer-badge"
          style={{ background: peer.color }}
          title={`${peer.name} is here${peer.role === "view" ? ", viewing" : ""}`}
          aria-label={`${peer.name} is here${peer.role === "view" ? ", viewing" : ""}`}
          role="img"
        >
          {initialOf(peer)}
        </span>
      ))}
      {word && <span className="live-status" title={reason ?? undefined}>{word}</span>}
    </div>
  );
}

export function DogEar({ indexOpen, onToggle }) {
  return (
    <button type="button" className="dog-ear" onClick={onToggle} aria-label={indexOpen ? "Close the notebook index" : "Notebooks"} data-testid="binder-dog-ear">
      <DogEarCorner size={46} />
    </button>
  );
}

// HandQuestionView: which side the island goes, before anything else.
export function HandQuestion({ onPick }) {
  return (
    <div className="hand-scrim">
      <Floating shape="card" seed="hand-question" className="hand-card" role="dialog" aria-label="Which hand do you write with?">
        <h2>Which hand do you write with?</h2>
        <p>Your tools and undo go under your other hand, out of the way of your writing.</p>
        <div className="hand-choices">
          {["left", "right"].map((hand) => (
            <button key={hand} type="button" className="hand-choice" onClick={() => onPick(hand)}>
              <svg viewBox="0 0 24 24" width="30" height="30" aria-hidden="true" style={{ transform: hand === "left" ? "scaleX(-1)" : undefined }}>
                <path d="M7 11V5.5a1.5 1.5 0 0 1 3 0V10m0-5.5V3.5a1.5 1.5 0 0 1 3 0V10m0-5.5a1.5 1.5 0 0 1 3 0V11m0-3.5a1.5 1.5 0 0 1 3 0V15a7 7 0 0 1-7 7h-.6a7 7 0 0 1-5.6-2.8L3.4 15.3a1.6 1.6 0 0 1 2.4-2.1L7 14.5V11" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round" />
              </svg>
              <span>{hand === "left" ? "Left hand" : "Right hand"}</span>
            </button>
          ))}
        </div>
        <p className="hand-foot">Change it anytime: tool button, then ···</p>
      </Floating>
    </div>
  );
}
