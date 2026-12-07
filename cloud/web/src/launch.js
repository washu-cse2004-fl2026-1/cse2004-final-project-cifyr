// Where the app opens and what the switcher lists: there is no home screen, so a launch goes to the notebook open
// last, else the one opened most recently, else Quick Notes (AppStore.launchNotebookID).

import { ownScope } from "./api.js";
import { folderPath } from "./binderIndex.js";
import { setting } from "./editor/tools.js";
import { routeKey as keyOf } from "./routes.js";

export const quickNotesName = "Quick Notes";

// The notebook a route names, as the library has it; null when it isn't there.
export function findTarget(state, target) {
  if (target.scope.kind === "shared") {
    const shared = state.shared.find((s) => s.scope.owner === target.scope.owner && s.scope.notebookID === target.notebookID);
    if (!shared?.doc) return null;
    return { doc: shared.doc, readOnly: shared.entry.role === "view", sharedBy: shared.entry.ownerEmail ?? "a friend", section: null };
  }
  const doc = state.notebooks.find((d) => d.notebook.id.toUpperCase() === target.notebookID);
  if (!doc) return null;
  const folderID = doc.notebook.folderID?.toUpperCase();
  const exists = folderID && state.folders.some((f) => f.id.toUpperCase() === folderID);
  return { doc, readOnly: false, sharedBy: null, section: exists ? folderPath(state.folders, folderID) : null };
}

// When each notebook was last opened in this browser (the iPad keeps lastOpenedAt per device too).
export function openedTimes() {
  try {
    return JSON.parse(setting.read("lastOpened") ?? "{}") ?? {};
  } catch {
    return {};
  }
}

export function markOpened(key) {
  const times = openedTimes();
  times[key] = Date.now();
  setting.write("lastOpened", JSON.stringify(times));
  setting.write("lastNotebook", key);
}

// The library as the switcher reads it: own notebooks, then those shared with this account.
export function switcherLibrary(state, times = openedTimes()) {
  const own = state.notebooks.map(({ notebook: n }) => ({
    id: n.id.toUpperCase(),
    name: n.name,
    folderID: n.folderID ?? null,
    isQuickNote: !!n.isQuickNote,
    layoutMode: n.layoutMode ?? "pages",
    pageCount: n.pages.length,
    pdf: !!n.sourcePDFFile,
    updatedAt: n.updatedAt,
    lastOpenedAt: times[`own:${n.id.toUpperCase()}`] ?? null,
    isShared: !!n.isShared,
    sharedFrom: null,
    target: { scope: ownScope, notebookID: n.id.toUpperCase() },
  }));
  const shared = state.shared.filter((s) => s.doc).map((s) => {
    const n = s.doc.notebook;
    const id = n.id.toUpperCase();
    return {
      id,
      name: s.entry.name ?? n.name,
      folderID: null,
      isQuickNote: false,
      layoutMode: n.layoutMode ?? "pages",
      pageCount: n.pages.length,
      pdf: !!n.sourcePDFFile,
      updatedAt: n.updatedAt,
      lastOpenedAt: times[`shared:${s.scope.owner}:${id}`] ?? null,
      isShared: true,
      sharedFrom: { ownerEmail: s.entry.ownerEmail ?? null, role: s.entry.role },
      target: { scope: s.scope, notebookID: id },
    };
  });
  return { notebooks: [...own, ...shared], folders: state.folders };
}

// AppStore.launchNotebookID: the one open last, else the most recently opened, else Quick Notes.
export function launchTarget(state, lastKey = setting.read("lastNotebook"), times = openedTimes()) {
  const library = switcherLibrary(state, times);
  const keyed = (n) => keyOf(n.target);
  const last = library.notebooks.find((n) => keyed(n) === lastKey);
  if (last) return last.target;
  const opened = library.notebooks.filter((n) => n.lastOpenedAt).sort((a, b) => b.lastOpenedAt - a.lastOpenedAt)[0];
  if (opened) return opened.target;
  return library.notebooks.find((n) => n.isQuickNote)?.target ?? null;
}

