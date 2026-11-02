import Foundation
import PDFKit
import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct AppStoreTests {
    @Test func opensAStarterNotebookOnFirstLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))

        await store.load()

        #expect(store.selectedNotebook?.name == "My First Notebook")
        #expect(store.selectedNotebook?.lastOpenedAt != nil)
    }

    @Test func createsMovesAndPersistsNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        await store.createFolder(name: "School")
        let folderID = try #require(store.library.folders.first?.id)
        let notebookID = try #require(await store.createNotebook(name: "Linear Algebra", paper: .grid))

        await store.moveNotebook(id: notebookID, to: folderID)
        let reloaded = try await repository.loadLibrary()

        #expect(reloaded.notebooks.first(where: { $0.id == notebookID })?.folderID == folderID)
        #expect(reloaded.notebooks.first(where: { $0.id == notebookID })?.pages.count == 1)
    }

    @Test func deletedPageComesBackWhereItWas() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Pages", paper: .ruled))
        _ = await store.addPage(to: notebookID)
        _ = await store.addPage(to: notebookID)
        let pages = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages)
        let middle = pages[1]
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: middle.id, drawing: ink)

        let removed = try #require(await store.deletePage(notebookID: notebookID, pageID: middle.id))
        #expect(removed.index == 1)
        let afterDelete = try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.pages
        #expect(afterDelete?.map(\.id) == [pages[0].id, pages[2].id])
        #expect(afterDelete?.map(\.title) == ["Page 1", "Page 2"])

        await store.restorePage(removed.page, at: removed.index, notebookID: notebookID)
        let restored = try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.pages
        #expect(restored?.map(\.id) == pages.map(\.id))
        let drawing = await store.loadDrawing(notebookID: notebookID, pageID: middle.id)
        #expect(drawing.strokes.count == 1, "the page's ink comes back with it")
    }

    @Test func aNotebooksOnlyPageIsNotDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Single", paper: .ruled))
        let only = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first)
        #expect(await store.deletePage(notebookID: notebookID, pageID: only.id) == nil)
        #expect(store.library.notebooks.first { $0.id == notebookID }?.pages.count == 1)
    }

    @Test func createsCanvasNotebookWithSelectedPaper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()

        let notebookID = try #require(await store.createNotebook(
            name: "Ideas",
            paper: .dotted,
            layoutMode: .canvas
        ))
        let reloaded = try await repository.loadLibrary()
        let notebook = try #require(reloaded.notebooks.first(where: { $0.id == notebookID }))

        #expect(notebook.layoutMode == .canvas)
        #expect(notebook.pages.first?.paper == .dotted)
        #expect(store.notebookPreviews[notebookID] != nil)
    }

    @Test func firstPageSaveRebuildsCachedPreview() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Preview Test", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first(where: { $0.id == notebookID })?.pages.first?.id)
        let before = try #require(await repository.loadFirstPagePreview(notebookID: notebookID))
        let points = [
            PKStrokePoint(location: CGPoint(x: 80, y: 120), timeOffset: 0, size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 900, y: 740), timeOffset: 0.2, size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let drawing = PKDrawing(strokes: [PKStroke(
            ink: PKInk(.pen, color: .red),
            path: PKStrokePath(controlPoints: points, creationDate: .now)
        )])

        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: drawing)
        let after = try #require(await repository.loadFirstPagePreview(notebookID: notebookID))

        #expect(after != before)
        #expect(UIImage(data: after) != nil)
    }

    @Test func importsMultipagePDFAndExportsEveryPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        try renderer.writePDF(to: sourceURL) { context in
            context.beginPage()
            "First".draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
            context.beginPage()
            "Second".draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
        }

        let notebookID = try #require(await store.importPDF(from: sourceURL))
        let notebook = try #require(store.library.notebooks.first(where: { $0.id == notebookID }))
        let exportedURL = try await ExportService.notebookPDF(notebook: notebook, store: store)
        let exported = try #require(PDFDocument(url: exportedURL))

        #expect(notebook.pages.count == 2)
        #expect(exported.pageCount == 2)
        #expect(notebook.pages.allSatisfy { $0.backgroundAsset?.kind == .pdf })
    }

    @Test func remembersLastPagePerNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Long Notes"))
        let pageID = try #require(await store.addPage(to: notebookID))

        store.setLastPageID(pageID, for: notebookID)

        #expect(store.lastPageID(for: notebookID) == pageID)
    }
}

@MainActor
struct PracticeNotebookTests {
    @Test func practiceNotebookIsCreatedOnceAndReopened() async throws {
        UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
        UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        defer {
            UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
            UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()

        await store.openPracticeNotebook()
        let practice = try #require(store.selectedNotebook)
        #expect(practice.name == "Practice")
        #expect(practice.pages.count == PracticeSheet.sheets.count)
        #expect(practice.pages.allSatisfy { $0.backgroundAsset?.kind == .image })
        let asset = try #require(practice.pages.first?.backgroundAsset)
        #expect(asset.kind == .image)
        let url = try await repository.assetURL(notebookID: practice.id, filename: asset.filename)
        #expect(UIImage(contentsOfFile: url.path) != nil)

        store.closeNotebook()
        await store.openPracticeNotebook()
        #expect(store.selectedNotebookID == practice.id)
        #expect(store.library.notebooks.filter { $0.name == "Practice" }.count == 1)
        #expect(try await repository.loadLibrary().notebooks.contains { $0.id == practice.id })

        // An older practice notebook gains the new sheets and keeps its ink pages.
        UserDefaults.standard.set(PracticeSheet.version - 1, forKey: AppStore.practiceVersionKey)
        store.closeNotebook()
        await store.openPracticeNotebook()
        #expect(store.selectedNotebook?.pages.map(\.id) == practice.pages.map(\.id))
        #expect(store.selectedNotebook?.pages.first?.backgroundAsset != practice.pages.first?.backgroundAsset, "sheet redrawn")
    }
}
