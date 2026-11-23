// Sign in with Apple, and Etch's own session tokens.
//
// The iPad (and later the web app) sends the identity token Apple gave it; once its signature, issuer, audience and
// expiry check out, the writer gets a session token signed with SESSION_SECRET. Every file request carries that.

export interface AuthEnv {
  SESSION_SECRET: string;
  APPLE_AUDIENCES: string;
  // Comma-separated OAuth client IDs (the iPad's, later the web's) whose Google ID tokens sign people in.
  GOOGLE_CLIENT_IDS?: string;
  // Test-only: key sets to check tokens against instead of fetching the provider's. Never set in wrangler.jsonc.
  APPLE_JWKS?: string;
  GOOGLE_JWKS?: string;
}

export class AuthError extends Error {
  constructor(message: string, readonly status = 401) {
    super(message);
  }
}

export const sessionLifetimeSeconds = 60 * 24 * 60 * 60;

interface JWK extends JsonWebKey {
  kid?: string;
}

// Who can vouch for a writer: an OpenID provider's issuers, where its signing keys are, and which of our app IDs its
// tokens must be for.
interface Provider {
  name: "apple" | "google";
  title: string;
  issuers: string[];
  keysURL: string;
  audiences: (env: AuthEnv) => string[];
  override: (env: AuthEnv) => string | undefined;
}

const list = (value: string | undefined) => (value ?? "").split(",").map((part) => part.trim()).filter(Boolean);

export const providers: Record<"apple" | "google", Provider> = {
  apple: {
    name: "apple", title: "Apple", issuers: ["https://appleid.apple.com"], keysURL: "https://appleid.apple.com/auth/keys",
    audiences: (env) => list(env.APPLE_AUDIENCES), override: (env) => env.APPLE_JWKS,
  },
  google: {
    name: "google", title: "Google", issuers: ["https://accounts.google.com", "accounts.google.com"],
    keysURL: "https://www.googleapis.com/oauth2/v3/certs",
    audiences: (env) => list(env.GOOGLE_CLIENT_IDS), override: (env) => env.GOOGLE_JWKS,
  },
};

const cachedKeys = new Map<string, { keys: JWK[]; fetchedAt: number }>();

async function signingKeys(provider: Provider, env: AuthEnv): Promise<JWK[]> {
  const override = provider.override(env);
  if (override) return (JSON.parse(override) as { keys: JWK[] }).keys;
  // Providers rotate keys rarely; an hour's cache keeps sign-ins from fetching them each time.
  const cached = cachedKeys.get(provider.name);
  if (cached && Date.now() - cached.fetchedAt < 60 * 60 * 1000) return cached.keys;
  const response = await fetch(provider.keysURL);
  if (!response.ok) throw new AuthError(`${provider.title}'s keys didn't load: HTTP ${response.status}`, 503);
  const body = (await response.json()) as { keys: JWK[] };
  cachedKeys.set(provider.name, { keys: body.keys, fetchedAt: Date.now() });
  console.log("Fetched sign-in keys", { provider: provider.name, count: body.keys.length });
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

interface IdentityClaims {
  iss?: string;
  aud?: string;
  sub?: string;
  exp?: number;
  email?: string;
  email_verified?: boolean | string;
}

export interface Identity {
  userID: string;
  // Lowercased, and only when the provider says it checked the address: shares are addressed by it.
  email?: string;
}

// The writer's stable ID with a provider, once its signature and claims check out: "google.<sub>", "apple.<sub>".
export async function verifyIdentityToken(provider: Provider, token: string, env: AuthEnv, now = Date.now() / 1000): Promise<Identity> {
  const what = `The ${provider.title} token`;
  const parts = token.split(".");
  if (parts.length !== 3) throw new AuthError(`${what} isn't a JWT`);
  const header = decodeJSON<{ alg?: string; kid?: string }>(parts[0], "header");
  const claims = decodeJSON<IdentityClaims>(parts[1], "claims");
  if (header.alg !== "RS256") throw new AuthError(`${what} is signed with ${header.alg}, not RS256`);
  const jwk = (await signingKeys(provider, env)).find((key) => key.kid === header.kid);
  if (!jwk) throw new AuthError(`No ${provider.title} key has id ${header.kid}`);
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
  const signed = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
  const valid = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, base64urlDecode(parts[2]), signed);
  if (!valid) throw new AuthError(`${what}'s signature doesn't match ${provider.title}'s key`);
  if (!claims.iss || !provider.issuers.includes(claims.iss)) throw new AuthError(`${what} was issued by ${claims.iss}`);
  if (!claims.aud || !provider.audiences(env).includes(claims.aud)) throw new AuthError(`${what} is for ${claims.aud}, not this app`);
  if (!claims.exp || claims.exp < now) throw new AuthError(`${what} has expired`);
  if (!claims.sub || !/^[A-Za-z0-9._-]{1,128}$/.test(claims.sub)) throw new AuthError(`${what} has no usable subject`);
  const verified = claims.email_verified === true || claims.email_verified === "true";
  const email = verified && typeof claims.email === "string" && claims.email.includes("@") ? claims.email.toLowerCase() : undefined;
  return { userID: `${provider.name}.${claims.sub}`, email };
}

