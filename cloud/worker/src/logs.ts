// Beta event logs: every device uploads compressed chunks of everything that happened in the app (strokes with every
// point, gestures, decisions, navigation), so a session can be replayed and studied. Kept apart from the library
// under logs/<user>/..., which sync never lists. Read back only through the admin routes, with ADMIN_TOKEN.
import type { FilesEnv } from "./files";
import { meter } from "./meter";

export interface LogsEnv extends FilesEnv {
  ADMIN_TOKEN?: string;
}

export class LogsError extends Error {
  constructor(message: string, readonly status: number) {
    super(message);
  }
}

// <device>/<day>/<file>, each part plain: nothing that could climb out of the user's folder.
const logPath = /^[A-Za-z0-9._-]{1,100}(\/[A-Za-z0-9._-]{1,100}){0,4}$/;
// A chunk is a few minutes of events, compressed; a long session of dense writing stays well under this.
export const maxLogBytes = 8 * 1024 * 1024;

export function checkLogPath(path: string): string {
  if (!logPath.test(path) || path.split("/").some((part) => part === "." || part === "..")) {
    throw new LogsError(`Not a log path: ${JSON.stringify(path.slice(0, 300))}`, 400);
  }
  return path;
}

export async function putLog(env: LogsEnv, user: string, path: string, body: ArrayBuffer): Promise<{ key: string; size: number }> {
  checkLogPath(path);
  if (body.byteLength === 0) throw new LogsError("An empty log chunk", 400);
  if (body.byteLength > maxLogBytes) throw new LogsError(`A log chunk is at most ${maxLogBytes} bytes; this one is ${body.byteLength}`, 413);
  const admission = await meter(env).admit({ classA: 1, classB: 0, addedBytes: body.byteLength });
  if (!admission.allowed) throw new LogsError(admission.reason ?? "Etch is at its free limit", 507);
  const key = `logs/${user}/${path}`;
  await env.FILES.put(key, body, { customMetadata: { user } });
  await meter(env).record({ bytes: body.byteLength, classA: 1 });
  console.log("Stored a log chunk", { user, path, bytes: body.byteLength });
  return { key, size: body.byteLength };
}

// Constant-time, so the token can't be guessed a byte at a time. Off entirely until ADMIN_TOKEN is set.
export function isAdmin(request: Request, env: LogsEnv): boolean {
  const expected = env.ADMIN_TOKEN;
  const given = request.headers.get("x-etch-admin");
  if (!expected || expected.length < 32 || !given) return false;
  const a = new TextEncoder().encode(given), b = new TextEncoder().encode(expected);
  if (a.byteLength !== b.byteLength) return false;
  return crypto.subtle.timingSafeEqual(a, b);
}

export async function listLogs(env: LogsEnv, prefix: string, cursor?: string): Promise<{ objects: { key: string; size: number; uploaded: string }[]; cursor?: string }> {
  if (prefix && !/^[A-Za-z0-9._\-/]{0,400}$/.test(prefix)) throw new LogsError("Not a log prefix", 400);
  const page = await env.FILES.list({ prefix: `logs/${prefix}`, cursor, limit: 1000 });
  return {
    objects: page.objects.map((o) => ({ key: o.key.slice("logs/".length), size: o.size, uploaded: o.uploaded.toISOString() })),
    cursor: page.truncated ? page.cursor : undefined,
  };
}

export async function getLog(env: LogsEnv, key: string): Promise<R2ObjectBody> {
  if (!/^[A-Za-z0-9._\-/]{1,600}$/.test(key) || key.split("/").some((part) => part === "..")) throw new LogsError("Not a log key", 400);
  const object = await env.FILES.get(`logs/${key}`);
  if (!object) throw new LogsError(`No log at ${key}`, 404);
  return object;
}
