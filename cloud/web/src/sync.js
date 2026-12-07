// The library and an open notebook as the server holds them, kept current by polling, with edits saved back the
// way the iPad's sync engine expects: If-Match on every write, and stroke-by-stroke merges when another device's
// write was replaced. Both classes are plain stores (subscribe/getSnapshot) for React's useSyncExternalStore.

import { ownScope } from "./api.js";
import { inkPage, newID, parseInk, serializeInk } from "./ink.js";
import {
  buildLibrary,
  classifyPath,
  encodeNotebookDocument,
  makeNotebookDocument,
  nextPageOrder,
  pdfPages,
  withAppendedPages,
  mergeNotebookDocuments,
  parseFolder,
  parseNotebookDocument,
  paths,
  sortedPages,
  withAddedPage,
  isoDate,
  makeFolder,
  sortedJSON,
} from "./library.js";
import { fingerprints, mergeInk, replay, sameInk } from "./merge.js";
import { Store } from "./store.js";

const stashKey = (scope, notebookID, pageID) => `etch.unsaved.${scopeKey(scope)}.${notebookID}.${pageID}`;

export const scopeKey = (scope) => (scope.kind === "shared" ? `shared:${scope.owner}/${scope.notebookID}` : "own");

// Runs `work` over `items`, at most `limit` at once.
async function mapLimit(items, limit, work) {
  const results = new Array(items.length);
  let next = 0;
  const run = async () => {
    while (next < items.length) {
      const index = next++;
      results[index] = await work(items[index], index);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, run));
  return results;
}

const describe = (err) => err?.message ?? String(err);

// The account's own library and the notebooks shared with it.
export class LibrarySync extends Store {
  constructor({ api, email = null }) {
    super({ status: "idle", error: null, folders: [], notebooks: [], shared: [], loadedAt: null });
    this.api = api;
    this.email = email;
    this.ownVersion = null;
    this.sharedVersions = {};
    this.listings = new Map();
    this.docs = new Map();
    this.sharedList = [];
    this.polls = 0;
    this.listingListeners = new Set();
  }

  // An open notebook hears every fresh listing of its scope.
  onListing(listener) {
    this.listingListeners.add(listener);
    return () => this.listingListeners.delete(listener);
  }

  listing(scope) {
    return this.listings.get(scopeKey(scope)) ?? [];
  }

  doc(scope, notebookID) {
    return this.docs.get(`${scopeKey(scope)}|${paths.notebook(notebookID)}`) ?? null;
  }

  async load() {
    console.info("loading the library");
    this.set({ status: this.state.loadedAt ? "ready" : "loading", error: null });
    try {
      const { version, shared } = await this.versions();
      this.ownVersion = version;
      await this.refreshOwn();
      await this.refreshShared(shared, { inbox: true, all: true });
      this.set({ status: "ready", loadedAt: Date.now() });
    } catch (err) {
      console.error("library load failed", { err });
      this.set({ status: "error", error: `Couldn't load your library: ${describe(err)}` });
      throw err;
    }
  }

  // One poll at a time: a poll asked for while one runs (a live "saved" during the timer's) runs once more after it.
  poll() {
    if (this.polling) {
      this.pollAgain = true;
      return this.polling;
    }
    this.polling = (async () => {
      try {
        do {
          this.pollAgain = false;
          await this.pollOnce();
        } while (this.pollAgain);
      } finally {
        this.polling = null;
      }
    })();
    return this.polling;
  }

  // This library's version and each sharing owner's, in one request from a server that answers both.
  async versions() {
    const { version, shared } = await this.api.versions({ shared: !!this.email });
    if (!this.email) return { version, shared: {} };
    return { version, shared: shared ?? (await this.api.sharedVersions()) };
  }

  // Cheap checks first: a file listing only when a version moved.
  async pollOnce() {
    this.polls++;
    try {
      const { version, shared } = await this.versions();
      if (version !== this.ownVersion) {
        console.info("library version moved", { from: this.ownVersion, to: version });
        this.ownVersion = version;
        await this.refreshOwn();
      }
      // A new share writes no file, so the inbox is re-read now and then as well.
      await this.refreshShared(shared, { inbox: this.polls % 6 === 0 });
      if (this.state.error) this.set({ error: null });
    } catch (err) {
      if (err?.name === "SignedOutError") throw err;
      console.error("poll failed", { err });
      this.set({ error: `Couldn't check for changes: ${describe(err)}` });
    }
  }

