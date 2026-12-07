// Who a pointer is (InkGestureSession / PagedNotebookCanvasContainerView rules, mapped to Pointer Events): the
// Pencil writes; fingers scroll, zoom and tap once a Pencil has been seen; a mouse writes on a desktop.

export const palmRadius = 42;

// Once a Pencil has been used in this tab, fingers navigate in every notebook, not just the one it wrote in.
export const pens = { seen: false };
export function resetPens() {
  pens.seen = false;
}
export const tapSlop = 10;
export const tapTime = 350;

// "write" or "navigate" for a pointer going down. On a phone the finger is the pen; a second finger scrolls.
export function pointerRole({ pointerType, button = 0, width = 1, height = 1 }, { penSeen, fingerWrites = false, readOnly = false, touchesDown = 0 }) {
  if (pointerType === "mouse" && button !== 0) return "navigate";
  if (readOnly) return "navigate";
  if (pointerType === "pen") return "write";
  if (fingerWrites && pointerType === "touch") return touchesDown === 0 ? "write" : "navigate";
  if (pointerType === "touch") {
    if (Math.max(width, height) > palmRadius * 2) return "ignore";
    return penSeen || touchesDown > 0 ? "navigate" : "write";
  }
  return "write";
}

// A finished multi-touch: one finger taps, two undo, three redo, as on the iPad. Two fingers resting longer are a
// pinch that didn't move, so that undo has to be quick.
export const twoFingerUndoTime = 300;

export function touchTap({ fingers, duration, travel }) {
  if (duration > tapTime || travel > tapSlop) return null;
  if (fingers === 1) return "tap";
  if (fingers === 2) return duration <= twoFingerUndoTime ? "undo" : null;
  if (fingers === 3) return "redo";
  return null;
}

// The keyboard's shortcuts in the editor. Quick Notes is Shift-Cmd/Ctrl-0: Cmd/Ctrl-0 alone is the browser's zoom reset.
export function shortcut(event) {
  const mod = event.metaKey || event.ctrlKey;
  if (!mod) {
    if (event.key === "Escape") return "escape";
    if (event.key === "Delete" || event.key === "Backspace") return "delete";
    return null;
  }
  const key = (event.key ?? "").toLowerCase();
  if (key === "z") return event.shiftKey ? "redo" : "undo";
  if (key === "y" && event.ctrlKey) return "redo";
  if (key === "k") return "index";
  if (event.shiftKey && (event.code === "Digit0" || key === "0" || key === ")")) return "quickNotes";
  if (event.shiftKey || event.altKey) return null;
  if (key === "c") return "copy";
  if (key === "v") return "paste";
  if (key === "d") return "duplicate";
  return null;
}

// The Quick Notes shortcut as the keyboard labels it.
export const quickNotesLabel = (key) => (key === "⌘" ? "⌘⇧0" : `${key}Shift 0`);

// Hold to snap is for something held still on purpose: the Pencil, or the finger where it's the pen (a phone). A
// mouse or trackpad pauses all the time.
export function holdArms(pointerType, { fingerWrites = false } = {}) {
  return pointerType === "pen" || (fingerWrites && pointerType === "touch");
}

// Palm rejection: while a pen is down, and a moment after it lifts, a touch is the hand resting.
export const palmAfterPen = 300;
export function isPalm(pointerType, { penDown, penUpAt = -Infinity, now }) {
  return pointerType === "touch" && (penDown || now - penUpAt < palmAfterPen);
}

// A ctrl/cmd-wheel (a Chrome trackpad pinch, or a mouse wheel) as a zoom factor: lines and pages read as pixels, and
// one event never jumps more than about 35%.
export function wheelZoom(event, pageHeight = 800) {
  const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? pageHeight : 1;
  const step = Math.max(-0.3, Math.min(0.3, event.deltaY * unit * 0.01));
  return Math.exp(-step);
}

// A pen's first samples can come with pressure 0 before the digitizer reads it; they take the first real reading
// instead of drawing at full width.
export function carryPressure(points, reading) {
  for (const point of points) {
    if (!point.unpressed) continue;
    point.force = reading.force;
    point.width = reading.width;
    delete point.unpressed;
  }
}

// iPad and iPhone rule: a tap-sized mark (under 4 points of travel, under 0.3 s) made while an offer, the menu or a
// selection waits for a tap, or within half a second of a tap that was answered, is that tap, not ink.
export const tapTravel = 4;
export const tapMarkTime = 300;
export const tapFollowTime = 500;

export function markIsTap({ travel, duration, waiting, sinceHandledTap = Infinity }) {
  if (travel >= tapTravel || duration > tapMarkTime) return false;
  return !!waiting || sinceHandledTap < tapFollowTime;
}

// The shortcut key as the keyboard labels it: ⌘ on a Mac (and iPad), Ctrl elsewhere.
export function shortcutKey(platform = typeof navigator === "undefined" ? "" : navigator.userAgentData?.platform ?? navigator.platform ?? "") {
  return /mac|iphone|ipad|ipod/i.test(platform) ? "⌘" : "Ctrl ";
}
