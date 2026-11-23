// The inks and colors the web offers: the iPad's pen and highlighter, a pencil, and its palette.

export const inks = {
  pen: { ink: "pen", width: 3.5, alpha: 1 },
  pencil: { ink: "pencil", width: 4, alpha: 1 },
  // The iPad's highlighter: a marker 3.5 times the pen's width at 45% ink.
  marker: { ink: "marker", width: 12.25, alpha: 0.45 },
};

// The iPad's three palette inks, then the Graphite pencils and a highlighter yellow.
export const palette = [
  { name: "black", rgb: [0.07, 0.07, 0.07] },
  { name: "blue", rgb: [0.12, 0.33, 0.72] },
  { name: "red", rgb: [0.76, 0.18, 0.16] },
  { name: "graphite", rgb: [0x3a / 255, 0x3a / 255, 0x3a / 255] },
  { name: "pencil blue", rgb: [0x3e / 255, 0x5f / 255, 0x8c / 255] },
  { name: "green", rgb: [0.18, 0.49, 0.25] },
  { name: "yellow", rgb: [1, 0.8, 0.1] },
];

export const tools = [
  { id: "pen", label: "Pen", icon: "pen", key: "p" },
  { id: "pencil", label: "Pencil", icon: "pencil", key: "n" },
  { id: "marker", label: "Marker", icon: "marker", key: "m" },
  { id: "eraser", label: "Eraser (removes whole strokes)", icon: "eraser", key: "e" },
];