export const verifyAppleToken = (token: string, env: AuthEnv, now?: number) => verifyIdentityToken(providers.apple, token, env, now);

async function hmacKey(secret: string): Promise<CryptoKey> {
  if (!secret || secret.length < 32) throw new AuthError("SESSION_SECRET is missing or shorter than 32 characters", 500);
  return crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

export async function issueSession(userID: string, env: AuthEnv, now = Math.floor(Date.now() / 1000), email?: string): Promise<string> {
  const header = base64urlEncode(JSON.stringify({ alg: "HS256", typ: "JWT" }));
  const claims = base64urlEncode(JSON.stringify({ sub: userID, iat: now, exp: now + sessionLifetimeSeconds, ...(email ? { email } : {}) }));
  const signature = await crypto.subtle.sign("HMAC", await hmacKey(env.SESSION_SECRET), new TextEncoder().encode(`${header}.${claims}`));
  return `${header}.${claims}.${base64urlEncode(new Uint8Array(signature))}`;
}

// The user a request's `Authorization: Bearer` session token belongs to.
export async function sessionUser(request: Request, env: AuthEnv, now = Date.now() / 1000): Promise<string> {
  return (await sessionIdentity(request, env, now)).userID;
}

// Sessions from before sharing carry no email; signing in again adds it.
// A browser can't set headers on a WebSocket, so the web app sends its session as a subprotocol, "bearer.<token>",
// beside "etch"; the token never goes in the URL, where logs would keep it.
export function webSocketBearer(request: Request): string | null {
  if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") return null;
  const offered = (request.headers.get("sec-websocket-protocol") ?? "").split(",").map((p) => p.trim());
  const token = offered.find((p) => p.startsWith("bearer."))?.slice("bearer.".length);
  return token ? `Bearer ${token}` : null;
}

export async function sessionIdentity(request: Request, env: AuthEnv, now = Date.now() / 1000): Promise<Identity> {
  const header = request.headers.get("authorization") ?? webSocketBearer(request) ?? "";
  const match = /^Bearer (.+)$/.exec(header);
  if (!match) throw new AuthError("Sign in first: no session token was sent");
  const parts = match[1].split(".");
  if (parts.length !== 3) throw new AuthError("The session token isn't a JWT");
  const valid = await crypto.subtle.verify("HMAC", await hmacKey(env.SESSION_SECRET), base64urlDecode(parts[2]),
    new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
  if (!valid) throw new AuthError("The session token's signature doesn't match");
  const claims = decodeJSON<{ sub?: string; exp?: number; email?: string }>(parts[1], "claims");
  if (!claims.exp || claims.exp < now) throw new AuthError("The session has expired; sign in again");
  if (!claims.sub) throw new AuthError("The session token names no user");
  return { userID: claims.sub, email: typeof claims.email === "string" ? claims.email : undefined };
}
