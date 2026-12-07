// Where pages sit and how the view scrolls and zooms over them (NotebookCanvasLayout.swift and the UIScrollView
// settings in PagedNotebookCanvasContainerView): pages stacked 20 apart from y 36, 14 on each side, fit zoom
// min(1, (W-28)/pageW, (H-28)/pageH), zoom from 0.3 x fit to max(3, fit). A canvas is one endless page, 0.25 to 4.

export const pageGap = 20;
export const pageTop = 36;
export const pageBottom = 36;
export const sideInset = 14;
export const overviewZoom = 0.3;
export const canvasZoom = { min: 0.25, max: 4 };
export const defaultPageSize = { width: 1536, height: 2048 };

export function pageSize(page) {
  const s = page?.size;
  if (Array.isArray(s) && s.length === 2) return { width: s[0], height: s[1] };
  if (s && s.width > 0 && s.height > 0) return { width: s.width, height: s.height };
  return defaultPageSize;
}

// Each page's frame in content points, and the content's size.
export function layoutPages(pages) {
  const widest = pages.reduce((w, p) => Math.max(w, pageSize(p).width), defaultPageSize.width);
  const width = widest + 2 * sideInset;
  let y = pageTop;
  const frames = pages.map((page) => {
    const size = pageSize(page);
    const frame = { id: page.id, x: (width - size.width) / 2, y, width: size.width, height: size.height };
    y += size.height + pageGap;
    return frame;
  });
  const height = (frames.length ? y - pageGap : pageTop) + pageBottom;
  return { frames, width, height };
}

export function fitZoom(viewW, viewH, page = defaultPageSize) {
  if (!(viewW > 0 && viewH > 0)) return 0.5;
  return Math.min(1, (viewW - 28) / page.width, (viewH - 28) / page.height);
}

export function zoomLimits(mode, fit) {
  if (mode === "canvas") return canvasZoom;
  return { min: fit * overviewZoom, max: Math.max(3, fit) };
}

// Keeps the content on screen: centered when narrower than the view, otherwise inside its edges.
export function clampView(view, content, viewW, viewH, mode = "pages") {
  if (mode === "canvas") return view;
  const cw = content.width * view.zoom, ch = content.height * view.zoom;
  const tx = cw <= viewW ? (viewW - cw) / 2 : Math.min(0, Math.max(viewW - cw, view.tx));
  // Shorter than the view (a phone fitting a page to its width), the pages sit in the middle of it.
  const ty = ch <= viewH ? (viewH - ch) / 2 : Math.min(0, Math.max(viewH - ch, view.ty));
  return { zoom: view.zoom, tx, ty };
}

// Zoom to `zoom` keeping the content point under screen point (sx, sy) where it is.
export function zoomAbout(view, zoom, sx, sy) {
  const cx = (sx - view.tx) / view.zoom, cy = (sy - view.ty) / view.zoom;
  return { zoom, tx: sx - cx * zoom, ty: sy - cy * zoom };
}

export const toContent = (view, sx, sy) => ({ x: (sx - view.tx) / view.zoom, y: (sy - view.ty) / view.zoom });
export const toScreen = (view, x, y) => ({ x: x * view.zoom + view.tx, y: y * view.zoom + view.ty });

// The page under a content point, with the point in that page's own coordinates.
export function pageAt(frames, x, y, slop = 0) {
  for (const f of frames) {
    if (x >= f.x - slop && x <= f.x + f.width + slop && y >= f.y - slop && y <= f.y + f.height + slop) {
      return { frame: f, point: { x: x - f.x, y: y - f.y } };
    }
  }
  return null;
}

// The page most of the view is on.
export function activePage(frames, view, viewH) {
  const top = -view.ty / view.zoom, bottom = (viewH - view.ty) / view.zoom;
  let best = null, bestCover = -1;
  for (const f of frames) {
    const cover = Math.min(bottom, f.y + f.height) - Math.max(top, f.y);
    if (cover > bestCover) { best = f; bestCover = cover; }
  }
  return best;
}

// The pages within `margin` screens of the view, for rendering.
export function visibleFrames(frames, view, viewW, viewH, margin = 0.5) {
  const pad = viewH * margin;
  const top = (-view.ty - pad) / view.zoom, bottom = (viewH - view.ty + pad) / view.zoom;
  return frames.filter((f) => f.y + f.height >= top && f.y <= bottom);
}

// A pinch released close to fit settles on fit (0.9 to 1.06 of it), as the iPad does.
export function settleZoom(zoom, fit) {
  return zoom >= fit * 0.9 && zoom <= fit * 1.06 ? fit : zoom;
}

// The view that shows a canvas's ink with a 64 point margin, or the origin area when there's none.
export function recenterView(bounds, viewW, viewH) {
  if (!bounds || bounds.width <= 0 || bounds.height <= 0) return { zoom: 1, tx: viewW / 2 - 400, ty: 80 };
  const margin = 64;
  const zoom = Math.min(canvasZoom.max, Math.max(canvasZoom.min, Math.min((viewW - 2 * margin) / bounds.width, (viewH - 2 * margin) / bounds.height, 1.5)));
  const cx = bounds.x + bounds.width / 2, cy = bounds.y + bounds.height / 2;
  return { zoom, tx: viewW / 2 - cx * zoom, ty: viewH / 2 - cy * zoom };
}