  async readDocs(scope, files) {
    const key = scopeKey(scope);
    const wanted = files.filter((f) => {
      const kind = classifyPath(f.path).kind;
      return kind === "folder" || kind === "notebook";
    });
    const live = new Set(wanted.map((f) => `${key}|${f.path}`));
    for (const docKey of [...this.docs.keys()]) if (docKey.startsWith(`${key}|`) && !live.has(docKey)) this.docs.delete(docKey);
    const stale = wanted.filter((f) => this.docs.get(`${key}|${f.path}`)?.etag !== f.etag);
    await mapLimit(stale, 6, async (file) => {
      try {
        const { etag, json } = await this.api.readJSON(scope, file.path);
        const kind = classifyPath(file.path).kind;
        const value = kind === "folder" ? parseFolder(json, file.path) : parseNotebookDocument(json, file.path);
        this.docs.set(`${key}|${file.path}`, { etag: etag ?? file.etag, value });
      } catch (err) {
        if (err?.name === "SignedOutError") throw err;
        console.error("couldn't read a library file", { path: file.path, scope: key, err });
      }
    });
    return new Map(wanted.filter((f) => this.docs.has(`${key}|${f.path}`)).map((f) => [f.path, this.docs.get(`${key}|${f.path}`).value]));
  }

  async refreshOwn() {
    const files = await this.api.listFiles(ownScope);
    this.listings.set("own", files);
    const docs = await this.readDocs(ownScope, files);
    const library = buildLibrary({ files, docs });
    this.set({ folders: library.folders, notebooks: library.notebooks, pageFiles: library.pageFiles });
    this.announce(ownScope, files);
  }

  // `inbox`: read the list of what's shared again. `all`: list every shared notebook's files, not only those whose
  // owner's version moved.
  async refreshShared(versions, { inbox = false, all = false } = {}) {
    if (!this.email) return;
    const moved = new Set(Object.keys(versions).filter((owner) => versions[owner] !== this.sharedVersions[owner]));
    const ownersGone = Object.keys(this.sharedVersions).some((owner) => !(owner in versions));
    if (!inbox && !all && moved.size === 0 && !ownersGone && this.sharedLoaded) return;
    this.sharedVersions = versions;
    this.sharedList = await this.api.sharedNotebooks();
    this.sharedLoaded = true;
    const refreshed = await mapLimit(this.sharedList, 4, async (entry) => {
      const scope = { kind: "shared", owner: entry.owner, notebookID: entry.notebookID.toUpperCase() };
      const previous = this.state.shared.find((s) => scopeKey(s.scope) === scopeKey(scope));
      // The inbox entry is fresh either way: a role or a name can change without the owner's library moving.
      if (previous && !all && !previous.error && !moved.has(entry.owner)) {
        return JSON.stringify(previous.entry) === JSON.stringify(entry) ? previous : { ...previous, entry };
      }
      try {
        const files = await this.api.listFiles(scope);
        this.listings.set(scopeKey(scope), files);
        const docs = await this.readDocs(scope, files);
        const library = buildLibrary({ files, docs });
        this.announce(scope, files);
        const deleted = library.tombstoned.notebook.has(scope.notebookID);
        return { scope, entry, doc: library.notebooks[0] ?? null, pageFiles: library.pageFiles, error: null, deleted };
      } catch (err) {
        if (err?.name === "SignedOutError") throw err;
        console.error("couldn't read a shared notebook", { owner: entry.owner, notebookID: entry.notebookID, err });
        return { scope, entry, doc: previous?.doc ?? null, pageFiles: previous?.pageFiles ?? new Map(), error: describe(err) };
      }
    });
    // A notebook its owner deleted carries a tombstone; one not synced up yet still shows, unopenable.
    const shared = refreshed.filter((s) => !s.deleted);
    const same = shared.length === this.state.shared.length && shared.every((s, i) => s === this.state.shared[i]);
    if (!same) this.set({ shared });
  }

  announce(scope, files) {
    for (const listener of this.listingListeners) {
      try {
        listener(scope, files);
      } catch (err) {
        console.error("a listing listener failed", { scope: scopeKey(scope), err });
      }
    }
  }

