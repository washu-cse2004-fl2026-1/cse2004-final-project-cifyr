import { describe, expect, it } from "vitest";
import {
  buildLibrary,
  classifyPath,
  countNotebooks,
  deletedIDsOf,
  encodeNotebookDocument,
  folderTree,
  isoDate,
  makeNotebookDocument,
  mergeNotebookDocuments,
  parseNotebookDocument,
  sortedJSON,
  withAddedPage,
} from "../src/library.js";

const F1 = "11111111-1111-4111-8111-111111111111";
const F2 = "22222222-2222-4222-8222-222222222222";
const F3 = "33333333-3333-4333-8333-333333333333";
const N1 = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA";
const N2 = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB";
const P1 = "DDDDDDDD-DDDD-4DDD-8DDD-DDDDDDDDDDDD";

const folder = (id, name, parentID) => ({ id, name, ...(parentID ? { parentID } : {}), createdAt: "2026-11-01T10:00:00Z" });
const notebookDoc = (id, name, folderID, pages = []) => parseNotebookDocument({
  notebook: { id, name, ...(folderID ? { folderID } : {}), kind: "notebook", layoutMode: "pages", pages, isQuickNote: false,
    createdAt: "2026-11-01T10:00:00Z", updatedAt: "2026-11-02T10:00:00Z", isShared: false },
  deletedIDs: [],
  savedBy: "iPad",
});
const page = (id, order, updatedAt = "2026-11-02T10:00:00Z") => ({ id, title: `Page ${order + 1}`, order, paper: "ruled",
  size: { width: 1536, height: 2048 }, createdAt: "2026-11-01T10:00:00Z", updatedAt, images: [] });
const entry = (path) => ({ path, etag: `"${path}"`, size: 10, modified: "2026-11-02T10:00:00Z", conflicts: false });

describe("reading the library's files", () => {
  it("knows each kind of path", () => {
    expect(classifyPath(`folders/${F1}.json`)).toEqual({ kind: "folder", id: F1 });
    expect(classifyPath(`notebooks/${N1}/notebook.json`)).toEqual({ kind: "notebook", id: N1 });
    expect(classifyPath(`tombstones/notebook-${N1}.json`)).toEqual({ kind: "tombstone", of: "notebook", id: N1 });
    expect(classifyPath(`notebooks/${N1}/drawings/${P1}.drawing`)).toMatchObject({ kind: "drawing", pageID: P1 });
    expect(classifyPath(`notebooks/${N1}/drawings/${P1}.ink.json`)).toMatchObject({ kind: "ink", pageID: P1 });
    expect(classifyPath(`notebooks/${N1}/assets/scan.pdf`).kind).toBe("other");
  });

  it("hides tombstoned folders and notebooks", () => {
    const files = [`folders/${F1}.json`, `folders/${F2}.json`, `tombstones/folder-${F2}.json`,
      `notebooks/${N1}/notebook.json`, `notebooks/${N2}/notebook.json`, `tombstones/notebook-${N2}.json`].map(entry);
    const docs = new Map([
      [`folders/${F1}.json`, folder(F1, "School")],
      [`folders/${F2}.json`, folder(F2, "Gone")],
      [`notebooks/${N1}/notebook.json`, notebookDoc(N1, "Biology", F1)],
      [`notebooks/${N2}/notebook.json`, notebookDoc(N2, "Deleted")],
    ]);
    const library = buildLibrary({ files, docs });
    expect(library.folders.map((f) => f.name)).toEqual(["School"]);
    expect(library.notebooks.map((n) => n.notebook.name)).toEqual(["Biology"]);
  });

  it("notes which pages have ink and which have only the iPad's drawing", () => {
    const files = [`notebooks/${N1}/drawings/${P1}.drawing`, `notebooks/${N1}/drawings/${P1}.ink.json`].map(entry);
    const library = buildLibrary({ files, docs: new Map() });
    expect(Object.keys(library.pageFiles.get(`${N1}/${P1}`)).sort()).toEqual(["drawing", "ink"]);
  });

  it("nests folders by parent, and a folder in a cycle or with a missing parent stays visible", () => {
    const folders = [folder(F1, "School"), folder(F2, "Biology", F1), folder(F3, "Orphan", "99999999-9999-4999-8999-999999999999")];
    const tree = folderTree(folders, [notebookDoc(N1, "Cells", F2), notebookDoc(N2, "Loose")]);
    expect(tree.roots.map((n) => n.folder.name)).toEqual(["Orphan", "School"]);
    const school = tree.roots[1];
    expect(school.children.map((n) => n.folder.name)).toEqual(["Biology"]);
    expect(countNotebooks(school)).toBe(1);
    expect(tree.loose.map((d) => d.notebook.name)).toEqual(["Loose"]);

    const cycle = folderTree([folder(F1, "A", F2), folder(F2, "B", F1)], []);
    expect(cycle.roots.length + cycle.roots.flatMap((r) => r.children).length).toBe(2);
  });
});

