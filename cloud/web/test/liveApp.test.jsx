import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { createApi } from "../src/api.js";
import App from "../src/App.jsx";
import { inkPage, makeStroke } from "../src/ink.js";
import { encodeNotebookDocument, makeNotebookDocument, paths } from "../src/library.js";
import { storageKey } from "../src/session.js";
import { fakeServer } from "./fakeServer.js";
import { socketClass } from "./support/fakeSocket.js";

const b64 = (value) => btoa(JSON.stringify(value)).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
const token = `${b64({ alg: "HS256" })}.${b64({ sub: "google.1", exp: Math.floor(Date.now() / 1000) + 50 * 86400 })}.sig`;
const ipad = { id: "peer-ipad", name: "Ivy", color: "#B11226", role: "edit" };

function library() {
  const server = fakeServer({ token });
  const doc = makeNotebookDocument("Quick Notes", { isQuickNote: true });
  const pageID = doc.notebook.pages[0].id;
  server.write(paths.notebook(doc.notebook.id), encodeNotebookDocument(doc));
  server.write(paths.ink(doc.notebook.id, pageID), inkPage([]));
  localStorage.setItem(storageKey, JSON.stringify({ token, userID: "google.1", email: "me@example.com" }));
  localStorage.setItem("etch.writingHand", "right");
  return { server, doc, pageID };
}

beforeEach(() => {
  localStorage.clear();
  location.hash = "";
});

describe("live writing in the app", () => {
  it("joins the open notebook's room, shows who's here and their ink, sends its own, and refreshes on a save", async () => {
    const { server, doc, pageID } = library();
    const Socket = socketClass();
    render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={{ baseURL: "https://etch.test", googleClientID: "" }} liveSocket={Socket} />);
    await screen.findByRole("img", { name: /Page 1, 0 strokes/ });
    await waitFor(() => expect(Socket.instances.length).toBeGreaterThan(0));
    const socket = Socket.instances.at(-1);
    expect(socket.url).toBe(`wss://etch.test/v1/live/google.1/${doc.notebook.id}`);
    expect(socket.protocols).toEqual(["etch", `bearer.${token}`]);

    act(() => {
      socket.open();
      socket.deliver({ t: "welcome", you: { id: "peer-web", name: "Me", color: "#000000", role: "owner" }, peers: [ipad] });
    });
    expect(screen.getByRole("img", { name: "Ivy is here" })).toBeTruthy();
    await waitFor(() => expect(socket.sentOf("page")).toEqual([{ t: "page", page: pageID }]));

    // Their stroke in progress shows their initial at the tip; their finished stroke lands on the page.
    act(() => socket.deliver({ t: "pts", page: pageID, s: "k1", p: [100, 100, 120, 110], c: "#112233", w: 3.5, from: "peer-ipad" }));
    expect(document.querySelector(".peer-badge.is-tip")?.textContent).toBe("I");
    const theirs = makeStroke({ ink: "pen", color: [0.07, 0.13, 0.2, 1], points: [{ x: 100, y: 100, t: 0, width: 3.23, force: 1 }, { x: 120, y: 110, t: 0.1, width: 3.23, force: 1 }] });
    act(() => {
      socket.deliver({ t: "end", s: "k1", from: "peer-ipad" });
      socket.deliver({ t: "add", page: pageID, d: "UEtEcmF3aW5n", k: inkPage([theirs]), from: "peer-ipad" });
    });
    expect(await screen.findByRole("img", { name: /Page 1, 1 strokes/ })).toBeTruthy();
    expect(document.querySelector(".peer-badge.is-tip")).toBeNull();

    // A stroke written here streams as points, then goes as portable ink.
    const workspace = document.querySelector(".workspace");
    fireEvent.pointerDown(workspace, { pointerId: 1, pointerType: "pen", button: 0, buttons: 1, clientX: 400, clientY: 300, pressure: 0.5 });
    fireEvent.pointerMove(workspace, { pointerId: 1, pointerType: "pen", buttons: 1, clientX: 460, clientY: 330, pressure: 0.5 });
    fireEvent.pointerUp(workspace, { pointerId: 1, pointerType: "pen", clientX: 460, clientY: 330 });
    expect(socket.sentOf("pts").length).toBeGreaterThan(0);
    expect(socket.sentOf("end")).toHaveLength(1);
    const add = socket.sentOf("add");
    expect(add).toHaveLength(1);
    expect(add[0].k.strokes).toHaveLength(1);
    expect(add[0].k.strokes[0].id).not.toBe(theirs.id);
    expect(add[0].d).toBeUndefined();

    const versions = () => server.requests.filter((r) => r.path === "/v1/version").length;
    const before = versions();
    act(() => {
      socket.deliver({ t: "saved", from: "server" });
      socket.deliver({ t: "saved", from: "server" });
    });
    await waitFor(() => expect(versions()).toBe(before + 1));
  });

  it("joins a shared notebook's room under its owner", async () => {
    const { server } = library();
    const lab = makeNotebookDocument("Lab");
    server.write(paths.notebook(lab.notebook.id), encodeNotebookDocument(lab));
    server.shared.set(`google.9/${lab.notebook.id}`, {
      entry: { owner: "google.9", ownerEmail: "friend@example.com", notebookID: lab.notebook.id, name: "Lab", role: "edit" },
      version: 1,
    });
    location.hash = `#/s/google.9/${lab.notebook.id}`;
    const Socket = socketClass();
    render(<App apiFactory={(o) => createApi({ ...o, fetch: server.fetch })} settings={{ baseURL: "https://etch.test", googleClientID: "" }} liveSocket={Socket} />);
    await waitFor(() => expect(Socket.instances.length).toBeGreaterThan(0));
    expect(Socket.instances.at(-1).url).toBe(`wss://etch.test/v1/live/google.9/${lab.notebook.id}`);
  });
});
