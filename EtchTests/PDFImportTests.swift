import PDFKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct PDFImportTests {
    private func makeStore() async -> AppStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        UserDefaults.standard.removeObject(forKey: AppStore.lastImportFolderKey)
        return store
    }

    // A Safari download handed to Etch: a copy in an Inbox folder that Etch owns.
    private func handedOverPDF(pages: Int, size: CGSize = CGSize(width: 792, height: 612)) throws -> URL {
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("Inbox-\(UUID().uuidString)/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appendingPathComponent("Lecture 5.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).writePDF(to: url) { context in
            for _ in 0..<pages { context.beginPage() }
        }
        return url
    }

    @Test func importAsksFirstThenFilesThePDFInTheChosenFolder() async throws {
        let store = await makeStore()
        let folder = try #require(await store.createFolder(name: "Biology"))
        let url = try handedOverPDF(pages: 3)

        let notebooksBefore = store.library.notebooks.count
        store.preparePDFImport(url, ownsFile: true)
        let pending = try #require(store.pendingImport, "the folder question comes before anything is imported")
        #expect(pending.name == "Lecture 5")
        #expect(pending.pageCount == 3)
        #expect(store.library.notebooks.count == notebooksBefore)

        let id = try #require(await store.finishPendingImport(name: "Cells", folderID: folder))
        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        #expect(notebook.folderID == folder)
        #expect(notebook.name == "Cells")
        #expect(notebook.pages.count == 3)
        #expect(abs(notebook.pages[0].size.height / notebook.pages[0].size.width - 612.0 / 792.0) < 0.01, "pages keep the slide shape")
        #expect(store.selectedNotebookID == id, "the imported notebook opens")
        #expect(store.pendingImport == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path), "the handed-over copy is cleaned up")
        #expect(store.suggestedImportFolderID == folder, "the next import suggests the same folder")
    }

    // The crop box is the page as shown, so the page takes its shape rather than the media box's.
    @Test func importedPagesTakeTheCropBoxShape() async throws {
        let store = await makeStore()
        let folder = try #require(await store.createFolder(name: "Scans"))
        let url = try handedOverPDF(pages: 1, size: CGSize(width: 600, height: 800))
        let document = try #require(PDFDocument(url: url))
        document.page(at: 0)?.setBounds(CGRect(x: 0, y: 0, width: 600, height: 300), for: .cropBox)
        #expect(document.write(to: url))

        let id = try #require(await store.importPDF(from: url, folderID: folder))
        let page = try #require(store.library.notebooks.first { $0.id == id }?.pages.first)
        #expect(abs(page.size.height / page.size.width - 0.5) < 0.01, "\(page.size.width)x\(page.size.height)")
    }

    @Test func importCanCreateItsFolder() async throws {
        let store = await makeStore()
        store.preparePDFImport(try handedOverPDF(pages: 1), ownsFile: true)
        let id = try #require(await store.finishPendingImport(name: "Syllabus", folderID: nil, newFolderName: "Chemistry"))
        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        let folder = try #require(store.library.folders.first { $0.name == "Chemistry" })
        #expect(notebook.folderID == folder.id)
    }

    @Test func importWithoutAFolderDoesNothing() async throws {
        let store = await makeStore()
        store.preparePDFImport(try handedOverPDF(pages: 1), ownsFile: true)
        let before = store.library.notebooks.count
        #expect(await store.finishPendingImport(name: "Loose", folderID: nil) == nil)
        #expect(store.library.notebooks.count == before)
        #expect(store.presentedError?.title == "Choose a folder")
    }

    // Found in review: a refused choice cleared the import and deleted its file, so the writer had to share it again.
    @Test func aRefusedChoiceKeepsTheImportWaiting() async throws {
        let store = await makeStore()
        let url = try handedOverPDF(pages: 1)
        store.preparePDFImport(url, ownsFile: true)
        #expect(await store.finishPendingImport(name: "Loose", folderID: UUID()) == nil, "a folder gone by sync")
        #expect(store.pendingImport != nil, "the sheet stays to pick again")
        #expect(FileManager.default.fileExists(atPath: url.path))
        let canvas = try #require(await store.createNotebook(name: "Board", layoutMode: .canvas))
        #expect(await store.finishPendingImport(appendingTo: canvas) == nil, "a canvas shows one sheet; added pages would be unseen")
        #expect(store.library.notebooks.first { $0.id == canvas }?.pages.count == 1)
        #expect(store.pendingImport != nil)
        let folder = try #require(await store.createFolder(name: "Biology"))
        #expect(await store.finishPendingImport(name: "Cells", folderID: folder) != nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // Found in review: sharing a second PDF while the first waited left the first's Inbox copy behind for good.
    @Test func aSecondSharedPDFRemovesTheFirstsCopy() async throws {
        let store = await makeStore()
        let first = try handedOverPDF(pages: 1)
        let second = try handedOverPDF(pages: 2)
        store.preparePDFImport(first, ownsFile: true)
        store.preparePDFImport(second, ownsFile: true)
        #expect(store.pendingImport?.pageCount == 2)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test func cancellingRemovesTheCopyAndImportsNothing() async throws {
        let store = await makeStore()
        let url = try handedOverPDF(pages: 2)
        let before = store.library.notebooks.count
        store.preparePDFImport(url, ownsFile: true)
        store.cancelPendingImport()
        #expect(store.pendingImport == nil)
        #expect(store.library.notebooks.count == before)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileThatIsNotAPDFIsRefused() async throws {
        let store = await makeStore()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data("not a pdf".utf8).write(to: url)
        store.preparePDFImport(url, ownsFile: false)
        #expect(store.pendingImport == nil)
        #expect(store.presentedError?.title == "Unsupported PDF")
        #expect(FileManager.default.fileExists(atPath: url.path), "files Etch doesn't own are left alone")
    }

    @Test func nestedFoldersShowTheirPath() async throws {
        let store = await makeStore()
        let school = try #require(await store.createFolder(name: "School"))
        let biology = try #require(await store.createFolder(name: "Biology", parentID: school))
        #expect(store.folderPath(biology) == "School / Biology")
    }

    private func lockedPDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Locked-\(UUID().uuidString).pdf")
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextUserPassword as String: "secret", kCGPDFContextOwnerPassword as String: "owner"]
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 600), format: format).writePDF(to: url) { context in
            context.beginPage()
            ("Locked" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            context.beginPage()
        }
        return url
    }

    // A password-locked PDF opens and counts its pages but draws none; it is refused rather than imported as blanks.
    @Test func aPasswordLockedPDFIsRefusedWithItsReason() async throws {
        let store = await makeStore()
        let url = try lockedPDF()
        #expect(PDFDocument(url: url)?.isLocked == true)
        let before = store.library.notebooks.count

        store.preparePDFImport(url, ownsFile: false)
        #expect(store.pendingImport == nil)
        #expect(store.presentedError?.title == "Password-protected PDF")

        store.presentedError = nil
        #expect(await store.importPDF(from: url, name: "Locked") == nil)
        #expect(store.presentedError?.title == "Password-protected PDF")

        let notebookID = try #require(store.library.notebooks.first?.id)
        let pageCount = store.library.notebooks.first?.pages.count
        #expect(await store.insertPDFPages(from: url, into: notebookID).isEmpty)
        #expect(store.library.notebooks.first?.pages.count == pageCount)
        #expect(store.library.notebooks.count == before)
    }
}
