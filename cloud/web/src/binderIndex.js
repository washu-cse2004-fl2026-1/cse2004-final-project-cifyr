// What the notebook switcher lists (Etch/Views/Library/BinderIndex.swift): one place at a time, the front, a
// section, or a search. Notebooks here are flat entries: { id, name, folderID, isQuickNote, layoutMode, pageCount,
// pdf, updatedAt, lastOpenedAt, isShared, sharedFrom: { ownerEmail, role } | null, target }.

export const recentLimit = 5;
export const searchLimit = 6;
export const looseTitle = "Loose sheets";
export const deletedTitle = "Recently deleted";
export const sharedTitle = "Shared with you";

const time = (value) => (typeof value === "number" ? value : Date.parse(value ?? 0) || 0);

export function isMoreRecent(a, b) {
  const left = time(a.lastOpenedAt ?? a.updatedAt), right = time(b.lastOpenedAt ?? b.updatedAt);
  return left === right ? a.id < b.id : left > right;
}

const byRecency = (a, b) => (isMoreRecent(a, b) ? -1 : isMoreRecent(b, a) ? 1 : 0);
const byName = (a, b) => a.name.localeCompare(b.name, undefined, { numeric: true, sensitivity: "base" });

export function folderPath(folders, id) {
  const byID = new Map(folders.map((f) => [f.id.toUpperCase(), f]));
  const names = [];
  const seen = new Set();
  for (let f = byID.get(id?.toUpperCase()); f && !seen.has(f.id); f = f.parentID ? byID.get(f.parentID.toUpperCase()) : null) {
    seen.add(f.id);
    names.unshift(f.name);
  }
  return names.join(" / ");
}

const folderExists = (library, id) => !!id && library.folders.some((f) => f.id.toUpperCase() === id.toUpperCase());
const sameID = (a, b) => !!a && !!b && a.toUpperCase() === b.toUpperCase();
const shelf = (library) => library.notebooks.filter((n) => !n.isQuickNote).sort(byRecency);
const looseNotebooks = (library) => shelf(library).filter((n) => !n.sharedFrom && !folderExists(library, n.folderID));
const countIn = (library, folderID) => library.notebooks.filter((n) => !n.isQuickNote && !n.sharedFrom && sameID(n.folderID, folderID)).length;

// The folder ink letters a notebook's or folder's name, inherited up the parent chain.
export function inkForFolder(library, folderID) {
  const byID = new Map(library.folders.map((f) => [f.id.toUpperCase(), f]));
  const seen = new Set();
  for (let f = folderID ? byID.get(folderID.toUpperCase()) : null; f && !seen.has(f.id); f = f.parentID ? byID.get(f.parentID.toUpperCase()) : null) {
    seen.add(f.id);
    if (f.inkKey) return f.inkKey;
  }
  return null;
}

export function simplified(text) {
  return text.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/[^\p{L}\p{N} ]/gu, "");
}

function needleOf(query) {
  const text = simplified(query);
  if (!text) return null;
  const parts = query.toLowerCase().split(" ").map(simplified).filter(Boolean);
  return { text, parts };
}

function keyOf(name, section) {
  const title = simplified(name);
  const initials = name.split(/[^\p{L}\p{N}]+/u).filter(Boolean).map((w) => w[0]).join("").toLowerCase();
  return { title, initials, haystack: (section ? `${simplified(section)} ` : "") + title };
}

function isSubsequence(needle, haystack) {
  const chars = [...needle.replaceAll(" ", "")];
  if (chars.length === 0) return true;
  let i = 0;
  for (const c of haystack) {
    if (c === chars[i]) i++;
    if (i === chars.length) return true;
  }
  return false;
}

function score(needle, key) {
  if (key.title.startsWith(needle.text)) return 400;
  if (key.title.includes(needle.text)) return 300;
  if (key.initials.startsWith(needle.text)) return 250;
  if (key.haystack.includes(needle.text)) return 200;
  if (!needle.parts.every((p) => isSubsequence(p, key.haystack)) || !isSubsequence(needle.parts.join(""), key.haystack)) return null;
  return 100;
}

export function matchScore(query, name, section = null) {
  const needle = needleOf(query);
  return needle ? score(needle, keyOf(name, section)) : null;
}

const nothing = (query) => [{ title: `Nothing called “${query}” yet`, rows: [{ kind: "newNamed", id: `new-named-${query}`, name: query }] }];

function search(query, library) {
  const needle = needleOf(query);
  if (!needle) return nothing(query);
  const notebooks = [];
  for (const n of library.notebooks) {
    const section = folderExists(library, n.folderID) ? folderPath(library.folders, n.folderID) : null;
    const s = score(needle, keyOf(n.name, section));
    if (s !== null) notebooks.push({ s, n });
  }
  notebooks.sort((a, b) => (a.s !== b.s ? b.s - a.s : byRecency(a.n, b.n)));
  const folders = [];
  for (const f of library.folders) {
    const s = score(needle, keyOf(f.name, null));
    if (s !== null) folders.push({ s, f });
  }
  folders.sort((a, b) => (a.s !== b.s ? b.s - a.s : byName(a.f, b.f)));
  const rows = [
    ...notebooks.map(({ n }) => (n.isQuickNote ? { kind: "quickNotes", id: `quick-${n.id}`, notebook: n } : { kind: "notebook", id: `notebook-${n.id}`, notebook: n })),
    ...folders.map(({ f }) => ({ kind: "folder", id: `folder-${f.id}`, folderID: f.id, title: folderPath(library.folders, f.id), count: countIn(library, f.id) })),
  ].slice(0, searchLimit);
  return rows.length ? [{ title: "Found", rows }] : nothing(query);
}

