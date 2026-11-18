// A writer's library as a tree of files, the same tree the iPad's sync engine kept in iCloud (folders/, notebooks/,
// tombstones/), under their own prefix in R2.
//
// Like iCloud, a write never loses another device's write: a PUT whose If-Match no longer matches still replaces the
// file, and the copy it replaced is kept as a conflict version for the sync engine to merge. Nothing but a tombstone
// is ever deleted.

export interface FilesEnv {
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
}

const safePath = /^[A-Za-z0-9][A-Za-z0-9._-]*(\/[A-Za-z0-9][A-Za-z0-9._-]*)*$/;

export function checkPath(path: string): string {
  if (path.length === 0 || path.length > 512 || !safePath.test(path) || path.split("/").some((part) => part === "." || part === "..")) {
    throw new FilesError(`Not a library path: ${JSON.stringify(path.slice(0, 600))}`, 400);
  }
  return path;
}

const filesKey = (user: string, path: string) => `users/${user}/files/${path}`;
const conflictsPrefix = (user: string, path: string) => `users/${user}/conflicts/${path}/`;

async function listAll(bucket: R2Bucket, prefix: string): Promise<R2Object[]> {
  const objects: R2Object[] = [];
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix, cursor, limit: 1000 });
    objects.push(...page.objects);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return objects;
}

export async function listFiles(env: FilesEnv, user: string): Promise<FileEntry[]> {
  const prefix = `users/${user}/files/`;
  const [files, conflicts] = await Promise.all([listAll(env.FILES, prefix), listAll(env.FILES, `users/${user}/conflicts/`)]);
  const conflicted = new Set(conflicts.map((object) => object.key.slice(`users/${user}/conflicts/`.length).replace(/\/[^/]+$/, "")));
  return files.map((object) => {
    const path = object.key.slice(prefix.length);
    return { path, size: object.size, modified: object.uploaded.toISOString(), etag: object.httpEtag, conflicts: conflicted.has(path) };
  });
}

export async function readFile(env: FilesEnv, user: string, path: string): Promise<R2ObjectBody> {
  const object = await env.FILES.get(filesKey(user, checkPath(path)));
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

export async function writeFile(env: FilesEnv, user: string, path: string, body: ArrayBuffer, ifMatch: string | null): Promise<WriteResult> {
  const key = filesKey(user, checkPath(path));
  let conflicted = false;
  // The current file is read, then replaced only if it's still that file; a write that landed in between is
  // checked again, so every replaced version that wasn't the writer's base is kept.
  for (let attempt = 0; attempt < 5; attempt++) {
    const current = await env.FILES.head(key);
    if (current && ifMatch !== null && current.httpEtag !== ifMatch) {
      await keepConflict(env, user, path, current);
      conflicted = true;
    }
    const written = current
      ? await env.FILES.put(key, body, { onlyIf: { etagMatches: current.etag } })
      : await env.FILES.put(key, body);
    if (written) {
      console.log("Wrote file", { user, path, size: written.size, conflicted, attempt });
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
  await env.FILES.put(key, await body.arrayBuffer());
  console.log("Kept the replaced version as a conflict", { user, path, key });
}

export async function deleteTombstone(env: FilesEnv, user: string, path: string): Promise<void> {
  checkPath(path);
  if (!path.startsWith("tombstones/")) throw new FilesError(`Only tombstones are ever deleted, not ${path}`, 403);
  await env.FILES.delete(filesKey(user, path));
  console.log("Removed a tombstone", { user, path });
}

export async function conflictVersions(env: FilesEnv, user: string, path: string): Promise<string[]> {
  const prefix = conflictsPrefix(user, checkPath(path));
  return (await listAll(env.FILES, prefix)).map((object) => object.key.slice(prefix.length));
}

export async function readConflict(env: FilesEnv, user: string, path: string, version: string): Promise<R2ObjectBody> {
  if (!/^[A-Za-z0-9-]+$/.test(version)) throw new FilesError(`Not a conflict version: ${version}`, 400);
  const object = await env.FILES.get(`${conflictsPrefix(user, checkPath(path))}${version}`);
  if (!object) throw new FilesError(`No conflict version ${version} of ${path}`, 404);
  return object;
}

export async function resolveConflicts(env: FilesEnv, user: string, path: string): Promise<number> {
  const keys = (await listAll(env.FILES, conflictsPrefix(user, checkPath(path)))).map((object) => object.key);
  if (keys.length) await env.FILES.delete(keys);
  console.log("Resolved conflict versions", { user, path, count: keys.length });
  return keys.length;
}
