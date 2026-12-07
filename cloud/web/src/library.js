// The library's JSON as the iPad writes it (Etch/Models/LibraryModels.swift, Etch/Sync/SyncModels.swift): sorted keys,
// uppercase UUIDs, ISO 8601 dates in whole seconds. Anything written here must decode with the iPad's JSONDecoder.

import { newID } from "./ink.js";
import { isoDate, sortedJSON } from "./json.js";

export { isoDate, sortedJSON };

export const defaultPageSize = { width: 1536, height: 2048 };
export const webDeviceName = "Etch on the web";

export const paths = {
  folder: (id) => `folders/${id}.json`,
  notebook: (id) => `notebooks/${id}/notebook.json`,
  drawing: (notebookID, pageID) => `notebooks/${notebookID}/drawings/${pageID}.drawing`,
  ink: (notebookID, pageID) => `notebooks/${notebookID}/drawings/${pageID}.ink.json`,
  asset: (notebookID, filename) => `notebooks/${notebookID}/assets/${filename}`,
};

const folderPath = /^folders\/([0-9A-Fa-f-]+)\.json$/;
const notebookPath = /^notebooks\/([0-9A-Fa-f-]+)\/notebook\.json$/;
const tombstonePath = /^tombstones\/(folder|notebook)-([0-9A-Fa-f-]+)\.json$/;
const pageFilePath = /^notebooks\/([0-9A-Fa-f-]+)\/drawings\/([0-9A-Fa-f-]+)\.(drawing|ink\.json)$/;

export function classifyPath(path) {
  let m = folderPath.exec(path);
  if (m) return { kind: "folder", id: m[1].toUpperCase() };
  m = notebookPath.exec(path);
  if (m) return { kind: "notebook", id: m[1].toUpperCase() };
  m = tombstonePath.exec(path);
  if (m) return { kind: "tombstone", of: m[1], id: m[2].toUpperCase() };
  m = pageFilePath.exec(path);
  if (m) return { kind: m[3] === "drawing" ? "drawing" : "ink", notebookID: m[1].toUpperCase(), pageID: m[2].toUpperCase() };
  return { kind: "other" };
}

// Swift encodes a [UUID: Date] as [uuid, date, uuid, date, ...]; a keyed object is accepted too.
export function deletedIDsOf(raw) {
  const out = {};
  if (Array.isArray(raw)) {
    for (let i = 0; i + 1 < raw.length; i += 2) if (typeof raw[i] === "string") out[raw[i].toUpperCase()] = raw[i + 1];
  } else if (raw && typeof raw === "object") {
    for (const [k, v] of Object.entries(raw)) out[k.toUpperCase()] = v;
  }
  return out;
}

export function encodeDeletedIDs(map) {
  return Object.keys(map).sort().flatMap((id) => [id, map[id]]);
}

export class LibraryFormatError extends Error {}

const need = (ok, message) => {
  if (!ok) throw new LibraryFormatError(message);
};

export function parseFolder(json, path = "a folder") {
  need(json && typeof json === "object", `${path} isn't a JSON object`);
  need(typeof json.id === "string" && typeof json.name === "string", `${path} has no id or name`);
  return json;
}

// A notebook.json, with the page list sorted by `order`; the raw document is kept so a rewrite keeps unknown keys.
export function parseNotebookDocument(json, path = "a notebook") {
  need(json && typeof json === "object" && json.notebook && typeof json.notebook === "object", `${path} has no notebook`);
  const notebook = json.notebook;
  need(typeof notebook.id === "string" && typeof notebook.name === "string", `${path} has no id or name`);
  need(Array.isArray(notebook.pages), `${path} has no page list`);
  for (const page of notebook.pages) need(page && typeof page.id === "string", `${path} has a page without an id`);
  return { raw: json, notebook, deletedIDs: deletedIDsOf(json.deletedIDs), savedBy: json.savedBy ?? "" };
}

export function encodeNotebookDocument(doc) {
  const { sharedFrom: _local, ...notebook } = doc.notebook;
  return sortedJSON({ ...doc.raw, notebook, deletedIDs: encodeDeletedIDs(doc.deletedIDs), savedBy: webDeviceName });
}

export function sortedPages(notebook, deletedIDs = {}) {
  return notebook.pages.filter((p) => !deletedIDs[p.id.toUpperCase()]).sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
}

// NotePage.make: every key the iPad's decoder requires.
export function makePage(order, { paper = "blank", size = defaultPageSize, now = new Date() } = {}) {
  const stamp = isoDate(now);
  return { id: newID(), title: `Page ${order + 1}`, order, paper, size: { ...size }, createdAt: stamp, updatedAt: stamp, images: [] };
}

// Notebook.make, wrapped as the RemoteNotebookDocument the sync engine reads.
export function makeNotebookDocument(name, { folderID, paper = "blank", isQuickNote = false, layoutMode = "pages", now = new Date() } = {}) {
  const stamp = isoDate(now);
  const notebook = {
    id: newID(),
    name,
    kind: "notebook",
    layoutMode,
    pages: [makePage(0, { paper, now })],
    isQuickNote,
    createdAt: stamp,
    updatedAt: stamp,
    isShared: false,
  };
  if (folderID) notebook.folderID = folderID;
  return { raw: {}, notebook, deletedIDs: {}, savedBy: webDeviceName };
}

// One page per PDF page (AppStore.pdfPages): each the PDF page's own size, the PDF behind it, numbered from `firstOrder`.
export function pdfPages(filename, sizes, { firstOrder = 0, now = new Date() } = {}) {
  return sizes.map((size, i) => ({ ...makePage(firstOrder + i, { size, now }), backgroundAsset: { kind: "pdf", filename, pageIndex: i } }));
}

