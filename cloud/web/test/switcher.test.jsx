import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import Switcher from "../src/components/Switcher.jsx";

// pdf.js doesn't run in jsdom; the import sheet only needs each page's size.
vi.mock("../src/editor/paper.js", async (original) => ({ ...(await original()), pdfPageSizes: vi.fn(async () => [{ width: 612, height: 792 }, { width: 612, height: 792 }]) }));

beforeEach(() => localStorage.clear());

const n = (id, name, extra = {}) => ({ id, name, folderID: null, isQuickNote: false, layoutMode: "pages", pageCount: 3, pdf: false, updatedAt: 0, lastOpenedAt: null, isShared: false, sharedFrom: null, ...extra });
const library = {
  folders: [{ id: "F1", name: "MTX" }],
  notebooks: [n("Q", "Quick Notes", { isQuickNote: true }), n("T", "Calculus Textbook", { lastOpenedAt: 9 }), n("L", "Lab", { lastOpenedAt: 4 }), n("S", "Sketch", { layoutMode: "canvas" })],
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

  const pick = async (name = "Problem Set 5.pdf") => {
    const pdf = new File(["%PDF"], name, { type: "application/pdf" });
    // jsdom's File has no arrayBuffer(), which every browser's does.
    pdf.arrayBuffer = async () => new TextEncoder().encode("%PDF").buffer;
    await act(async () => fireEvent.change(screen.getByTestId("switcher-import-file"), { target: { files: [pdf] } }));
    return screen.findByTestId("import-pdf-sheet");
  };
  const done = (label) => screen.getByRole("button", { name: label });

  it("asks where a picked PDF goes, as the iPad does, and needs a section for a new notebook", async () => {
    const onImportPDF = vi.fn(async () => {});
    open({ onImportPDF });
    expect(screen.getByTestId("switcher-import-file").getAttribute("accept")).toContain(".etch");
    await pick();
    expect(screen.getByTestId("import-name").value).toBe("Problem Set 5");
    expect(screen.getByText("2 pages")).toBeTruthy();
    expect(done("Import").disabled, "no section chosen yet").toBe(true);
    fireEvent.click(screen.getByTestId("import-folder"));
    fireEvent.change(screen.getByTestId("import-name"), { target: { value: "PS5" } });
    await act(async () => fireEvent.click(done("Import")));
    expect(onImportPDF).toHaveBeenCalledWith(expect.objectContaining({ name: "PS5", folderID: "F1", newFolderName: null, sizes: [{ width: 612, height: 792 }, { width: 612, height: 792 }] }));
    expect(onImportPDF.mock.calls[0][0].bytes).toBeInstanceOf(Uint8Array);
  });

  it("makes a new section for the PDF when one is named, and suggests the section used last", async () => {
    const onImportPDF = vi.fn(async () => {});
    open({ onImportPDF });
    await pick();
    fireEvent.change(screen.getByTestId("import-new-folder"), { target: { value: "ECON" } });
    await act(async () => fireEvent.click(done("Import")));
    expect(onImportPDF).toHaveBeenCalledWith(expect.objectContaining({ folderID: null, newFolderName: "ECON" }));
  });

  it("suggests the section a PDF went to last time", async () => {
    localStorage.setItem("etch.lastImportFolder", "F1");
    open({ onImportPDF: vi.fn() });
    await pick();
    expect(screen.getByTestId("import-folder").getAttribute("aria-pressed")).toBe("true");
    expect(done("Import").disabled).toBe(false);
  });

  it("adds the pages to a notebook, the open one first, leaving out endless canvases", async () => {
    const onAppendPDF = vi.fn(async () => {});
    open({ onImportPDF: vi.fn(), onAppendPDF });
    await pick();
    fireEvent.click(screen.getByRole("radio", { name: "Add to a notebook" }));
    const choices = screen.getAllByTestId("import-target-notebook").map((b) => b.textContent);
    expect(choices[0]).toContain("Calculus Textbook");
    expect(choices.some((c) => c.includes("Sketch"))).toBe(false);
    expect(screen.getByText("The 2 pages go after the notebook's last page, each keeping its own shape.")).toBeTruthy();
    await act(async () => fireEvent.click(done("Add Pages")));
    expect(onAppendPDF).toHaveBeenCalledWith(expect.objectContaining({ notebookID: "T" }));
  });

  it("keeps the sheet open and says why when the import fails", async () => {
    open({ onImportPDF: vi.fn(async () => { throw new Error("Etch is at its free limit"); }) });
    await pick();
    fireEvent.click(screen.getByTestId("import-folder"));
    await act(async () => fireEvent.click(done("Import")));
    expect(screen.getByTestId("import-problem").textContent).toBe("Etch is at its free limit");
    expect(screen.getByTestId("import-pdf-sheet")).toBeTruthy();
  });

  it("sends .etch files to the iPad for now", async () => {
    const { calls } = open({ onImportPDF: vi.fn() });
    await act(async () => fireEvent.change(screen.getByTestId("switcher-import-file"), { target: { files: [new File(["x"], "Lab.etch")] } }));
    expect(calls.status).toEqual(["Open .etch files on the iPad for now"]);
    expect(screen.queryByTestId("import-pdf-sheet")).toBeNull();
  });
});
