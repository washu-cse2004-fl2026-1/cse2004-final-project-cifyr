import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import Switcher from "../src/components/Switcher.jsx";

const n = (id, name, extra = {}) => ({ id, name, folderID: null, isQuickNote: false, layoutMode: "pages", pageCount: 3, pdf: false, updatedAt: 0, lastOpenedAt: null, isShared: false, sharedFrom: null, ...extra });
const library = {
  folders: [{ id: "F1", name: "MTX" }],
  notebooks: [n("Q", "Quick Notes", { isQuickNote: true }), n("T", "Calculus Textbook", { lastOpenedAt: 9 }), n("L", "Lab", { lastOpenedAt: 4 })],
};

function open(props = {}) {
  const calls = { status: [], created: [] };
  const sharing = {
    members: vi.fn(async () => [{ email: "sam@x.com", role: "view" }]),
    share: vi.fn(async (id, { email, role }) => [{ email: "sam@x.com", role: "view" }, { email, role }]),
    unshare: vi.fn(async () => []),
  };
  render(
    <Switcher library={library} currentID="T" phone={false} maxListHeight={600} account={{ email: "me@x.com" }}
      onOpen={() => {}} onClose={vi.fn()} onCreateNotebook={vi.fn()} onCreateFolder={vi.fn(async (name) => { calls.created.push(name); return { id: "F9" }; })}
      onUpdateNotebook={vi.fn()} onUpdateFolder={vi.fn()} onSignOut={() => {}} sharing={sharing}
      showStatus={(m) => calls.status.push(m)} {...props} />,
  );
  return { calls, sharing };
}

describe("the web index, as on the iPad", () => {
  it("shows the current book under Quick Notes, and + section on the sections line", async () => {
    const { calls } = open();
    const current = screen.getByTestId("switcher-current-book");
    expect(current.getAttribute("aria-label")).toBe("Current book, Calculus Textbook");
    expect(within(current).getByText("current book")).toBeTruthy();
    fireEvent.click(screen.getByTestId("switcher-new-folder"));
    const field = await screen.findByPlaceholderText("Section name, like MTX");
    fireEvent.change(field, { target: { value: "ECON" } });
    fireEvent.keyDown(field, { key: "Enter" });
    await waitFor(() => expect(calls.created).toEqual(["ECON"]));
  });

  it("has import, share, settings and help in the footer", () => {
    open();
    for (const id of ["switcher-import", "switcher-share", "switcher-settings", "switcher-help"]) expect(screen.getByTestId(id)).toBeTruthy();
    expect(screen.queryByTestId("switcher-import-pdf")).toBeNull();
    fireEvent.click(screen.getByTestId("switcher-help"));
    expect(screen.getByTestId("switcher-help-sheet").textContent).toContain("Scribble to erase");
  });

  it("offers sharing with people first, then a PDF copy and an .etch copy", async () => {
    const onExportPDF = vi.fn(async () => {});
    const { calls } = open({ onExportPDF });
    fireEvent.click(screen.getByTestId("switcher-share"));
    const menu = screen.getByTestId("switcher-share-menu");
    const items = within(menu).getAllByRole("menuitem").map((b) => b.getAttribute("data-testid"));
    expect(items).toEqual(["share-menu-people", "share-menu-export-pdf", "share-menu-etch"]);
    await act(async () => fireEvent.click(screen.getByTestId("share-menu-export-pdf")));
    expect(onExportPDF).toHaveBeenCalledOnce();
    await waitFor(() => expect(screen.queryByTestId("switcher-share-menu")).toBeNull());
    fireEvent.click(screen.getByTestId("switcher-share"));
    fireEvent.click(screen.getByTestId("share-menu-etch"));
    expect(calls.status).toEqual([".etch copies are made on the iPad for now"]);
  });

  it("shares the open notebook by Google address and lists who has it", async () => {
    const { sharing } = open();
    fireEvent.click(screen.getByTestId("switcher-share"));
    fireEvent.click(screen.getByTestId("share-menu-people"));
    await waitFor(() => expect(screen.getAllByTestId("share-member")).toHaveLength(1));
    expect(sharing.members).toHaveBeenCalledWith("T");
    fireEvent.change(screen.getByTestId("share-email"), { target: { value: "prof@wustl.edu" } });
    await act(async () => fireEvent.click(screen.getByTestId("share-add")));
    expect(sharing.share).toHaveBeenCalledWith("T", { email: "prof@wustl.edu", role: "edit", name: "Calculus Textbook" });
    await waitFor(() => expect(screen.getAllByTestId("share-member")).toHaveLength(2));
  });

  it("doesn't offer sharing Quick Notes with people", () => {
    open({ currentID: "Q" });
    fireEvent.click(screen.getByTestId("switcher-share"));
    expect(screen.queryByTestId("share-menu-people")).toBeNull();
  });

  it("imports a picked PDF into the section being looked at, and sends .etch files to the iPad", async () => {
    const onImportPDF = vi.fn(async () => {});
    const { calls } = open({ onImportPDF });
    const input = screen.getByTestId("switcher-import-file");
    expect(input.getAttribute("accept")).toContain(".etch");
    const pdf = new File(["%PDF"], "Problem Set 5.pdf", { type: "application/pdf" });
    await act(async () => fireEvent.change(input, { target: { files: [pdf] } }));
    expect(onImportPDF).toHaveBeenCalledWith(pdf, { folderID: null });
    await act(async () => fireEvent.change(input, { target: { files: [new File(["x"], "Lab.etch")] } }));
    expect(calls.status).toEqual(["Importing Problem Set 5.pdf", "Open .etch files on the iPad for now"]);
  });
});
