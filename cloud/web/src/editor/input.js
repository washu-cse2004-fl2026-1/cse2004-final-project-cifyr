// Who a pointer is (InkGestureSession / PagedNotebookCanvasContainerView rules, mapped to Pointer Events): the
// Pencil writes; fingers scroll, zoom and tap once a Pencil has been seen; a mouse writes on a desktop.

export const palmRadius = 42;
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

// A finished multi-touch: one finger taps, three undo, four redo.
export function touchTap({ fingers, duration, travel }) {
  if (duration > tapTime || travel > tapSlop) return null;
  if (fingers === 1) return "tap";
  if (fingers === 3) return "undo";
  if (fingers === 4) return "redo";
  return null;
}

// The keyboard's shortcuts in the editor.
export function shortcut(event) {
  const mod = event.metaKey || event.ctrlKey;
  if (!mod) return event.key === "Escape" ? "escape" : null;
  const key = event.key.toLowerCase();
  if (key === "z") return event.shiftKey ? "redo" : "undo";
  if (key === "y" && event.ctrlKey) return "redo";
  if (key === "k") return "index";
  if (key === "0") return "quickNotes";
  return null;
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
