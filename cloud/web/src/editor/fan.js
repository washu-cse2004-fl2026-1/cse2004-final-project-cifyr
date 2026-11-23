// IslandInkFan (IslandInkFan.swift): inks then, past a gap, the two tools not in hand, fanned toward the middle of
// the chrome area; turned up to 72 degrees and pushed out up to 72 points when a corner crowds it.

import { fanInks } from "../graphite/palette.js";

export const fanRadius = 120;
export const fanSwatch = 40;
export const fanSpacing = Math.PI / 8.5;
export const fanGroupGap = fanSpacing * 0.6;
export const fanDeadZone = 38;

export function fanTools(active) {
  switch (active) {
    case "highlighter": return ["pen", "eraser"];
    case "eraser": return ["pen", "highlighter"];
    case "lasso": return ["pen", "eraser"];
    default: return ["highlighter", "eraser"];
  }
}

export function makeFan(center, area, activeTool = "pen") {
  const slots = [...fanInks.map((ink) => ({ kind: "ink", ink })), ...fanTools(activeTool).map((tool) => ({ kind: "tool", tool }))];
  const midX = area.x + area.width / 2, midY = area.y + area.height / 2;
  const dx = midX - center.x, dy = midY - center.y;
  const facing = dx === 0 && dy === 0 ? 0 : Math.atan2(dy, dx);
  const inkCount = fanInks.length, count = slots.length;
  const chord = 2 * fanRadius * Math.sin(fanSpacing / 2);
  const half = fanSwatch / 2;
  const bounds = { minX: area.x + half, minY: area.y + half, maxX: area.x + area.width - half, maxY: area.y + area.height - half };
  const layout = (radius, turn) => {
    const spacing = 2 * Math.asin(Math.min(1, chord / (2 * radius)));
    const gap = spacing * (fanGroupGap / fanSpacing);
    const span = spacing * (count - 1) + gap;
    const first = facing + turn - span / 2;
    return { spacing, angles: slots.map((_, i) => first + spacing * i + (i >= inkCount ? gap : 0)) };
  };
  const fits = (angles, radius) => angles.every((a) => {
    const x = center.x + radius * Math.cos(a), y = center.y + radius * Math.sin(a);
    return x >= bounds.minX && x <= bounds.maxX && y >= bounds.minY && y <= bounds.maxY;
  });
  const turns = [0];
  for (let step = 1; step <= 18; step++) turns.push((step * Math.PI) / 45, (-step * Math.PI) / 45);
  let chosen = { radius: fanRadius, ...layout(fanRadius, 0) };
  search: for (let growth = 0; growth <= 6; growth++) {
    const radius = fanRadius + growth * 12;
    for (const turn of turns) {
      const candidate = layout(radius, turn);
      if (fits(candidate.angles, radius)) {
        chosen = { radius, ...candidate };
        break search;
      }
    }
  }
  return { center, slots, radius: chosen.radius, spacing: chosen.spacing, angles: chosen.angles, highlighted: null };
}

export const fanPosition = (fan, i) => ({ x: fan.center.x + fan.radius * Math.cos(fan.angles[i]), y: fan.center.y + fan.radius * Math.sin(fan.angles[i]) });

const angleGap = (a, b) => {
  const d = Math.abs(a - b) % (2 * Math.PI);
  return Math.min(d, 2 * Math.PI - d);
};

export function fanIndexAt(fan, point) {
  const dx = point.x - fan.center.x, dy = point.y - fan.center.y;
  if (Math.hypot(dx, dy) < fanDeadZone) return null;
  const angle = Math.atan2(dy, dx);
  let nearest = null;
  fan.angles.forEach((a, i) => {
    if (nearest === null || angleGap(a, angle) < angleGap(fan.angles[nearest], angle)) nearest = i;
  });
  return nearest !== null && angleGap(fan.angles[nearest], angle) <= fan.spacing * 0.75 ? nearest : null;
}

