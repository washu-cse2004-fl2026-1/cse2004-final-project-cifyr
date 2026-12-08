// The demo: the signed-in app against a sync server inside this browser, for anyone without an account.

import { createApi } from "../api.js";
import { demoServer } from "./demoServer.js";

const storageKey = "etch.demo";

export const demoAccount = Object.freeze({ userID: "demo", email: null, demo: true });

// Whether this browser was last in the demo, so a reload stays there.
export const demoMode = {
  read(storage = globalThis.localStorage) {
    try {
      return storage?.getItem(storageKey) === "1";
    } catch (err) {
      console.error("couldn't read whether the demo was open", { err });
      return false;
    }
  },
  write(on, storage = globalThis.localStorage) {
    try {
      if (on) storage?.setItem(storageKey, "1");
      else storage?.removeItem(storageKey);
    } catch (err) {
      console.error("couldn't remember whether the demo is open", { on, err });
    }
  },
};

export function createDemoApi({ server = demoServer() } = {}) {
  return createApi({ baseURL: "https://demo.etch.invalid", getToken: () => "demo", fetch: server.fetch });
}
