import PDFKit
import Testing
import UIKit
@testable import Etch

// The page editor's store operations, PDF pages of other shapes, appending a PDF to a notebook, and launching back
// into the notebook and spot the writer left.
@MainActor
struct PageEditorTests {
    private func makeStore(root: URL? = nil) async -> (AppStore, URL) {
        let root = root ?? TestScratch.directory("page-editor")
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        return (store, root)
    }

    // Opening dates are saved to the second. Rather than sleep past one, every notebook but `newest` is opened a minute
    // earlier on disk, before the next launch reads it.
    private func makeNewestOpened(_ newest: UUID, root: URL) async throws {
        let repository = NoteRepository(rootURL: root)
        var library = try await repository.loadLibrary()
        for index in library.notebooks.indices where library.notebooks[index].id != newest {
            library.notebooks[index].lastOpenedAt = library.notebooks[index].lastOpenedAt?.addingTimeInterval(-60)
        }
        try await repository.saveLibrary(library)
    }

    private func pages(_ store: AppStore, _ id: UUID) -> [NotePage] {
        store.library.notebooks.first { $0.id == id }?.pages.sorted { $0.order < $1.order } ?? []
    }

    // Pages of three shapes: a landscape slide, a tall receipt, and a portrait page turned 90 degrees, which shows wide.
    private func mixedPDF() throws -> URL {
        let url = TestScratch.uniqueFile("Mixed", fileExtension: "pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: url) { context in
            context.beginPage()
            context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 300, height: 900), pageInfo: [:])
            context.beginPage(withBounds: CGRect(x: 0, y: 0, width: 612, height: 792), pageInfo: [:])
        }
        let document = try #require(PDFDocument(url: url))
        document.page(at: 2)?.rotation = 90
        #expect(document.write(to: url))
        return url
    }

    @Test func pagesAreInsertedMovedAndRenumbered() async throws {
        let (store, _) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Lab", paper: .grid))
        let first = try #require(pages(store, id).first?.id)
        let second = try #require(await store.insertPage(into: id, at: 1, paper: .dotted))
        let between = try #require(await store.insertPage(into: id, at: 1))
        #expect(pages(store, id).map(\.id) == [first, between, second])
        #expect(pages(store, id)[1].paper == .grid, "a new page takes the paper of the page before it")
        #expect(pages(store, id).map(\.title) == ["Page 1", "Page 2", "Page 3"])

        await store.movePage(notebookID: id, pageID: second, to: 0)
        #expect(pages(store, id).map(\.id) == [second, first, between])
        #expect(pages(store, id).map(\.order) == [0, 1, 2])
        await store.movePage(notebookID: id, pageID: second, to: 99)
        #expect(pages(store, id).last?.id == second, "a move past the end goes to the end")
    }

    // A page iCloud sync made for the other side of a conflict keeps saying so when pages around it are added, moved
    // or deleted, as sync's own renumbering keeps it.
    @Test func renumberingKeepsAConflictedCopysMark() async throws {
        let root = TestScratch.directory()
        var notebook = Notebook.make(name: "Synced")
        notebook.pages.append(.make(order: 1))
        notebook.pages[1].title = "Page 2" + SyncMerge.conflictSuffix
        try await NoteRepository(rootURL: root).saveLibrary(LibrarySnapshot(notebooks: [notebook]))
        let (store, _) = await makeStore(root: root)
        let copy = notebook.pages[1].id

        await store.insertPage(into: notebook.id, at: 0)
        #expect(pages(store, notebook.id).map(\.title) == ["Page 1", "Page 2", "Page 3 (conflicted copy)"])
        await store.movePage(notebookID: notebook.id, pageID: copy, to: 0)
        #expect(pages(store, notebook.id).map(\.title) == ["Page 1 (conflicted copy)", "Page 2", "Page 3"])
        _ = await store.deletePage(notebookID: notebook.id, pageID: pages(store, notebook.id)[1].id)
        #expect(pages(store, notebook.id).map(\.title) == ["Page 1 (conflicted copy)", "Page 2"])
    }

    @Test func aBackgroundPictureGivesThePageItsShapeAndCanBeTakenOff() async throws {
        let (store, root) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Photos"))
        let page = try #require(pages(store, id).first)
        let data = PickedImage.stubPhoto()
        #expect(await store.setPageBackgroundImage(notebookID: id, pageID: page.id, imageData: data, fileExtension: "jpg",
                                                   pixelSize: CGSize(width: 1200, height: 800)))
        let changed = try #require(pages(store, id).first)
        #expect(changed.backgroundAsset?.kind == .image)
        #expect(changed.size == PageSize(width: 1536, height: 1024))
        let saved = try await NoteRepository(rootURL: root).loadLibrary()
        #expect(saved.notebooks.first { $0.id == id }?.pages.first?.backgroundAsset == changed.backgroundAsset)

        // A panorama is held to 3:1 so the page can still be written on.
        await store.setPageBackgroundImage(notebookID: id, pageID: page.id, imageData: data, fileExtension: "jpg",
                                           pixelSize: CGSize(width: 9000, height: 1000))
        #expect(pages(store, id).first?.size == PageSize(width: 1536, height: 512))

        await store.clearPageBackground(notebookID: id, pageID: page.id)
        #expect(pages(store, id).first?.backgroundAsset == nil)
    }

    // The page editor's undo for "picture" and "plain": a PDF slide replaced or taken off comes back in its own shape.
    @Test func aBackgroundTakenOffOrReplacedCanBePutBack() async throws {
        let (store, root) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Slides"))
        let pageID = try #require(await store.insertPDFPages(from: try mixedPDF(), into: id, at: 0).first)
        let slide = try #require(pages(store, id).first { $0.id == pageID })
        #expect(slide.backgroundAsset?.kind == .pdf)

        #expect(await store.setPageBackgroundImage(notebookID: id, pageID: pageID, imageData: PickedImage.stubPhoto(), fileExtension: "jpg",
                                                   pixelSize: CGSize(width: 800, height: 1200)))
        #expect(pages(store, id).first { $0.id == pageID }?.size != slide.size)
        await store.restorePageBackground(notebookID: id, pageID: pageID, asset: slide.backgroundAsset, size: slide.size)
        var restored = try #require(pages(store, id).first { $0.id == pageID })
        #expect(restored.backgroundAsset == slide.backgroundAsset)
        #expect(restored.size == slide.size)

        await store.clearPageBackground(notebookID: id, pageID: pageID)
        #expect(pages(store, id).first { $0.id == pageID }?.backgroundAsset == nil)
        await store.restorePageBackground(notebookID: id, pageID: pageID, asset: slide.backgroundAsset, size: slide.size)
        restored = try #require(pages(store, id).first { $0.id == pageID })
        #expect(restored.backgroundAsset == slide.backgroundAsset)
        let saved = try await NoteRepository(rootURL: root).loadLibrary()
        #expect(saved.notebooks.first { $0.id == id }?.pages.first { $0.id == pageID }?.backgroundAsset == slide.backgroundAsset)
    }

    @Test func pdfPagesKeepTheirOwnShapeWhereverTheyGo() async throws {
        let (store, _) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Mixed"))
        let original = try #require(pages(store, id).first?.id)
        let added = await store.insertPDFPages(from: try mixedPDF(), into: id, at: 0)
        #expect(added.count == 3)
        let all = pages(store, id)
        #expect(all.map(\.id) == added + [original], "inserted before the first page")
        #expect(abs(all[0].size.height / all[0].size.width - 612.0 / 792.0) < 0.01, "landscape slide")
        #expect(abs(all[1].size.height / all[1].size.width - 3.0) < 0.01, "tall receipt")
        // PDFKit rewrites the box when it saves a rotation, so the shape on screen is read the way the page picture
        // draws it: the raw crop box, turned by the page's angle.
        let raw = try #require(CGPDFDocument(try mixedPDF() as CFURL)?.page(at: 3))
        #expect(raw.rotationAngle == 90)
        let box = raw.getBoxRect(.cropBox)
        #expect(abs(all[2].size.height / all[2].size.width - box.width / box.height) < 0.01, "a turned page is turned: \(all[2].size), box \(box)")
        #expect(all[3].size == .portrait, "the notebook's own page is untouched")
        #expect(Set(all.prefix(3).compactMap(\.backgroundAsset?.filename)).count == 1)
        #expect(all.prefix(3).map { $0.backgroundAsset?.pageIndex } == [0, 1, 2])
        #expect(all.map(\.title) == ["Page 1", "Page 2", "Page 3", "Page 4"])
    }

    @Test func aSharedPDFCanGoAtTheEndOfAnExistingNotebook() async throws {
        let (store, _) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Biology", paper: .ruled))
        let before = pages(store, id).map(\.id)
        let inbox = TestScratch.directory("Inbox").appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appendingPathComponent("Lecture 6.pdf")
        try FileManager.default.copyItem(at: try mixedPDF(), to: url)
        let notebooksBefore = store.library.notebooks.count

        store.preparePDFImport(url, ownsFile: true)
        let first = try #require(await store.finishPendingImport(appendingTo: id))
        let after = pages(store, id)
        #expect(after.count == before.count + 3)
        #expect(after.map(\.id).prefix(before.count) == before[...], "the notebook's pages stay first")
        #expect(after[before.count].id == first)
        #expect(store.library.notebooks.count == notebooksBefore, "no new notebook is made")
        #expect(store.selectedNotebookID == id, "the notebook opens")
        #expect(store.lastPageID(for: id) == first, "at the first added page")
        #expect(!FileManager.default.fileExists(atPath: url.path), "the handed-over copy is cleaned up")
        #expect(store.pendingImport == nil)
    }

    @Test func addingToTheOpenNotebookAsksTheEditorToShowTheNewPages() async throws {
        let (store, _) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Open"))
        await store.openNotebook(id: id)
        let url = try mixedPDF()
        store.preparePDFImport(url, ownsFile: false)
        let first = try #require(await store.finishPendingImport(appendingTo: id))
        #expect(store.pageToReveal?.notebookID == id)
        #expect(store.pageToReveal?.pageID == first)
    }

    @Test func aLaunchReopensTheNotebookLastOpenedNotQuickNotes() async throws {
        let (first, root) = await makeStore()
        #expect(first.selectedNotebook?.isQuickNote == true, "a new binder opens on Quick Notes")
        let other = try #require(await first.createNotebook(name: "MEC", paper: .ruled))
        await first.openNotebook(id: other)
        try await makeNewestOpened(other, root: root)

        let (relaunched, _) = await makeStore(root: root)
        #expect(relaunched.selectedNotebookID == other)
        #expect(relaunched.library.notebooks.filter(\.isQuickNote).count == 1)

        await relaunched.openQuickNote()
        let quickNotes = try #require(relaunched.selectedNotebookID)
        try await makeNewestOpened(quickNotes, root: root)
        let (again, _) = await makeStore(root: root)
        #expect(again.selectedNotebook?.isQuickNote == true, "Quick Notes when it was the last one open")

        // A notebook deleted since falls back to the next most recent.
        await again.openNotebook(id: other)
        await again.deleteNotebook(id: other)
        let (afterDelete, _) = await makeStore(root: root)
        #expect(afterDelete.selectedNotebook?.isQuickNote == true)
    }

    @Test func launchPicksTheMostRecentlyOpenedAndFallsBackToQuickNotes() {
        var quick = Notebook.make(name: "Quick Notes", isQuickNote: true)
        var old = Notebook.make(name: "Old")
        let synced = Notebook.make(name: "From the other iPad")
        quick.lastOpenedAt = Date(timeIntervalSince1970: 100)
        old.lastOpenedAt = Date(timeIntervalSince1970: 50)
        #expect(AppStore.launchNotebookID(in: LibrarySnapshot(notebooks: [old, quick, synced])) == quick.id)
        old.lastOpenedAt = Date(timeIntervalSince1970: 200)
        #expect(AppStore.launchNotebookID(in: LibrarySnapshot(notebooks: [old, quick, synced])) == old.id)
        #expect(AppStore.launchNotebookID(in: LibrarySnapshot(notebooks: [old, quick, synced]), lastOpen: synced.id) == synced.id,
                "the notebook recorded as open last wins while it's still there")
        #expect(AppStore.launchNotebookID(in: LibrarySnapshot(notebooks: [old, quick]), lastOpen: synced.id) == old.id)
        quick.lastOpenedAt = nil
        old.lastOpenedAt = nil
        #expect(AppStore.launchNotebookID(in: LibrarySnapshot(notebooks: [old, quick, synced])) == quick.id)
    }

    @Test func theViewOfANotebookIsRememberedAndForgottenWithIt() async throws {
        let (store, _) = await makeStore()
        let id = try #require(await store.createNotebook(name: "Zoomed"))
        let page = try #require(pages(store, id).first?.id)
        let view = NotebookViewport(pageID: page, center: CGPoint(x: 400, y: 1500), zoom: 2.5, isCanvas: false)
        store.setLastViewport(view, for: id)
        #expect(store.lastViewport(for: id) == view)
        #expect(store.lastPageID(for: id) == page, "the page is remembered with it")
        await store.deleteNotebook(id: id)
        #expect(store.lastViewport(for: id) == nil)
    }

    @Test func aRememberedViewStaysOnItsPage() {
        let view = NotebookViewport(pageID: UUID(), center: CGPoint(x: 1700, y: 3000), zoom: 1.01, isCanvas: false)
        #expect(view.isAtFit)
        #expect(view.clamped(to: CGSize(width: 1536, height: 1152)).center == CGPoint(x: 1536, y: 1152))
        let canvas = NotebookViewport(pageID: UUID(), center: CGPoint(x: -9000, y: 40_000), zoom: 0.2, isCanvas: true)
        #expect(canvas.clamped(to: CGSize(width: 10, height: 10)) == canvas, "the canvas reaches past its sheet")
    }
}