  async createNotebook(name, { folderID, paper, isQuickNote, layoutMode } = {}) {
    const doc = makeNotebookDocument(name.trim() || "Untitled", { folderID, paper, isQuickNote, layoutMode });
    const path = paths.notebook(doc.notebook.id);
    console.info("creating a notebook", { id: doc.notebook.id, name: doc.notebook.name, folderID: folderID ?? null });
    const result = await this.api.writeFile(ownScope, path, encodeNotebookDocument(doc), null);
    this.docs.set(`own|${path}`, { etag: result.etag, value: doc });
    const files = [...this.listing(ownScope).filter((f) => f.path !== path), { path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }];
    this.listings.set("own", files);
    const library = buildLibrary({ files, docs: new Map([...this.docs].filter(([k]) => k.startsWith("own|")).map(([k, v]) => [k.slice(4), v.value])) });
    this.set({ folders: library.folders, notebooks: library.notebooks, pageFiles: library.pageFiles });
    return doc;
  }

  // A PDF as a new notebook, one page per PDF page (AppStore.importPDF): the file goes up first as the notebook's asset,
  // then notebook.json, so no device ever sees pages whose PDF isn't there yet. `sizes` are each page's size in points.
  async importPDF(bytes, { name, folderID, sizes }) {
    if (!sizes?.length) throw new Error("That PDF has no pages");
    const doc = makeNotebookDocument(name.trim() || "Imported PDF", { folderID });
    const notebookID = doc.notebook.id;
    const filename = `${newID()}.pdf`;
    console.info("importing a PDF", { notebookID, filename, pages: sizes.length, bytes: bytes.length, folderID: folderID ?? null });
    await this.api.writeFile(ownScope, paths.asset(notebookID, filename), bytes, null, { contentType: "application/pdf" });
    const now = new Date();
    const pages = pdfPages(filename, sizes, { now });
    const imported = { ...doc, notebook: { ...doc.notebook, kind: "pdf", pages, sourcePDFFile: filename, lastOpenedAt: isoDate(now) } };
    const path = paths.notebook(notebookID);
    const result = await this.api.writeFile(ownScope, path, encodeNotebookDocument(imported), null);
    this.docs.set(`own|${path}`, { etag: result.etag, value: imported });
    this.rebuildOwn([{ path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }]);
    return imported;
  }

  // A PDF's pages after the last page of one of your notebooks that isn't open (AppStore.finishPendingImport
  // appendingTo); the open one appends through its NotebookSession. The PDF goes up before the pages that show it.
  async appendPDF(notebookID, bytes, { sizes }) {
    if (!sizes?.length) throw new Error("That PDF has no pages");
    const path = paths.notebook(notebookID);
    const stored = this.docs.get(`own|${path}`);
    if (!stored) throw new Error(`No notebook ${notebookID} in this library to add pages to`);
    const filename = `${newID()}.pdf`;
    console.info("adding a PDF's pages to a notebook", { notebookID, filename, pages: sizes.length, bytes: bytes.length });
    await this.api.writeFile(ownScope, paths.asset(notebookID, filename), bytes, null, { contentType: "application/pdf" });
    const now = new Date();
    const next = withAppendedPages(stored.value, pdfPages(filename, sizes, { firstOrder: nextPageOrder(stored.value), now }), now);
    const result = await this.api.writeFile(ownScope, path, encodeNotebookDocument(next), stored.etag);
    this.docs.set(`own|${path}`, { etag: result.etag, value: next });
    this.rebuildOwn([{ path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }]);
    return next;
  }

  // A new section, written the way the iPad writes folders/<id>.json.
  async createFolder(name, { parentID } = {}) {
    const folder = makeFolder(name.trim() || "Section", { parentID });
    const path = paths.folder(folder.id);
    console.info("creating a section", { id: folder.id, name: folder.name, parentID: parentID ?? null });
    const result = await this.api.writeFile(ownScope, path, sortedJSON(folder), null);
    this.docs.set(`own|${path}`, { etag: result.etag, value: folder });
    this.rebuildOwn([{ path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }]);
    return folder;
  }

  // Renames or files a notebook: notebook.json rewritten with a later updatedAt, so the iPad's merge takes it.
  async updateNotebook(notebookID, patch) {
    const path = paths.notebook(notebookID);
    const stored = this.docs.get(`own|${path}`);
    if (!stored) throw new Error(`No notebook ${notebookID} in this library to change`);
    const doc = stored.value;
    const notebook = { ...doc.notebook, ...patch, updatedAt: isoDate() };
    if (patch.folderID === null) delete notebook.folderID;
    const next = { ...doc, notebook };
    console.info("changing a notebook", { notebookID, patch });
    const result = await this.api.writeFile(ownScope, path, encodeNotebookDocument(next), stored.etag);
    this.docs.set(`own|${path}`, { etag: result.etag, value: next });
    this.rebuildOwn([{ path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }]);
    return next;
  }

