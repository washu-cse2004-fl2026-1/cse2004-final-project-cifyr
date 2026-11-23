// Etch/Sync/InkMerge.swift in the browser: pages merge stroke by stroke. Every stroke either side added is kept, and
// a stroke either side erased since the last sync goes on both. Stroke ids last through saving and syncing.

import { sortedJSON } from "./json.js";

/** @typedef {import("./ink.js").InkStroke} InkStroke */

// What a stroke looks like: a pixel eraser keeps the id and changes the mask, and a move changes the transform, so
// both show as an edit.
/** @param {InkStroke} stroke */
export function fingerprint(stroke) {
  return sortedJSON([stroke.points, stroke.transform ?? null, stroke.mask ?? null]);
}

/** @param {InkStroke[]} strokes @returns {Record<string, string>} */
export function fingerprints(strokes) {
  const out = {};
  for (const stroke of strokes) if (!(stroke.id in out)) out[stroke.id] = fingerprint(stroke);
  return out;
}

const byID = (strokes) => {
  const map = new Map();
  for (const stroke of strokes) if (!map.has(stroke.id)) map.set(stroke.id, stroke);
  return map;
};

/**
 * `base`: each stroke's fingerprint as both sides had it at the last sync; null when unknown (then nothing counts
 * as erased).
 * @param {Record<string, string> | null} baseMap @param {InkStroke[]} local @param {InkStroke[]} remote
 * @returns {{ strokes: InkStroke[], erased: number }}
 */
export function mergeInk(baseMap, local, remote) {
  const base = baseMap ?? {};
  const localByID = byID(local);
  const remoteByID = byID(remote);
  const changed = (stroke) => base[stroke.id] !== fingerprint(stroke);

  const kept = new Map();
  let erased = 0;
  for (const [id, mine] of localByID) {
    const theirs = remoteByID.get(id);
    if (theirs) {
      // Both have it: whichever side changed it wins, this side when both did.
      kept.set(id, !changed(mine) && changed(theirs) ? theirs : mine);
    } else if (!(id in base) || changed(mine)) {
      kept.set(id, mine);
    } else {
      erased++;
    }
  }
  for (const [id, theirs] of remoteByID) {
    if (localByID.has(id)) continue;
    if (!(id in base) || changed(theirs)) kept.set(id, theirs);
    else erased++;
  }

  // This side's order, with the other side's new strokes after the stroke they followed there.
  const order = [...localByID.keys()].filter((id) => kept.has(id));
  const placed = new Set(order);
  const remoteOrder = [...remoteByID.keys()];
  remoteOrder.forEach((id, index) => {
    if (!kept.has(id) || placed.has(id)) return;
    let anchor;
    for (let i = index - 1; i >= 0; i--) if (placed.has(remoteOrder[i])) { anchor = remoteOrder[i]; break; }
    const position = anchor === undefined ? order.length : order.indexOf(anchor) + 1;
    order.splice(position, 0, id);
    placed.add(id);
  });
  const strokes = order.map((id) => kept.get(id));
  console.info("merged ink", { local: local.length, remote: remote.length, kept: strokes.length, erased });
  return { strokes, erased };
}

/**
 * Undo and redo put back only what the step changed, so strokes the other side wrote since stay. `target` is what
 * the step goes back (or forward) to, `source` what it left.
 * @param {InkStroke[]} target @param {InkStroke[]} source @param {InkStroke[]} current @returns {InkStroke[]}
 */
export function replay(target, source, current) {
  const targetByID = byID(target);
  const sourceIDs = new Set(source.map((s) => s.id));
  const dropped = new Set([...sourceIDs].filter((id) => !targetByID.has(id)));
  const strokes = current
    .filter((stroke) => !dropped.has(stroke.id))
    .map((stroke) => (sourceIDs.has(stroke.id) ? (targetByID.get(stroke.id) ?? stroke) : stroke));
  const present = new Set(strokes.map((s) => s.id));
  const targetOrder = target.map((s) => s.id);
  targetOrder.forEach((id, index) => {
    if (present.has(id)) return;
    const stroke = targetByID.get(id);
    if (!stroke) return;
    let anchor;
    for (let i = index - 1; i >= 0; i--) if (present.has(targetOrder[i])) { anchor = targetOrder[i]; break; }
    const position = anchor === undefined ? 0 : strokes.findIndex((s) => s.id === anchor) + 1;
    strokes.splice(position, 0, stroke);
    present.add(id);
  });
  return strokes;
}

// Same strokes in the same order with the same looks: nothing to save.
export function sameInk(a, b) {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i] && (a[i].id !== b[i].id || fingerprint(a[i]) !== fingerprint(b[i]))) return false;
  }
  return true;
}
