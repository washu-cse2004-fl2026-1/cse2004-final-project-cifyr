import { ownScope } from "./api.js";

// #/n/<notebookID> for your own notebook, #/s/<owner>/<notebookID> for one shared with you.
export function parseRoute(hash) {
  const parts = hash.replace(/^#\/?/, "").split("/").filter(Boolean).map(decodeURIComponent);
  if (parts[0] === "n" && parts[1]) return { scope: ownScope, notebookID: parts[1].toUpperCase() };
  if (parts[0] === "s" && parts[1] && parts[2]) {
    return { scope: { kind: "shared", owner: parts[1], notebookID: parts[2].toUpperCase() }, notebookID: parts[2].toUpperCase() };
  }
  return null;
}

export function routeHash(target) {
  if (!target) return "#/";
  if (target.scope.kind === "shared") return `#/s/${encodeURIComponent(target.scope.owner)}/${target.notebookID}`;
  return `#/n/${target.notebookID}`;
}

export const routeKey = (route) => (route ? `${route.scope.kind}:${route.scope.owner ?? ""}:${route.notebookID}` : "");
