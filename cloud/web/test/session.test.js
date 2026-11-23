import { describe, expect, it } from "vitest";
import { isExpired, loadSession, needsRenewal, saveSession, storageKey, tokenExpiry } from "../src/session.js";

const b64 = (value) => btoa(JSON.stringify(value)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
const token = (exp) => `${b64({ alg: "HS256", typ: "JWT" })}.${b64({ sub: "google.1", exp, email: "me@example.com" })}.sig`;
const now = 1_800_000_000;
const day = 24 * 60 * 60;

function memoryStorage() {
  const map = new Map();
  return { getItem: (k) => map.get(k) ?? null, setItem: (k, v) => map.set(k, v), removeItem: (k) => map.delete(k), map };
}

describe("the saved session", () => {
  it("reads the expiry from the token's claims", () => {
    expect(tokenExpiry(token(now + 5))).toBe(now + 5);
    expect(tokenExpiry("not-a-jwt")).toBeNull();
  });

  it("renews with under 30 days left, not before, and not once expired", () => {
    expect(needsRenewal({ token: token(now + 60 * day) }, now)).toBe(false);
    expect(needsRenewal({ token: token(now + 29 * day) }, now)).toBe(true);
    expect(needsRenewal({ token: token(now - 1) }, now)).toBe(false);
    expect(isExpired({ token: token(now - 1) }, now)).toBe(true);
  });

  it("keeps a session in storage and drops an expired one", () => {
    const storage = memoryStorage();
    const session = { token: token(Date.now() / 1000 + 40 * day), userID: "google.1", email: "me@example.com" };
    saveSession(session, storage);
    expect(loadSession(storage)).toEqual(session);
    storage.setItem(storageKey, JSON.stringify({ ...session, token: token(Date.now() / 1000 - 10) }));
    expect(loadSession(storage)).toBeNull();
    expect(storage.map.has(storageKey)).toBe(false);
    saveSession(null, storage);
    expect(loadSession(storage)).toBeNull();
  });
});