  // Renames or colors a section: folders/<id>.json rewritten with If-Match.
  async updateFolder(folderID, patch) {
    const path = paths.folder(folderID);
    const stored = this.docs.get(`own|${path}`);
    if (!stored) throw new Error(`No section ${folderID} in this library to change`);
    const folder = { ...stored.value, ...patch };
    for (const [key, value] of Object.entries(patch)) if (value === null) delete folder[key];
    console.info("changing a section", { folderID, patch });
    const result = await this.api.writeFile(ownScope, path, sortedJSON(folder), stored.etag);
    this.docs.set(`own|${path}`, { etag: result.etag, value: folder });
    this.rebuildOwn([{ path, etag: result.etag, size: result.size, modified: result.modified, conflicts: false, writer: "web" }]);
    return folder;
  }

  rebuildOwn(changed) {
    const replaced = new Set(changed.map((f) => f.path));
    const files = [...this.listing(ownScope).filter((f) => !replaced.has(f.path)), ...changed];
    this.listings.set("own", files);
    const library = buildLibrary({ files, docs: new Map([...this.docs].filter(([k]) => k.startsWith("own|")).map(([k, v]) => [k.slice(4), v.value])) });
    this.set({ folders: library.folders, notebooks: library.notebooks, pageFiles: library.pageFiles });
  }
}

const emptyPage = { status: "idle", strokes: [], error: null };

// One open notebook: its pages' ink, loaded as they come into view, saved after a pause in writing.
export class NotebookSession extends Store {
  constructor({ api, scope, notebookID, doc, docETag, listing = [], readOnly = false, saveDelay = 800, retryDelay = 1000 }) {
    super({
      doc,
      pages: sortedPages(doc.notebook, doc.deletedIDs),
      ink: {},
      saving: false,
      error: null,
      canUndo: false,
      canRedo: false,
    });
    this.api = api;
    this.scope = scope;
    this.notebookID = notebookID;
    this.docETag = docETag;
    this.readOnly = readOnly;
    this.saveDelay = saveDelay;
    this.retryDelay = retryDelay;
    this.files = new Map(listing.map((f) => [f.path, f]));
    this.pages = new Map();
    this.undoStack = [];
    this.redoStack = [];
    this.disposed = false;
    this.assets = new Map();
    this.localListeners = new Set();
  }

  // Hears every change made to a page here (pen, eraser, gestures, undo), with the strokes before and after; not ink
  // that sync or live writing brought in.
  onLocalChange(listener) {
    this.localListeners.add(listener);
    return () => this.localListeners.delete(listener);
  }

  page(pageID) {
    let p = this.pages.get(pageID);
    if (!p) {
      p = { strokes: [], base: null, etag: null, dirty: false, timer: null, saving: null, again: false, loading: null, status: "idle" };
      this.pages.set(pageID, p);
    }
    return p;
  }

  inkPath(pageID) {
    return paths.ink(this.notebookID, pageID);
  }

  publish(pageID, extra = {}) {
    const p = this.page(pageID);
    this.set({
      ink: { ...this.state.ink, [pageID]: { status: p.status, strokes: p.strokes, error: p.error ?? null, dirty: p.dirty, ...extra } },
      saving: [...this.pages.values()].some((x) => x.saving || x.dirty),
      canUndo: this.undoStack.length > 0,
      canRedo: this.redoStack.length > 0,
    });
  }

  pageState(pageID) {
    return this.state.ink[pageID] ?? emptyPage;
  }

  // Reads a page's ink the first time it's wanted. A page the iPad drew but hasn't mirrored as portable ink waits.
  loadPage(pageID) {
    const p = this.page(pageID);
    if (p.loading || p.status === "ready" || p.status === "awaiting") return p.loading;
    const path = this.inkPath(pageID);
    const listed = this.files.get(path);
    if (!listed) {
      p.status = this.files.has(paths.drawing(this.notebookID, pageID)) ? "awaiting" : "ready";
      this.publish(pageID);
      return null;
    }
    p.status = "loading";
    this.publish(pageID);
    p.loading = (async () => {
      try {
        const { etag, json } = await this.api.readJSON(this.scope, path);
        const strokes = parseInk(json).strokes;
        p.strokes = p.dirty ? mergeInk(null, p.strokes, strokes).strokes : strokes;
        p.base = fingerprints(strokes);
        this.restoreStash(pageID, strokes);
        p.etag = etag ?? listed.etag;
        p.status = "ready";
        p.error = null;
        console.info("read page ink", { path, strokes: strokes.length, etag: p.etag });
      } catch (err) {
        if (err?.name === "SignedOutError") throw err;
        console.error("couldn't read page ink", { path, status: err?.status, err });
        p.status = "error";
        p.error = `Couldn't read this page's ink: ${describe(err)}`;
      } finally {
        p.loading = null;
        this.publish(pageID);
      }
    })();
    return p.loading;
  }

