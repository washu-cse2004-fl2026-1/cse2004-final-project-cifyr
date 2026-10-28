import Foundation
import PDFKit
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
