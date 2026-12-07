// A writer's library as a tree of files, the same tree the iPad's sync engine kept in iCloud (folders/, notebooks/,
// tombstones/), under their own prefix in R2.
//
// Like iCloud, a write never loses another device's write: a PUT whose If-Match no longer matches still replaces the
// file, and the copy it replaced is kept as a conflict version for the sync engine to merge. Nothing but a tombstone
// is ever deleted.

import { clock, type ClockEnv } from "./clock";
import { meter, type Admission, type MeterEnv } from "./meter";

export interface FilesEnv extends MeterEnv, ClockEnv {
  FILES: R2Bucket;
}

export class FilesError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
  }
}

export interface FileEntry {
  path: string;
  size: number;
  modified: string;
  etag: string;
  conflicts: boolean;
  // Which kind of client wrote it, when it said: "web" for the browser, so the iPad knows a page's portable ink is
  // an edit to merge and not its own mirror.
  writer?: string;
}

// A writer names itself in a word; anything else is dropped rather than stored.
export function checkWriter(writer: string | null): string | undefined {
  return writer && /^[a-z]{1,16}$/.test(writer) ? writer : undefined;
}

const safePath = /^[A-Za-z0-9][A-Za-z0-9._-]*(\/[A-Za-z0-9][A-Za-z0-9._-]*)*$/;
// The folders a library is made of (SyncPaths, LearnerStore, HandwritingStore); anything else is storage nobody reads.
const libraryRoots = new Set(["folders", "notebooks", "tombstones", "learner", "handwriting", "settings"]);
// A long scanned PDF; one file past this is someone filling the bucket.
export const maxFileBytes = 64 * 1024 * 1024;
// Each account's share of the free bucket (about 9 GiB in all).
export const accountBytes = 2 * 1024 * 1024 * 1024;

export function checkPath(path: string): string {
  if (path.length === 0 || path.length > 512 || !safePath.test(path) || path.split("/").some((part) => part === "." || part === "..")
    || !libraryRoots.has(path.split("/")[0])) {
    throw new FilesError(`Not a library path: ${JSON.stringify(path.slice(0, 600))}`, 400);
  }
  return path;
}

// Counts what a request will cost against the free tier first, and refuses it when that would pass a budget.
async function admit(env: FilesEnv, request: { classA?: number; classB?: number; addedBytes?: number }): Promise<void> {
  const addedBytes = request.addedBytes ?? 0;
  refuseUnless(await meter(env).admit({ classA: request.classA ?? 0, classB: request.classB ?? 0, addedBytes }), addedBytes);
}

function refuseUnless(admission: Admission, addedBytes: number): void {
  if (!admission.allowed) throw new FilesError(admission.reason ?? "Etch is at its free limit", addedBytes > 0 ? 507 : 429);
}

const filesKey = (user: string, path: string) => `users/${user}/files/${path}`;
const conflictsPrefix = (user: string, path: string) => `users/${user}/conflicts/${path}/`;