  // Ink kept by stashUnsaved, merged over what the server has and saved.
  restoreStash(pageID, remote) {
    const key = stashKey(this.scope, this.notebookID, pageID);
    let stash = null;
    try {
      stash = JSON.parse(localStorage.getItem(key) ?? "null");
    } catch (err) {
      console.error("kept ink in this browser is unreadable", { key, err });
    }
    if (!stash?.strokes) return;
    const p = this.page(pageID);
    p.strokes = mergeInk(stash.base, stash.strokes, remote).strokes;
    p.dirty = !sameInk(p.strokes, remote);
    try {
      localStorage.removeItem(key);
    } catch {
      // A stash that can't be removed is merged again next time; merging is idempotent.
    }
    console.info("merged ink kept in this browser", { pageID, strokes: p.strokes.length, unsaved: p.dirty });
    if (p.dirty) this.scheduleSave(pageID);
  }

  editable(pageID) {
    return !this.readOnly && this.page(pageID).status === "ready";
  }

  // One undoable step: the page's strokes before and after it, named as the iPad names undo steps.
  record(pageID, before, after, name = "Write") {
    this.undoStack.push({ pageID, before, after, name });
    if (this.undoStack.length > 200) this.undoStack.shift();
    this.redoStack = [];
  }

  setStrokes(pageID, strokes) {
    const p = this.page(pageID);
    const before = p.strokes;
    p.strokes = strokes;
    p.dirty = true;
    this.scheduleSave(pageID);
    this.publish(pageID);
    for (const listener of this.localListeners) {
      try {
        listener(pageID, before, strokes);
      } catch (err) {
        console.error("a local change listener failed", { pageID, err });
      }
    }
  }

  // Strokes another device drew or erased, as live writing brings them: on the page by id, with no undo step and no
  // save (the device that drew them saves them). A page not open here gets them by sync instead.
  applyRemote(pageID, { added = [], erased = [] }) {
    const p = this.pages.get(pageID);
    if (!p || p.status !== "ready") {
      console.info("live ink for a page not open here; sync brings it", { pageID, added: added.length, erased: erased.length });
      return false;
    }
    const gone = new Set(erased);
    const incoming = new Map(added.map((s) => [s.id, s]));
    let changed = false;
    const strokes = [];
    for (const stroke of p.strokes) {
      if (gone.has(stroke.id)) {
        changed = true;
        continue;
      }
      const replacement = incoming.get(stroke.id);
      if (replacement) {
        incoming.delete(stroke.id);
        if (replacement !== stroke) changed = true;
        strokes.push(replacement);
      } else {
        strokes.push(stroke);
      }
    }
    for (const stroke of incoming.values()) {
      if (gone.has(stroke.id)) continue;
      strokes.push(stroke);
      changed = true;
    }
    if (!changed) return false;
    p.strokes = strokes;
    this.publish(pageID);
    console.info("took live ink", { pageID, added: added.length, erased: erased.length, strokes: strokes.length });
    return true;
  }

  addStroke(pageID, stroke) {
    if (!this.editable(pageID)) return;
    const before = this.page(pageID).strokes;
    const after = [...before, stroke];
    this.record(pageID, before, after);
    this.setStrokes(pageID, after);
  }

  // A whole-page change made by a gesture (scratch out, move, recolor...), as one named undo step.
  applyEdit(pageID, after, name) {
    if (!this.editable(pageID)) return false;
    const before = this.page(pageID).strokes;
    if (after === before) return false;
    this.record(pageID, before, after, name);
    this.setStrokes(pageID, after);
    console.info("applied an edit", { pageID, name, before: before.length, after: after.length });
    return true;
  }

  // Takes gesture marks back off the page (a confirmed "||", a menu line, the loop that selected): the strokes go, and
  // so do the "Write" steps that only added them, so undo after a gesture undoes what came before it.
  retract(pageID, ids) {
    if (!ids?.size) return;
    const p = this.page(pageID);
    const after = p.strokes.filter((s) => !ids.has(s.id));
    if (after.length === p.strokes.length) return;
    for (let i = this.undoStack.length - 1; i >= 0; i--) {
      const step = this.undoStack[i];
      if (step.pageID !== pageID || step.name !== "Write" || step.after.length !== step.before.length + 1) continue;
      if (ids.has(step.after[step.after.length - 1].id)) this.undoStack.splice(i, 1);
    }
    this.setStrokes(pageID, after);
  }

