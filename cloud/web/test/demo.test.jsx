import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { createApi, ownScope } from "../src/api.js";
import App from "../src/App.jsx";
import { createDemoApi, demoMode } from "../src/demo/demoApi.js";
import { demoServer, memoryStorage } from "../src/demo/demoServer.js";
import { welcomeLines, welcomeStrokes } from "../src/demo/seed.js";
import { strokeBounds } from "../src/ink.js";
import { defaultPageSize, parseNotebookDocument } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { fakeServer } from "./fakeServer.js";

const settings = { baseURL: "https://etch.test", googleClientID: "" };

beforeEach(() => {
  localStorage.clear();
  localStorage.setItem("etch.writingHand", "right");
  history.replaceState(null, "", "/");
});

const demoAt = (storage) => createApi({ baseURL: "https://demo.test", getToken: () => "demo", fetch: demoServer({ storage }).fetch });

describe("the demo's server", () => {
  it("starts an empty browser on Quick Notes with the welcome page written in", async () => {
    const storage = memoryStorage();
    const api = demoAt(storage);
    const files = await api.listFiles(ownScope);
    const notebookFile = files.find((f) => f.path.endsWith("notebook.json"));
    const { json } = await api.readJSON(ownScope, notebookFile.path);
    const { notebook } = parseNotebookDocument(json);
    expect(notebook).toMatchObject({ name: "Quick Notes", isQuickNote: true });
    expect(notebook.pages[0].paper).toBe("dotted");
    const ink = files.find((f) => f.path.endsWith(".ink.json"));
    expect(ink.path).toContain(notebook.pages[0].id);
    expect((await api.readJSON(ownScope, ink.path)).json.strokes.length).toBeGreaterThan(100);
    await waitFor(() => expect(storage.files.size).toBe(2));
  });

  it("keeps what's written, text and bytes, for the next visit, without starting over", async () => {
    const storage = memoryStorage();
    const first = demoAt(storage);
    await first.writeFile(ownScope, "notebooks/A/notebook.json", '{"x":1}', null);
    await first.writeFile(ownScope, "notebooks/A/assets/b.pdf", new Uint8Array([37, 80, 68, 70]), null, { contentType: "application/pdf" });
    await waitFor(() => expect(storage.files.size).toBe(4));

    const again = demoAt(storage);
    const files = await again.listFiles(ownScope);
    expect(files).toHaveLength(4);
    expect((await again.readJSON(ownScope, "notebooks/A/notebook.json")).json).toEqual({ x: 1 });
    const { response } = await again.readFile(ownScope, "notebooks/A/assets/b.pdf");
    expect([...new Uint8Array(await response.arrayBuffer())]).toEqual([37, 80, 68, 70]);
  });

  it("moves the library version on each write and never reports a conflict", async () => {
    const api = demoAt(memoryStorage());
    const before = await api.version();
    const saved = await api.writeFile(ownScope, "notebooks/A/notebook.json", "{}", '"stale"');
    expect(saved.conflicted).toBe(false);
    expect(await api.version()).toBe(before + 1);
    expect(await api.conflictVersions(ownScope, "notebooks/A/notebook.json")).toEqual([]);
    expect(await api.sharedNotebooks()).toEqual([]);
  });

  it("says sharing needs a Google sign-in", async () => {
    const api = demoAt(memoryStorage());
    await expect(api.members("A")).rejects.toThrow(/Sign in with Google to share/);
  });

  it("writes every welcome line inside the page", () => {
    const strokes = welcomeStrokes();
    const boxes = strokes.map(strokeBounds);
    expect(Math.min(...boxes.map((b) => b.x))).toBeGreaterThan(0);
    expect(Math.max(...boxes.map((b) => b.x + b.width))).toBeLessThan(defaultPageSize.width);
    expect(Math.max(...boxes.map((b) => b.y + b.height))).toBeLessThan(defaultPageSize.height / 2);
    expect(welcomeLines.at(-1)).toMatch(/define/);
  });
});

describe("opening the demo", () => {
  class NoSocket {
    static made = 0;
    constructor() {
      NoSocket.made++;
    }
  }
  const app = (storage = memoryStorage()) => {
    const server = fakeServer();
    const ui = render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={settings} liveSocket={NoSocket}
      demoFactory={() => createDemoApi({ server: demoServer({ storage }) })} />);
    return { server, ui, storage };
  };

  it("opens Quick Notes with the welcome page from the sign-in card, with no account and no server", async () => {
    NoSocket.made = 0;
    const { server } = app();
    fireEvent.click(screen.getByTestId("signin-demo"));
    expect(await screen.findByRole("button", { name: /Quick Notes\. Open the notebook index/ })).toBeTruthy();
    expect(await screen.findByRole("img", { name: /Page 1, \d{3,} strokes/ })).toBeTruthy();
    expect(server.requests).toEqual([]);
    expect(NoSocket.made).toBe(0);
    expect(demoMode.read()).toBe(true);
    expect(localStorage.getItem(storageKey)).toBeNull();
  });

  it("stays in the demo on reload, and goes back to the sign-in card from Settings", async () => {
    const storage = memoryStorage();
    demoMode.write(true);
    const { ui } = app(storage);
    expect(await screen.findByRole("button", { name: /Quick Notes\. Open the notebook index/ })).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Notebooks" }));
    const index = await screen.findByTestId("notebook-switcher");
    fireEvent.click(within(index).getByTestId("switcher-share"));
    expect(screen.queryByTestId("share-menu-people")).toBeNull();
    expect(screen.getByTestId("share-menu-export-pdf")).toBeTruthy();
    fireEvent.click(within(index).getByTestId("switcher-settings"));
    expect(screen.getByText("These notebooks are kept in this browser only.")).toBeTruthy();
    fireEvent.click(screen.getByTestId("settings-leave-demo"));
    expect(await screen.findByTestId("signin-demo")).toBeTruthy();
    expect(demoMode.read()).toBe(false);
    ui.unmount();

    app(storage);
    fireEvent.click(screen.getByTestId("signin-demo"));
    expect(await screen.findByRole("img", { name: /Page 1, \d{3,} strokes/ })).toBeTruthy();
    expect(storage.files.size).toBe(2);
  });
});