// Every object under the prefix, and how many list calls (Class A operations) that took.
export async function listAll(bucket: R2Bucket, prefix: string): Promise<R2Object[] & { calls?: number }> {
  const objects: R2Object[] & { calls?: number } = [];
  let cursor: string | undefined, calls = 0;
  do {
    const page = await bucket.list({ prefix, cursor, limit: 1000, include: ["customMetadata"] });
    calls++;
    objects.push(...page.objects);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  objects.calls = calls;
  return objects;
}

// `within`: only files under this library path, for a notebook shared from someone else's library.
export async function listFiles(env: FilesEnv, user: string, within = ""): Promise<FileEntry[]> {
  const prefix = `users/${user}/files/`;
  await admit(env, { classA: 2 });
  const [files, conflicts] = await Promise.all([
    listAll(env.FILES, prefix + within),
    listAll(env.FILES, `users/${user}/conflicts/${within}`),
  ]);
  const extra = (files.calls ?? 1) + (conflicts.calls ?? 1) - 2;
  if (extra > 0) await meter(env).record({ bytes: 0, classA: extra });
  const conflicted = new Set(conflicts.map((object) => object.key.slice(`users/${user}/conflicts/`.length).replace(/\/[^/]+$/, "")));
  return files.map((object) => {
    const path = object.key.slice(prefix.length);
    const entry: FileEntry = { path, size: object.size, modified: object.uploaded.toISOString(), etag: object.httpEtag, conflicts: conflicted.has(path) };
    const writer = object.customMetadata?.writer;
    if (writer) entry.writer = writer;
    return entry;
  });
}

export async function fileExists(env: FilesEnv, user: string, path: string): Promise<FileEntry | null> {
  await admit(env, { classB: 1 });
  const object = await env.FILES.head(filesKey(user, checkPath(path)));
  return object ? { path, size: object.size, modified: object.uploaded.toISOString(), etag: object.httpEtag, conflicts: false } : null;
}

export async function readFile(env: FilesEnv, user: string, path: string): Promise<R2ObjectBody> {
  const key = filesKey(user, checkPath(path));
  await admit(env, { classB: 1 });
  const object = await env.FILES.get(key);
  if (!object) throw new FilesError(`No file at ${path}`, 404);
  return object;
}

export interface WriteResult {
  etag: string;
  size: number;
  modified: string;
  // The write replaced a version this writer hadn't seen; that version is kept as a conflict.
  conflicted: boolean;
}

// `keepUnmatched`: a write that names no version it saw keeps whatever it replaces as a conflict. On a shared notebook
// an editor's write without If-Match would otherwise leave the owner nothing to recover.
export async function writeFile(env: FilesEnv, user: string, path: string, body: ArrayBuffer, ifMatch: string | null, writer?: string,
  keepUnmatched = false): Promise<WriteResult> {
  const key = filesKey(user, checkPath(path));
  if (body.byteLength > maxFileBytes) throw new FilesError(`${path} is ${body.byteLength} bytes, over the ${maxFileBytes}-byte limit for one file`, 413);
  // At most the whole body is new; the size it replaces is taken off once known.
  const [used, admission] = await Promise.all([
    clock(env, user).bytes(),
    meter(env).admit({ classA: 1, classB: 1, addedBytes: body.byteLength }),
  ]);
  if (used + body.byteLength > accountBytes) {
    throw new FilesError(`This library holds ${used} bytes; ${body.byteLength} more would pass its ${accountBytes}-byte share`, 507);
  }
  refuseUnless(admission, body.byteLength);
  // Always set, so a write from the iPad clears the web's mark on the file it replaces.
  const options: R2PutOptions = { customMetadata: writer ? { writer } : {} };
  let conflicted = false, extraA = 0, extraB = 0, keptBytes = 0;
  // The current file is read, then replaced only if it's still that file; a write that landed in between is
  // checked again, so every replaced version that wasn't the writer's base is kept.
  for (let attempt = 0; attempt < 5; attempt++) {
    const current = await env.FILES.head(key);
    if (attempt > 0) { extraA++; extraB++; }
    if (current && (ifMatch !== null ? current.httpEtag !== ifMatch : keepUnmatched)) {
      await keepConflict(env, user, path, current);
      conflicted = true;
      extraA++; extraB++;
      keptBytes += current.size;
    }
    const written = current
      ? await env.FILES.put(key, body, { ...options, onlyIf: { etagMatches: current.etag } })
      : await env.FILES.put(key, body, options);
    if (written) {
      // The file is written; a failure to count it or announce it mustn't turn into an error the device retries,
      // or its retry (with the old If-Match) keeps its own write as a conflict.
      const grew = written.size - (current?.size ?? 0) + keptBytes;
      const settle = (what: string, work: () => Promise<unknown>) =>
        Promise.resolve().then(work).catch((err: unknown) => console.error(what, { user, path, err }));
      await Promise.all([
        settle("Couldn't count a write; the hourly recount will", () => meter(env).record({ bytes: grew, classA: extraA, classB: extraB })),
        settle("Couldn't move the library version after a write; other devices see it at their next listing", () => clock(env, user).bump(grew)),
      ]);
      console.log("Wrote file", { user, path, size: written.size, conflicted, attempt, writer: writer ?? null });
      return { etag: written.httpEtag, size: written.size, modified: written.uploaded.toISOString(), conflicted };
    }
    console.log("A write landed first; checking again", { user, path, attempt });
    ifMatch = ifMatch ?? current?.httpEtag ?? null;
  }
  throw new FilesError(`Kept losing races writing ${path}; try again`, 409);
}

async function keepConflict(env: FilesEnv, user: string, path: string, current: R2Object): Promise<void> {
  const body = await env.FILES.get(current.key);
  if (!body) return;
  const key = `${conflictsPrefix(user, path)}${current.uploaded.getTime()}-${crypto.randomUUID()}`;
  // Streamed, not buffered: a large page beside the incoming body held twice its size, past the isolate's memory.
  await env.FILES.put(key, body.body);
  console.log("Kept the replaced version as a conflict", { user, path, key });
}

export async function deleteTombstone(env: FilesEnv, user: string, path: string): Promise<void> {
  checkPath(path);
  if (!path.startsWith("tombstones/")) throw new FilesError(`Only tombstones are ever deleted, not ${path}`, 403);
  // Deletes are free; the few bytes a tombstone held come off the total at the hourly recount.
  await env.FILES.delete(filesKey(user, path));
  await clock(env, user).bump();
  console.log("Removed a tombstone", { user, path });
}

export async function conflictVersions(env: FilesEnv, user: string, path: string): Promise<string[]> {
  const prefix = conflictsPrefix(user, checkPath(path));
  await admit(env, { classA: 1 });
  return (await listAll(env.FILES, prefix)).map((object) => object.key.slice(prefix.length));
}

export async function readConflict(env: FilesEnv, user: string, path: string, version: string): Promise<R2ObjectBody> {
  if (!/^[A-Za-z0-9-]+$/.test(version)) throw new FilesError(`Not a conflict version: ${version}`, 400);
  await admit(env, { classB: 1 });
  const object = await env.FILES.get(`${conflictsPrefix(user, checkPath(path))}${version}`);
  if (!object) throw new FilesError(`No conflict version ${version} of ${path}`, 404);
  return object;
}

// `only`: the versions the device read and merged. One set aside after it read them (another device's write landing
// between its read and this delete) is kept for its next round instead of deleted unseen.
export async function resolveConflicts(env: FilesEnv, user: string, path: string, only?: string[]): Promise<number> {
  for (const version of only ?? []) {
    if (!/^[A-Za-z0-9-]+$/.test(version)) throw new FilesError(`Not a conflict version: ${version}`, 400);
  }
  await admit(env, { classA: 1 });
  const prefix = conflictsPrefix(user, checkPath(path));
  const objects = (await listAll(env.FILES, prefix)).filter((object) => !only || only.includes(object.key.slice(prefix.length)));
  const keys = objects.map((object) => object.key);
  // R2 takes at most 1,000 keys a call; past that one call failed every time and the pile could never be cleared.
  for (let start = 0; start < keys.length; start += 1000) await env.FILES.delete(keys.slice(start, start + 1000));
  await meter(env).record({ bytes: -objects.reduce((sum, object) => sum + object.size, 0) });
  if (keys.length) await clock(env, user).bump();
  console.log("Resolved conflict versions", { user, path, count: keys.length });
  return keys.length;
}