function front(library, current, deletedCount) {
  const groups = [];
  const quick = library.notebooks.find((n) => n.isQuickNote);
  const book = currentBook(library, current);
  const pinned = [];
  if (quick) pinned.push({ kind: "quickNotes", id: `quick-${quick.id}`, notebook: quick });
  if (book) pinned.push({ kind: "current", id: `current-${book.id}`, notebook: book });
  if (pinned.length) groups.push({ title: null, rows: pinned });
  const recent = shelf(library).filter((n) => n.lastOpenedAt && !sameID(n.id, current) && !sameID(n.id, book?.id)).slice(0, recentLimit);
  if (recent.length) groups.push({ title: "Recent", rows: recent.map((n) => ({ kind: "notebook", id: `notebook-${n.id}`, notebook: n })) });
  const shared = shelf(library).filter((n) => n.sharedFrom);
  if (shared.length) groups.push({ title: sharedTitle, rows: shared.map((n) => ({ kind: "notebook", id: `notebook-${n.id}`, notebook: n })) });
  const sections = library.folders
    .filter((f) => !f.parentID || !folderExists(library, f.parentID))
    .sort(byName)
    .map((f) => ({ kind: "folder", id: `folder-${f.id}`, folderID: f.id, title: f.name, count: countIn(library, f.id) }));
  const loose = looseNotebooks(library).length;
  if (loose > 0) sections.push({ kind: "folder", id: "folder-loose", folderID: null, title: looseTitle, count: loose });
  if (deletedCount > 0) sections.push({ kind: "recentlyDeleted", id: "recently-deleted", count: deletedCount });
  sections.push({ kind: "newNotebook", id: "new-loose", folderID: null });
  groups.push({ title: "Sections", rows: sections });
  return groups;
}

// The book being worked in, under Quick Notes (BinderIndex.currentBook): the open one, or from Quick Notes the last
// book opened, so a quick aside never loses the place in the textbook.
export function currentBook(library, current) {
  const open = library.notebooks.find((n) => sameID(n.id, current));
  if (!open) return null;
  if (!open.isQuickNote) return open;
  return shelf(library).find((n) => n.lastOpenedAt) ?? null;
}

function section(library, folderID) {
  if (!folderID) {
    return [{ title: "In this section", rows: [...looseNotebooks(library).map((n) => ({ kind: "notebook", id: `notebook-${n.id}`, notebook: n })), { kind: "newNotebook", id: "new-loose", folderID: null }] }];
  }
  const subfolders = library.folders
    .filter((f) => sameID(f.parentID, folderID))
    .sort(byName)
    .map((f) => ({ kind: "folder", id: `folder-${f.id}`, folderID: f.id, title: f.name, count: countIn(library, f.id) }));
  const notebooks = shelf(library).filter((n) => sameID(n.folderID, folderID) && !n.sharedFrom).map((n) => ({ kind: "notebook", id: `notebook-${n.id}`, notebook: n }));
  return [{ title: "In this section", rows: [...subfolders, ...notebooks, { kind: "newNotebook", id: `new-${folderID}`, folderID }] }];
}

// place: { kind: "front" } | { kind: "folder", folderID } | { kind: "deleted" }.
export function groups(library, { current = null, place = { kind: "front" }, query = "", deleted = [] } = {}) {
  const trimmed = query.trim();
  if (trimmed) return search(trimmed, library);
  if (place.kind === "folder") return section(library, place.folderID);
  if (place.kind === "deleted") {
    if (deleted.length === 0) return [{ title: "Nothing deleted in the last 30 days", rows: [] }];
    return [{ title: "Tap one to put it back", rows: deleted.map((d) => ({ kind: "deleted", id: `deleted-${d.id}`, deleted: d })) }];
  }
  return front(library, current, deleted.length);
}

export function placeTitle(place, library) {
  if (place.kind === "folder") return place.folderID ? folderPath(library.folders, place.folderID) : looseTitle;
  if (place.kind === "deleted") return deletedTitle;
  return null;
}

export function notebookDetail(notebook, library, { place = { kind: "front" }, query = "" } = {}) {
  const parts = [];
  if (notebook.sharedFrom) {
    parts.push(`from ${notebook.sharedFrom.ownerEmail?.split("@")[0] || "a friend"}`);
    if (notebook.sharedFrom.role === "view") parts.push("view");
    return parts.join(" · ");
  }
  if (notebook.isShared) parts.push("shared");
  if ((place.kind === "front" || query) && folderExists(library, notebook.folderID)) parts.push(folderPath(library.folders, notebook.folderID));
  if (notebook.layoutMode === "canvas") parts.push("canvas");
  else {
    if (notebook.pdf) parts.push("pdf");
    parts.push(notebook.pageCount === 1 ? "1 p" : `${notebook.pageCount} pp`);
  }
  return parts.join(" · ");
}

export function notebookIcon(notebook) {
  if (notebook.layoutMode === "canvas") return "canvas";
  return notebook.pdf ? "pdf" : "page";
}

export const countLabel = (count) => (count === 1 ? "1 notebook" : `${count} notebooks`);