  // The names of the steps undo and redo would take, for the status pill.
  get undoName() {
    return this.undoStack[this.undoStack.length - 1]?.name ?? null;
  }

  get redoName() {
    return this.redoStack[this.redoStack.length - 1]?.name ?? null;
  }

  // Removes whole strokes; one eraser drag is one undo step (begin, erase..., end).
  beginErase(pageID) {
    this.erasing = { pageID, before: this.page(pageID).strokes };
  }

  erase(pageID, ids) {
    if (!this.editable(pageID) || ids.size === 0) return;
    if (this.erasing?.pageID !== pageID) this.beginErase(pageID);
    const strokes = this.page(pageID).strokes.filter((s) => !ids.has(s.id));
    this.setStrokes(pageID, strokes);
  }

  endErase() {
    const step = this.erasing;
    this.erasing = null;
    if (!step) return;
    const after = this.page(step.pageID).strokes;
    if (after !== step.before) this.record(step.pageID, step.before, after, "Erase");
    this.publish(step.pageID);
  }

  undo() {
    const step = this.undoStack.pop();
    if (!step) return;
    this.redoStack.push(step);
    this.setStrokes(step.pageID, replay(step.before, step.after, this.page(step.pageID).strokes));
  }

  redo() {
    const step = this.redoStack.pop();
    if (!step) return;
    this.undoStack.push(step);
    this.setStrokes(step.pageID, replay(step.after, step.before, this.page(step.pageID).strokes));
  }

  scheduleSave(pageID, delay = this.saveDelay) {
    const p = this.page(pageID);
    clearTimeout(p.timer);
    p.timer = setTimeout(() => {
      p.timer = null;
      // save() reports its own failure; a sign-out rejection here has nowhere else to go.
      this.save(pageID).catch((err) => console.error("a scheduled save failed", { pageID, err }));
    }, delay);
  }

  // Whether anything written here hasn't reached the server yet.
  get hasUnsaved() {
    return [...this.pages.values()].some((p) => p.dirty || p.saving || p.timer);
  }

  // `keepalive` when the tab is going away: the requests are sent so they outlive the page.
  async flush({ keepalive = false } = {}) {
    await Promise.all([...this.pages.entries()].map(([pageID, p]) => {
      if (p.timer) {
        clearTimeout(p.timer);
        p.timer = null;
      }
      return p.dirty || p.saving ? this.save(pageID, { keepalive }) : null;
    }));
  }

  // Back online (or asked to): every page still waiting tries again now.
  retryNow() {
    for (const [pageID, p] of this.pages) {
      if (!p.dirty || p.saving) continue;
      p.failures = 0;
      this.scheduleSave(pageID, 0);
    }
  }

  save(pageID, { keepalive = false } = {}) {
    const p = this.page(pageID);
    if (p.saving) {
      p.again = true;
      return p.saving;
    }
    if (!p.dirty || this.readOnly) return Promise.resolve();
    const path = this.inkPath(pageID);
    // Started a tick later, so the page reads as saving from the first publish on.
    p.saving = Promise.resolve().then(async () => {
      try {
        do {
          p.again = false;
          const sent = p.strokes;
          const baseBefore = p.base;
          p.dirty = false;
          this.publish(pageID);
          const result = await this.api.writeFile(this.scope, path, serializeInk(inkPage(sent)), p.etag, { keepalive });
          p.etag = result.etag;
          p.base = fingerprints(sent);
          if (p.strokes !== sent) p.dirty = true;
          if (result.conflicted) await this.resolveConflicts(pageID, baseBefore, sent);
          this.files.set(path, { path, etag: p.etag, conflicts: false, writer: "web" });
        } while (p.dirty && !this.disposed);
        p.error = null;
        p.failures = 0;
        if (![...this.pages.values()].some((x) => x.error)) this.set({ error: null, saveProblem: null });
      } catch (err) {
        p.dirty = true;
        p.failures = (p.failures ?? 0) + 1;
        console.error("save failed", { path, status: err?.status, failures: p.failures, err });
        p.error = `Couldn't save this page: ${describe(err)}`;
        this.set({ error: `Couldn't save ${path.split("/").pop()}: ${describe(err)}`, saveProblem: describe(err) });
        if (err?.name === "SignedOutError") throw err;
        // Tries again on its own, 1 s, 2 s, 4 s... up to a minute apart, and at once when the browser is back online.
        if (!this.disposed) this.scheduleSave(pageID, Math.min(60_000, this.retryDelay * 2 ** (p.failures - 1)));
      } finally {
        p.saving = null;
        this.publish(pageID);
      }
    });
    return p.saving;
  }

