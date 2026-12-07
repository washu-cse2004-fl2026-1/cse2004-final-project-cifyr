// InkToolState (DrawingToolState.swift): the tool in hand, the one before it, the ink, one recent ink and the pen
// width, remembered across visits under the iPad's own key names.

import { colorNamed, palette } from "../graphite/palette.js";
import { markerPointSize, penPointSize } from "./inkRender.js";

export const defaultPenWidth = 3.5;
export const highlighterAlpha = 0.45;
export const highlighterScale = 3.5;
export const toolTitles = { pen: "Pen", highlighter: "Highlighter", eraser: "Eraser", lasso: "Lasso" };
export const toolIcons = { pen: "pencil", lasso: "pencil", highlighter: "highlighter", eraser: "eraser" };

const store = () => {
  try {
    return typeof localStorage === "undefined" ? null : localStorage;
  } catch {
    return null;
  }
};

const read = (key) => store()?.getItem(`etch.${key}`) ?? null;
const write = (key, value) => {
  try {
    store()?.setItem(`etch.${key}`, value);
  } catch (err) {
    console.error("couldn't remember a setting", { key, err });
  }
};

export function loadTools() {
  const index = Number(read("favoriteColorIndex") ?? 0) || 0;
  const ink = colorNamed(read("inkColor") ?? "") ?? palette[index % palette.length];
  let recent = [];
  try {
    recent = (JSON.parse(read("recentInkColors") ?? "[]") ?? []).map(colorNamed).filter(Boolean).slice(0, 1);
  } catch {
    recent = [];
  }
  const width = Number(read("penWidth"));
  return { tool: "pen", previousTool: "pen", ink, recent, penWidth: width > 0 ? width : defaultPenWidth };
}

export function withInk(state, ink) {
  write("inkColor", ink.key);
  const index = palette.findIndex((c) => c.key === ink.key);
  if (index >= 0) write("favoriteColorIndex", String(index));
  let recent = state.recent;
  if (index < 0 && recent[0]?.key !== ink.key) {
    recent = [ink];
    write("recentInkColors", JSON.stringify(recent.map((c) => c.key)));
  }
  return { ...state, ink, recent };
}

export function withTool(state, tool) {
  if (tool === state.tool) return state;
  return { ...state, previousTool: state.tool, tool };
}

export function withWidth(state, penWidth) {
  write("penWidth", String(penWidth));
  return { ...state, penWidth };
}

// The ink a new stroke gets with this tool, and the point size PencilKit would store for its width.
export function strokeStyle(state) {
  const rgb = [state.ink.red, state.ink.green, state.ink.blue];
  if (state.tool === "highlighter") return { ink: "marker", color: [...rgb, highlighterAlpha], width: markerPointSize(state.penWidth * highlighterScale) };
  return { ink: "pen", color: [...rgb, 1], width: penPointSize(state.penWidth) };
}

// A Pencil pressed harder stores a slightly larger point, as the iPad's do (up to about 1.2 times the lightest).
export function pressedSize(size, force, ink) {
  if (ink !== "pen") return size;
  return Math.round(size * (1 + 0.2 * Math.min(1, Math.max(0, force - 1))) * 100) / 100;
}

export const setting = { read, write };
