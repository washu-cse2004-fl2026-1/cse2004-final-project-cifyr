import { describe, expect, it } from "vitest";
import { config, defaults } from "../src/config.js";
import { installGrain } from "../src/grain.js";
import { parseRoute, routeHash, routeKey } from "../src/routes.js";

describe("the site's built-in settings", () => {
  it("signs in with Etch's public web client and talks to the deployed worker unless env overrides them", () => {
    expect(defaults.googleClientID).toMatch(/^\d+-[a-z0-9]+\.apps\.googleusercontent\.com$/);
    expect(defaults.baseURL).toBe("https://etch-sync.bearhug-api.workers.dev");
    expect(config.googleClientID).toBe(import.meta.env.VITE_GOOGLE_CLIENT_ID || defaults.googleClientID);
  });

  it("leaves pages plain where no canvas can draw the grain", () => {
    expect(() => installGrain()).not.toThrow();
  });
});

describe("routes", () => {
  it("round-trips own and shared notebooks through the hash", () => {
    const own = parseRoute("#/n/abc-123");
    expect(own).toEqual({ scope: { kind: "own" }, notebookID: "ABC-123" });
    const shared = { scope: { kind: "shared", owner: "google.9", notebookID: "NB" }, notebookID: "NB" };
    expect(parseRoute(routeHash(shared))).toEqual(shared);
    expect(routeKey(shared)).not.toBe(routeKey(own));
    expect(parseRoute("#/")).toBeNull();
    expect(routeHash(null)).toBe("#/");
  });
});
