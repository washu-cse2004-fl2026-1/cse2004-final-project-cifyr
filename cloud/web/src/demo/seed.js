// What the demo opens on: Quick Notes with a page that says, in Etch's hand, what to try first.

import { inkPage, makeStroke, serializeInk } from "../ink.js";
import { layText, linePitch, textPaths, timedPoints } from "../editor/handwriting.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../library.js";
import { penPointSize } from "../editor/inkRender.js";
import { defaultPenWidth } from "../editor/tools.js";

export const welcomeLines = [
  "This is the Etch demo. It all stays in this browser.",
  "",
  "Write anywhere with the mouse, a finger or a pen.",
  "Draw a loop around ink, then drag it to move it.",
  "Scribble back and forth over a word to erase it.",
  "Draw a rough box and hold still: it snaps square.",
  "Draw a long flat line in open space, tap it: menu.",
  "Lift the folded corner, top right, for notebooks.",
  "Tap Aa and type:  define photosynthesis",
];

const graphite = [0.227, 0.227, 0.227, 1];
const blue = [0.243, 0.373, 0.549, 1];

// Each line from `left`, wrapping at `right`, a line pitch apart; the last line, the thing to type, in blue.
export function welcomeStrokes({ left = 130, top = 240, xHeight = 24, right = 1420 } = {}) {
  const width = penPointSize(defaultPenWidth);
  const strokes = [];
  let baseline = top;
  welcomeLines.forEach((line, i) => {
    if (line) {
      const laid = layText(line, { left, right, baseline, bottom: Infinity, xHeight });
      const color = i === welcomeLines.length - 1 ? blue : graphite;
      for (const points of timedPoints(textPaths(laid), { width })) {
        strokes.push(makeStroke({ ink: "pen", color, points, seed: (i + 1) * 7919 }));
      }
      baseline += laid.lines * linePitch * xHeight;
    } else {
      baseline += linePitch * xHeight * 0.6;
    }
  });
  return strokes;
}

/** @returns {[string, string][]} library path and body for each file */
export function demoLibrary() {
  const doc = makeNotebookDocument("Quick Notes", { paper: "dotted", isQuickNote: true });
  const page = doc.notebook.pages[0];
  return [
    [paths.notebook(doc.notebook.id), encodeNotebookDocument(doc)],
    [paths.ink(doc.notebook.id, page.id), serializeInk(inkPage(welcomeStrokes()))],
  ];
}
