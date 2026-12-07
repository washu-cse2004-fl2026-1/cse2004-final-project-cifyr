import { generateKeyPairSync } from "node:crypto";
import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

// A throwaway key stands in for Apple's: the worker checks tokens against its public half (APPLE_JWKS), and the tests
// sign with the private half.
const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const kid = "test-key";

export default defineConfig({
  // One usage meter serves the whole bucket, so test files that fill it up mustn't run alongside the others.
  test: { fileParallelism: false },
  plugins: [
    cloudflareTest({
      wrangler: { configPath: "./wrangler.jsonc" },
      miniflare: {
        bindings: {
          SESSION_SECRET: "test-session-secret-that-is-long-enough-for-hmac",
          APPLE_JWKS: JSON.stringify({ keys: [{ ...publicKey.export({ format: "jwk" }), kid, alg: "RS256", use: "sig" }] }),
          GOOGLE_JWKS: JSON.stringify({ keys: [{ ...publicKey.export({ format: "jwk" }), kid, alg: "RS256", use: "sig" }] }),
          GOOGLE_CLIENT_IDS: "ios-client.apps.googleusercontent.com, web-client.apps.googleusercontent.com",
          TEST_APPLE_PRIVATE_JWK: JSON.stringify({ ...privateKey.export({ format: "jwk" }), kid }),
          WEB_ORIGINS: "https://etch.example",
          ADMIN_TOKEN: "test-admin-token-that-is-at-least-32-characters",
        },
      },
    }),
  ],
});