  // The write replaced versions this browser hadn't read (the iPad's, or another tab's). They're merged stroke by
  // stroke against the last version read, saved again, and only the versions read are resolved.
  async resolveConflicts(pageID, baseBefore, sent, round = 0) {
    const p = this.page(pageID);
    const path = this.inkPath(pageID);
    const versions = await this.api.conflictVersions(this.scope, path);
    console.info("merging conflict versions", { path, versions });
    let merged = sent;
    const read = [];
    for (const version of versions) {
      try {
        const remote = parseInk(await this.api.readConflictJSON(this.scope, path, version)).strokes;
        merged = mergeInk(baseBefore, merged, remote).strokes;
        read.push(version);
      } catch (err) {
        if (err?.name === "SignedOutError") throw err;
        console.error("a conflict version didn't merge; it stays for the next round", { path, version, err });
      }
    }
    const result = await this.api.writeFile(this.scope, path, serializeInk(inkPage(merged)), p.etag);
    p.etag = result.etag;
    p.base = fingerprints(merged);
    if (read.length) await this.api.resolveConflicts(this.scope, path, read);
    // Strokes drawn while this ran are kept on top of the merge.
    const current = p.strokes;
    p.strokes = current === sent ? merged : mergeInk(fingerprints(sent), current, merged).strokes;
    p.dirty = !sameInk(p.strokes, merged);
    if (result.conflicted && round < 3) await this.resolveConflicts(pageID, fingerprints(merged), merged, round + 1);
  }

  // A fresh listing: pages whose ink changed elsewhere are read again and merged with what's here.
  async applyListing(files) {
    if (this.disposed) return;
    this.files = new Map(files.map((f) => [f.path, f]));
    const docEntry = this.files.get(paths.notebook(this.notebookID));
    if (docEntry && docEntry.etag !== this.docETag && !this.savingDoc) await this.reloadDoc();
    const work = [];
    for (const [pageID, p] of this.pages) {
      const entry = this.files.get(this.inkPath(pageID));
      if (p.status === "awaiting" && entry) {
        p.status = "idle";
        work.push(this.loadPage(pageID));
      } else if (p.status === "ready" && entry && entry.etag !== p.etag && !p.saving && !p.loading) {
        work.push(this.refreshPage(pageID, entry));
      }
    }
    await Promise.all(work);
  }

  async refreshPage(pageID) {
    const p = this.page(pageID);
    const path = this.inkPath(pageID);
    try {
      const { etag, json } = await this.api.readJSON(this.scope, path);
      if (p.saving) return;
      const remote = parseInk(json).strokes;
      const merged = mergeInk(p.base, p.strokes, remote).strokes;
      p.etag = etag;
      p.base = fingerprints(remote);
      p.strokes = merged;
      p.dirty = !sameInk(merged, remote);
      console.info("merged a newer version of a page", { path, remote: remote.length, kept: merged.length, unsaved: p.dirty });
      if (p.dirty) this.scheduleSave(pageID);
      this.publish(pageID);
    } catch (err) {
      if (err?.name === "SignedOutError") throw err;
      console.error("couldn't refresh a page", { path, status: err?.status, err });
    }
  }

  async reloadDoc() {
    const path = paths.notebook(this.notebookID);
    try {
      const { etag, json } = await this.api.readJSON(this.scope, path);
      const doc = parseNotebookDocument(json, path);
      this.docETag = etag;
      this.set({ doc, pages: sortedPages(doc.notebook, doc.deletedIDs) });
      console.info("notebook changed elsewhere", { path, pages: doc.notebook.pages.length });
    } catch (err) {
      if (err?.name === "SignedOutError") throw err;
      console.error("couldn't re-read the notebook", { path, err });
    }
  }

  async addPage() {
    if (this.readOnly) return null;
    const { doc, page } = withAddedPage(this.state.doc);
    this.page(page.id).status = "ready";
    const saved = await this.writeDoc(doc, "add a page");
    if (!saved) return null;
    console.info("added a page", { notebookID: this.notebookID, pageID: page.id });
    return page;
  }

