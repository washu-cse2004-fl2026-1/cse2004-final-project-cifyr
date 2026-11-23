// GraphitePalette and EtchTheme tokens, the ink palette and InkColorCatalog (Etch/Services/InkColorCatalog.swift).

export const graphite = {
  paper: "#F8F9F9",
  paperShade: "#E8EBEC",
  sheet: "#FBFCFC",
  graphite: "#3A3A3A",
  graphiteSoft: "#505357",
  faint: "#666B70",
  pencilBlue: "#3E5F8C",
  pencilRed: "#9A4431",
  eraserGhost: "#5F6266",
  wash: "rgba(240, 242, 243, 0.52)",
  tape: "rgba(217, 212, 196, 0.55)",
  fold: "#E6E8EA",
  shell: "#D3D7DA",
  line: "#D8DBDD",
  muted: "#808489",
  accentSoft: "#E3E9F1",
  pageEdge: "#B8BDC2",
};

// GraphiteInk: the chrome pencils.
export const graphiteInks = {
  graphite: { rgb: [0x3a, 0x3a, 0x3a], texture: [54, 54, 56], index: 0 },
  graphiteSoft: { rgb: [0x50, 0x53, 0x57], texture: [80, 83, 87], index: 1 },
  faint: { rgb: [0x66, 0x6b, 0x70], texture: [102, 107, 112], index: 2 },
  pencilBlue: { rgb: [0x3e, 0x5f, 0x8c], texture: [62, 95, 140], index: 3 },
  pencilRed: { rgb: [0x9a, 0x44, 0x31], texture: [154, 68, 49], index: 4 },
};

export const handFont = '"Architects Daughter", ui-rounded, system-ui, sans-serif';
export const systemFont = '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif';

const source = `
  alice blue:f0f8ff, antique white:faebd7, aqua:00ffff, aquamarine:7fffd4, azure:f0ffff, beige:f5f5dc, bisque:ffe4c4,
  blanched almond:ffebcd, blue violet:8a2be2, brown:a52a2a, burlywood:deb887, cadet blue:5f9ea0, chartreuse:7fff00,
  chocolate:d2691e, coral:ff7f50, cornflower blue:6495ed, cornsilk:fff8dc, crimson:dc143c, cyan:00ffff,
  dark blue:00008b, dark cyan:008b8b, dark goldenrod:b8860b, dark gray:a9a9a9, dark green:006400, dark khaki:bdb76b,
  dark magenta:8b008b, dark olive green:556b2f, dark orange:ff8c00, dark orchid:9932cc, dark red:8b0000,
  dark salmon:e9967a, dark sea green:8fbc8f, dark slate blue:483d8b, dark slate gray:2f4f4f, dark turquoise:00ced1,
  dark violet:9400d3, deep pink:ff1493, deep sky blue:00bfff, dim gray:696969, dodger blue:1e90ff, firebrick:b22222,
  floral white:fffaf0, forest green:228b22, fuchsia:ff00ff, gainsboro:dcdcdc, ghost white:f8f8ff, gold:ffd700,
  goldenrod:daa520, gray:808080, green:008000, green yellow:adff2f, honeydew:f0fff0, hot pink:ff69b4,
  indian red:cd5c5c, indigo:4b0082, ivory:fffff0, khaki:f0e68c, lavender:e6e6fa, lavender blush:fff0f5,
  lawn green:7cfc00, lemon chiffon:fffacd, light blue:add8e6, light coral:f08080, light cyan:e0ffff,
  light goldenrod yellow:fafad2, light gray:d3d3d3, light green:90ee90, light pink:ffb6c1, light salmon:ffa07a,
  light sea green:20b2aa, light sky blue:87cefa, light slate gray:778899, light steel blue:b0c4de,
  light yellow:ffffe0, lime:00ff00, lime green:32cd32, linen:faf0e6, magenta:ff00ff, maroon:800000,
  medium aquamarine:66cdaa, medium blue:0000cd, medium orchid:ba55d3, medium purple:9370db, medium sea green:3cb371,
  medium slate blue:7b68ee, medium spring green:00fa9a, medium turquoise:48d1cc, medium violet red:c71585,
  midnight blue:191970, mint cream:f5fffa, misty rose:ffe4e1, moccasin:ffe4b5, navajo white:ffdead, navy:000080,
  navy blue:000080, old lace:fdf5e6, olive:808000, olive drab:6b8e23, orange:ffa500, orange red:ff4500,
  orchid:da70d6, pale goldenrod:eee8aa, pale green:98fb98, pale turquoise:afeeee, pale violet red:db7093,
  papaya whip:ffefd5, peach puff:ffdab9, peru:cd853f, pink:ffc0cb, plum:dda0dd, powder blue:b0e0e6, purple:800080,
  rebecca purple:663399, rosy brown:bc8f8f, royal blue:4169e1, saddle brown:8b4513, salmon:fa8072,
  sandy brown:f4a460, sea green:2e8b57, seashell:fff5ee, sienna:a0522d, silver:c0c0c0, sky blue:87ceeb,
  slate blue:6a5acd, slate gray:708090, snow:fffafa, spring green:00ff7f, steel blue:4682b4, tan:d2b48c, teal:008080,
  thistle:d8bfd8, tomato:ff6347, turquoise:40e0d0, violet:ee82ee, wheat:f5deb3, white:ffffff, white smoke:f5f5f5,
  yellow:ffff00, yellow green:9acd32, amber:ffbf00, army green:4b5320, baby blue:89cff0, brick red:cb4154,
  burgundy:800020, charcoal:36454f, cobalt:0047ab, cream:fffdd0, emerald:50c878, hunter green:355e3b, jade:00a86b,
  kelly green:4cbb17, lilac:c8a2c8, mauve:e0b0ff, mint:3eb489, mustard:ffdb58, neon green:39ff14, periwinkle:ccccff,
  rose:ff007f, ruby:e0115f, sage:9caf88, sapphire:0f52ba, scarlet:ff2400, light purple:cbc3e3, dark purple:301934,
  dark pink:e75480, sea blue:006994
`;