describe("writing notebooks the iPad decodes", () => {
  it("writes dates in whole seconds and keys sorted", () => {
    expect(isoDate(new Date("2026-11-23T16:12:45.678Z"))).toBe("2026-11-23T16:12:45Z");
    expect(sortedJSON({ b: 1, a: { d: 2, c: [{ f: 1, e: 2 }] } })).toBe('{"a":{"c":[{"e":2,"f":1}],"d":2},"b":1}');
  });

  it("makes a notebook with every key NotebookDocument needs", () => {
    const doc = makeNotebookDocument("Physics", { now: new Date("2026-11-23T16:12:45.5Z") });
    const json = JSON.parse(encodeNotebookDocument(doc));
    expect(Object.keys(json)).toEqual(["deletedIDs", "notebook", "savedBy"]);
    expect(json.deletedIDs).toEqual([]);
    const nb = json.notebook;
    expect(nb).toMatchObject({ name: "Physics", kind: "notebook", layoutMode: "pages", isQuickNote: false, isShared: false,
      createdAt: "2026-11-23T16:12:45Z", updatedAt: "2026-11-23T16:12:45Z" });
    expect(nb.id).toMatch(/^[0-9A-F-]{36}$/);
    expect(nb.pages).toHaveLength(1);
    expect(Object.keys(nb.pages[0])).toEqual(["createdAt", "id", "images", "order", "paper", "size", "title", "updatedAt"]);
    expect(nb.pages[0]).toMatchObject({ order: 0, title: "Page 1", paper: "blank", size: { height: 2048, width: 1536 } });
  });

  it("adds a page at the end and moves the notebook's updatedAt", () => {
    const doc = notebookDoc(N1, "Biology", null, [page(P1, 0)]);
    const { doc: next, page: added } = withAddedPage(doc, new Date("2026-11-23T16:00:00Z"));
    expect(next.notebook.pages.map((p) => p.order)).toEqual([0, 1]);
    expect(added).toMatchObject({ order: 1, title: "Page 2", paper: "ruled", updatedAt: "2026-11-23T16:00:00Z" });
    expect(next.notebook.updatedAt).toBe("2026-11-23T16:00:00Z");
  });

  it("reads deletedIDs as Swift writes a UUID-keyed dictionary, and writes it back the same way", () => {
    const raw = [P1, "2026-11-20T10:00:00Z"];
    expect(deletedIDsOf(raw)).toEqual({ [P1]: "2026-11-20T10:00:00Z" });
    expect(deletedIDsOf({ [P1.toLowerCase()]: "x" })).toEqual({ [P1]: "x" });
    const doc = parseNotebookDocument({ notebook: { id: N1, name: "n", pages: [] }, deletedIDs: raw });
    expect(JSON.parse(encodeNotebookDocument(doc)).deletedIDs).toEqual(raw);
  });

  it("keeps unknown keys and never uploads sharedFrom", () => {
    const doc = parseNotebookDocument({ future: 1, notebook: { id: N1, name: "n", pages: [], sharedFrom: { owner: "x" } }, deletedIDs: [] });
    const json = JSON.parse(encodeNotebookDocument(doc));
    expect(json.future).toBe(1);
    expect(json.notebook.sharedFrom).toBeUndefined();
  });

  it("merges two versions of a notebook: pages from both, deleted pages gone, newer copies kept", () => {
    const P2 = "EEEEEEEE-EEEE-4EEE-8EEE-EEEEEEEEEEEE";
    const P3 = "FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF";
    const mine = notebookDoc(N1, "n", null, [page(P1, 0), page(P2, 1, "2026-11-05T00:00:00Z")]);
    const theirs = notebookDoc(N1, "n", null, [page(P1, 0), page(P2, 1, "2026-11-04T00:00:00Z"), page(P3, 2)]);
    theirs.deletedIDs = { [P1]: "2026-11-03T00:00:00Z" };
    const merged = mergeNotebookDocuments(mine, theirs);
    expect(merged.notebook.pages.map((p) => p.id)).toEqual([P2, P3]);
    expect(merged.notebook.pages[0].updatedAt).toBe("2026-11-05T00:00:00Z");
    expect(merged.deletedIDs[P1]).toBeDefined();
  });
});