// Where a bubble sketches in from: the side facing the button.
export function revealEdge(fan, i) {
  const a = fan.angles[i];
  if (Math.abs(Math.cos(a)) >= Math.abs(Math.sin(a))) return Math.cos(a) > 0 ? "leading" : "trailing";
  return Math.sin(a) > 0 ? "top" : "bottom";
}

// InkGestureOverlay.menuBeside / menuPosition / menuLimit, for the drawn ink menu.
export function menuBeside(anchor, size, viewport, islandVertical) {
  const nearTop = !islandVertical && anchor.y + anchor.height / 2 < viewport.height / 2;
  if (!islandVertical) {
    const x = Math.min(Math.max(anchor.x + anchor.width / 2, size.width / 2 + 16), Math.max(size.width / 2 + 16, viewport.width - size.width / 2 - 16));
    const y = nearTop ? anchor.y + anchor.height + 17 + size.height / 2 : anchor.y - 17 - size.height / 2;
    return { x, y };
  }
  const onLeft = anchor.x + anchor.width / 2 < viewport.width / 2;
  const x = onLeft ? anchor.x + anchor.width + 17 + size.width / 2 : anchor.x - 17 - size.width / 2;
  const midY = anchor.y + anchor.height / 2;
  const y = Math.min(Math.max(midY, 90 + size.height / 2), Math.max(90 + size.height / 2, viewport.height - size.height / 2 - 24));
  return { x, y };
}

export function menuNear(anchor, size, viewport, lefty) {
  const minX = size.width / 2 + (lefty ? 16 : 82);
  const maxX = viewport.width - size.width / 2 - (lefty ? 82 : 16);
  const x = Math.min(Math.max(anchor.x + anchor.width / 2, minX), Math.max(minX, maxX));
  const above = anchor.y - 14 - size.height / 2;
  const y = above - size.height / 2 >= 90 ? above : Math.min(anchor.y + anchor.height + 14 + size.height / 2, viewport.height - size.height / 2 - 24);
  return { x, y };
}

export function menuLimit(anchor, beside, islandVertical, viewport) {
  const fullHeight = viewport.height - 90 - 24;
  if (!beside) return { width: Math.max(0, viewport.width - 16 - 82), height: Math.max(0, fullHeight) };
  if (islandVertical) {
    const onLeft = anchor.x + anchor.width / 2 < viewport.width / 2;
    const width = onLeft ? viewport.width - (anchor.x + anchor.width) - 17 - 16 : anchor.x - 17 - 16;
    return { width: Math.max(0, width), height: Math.max(0, fullHeight) };
  }
  const nearTop = anchor.y + anchor.height / 2 < viewport.height / 2;
  const height = nearTop ? viewport.height - (anchor.y + anchor.height) - 17 - 24 : anchor.y - 17 - 24;
  return { width: Math.max(0, viewport.width - 32), height: Math.max(0, height) };
}

// The island's center on its edge (NotebookEditorView.islandCenter), and where a throw lands.
export function islandCenter(area, size, edge, along) {
  const hw = size.width / 2, hh = size.height / 2;
  if (edge === "left" || edge === "right") {
    const y = Math.min(Math.max(area.height * along, hh), Math.max(hh, area.height - hh));
    return { x: edge === "left" ? hw : area.width - hw, y };
  }
  const x = Math.min(Math.max(area.width * along, hw), Math.max(hw, area.width - hw));
  return { x, y: edge === "top" ? hh : area.height - hh };
}

export function throwIsland(landing, area) {
  const distances = [["left", landing.x], ["right", area.width - landing.x], ["top", landing.y], ["bottom", area.height - landing.y]];
  const edge = distances.reduce((best, d) => (d[1] < best[1] ? d : best))[0];
  const vertical = edge === "left" || edge === "right";
  const along = vertical ? landing.y / Math.max(area.height, 1) : landing.x / Math.max(area.width, 1);
  return { edge, along: Math.min(Math.max(along, 0.08), 0.92) };
}
