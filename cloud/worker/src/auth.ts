// Sign in with Apple, and Etch's own session tokens.
//
// The iPad (and later the web app) sends the identity token Apple gave it; once its signature, issuer, audience and
// expiry check out, the writer gets a session token signed with SESSION_SECRET. Every file request carries that.

export interface AuthEnv {
  SESSION_SECRET: string;
  APPLE_AUDIENCES: string;
  // Test-only: a JWKS to check Apple tokens against instead of fetching Apple's. Never set in wrangler.jsonc.
  APPLE_JWKS?: string;
}

export class AuthError extends Error {
  constructor(message: string, readonly status = 401) {
    super(message);
  }
}

const appleIssuer = "https://appleid.apple.com";
const appleKeysURL = "https://appleid.apple.com/auth/keys";
export const sessionLifetimeSeconds = 60 * 24 * 60 * 60;

interface JWK extends JsonWebKey {
  kid?: string;
}

let cachedAppleKeys: { keys: JWK[]; fetchedAt: number } | undefined;

async function appleKeys(env: AuthEnv): Promise<JWK[]> {
  if (env.APPLE_JWKS) return (JSON.parse(env.APPLE_JWKS) as { keys: JWK[] }).keys;
  // Apple rotates keys rarely; an hour's cache keeps sign-ins from fetching them each time.
  if (cachedAppleKeys && Date.now() - cachedAppleKeys.fetchedAt < 60 * 60 * 1000) return cachedAppleKeys.keys;
  const response = await fetch(appleKeysURL);
  if (!response.ok) throw new AuthError(`Apple's keys didn't load: HTTP ${response.status}`, 503);
  const body = (await response.json()) as { keys: JWK[] };
  cachedAppleKeys = { keys: body.keys, fetchedAt: Date.now() };
  console.log("Fetched Apple's sign-in keys", { count: body.keys.length });
  return body.keys;
}

function base64urlDecode(text: string): Uint8Array {
  const padded = text.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((text.length + 3) % 4);
  let binary: string;
  try {
    binary = atob(padded);
  } catch {
    throw new AuthError("The token isn't base64url");
  }
  return Uint8Array.from(binary, (c) => c.charCodeAt(0));
}

export function base64urlEncode(bytes: Uint8Array | string): string {
  const data = typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes;
  let binary = "";
  for (const byte of data) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function decodeJSON<T>(part: string, what: string): T {
  try {
    return JSON.parse(new TextDecoder().decode(base64urlDecode(part))) as T;
  } catch (error) {
    throw new AuthError(`The token's ${what} isn't JSON: ${String(error)}`);
  }
}

interface AppleClaims {
  iss?: string;
  aud?: string;
  sub?: string;
  exp?: number;
  email?: string;
}

// The writer's stable Apple ID for this app: the token's subject, once Apple's signature and claims check out.
export async function verifyAppleToken(token: string, env: AuthEnv, now = Date.now() / 1000): Promise<string> {
  const parts = token.split(".");
  if (parts.length !== 3) throw new AuthError("The Apple token isn't a JWT");
  const header = decodeJSON<{ alg?: string; kid?: string }>(parts[0], "header");
  const claims = decodeJSON<AppleClaims>(parts[1], "claims");
  if (header.alg !== "RS256") throw new AuthError(`The Apple token is signed with ${header.alg}, not RS256`);
  const jwk = (await appleKeys(env)).find((key) => key.kid === header.kid);
  if (!jwk) throw new AuthError(`No Apple key has id ${header.kid}`);
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
  const signed = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const valid = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, base64urlDecode(parts[2]), signed);
  if (!valid) throw new AuthError("The Apple token's signature doesn't match Apple's key");
  if (claims.iss !== appleIssuer) throw new AuthError(`The Apple token was issued by ${claims.iss}`);
  const audiences = env.APPLE_AUDIENCES.split(",").map((a) => a.trim()).filter(Boolean);
  if (!claims.aud || !audiences.includes(claims.aud)) throw new AuthError(`The Apple token is for ${claims.aud}, not this app`);
  if (!claims.exp || claims.exp < now) throw new AuthError("The Apple token has expired");
  if (!claims.sub || !/^[A-Za-z0-9._-]{1,128}$/.test(claims.sub)) throw new AuthError("The Apple token has no usable subject");
  return `apple.${claims.sub}`;
}

async function hmacKey(secret: string): Promise<CryptoKey> {
  if (!secret || secret.length < 32) throw new AuthError("SESSION_SECRET is missing or shorter than 32 characters", 500);
  return crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

export async function issueSession(userID: string, env: AuthEnv, now = Math.floor(Date.now() / 1000)): Promise<string> {
  const header = base64urlEncode(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const claims = base64urlEncode(JSON.stringify({ sub: userID, iat: now, exp: now + sessionLifetimeSeconds }));
  const signature = await crypto.subtle.sign("HMAC", await hmacKey(env.SESSION_SECRET), new TextEncoder().encode(`${header}.${claims}`));
  return `${header}.${claims}.${base64urlEncode(new Uint8Array(signature))}`;
}

// The user a request's `Authorization: Bearer` session token belongs to.
export async function sessionUser(request: Request, env: AuthEnv, now = Date.now() / 1000): Promise<string> {
  const header = request.headers.get("authorization") ?? "";
  const match = /^Bearer (.+)$/.exec(header);
  if (!match) throw new AuthError("Sign in first: no session token was sent");
  const parts = match[1].split(".");
  if (parts.length !== 3) throw new AuthError("The session token isn't a JWT");
  const valid = await crypto.subtle.verify("HMAC", await hmacKey(env.SESSION_SECRET), base64urlDecode(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
  if (!valid) throw new AuthError("The session token's signature doesn't match");
  const claims = decodeJSON<{ sub?: string; exp?: number }>(parts[1], "claims");
  if (!claims.exp || claims.exp < now) throw new AuthError("The session has expired; sign in again");
  if (!claims.sub) throw new AuthError("The session token names no user");
  return claims.sub;
}