const title = (name) => name.charAt(0).toUpperCase() + name.slice(1);
const named = (key, name, red, green, blue) => ({ key, name, red, green, blue, title: title(name) });

// The three palette inks are softer than their CSS namesakes so they read well on paper.
export const black = named("black", "black", 0.07, 0.07, 0.07);
export const red = named("red", "red", 0.76, 0.18, 0.16);
export const blue = named("blue", "blue", 0.12, 0.33, 0.72);
export const palette = [black, red, blue];

const colors = (() => {
  const table = new Map();
  for (const entry of source.split(",")) {
    const parts = entry.split(":");
    if (parts.length !== 2) continue;
    const value = parseInt(parts[1].trim(), 16);
    if (Number.isNaN(value)) continue;
    const name = parts[0].trim();
    const key = name.replace(/[^a-z]/gi, "");
    table.set(key, named(key, name, ((value >> 16) & 0xff) / 255, ((value >> 8) & 0xff) / 255, (value & 0xff) / 255));
  }
  for (const color of palette) table.set(color.key, color);
  return table;
})();

const distance = (c, r, g, b) => (c.red - r) ** 2 + (c.green - g) ** 2 + (c.blue - b) ** 2;

export function nearestName(r, g, b) {
  let best = null;
  for (const c of colors.values()) {
    if (!best) { best = c; continue; }
    const left = distance(c, r, g, b), right = distance(best, r, g, b);
    if (left < right || (left === right && (c.name.length < best.name.length || (c.name.length === best.name.length && c.name < best.name)))) best = c;
  }
  return best?.name ?? "ink";
}

export function fromHex(hex) {
  const digits = hex.toLowerCase();
  if (!/^#[0-9a-f]{6}$/.test(digits)) return null;
  const value = parseInt(digits.slice(1), 16);
  const r = ((value >> 16) & 0xff) / 255, g = ((value >> 8) & 0xff) / 255, b = (value & 0xff) / 255;
  return named(digits, nearestName(r, g, b), r, g, b);
}

// InkColorCatalog.color(named:): "#rrggbb", or a name with grey spelled either way.
export function colorNamed(text) {
  if (typeof text !== "string") return null;
  const hex = fromHex(text.trim());
  if (hex) return hex;
  const key = text.toLowerCase().replaceAll("grey", "gray").replace(/[^a-z]/g, "");
  return colors.get(key) ?? null;
}

// A color from RGB components (0...1), named as the iPad names a picked ink.
export function customColor(r, g, b) {
  const bytes = [r, g, b].map((v) => Math.round(Math.min(Math.max(v, 0), 1) * 255));
  const hex = `#${bytes.map((v) => v.toString(16).padStart(2, "0")).join("")}`;
  const known = palette.find((c) => Math.round(c.red * 255) === bytes[0] && Math.round(c.green * 255) === bytes[1] && Math.round(c.blue * 255) === bytes[2]);
  return known ?? fromHex(hex);
}

// The ink fan's and selection bar's inks, and folder colors (IslandInkFan.inks, LibraryModels inkChoices).
export const fanInks = [black, blue, red, colorNamed("forest green")];
export const folderInks = [...fanInks, ...["teal", "dark slate blue", "purple", "burgundy", "sienna", "dark olive green"].map(colorNamed)];

export const rgbOf = (c) => [c.red, c.green, c.blue];
export const cssOf = (c, alpha = 1) => `rgba(${Math.round(c.red * 255)}, ${Math.round(c.green * 255)}, ${Math.round(c.blue * 255)}, ${alpha})`;

// InkToolState.cycledColor: black, red, blue; a color outside them sits just before black.
export function cycledColor(current, step) {
  const index = palette.findIndex((c) => c.key === current?.key);
  const base = index >= 0 ? index : step > 0 ? -1 : 0;
  return palette[(((base + step) % palette.length) + palette.length) % palette.length];
}

// Shown in the status pill and the menu: "3.5 point".
export const widthLabel = (w) => (Number.isInteger(w) ? String(w) : w.toFixed(1));
export const inkWidths = [2, 3.5, 6, 12];

// Motion tokens (GraphiteMotion.swift).
export const motion = {
  sketch: { easing: "cubic-bezier(0.22, 0.75, 0.3, 1)", duration: 220 },
  quick: { easing: "cubic-bezier(0.22, 0.75, 0.3, 1)", duration: 140 },
  lift: { easing: "ease-out", duration: 140 },
  settle: { easing: "cubic-bezier(0.2, 0.7, 0.25, 1)", duration: 300 },
};
