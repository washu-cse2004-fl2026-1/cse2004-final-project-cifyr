// The Etch session the worker issues for a Google sign-in, kept in localStorage. Sessions last 60 days; one with
// under 30 left is traded for a fresh one, so a browser that opens Etch now and then never has to sign in again.

export const storageKey = "etch.session";
export const renewWithin = 30 * 24 * 60 * 60;

/** @typedef {{ token: string, userID: string, email: string | null }} Session */

function base64urlJSON(part) {
  const base64 = part.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(part.length / 4) * 4, "=");
  const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  return JSON.parse(new TextDecoder().decode(bytes));
}

// Seconds since 1970 the session token stops working, from its JWT claims; null when it can't be read.
export function tokenExpiry(token) {
  try {
    const exp = base64urlJSON(String(token).split(".")[1]).exp;
    return typeof exp === "number" ? exp : null;
  } catch (err) {
    console.error("couldn't read the session token's expiry", { err });
    return null;
  }
}

export function isExpired(session, now = Date.now() / 1000) {
  const exp = tokenExpiry(session?.token);
  return exp === null || exp <= now;
}

export function needsRenewal(session, now = Date.now() / 1000) {
  const exp = tokenExpiry(session?.token);
  return exp !== null && exp > now && exp - now < renewWithin;
}

/** @returns {Session | null} */
export function loadSession(storage = globalThis.localStorage) {
  try {
    const raw = storage?.getItem(storageKey);
    if (!raw) return null;
    const session = JSON.parse(raw);
    if (typeof session?.token !== "string" || typeof session?.userID !== "string") return null;
    if (isExpired(session)) {
      console.info("the saved session has expired", { userID: session.userID });
      storage.removeItem(storageKey);
      return null;
    }
    return session;
  } catch (err) {
    console.error("couldn't read the saved session", { err });
    return null;
  }
}

export function saveSession(session, storage = globalThis.localStorage) {
  try {
    if (session) storage?.setItem(storageKey, JSON.stringify(session));
    else storage?.removeItem(storageKey);
  } catch (err) {
    console.error("couldn't save the session", { userID: session?.userID, err });
  }
}
