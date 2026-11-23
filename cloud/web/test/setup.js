import { cleanup } from "@testing-library/react";
import { afterEach, beforeEach, vi } from "vitest";

// The app logs every request and merge at info; tests keep only errors in their output.
beforeEach(() => {
  vi.spyOn(console, "info").mockImplementation(() => {});
});

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
});