  // A PDF's pages after this notebook's last page; the PDF goes up first so no device sees pages without it.
  async appendPDF(bytes, { sizes }) {
    if (this.readOnly) throw new Error("This notebook is view-only");
    if (!sizes?.length) throw new Error("That PDF has no pages");
    const filename = `${newID()}.pdf`;
    console.info("adding a PDF's pages to the open notebook", { notebookID: this.notebookID, filename, pages: sizes.length, bytes: bytes.length });
    await this.api.writeFile(this.scope, paths.asset(this.notebookID, filename), bytes, null, { contentType: "application/pdf" });
    const now = new Date();
    const doc = this.state.doc;
    const pages = pdfPages(filename, sizes, { firstOrder: nextPageOrder(doc), now });
    for (const page of pages) this.page(page.id).status = "ready";
    const saved = await this.writeDoc(withAppendedPages(doc, pages, now), "add a PDF's pages");
    if (!saved) throw new Error("The new pages couldn't be saved");
    return pages;
  }

  // Changes one page's entry in notebook.json (its paper, say), moving updatedAt so the iPad's merge takes it.
  async updatePage(pageID, patch) {
    if (this.readOnly) return false;
    const now = isoDate();
    const doc = this.state.doc;
    const pages = doc.notebook.pages.map((p) => (p.id === pageID ? { ...p, ...patch, updatedAt: now } : p));
    return this.writeDoc({ ...doc, notebook: { ...doc.notebook, pages, updatedAt: now } }, "change the page");
  }

  // Shows `doc` at once, then writes it with If-Match, merging any version it replaced.
  async writeDoc(doc, operation) {
    const path = paths.notebook(this.notebookID);
    this.set({ doc, pages: sortedPages(doc.notebook, doc.deletedIDs) });
    for (const p of sortedPages(doc.notebook, doc.deletedIDs)) if (this.pages.get(p.id)?.status === "ready") this.publish(p.id);
    this.savingDoc = true;
    try {
      let result = await this.api.writeFile(this.scope, path, encodeNotebookDocument(doc), this.docETag);
      this.docETag = result.etag;
      if (result.conflicted) {
        const versions = await this.api.conflictVersions(this.scope, path);
        let merged = doc;
        const read = [];
        for (const version of versions) {
          try {
            merged = mergeNotebookDocuments(merged, parseNotebookDocument(await this.api.readConflictJSON(this.scope, path, version), path));
            read.push(version);
          } catch (err) {
            if (err?.name === "SignedOutError") throw err;
            console.error("a notebook conflict version didn't merge", { path, version, err });
          }
        }
        result = await this.api.writeFile(this.scope, path, encodeNotebookDocument(merged), this.docETag);
        this.docETag = result.etag;
        if (read.length) await this.api.resolveConflicts(this.scope, path, read);
        this.set({ doc: merged, pages: sortedPages(merged.notebook, merged.deletedIDs) });
      }
      return true;
    } catch (err) {
      console.error(`${operation} failed`, { path, status: err?.status, err });
      this.set({ error: `Couldn't ${operation}: ${describe(err)}` });
      if (err?.name === "SignedOutError") throw err;
      return false;
    } finally {
      this.savingDoc = false;
    }
  }

  // A background picture or placed image, read once with the session's token.
  asset(filename) {
    if (!this.assets.has(filename)) {
      const path = paths.asset(this.notebookID, filename);
      this.assets.set(filename, this.api.readBlob(this.scope, path).then(({ blob }) => blob).catch((err) => {
        console.error("couldn't read an asset", { path, status: err?.status, err });
        return null;
      }));
    }
    return this.assets.get(filename);
  }

  // The session was refused (or is ending) with ink still unsaved: it's kept in this browser and merged back the
  // next time the page is read, instead of being dropped with the token.
  stashUnsaved() {
    for (const [pageID, p] of this.pages) {
      if (!p.dirty) continue;
      try {
        localStorage.setItem(stashKey(this.scope, this.notebookID, pageID), JSON.stringify({ strokes: p.strokes, base: p.base ?? null }));
        console.info("kept unsaved ink in this browser", { notebookID: this.notebookID, pageID, strokes: p.strokes.length });
      } catch (err) {
        console.error("couldn't keep unsaved ink in this browser", { notebookID: this.notebookID, pageID, err });
      }
    }
  }

  async close() {
    try {
      await this.flush();
    } catch (err) {
      console.error("couldn't save everything on leaving the notebook", { notebookID: this.notebookID, err });
    }
    this.disposed = true;
  }
}
