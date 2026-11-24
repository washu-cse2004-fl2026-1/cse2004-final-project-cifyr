import { cleanup } from "@testing-library/react";
import { afterEach, beforeEach, vi } from "vitest";
import { resetPens } from "../src/editor/input.js";
import { InertSocket } from "./support/fakeSocket.js";

// jsdom has no 2D canvas; drawing code treats a missing context as "nothing to draw", quietly.
HTMLCanvasElement.prototype.getContext = () => null;

// jsdom's WebSocket would really dial the live room; tests that want one pass their own.
globalThis.WebSocket = InertSocket;

// The app logs every request and merge at info; tests keep only errors in their output.
beforeEach(() => {
  vi.spyOn(console, "info").mockImplementation(() => {});
  // A pen seen is remembered for the whole tab; each test starts in a fresh one.
  resetPens();
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});