// `doc` with `pages` after its last page, its updatedAt moved so the iPad's merge takes them.
export function withAppendedPages(doc, pages, now = new Date()) {
  return { ...doc, notebook: { ...doc.notebook, pages: [...doc.notebook.pages, ...pages], updatedAt: isoDate(now) } };
}

export function nextPageOrder(doc) {
  const pages = sortedPages(doc.notebook, doc.deletedIDs);
  const last = pages[pages.length - 1];
  return last ? (last.order ?? pages.length - 1) + 1 : 0;
}

// A page added at the end, with the notebook's updatedAt moved so the iPad's merge takes the change.
export function withAddedPage(doc, now = new Date()) {
  const pages = sortedPages(doc.notebook, doc.deletedIDs);
  const last = pages[pages.length - 1];
  const order = last ? (last.order ?? pages.length - 1) + 1 : 0;
  const page = makePage(order, { paper: last?.paper ?? "blank", size: last?.size ?? defaultPageSize, now });
  return { doc: { ...doc, notebook: { ...doc.notebook, pages: [...doc.notebook.pages, page], updatedAt: isoDate(now) } }, page };
}

const later = (a, b) => (Date.parse(a ?? 0) || 0) >= (Date.parse(b ?? 0) || 0);

// Two versions of one notebook.json, after a write replaced one this side hadn't read: every page either kept,
// pages deleted on purpose (deletedIDs) gone, and the newer copy of anything both have.
export function mergeNotebookDocuments(mine, theirs) {
  const deletedIDs = { ...theirs.deletedIDs };
  for (const [id, at] of Object.entries(mine.deletedIDs)) if (!deletedIDs[id] || later(at, deletedIDs[id])) deletedIDs[id] = at;
  const newer = later(mine.notebook.updatedAt, theirs.notebook.updatedAt) ? mine : theirs;
  const byID = new Map();
  for (const page of [...theirs.notebook.pages, ...mine.notebook.pages]) {
    const id = page.id.toUpperCase();
    if (deletedIDs[id]) continue;
    const seen = byID.get(id);
    if (!seen || later(page.updatedAt, seen.updatedAt)) byID.set(id, page);
  }
  const pages = [...byID.values()].sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
  const updatedAt = later(mine.notebook.updatedAt, theirs.notebook.updatedAt) ? mine.notebook.updatedAt : theirs.notebook.updatedAt;
  return { raw: { ...theirs.raw, ...mine.raw }, notebook: { ...newer.notebook, pages, updatedAt }, deletedIDs, savedBy: webDeviceName };
}

/**
 * The library as the listing and the JSON files read from it describe it, deleted things left out.
 * @param {{ files: { path: string, etag: string, writer?: string }[], docs: Map<string, any> }} input
 */
export function buildLibrary({ files, docs }) {
  const tombstoned = { folder: new Set(), notebook: new Set() };
  const pageFiles = new Map();
  for (const entry of files) {
    const info = classifyPath(entry.path);
    if (info.kind === "tombstone") tombstoned[info.of].add(info.id);
    if (info.kind === "drawing" || info.kind === "ink") {
      const key = `${info.notebookID}/${info.pageID}`;
      const seen = pageFiles.get(key) ?? {};
      seen[info.kind] = entry;
      pageFiles.set(key, seen);
    }
  }
  const folders = [];
  const notebooks = [];
  for (const entry of files) {
    const info = classifyPath(entry.path);
    const doc = docs.get(entry.path);
    if (!doc) continue;
    if (info.kind === "folder" && !tombstoned.folder.has(info.id)) folders.push(doc);
    if (info.kind === "notebook" && !tombstoned.notebook.has(info.id)) notebooks.push(doc);
  }
  folders.sort((a, b) => a.name.localeCompare(b.name));
  notebooks.sort((a, b) => a.notebook.name.localeCompare(b.notebook.name));
  return { folders, notebooks, pageFiles, tombstoned };
}

// Folders nested by parentID. A folder whose parent is missing (or a cycle) sits at the top rather than vanishing.
export function folderTree(folders, notebooks) {
  const byID = new Map(folders.map((f) => [f.id.toUpperCase(), { folder: f, children: [], notebooks: [] }]));
  const roots = [];
  const loose = [];
  for (const node of byID.values()) {
    const parentID = node.folder.parentID?.toUpperCase();
    let cyclic = false;
    for (let seen = new Set([node.folder.id.toUpperCase()]), up = parentID; up; up = byID.get(up)?.folder.parentID?.toUpperCase()) {
      if (seen.has(up)) { cyclic = true; break; }
      seen.add(up);
    }
    const parent = parentID && !cyclic ? byID.get(parentID) : undefined;
    (parent ? parent.children : roots).push(node);
  }
  for (const doc of notebooks) {
    const node = doc.notebook.folderID ? byID.get(doc.notebook.folderID.toUpperCase()) : undefined;
    (node ? node.notebooks : loose).push(doc);
  }
  const sort = (list) => {
    list.sort((a, b) => a.folder.name.localeCompare(b.folder.name));
    for (const node of list) sort(node.children);
  };
  sort(roots);
  return { roots, loose };
}

// Every notebook under a folder and its subfolders, for counts.
export function countNotebooks(node) {
  return node.notebooks.length + node.children.reduce((sum, child) => sum + countNotebooks(child), 0);
}

// NotebookFolder: what the iPad's decoder needs for a new section.
export function makeFolder(name, { parentID = null, now = new Date() } = {}) {
  const folder = { id: newID(), name, createdAt: isoDate(now) };
  if (parentID) folder.parentID = parentID;
  return folder;
}
