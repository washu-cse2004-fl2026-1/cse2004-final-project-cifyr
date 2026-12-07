import Foundation
import PencilKit
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Etch

// .etch files: one notebook, written by EtchNotebookFile and restored by AppStore.importEtchNotebook.
@MainActor
struct EtchNotebookFileTests {
    private struct Binder {
        let store: AppStore
        let repository: NoteRepository
        let root: URL
    }

    private func makeBinder(_ name: String = "etch-file") async -> Binder {
        let root = TestScratch.directory(name)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        return Binder(store: store, repository: repository, root: root)
    }

    private func folder(_ name: String) throws -> URL {
        let url = TestScratch.directory(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pdf(pages: Int) throws -> URL {
        let url = try folder("etch-pdf").appendingPathComponent("Slides.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: url) { context in
            for number in 1...pages {
                context.beginPage()
                ("Slide \(number)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 40)])
            }
        }
        return url
    }

    private func png(_ color: UIColor, size: CGSize = CGSize(width: 60, height: 40)) -> Data {
        UIGraphicsImageRenderer(size: size).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    // A PDF notebook in a section: ink on two slides, a placed picture on the second, and a picture page after them.
    private func richNotebook(in binder: Binder) async throws -> Notebook {
        let store = binder.store
        let section = try #require(await store.createFolder(name: "MTX"))
        let id = try #require(await store.importPDF(from: try pdf(pages: 2), name: "Linear Maps", folderID: section))
        var pages = try #require(store.library.notebooks.first { $0.id == id }).pages.sorted { $0.order < $1.order }
        let picture = try #require(await store.saveImageAsset(png(.red), notebookID: id))
        await store.updatePageImages(notebookID: id, pageID: pages[1].id,
                                     images: [PageImage(id: UUID(), filename: picture, frame: CGRect(x: 40, y: 50, width: 120, height: 80))])
        let photo = try folder("etch-photo").appendingPathComponent("photo.png")
        try png(.blue, size: CGSize(width: 300, height: 200)).write(to: photo)
        _ = try #require(await store.importImage(from: photo, into: id))
        pages = try #require(store.library.notebooks.first { $0.id == id }).pages.sorted { $0.order < $1.order }
        for (index, word) in ["kernel", "image"].enumerated() {
            let strokes = InkGestureSynthesizer.handwriting(word, origin: CGPoint(x: 100, y: 120))
            await store.saveDrawingImmediately(notebookID: id, pageID: pages[index].id, drawing: PKDrawing(strokes: strokes))
        }
        return try #require(store.library.notebooks.first { $0.id == id })
    }

    // Everything but ids, section and the open/edit stamps an import sets.
    private struct Shape: Equatable {
        struct Page: Equatable {
            let title: String
            let order: Int
            let paper: PaperStyle
            let size: PageSize
            let backgroundAsset: PageBackgroundAsset?
            let createdAt: Date
            let updatedAt: Date
            let images: [String]
            let frames: [CGRect]
        }

        let name: String
        let kind: NotebookKind
        let layoutMode: NotebookLayoutMode
        let sourcePDFFile: String?
        let createdAt: Date
        let pages: [Page]

        init(_ notebook: Notebook) {
            name = notebook.name
            kind = notebook.kind
            layoutMode = notebook.layoutMode
            sourcePDFFile = notebook.sourcePDFFile
            createdAt = notebook.createdAt
            pages = notebook.pages.sorted { $0.order < $1.order }.map { page in
                Page(title: page.title, order: page.order, paper: page.paper, size: page.size, backgroundAsset: page.backgroundAsset,
                     createdAt: page.createdAt, updatedAt: page.updatedAt, images: page.images.map(\.filename), frames: page.images.map(\.frame))
            }
        }
    }

    private func drawings(of notebook: Notebook, in repository: NoteRepository) async throws -> [Data?] {
        var found: [Data?] = []
        for page in notebook.pages.sorted(by: { $0.order < $1.order }) {
            found.append(try await repository.loadDrawing(notebookID: notebook.id, pageID: page.id))
        }
        return found
    }

    private func assets(of notebook: Notebook, in repository: NoteRepository) async throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in EtchNotebookFile.assetFilenames(of: notebook) {
            found[name] = try await repository.loadAsset(notebookID: notebook.id, filename: name)
        }
        return found
    }

    private func notebookDirectories(_ binder: Binder) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: binder.root.appendingPathComponent("Notebooks").path)) ?? [])
    }

    // MARK: Round trip

    @Test func aNotebookComesBackWholeWithNewIDsBesideTheOriginal() async throws {
        let binder = await makeBinder()
        let original = try await richNotebook(in: binder)
        let originalInk = try await drawings(of: original, in: binder.repository)
        let originalAssets = try await assets(of: original, in: binder.repository)
        #expect(originalInk.compactMap { $0 }.count == 2)
        #expect(originalAssets.count == 3, "the slides PDF, the placed picture and the picture page")

        let file = try await ExportService.notebookFile(notebookID: original.id, store: binder.store)
        #expect(file.pathExtension == "etch")
        #expect(file.lastPathComponent == "Linear Maps.etch")

        let id = try #require(await binder.store.importEtchNotebook(from: file))
        let copy = try #require(binder.store.library.notebooks.first { $0.id == id })

        #expect(copy.id != original.id, "the original is still here, so the copy gets a new id")
        #expect(Set(copy.pages.map(\.id)).isDisjoint(with: original.pages.map(\.id)))
        #expect(Set(copy.pages.flatMap(\.images).map(\.id)).isDisjoint(with: original.pages.flatMap(\.images).map(\.id)))
        #expect(Shape(copy) == Shape(original))
        #expect(copy.folderID == original.folderID, "back in the section it came from")
        #expect(!copy.isQuickNote && copy.sharedFrom == nil && !copy.isShared)
        #expect(try await drawings(of: copy, in: binder.repository) == originalInk)
        #expect(try await assets(of: copy, in: binder.repository) == originalAssets)
        // The original is untouched.
        #expect(binder.store.library.notebooks.first { $0.id == original.id } == original)
        #expect(try await drawings(of: original, in: binder.repository) == originalInk)
    }

    // Even where nothing has the old ids, keeping them would put the copy on sync's records of the original.
    @Test func anotherBinderGivesNewIDsAndFindsTheSectionByName() async throws {
        let source = await makeBinder("etch-source")
        let original = try await richNotebook(in: source)
        let file = try await ExportService.notebookFile(notebookID: original.id, store: source.store)

        let other = await makeBinder("etch-other")
        let mtx = try #require(await other.store.createFolder(name: "mtx"))
        let id = try #require(await other.store.importEtchNotebook(from: file))
        let copy = try #require(other.store.library.notebooks.first { $0.id == id })

        #expect(copy.id != original.id)
        #expect(Set(copy.pages.map(\.id)).isDisjoint(with: original.pages.map(\.id)))
        #expect(Set(copy.pages.flatMap(\.images).map(\.id)).isDisjoint(with: original.pages.flatMap(\.images).map(\.id)))
        #expect(copy.folderID == mtx, "the same section by name, though its id differs")
        #expect(Shape(copy) == Shape(original))
        #expect(try await drawings(of: copy, in: other.repository) == (try await drawings(of: original, in: source.repository)))

        let loose = await makeBinder("etch-loose")
        let looseID = try #require(await loose.store.importEtchNotebook(from: file))
        #expect(loose.store.library.notebooks.first { $0.id == looseID }?.folderID == nil, "no such section: Loose sheets")
    }

    @Test func aCanvasAndQuickNotesComeBackAsOrdinaryNotebooks() async throws {
        let binder = await makeBinder()
        let quick = try #require(binder.store.library.notebooks.first { $0.isQuickNote })
        let strokes = InkGestureSynthesizer.handwriting("milk", origin: CGPoint(x: 80, y: 90))
        await binder.store.saveDrawingImmediately(notebookID: quick.id, pageID: quick.pages[0].id, drawing: PKDrawing(strokes: strokes))
        let file = try await ExportService.notebookFile(notebookID: quick.id, store: binder.store)

        let id = try #require(await binder.store.importEtchNotebook(from: file))
        #expect(binder.store.library.notebooks.filter { $0.isQuickNote }.count == 1, "never a second Quick Notes")
        #expect(binder.store.library.notebooks.first { $0.id == id }?.name == AppStore.quickNotesName)

        let canvasID = try #require(await binder.store.createNotebook(name: "Board", layoutMode: .canvas))
        let canvasFile = try await ExportService.notebookFile(notebookID: canvasID, store: binder.store)
        let canvasCopy = try #require(await binder.store.importEtchNotebook(from: canvasFile))
        #expect(binder.store.library.notebooks.first { $0.id == canvasCopy }?.layoutMode == .canvas)
    }

    // MARK: Never over an existing notebook

    @Test func importingTwiceMakesTwoCopiesAndLeavesTheOriginalAlone() async throws {
        let binder = await makeBinder()
        let original = try await richNotebook(in: binder)
        let ink = try await drawings(of: original, in: binder.repository)
        let file = try await ExportService.notebookFile(notebookID: original.id, store: binder.store)
        let before = binder.store.library.notebooks.count

        let first = try #require(await binder.store.importEtchNotebook(from: file))
        let second = try #require(await binder.store.importEtchNotebook(from: file))

        #expect(Set([original.id, first, second]).count == 3)
        #expect(binder.store.library.notebooks.count == before + 2)
        #expect(binder.store.library.notebooks.first { $0.id == original.id } == original)
        #expect(try await drawings(of: original, in: binder.repository) == ink)
    }

    @Test func anIDInRecentlyDeletedOrLeftOnDiskIsNotReused() async throws {
        let binder = await makeBinder()
        let original = try await richNotebook(in: binder)
        let file = try await ExportService.notebookFile(notebookID: original.id, store: binder.store)
        await binder.store.deleteNotebook(id: original.id)
        #expect(binder.store.recentlyDeleted.contains { $0.notebook.id == original.id })

        let id = try #require(await binder.store.importEtchNotebook(from: file))
        #expect(id != original.id, "the deleted one could still be put back under its id")
        let deleted = try #require(binder.store.recentlyDeleted.first { $0.notebook.id == original.id })
        #expect(await binder.store.restoreDeletedNotebook(deleted) == original.id, "and it still can be")

        // Sync takes a notebook out of the library but leaves its files; a copy mustn't be written into them.
        let leftover = UUID()
        try FileManager.default.createDirectory(at: binder.root.appendingPathComponent("Notebooks/\(leftover.uuidString)/Drawings"),
                                                withIntermediateDirectories: true)
        let made = Notebook.make(name: "Leftover")
        let notebook = Notebook(id: leftover, name: made.name, folderID: nil, kind: .notebook, layoutMode: .pages, pages: made.pages,
                                sourcePDFFile: nil, isQuickNote: false, createdAt: made.createdAt, updatedAt: made.updatedAt, lastOpenedAt: nil)
        let leftoverFile = try folder("etch-leftover").appendingPathComponent("Leftover.etch")
        try EtchNotebookFile.encode([
            .init(name: EtchNotebookFile.manifestName,
                  data: try EtchNotebookFile.encoder().encode(EtchNotebookManifest(exportedAt: .now, notebook: notebook))),
        ]).write(to: leftoverFile)
        let leftoverCopy = try #require(await binder.store.importEtchNotebook(from: leftoverFile))
        #expect(leftoverCopy != leftover)
    }

    // MARK: The format

    @Test func theFileStartsWithItsMagicVersionAndEntryCount() throws {
        let data = try EtchNotebookFile.encode([.init(name: "manifest.json", data: Data("{}".utf8))])
        #expect(data.prefix(8) == Data("ETCHNOTE".utf8))
        #expect(Array(data[8..<10]) == [1, 0], "version 1, little-endian")
        #expect(Array(data[10..<14]) == [1, 0, 0, 0], "one entry")
        #expect(Array(data[14..<16]) == [13, 0], "the name's length")
        #expect(data[16..<29] == Data("manifest.json".utf8))
        #expect(Array(data[29..<37]) == [2, 0, 0, 0, 0, 0, 0, 0], "the data's length")
        #expect(data.suffix(2) == Data("{}".utf8))
        #expect(data.count == 39)
        #expect(try EtchNotebookFile.decode(data) == [.init(name: "manifest.json", data: Data("{}".utf8))])
    }

    @Test func theTypeIsDeclaredForDotEtch() {
        #expect(UTType.etchNotebook.identifier == "com.cadenwarren.etch.notebook")
        #expect(UTType.etchNotebook.preferredFilenameExtension == "etch")
        #expect(UTType.etchNotebook.conforms(to: .data))
        #expect(UTType.etchNotebook.conforms(to: .content))
        #expect(UTType(filenameExtension: "etch") == .etchNotebook)
        #expect(NotebookSwitcherView.importTypes.contains(.pdf), "import offers PDFs")
        #expect(NotebookSwitcherView.importTypes.contains(.etchNotebook), "and Etch notebooks")
    }

    // MARK: Damaged files

    private func validFile() async throws -> (Binder, Data) {
        let binder = await makeBinder()
        let original = try await richNotebook(in: binder)
        let url = try await ExportService.notebookFile(notebookID: original.id, store: binder.store)
        return (binder, try Data(contentsOf: url))
    }

    private func expectDecodeFails(_ data: Data, with expected: EtchNotebookFileError, _ comment: Comment? = nil) {
        #expect(throws: expected, comment) { try EtchNotebookFile.decode(data) }
    }

    @Test func wrongMagicAndUnknownVersionAreRefused() async throws {
        let (_, data) = try await validFile()
        var wrong = data
        wrong.replaceSubrange(0..<4, with: Data("%PDF".utf8))
        expectDecodeFails(wrong, with: .wrongMagic)
        expectDecodeFails(Data("ETCH".utf8), with: .wrongMagic, "shorter than the magic")
        expectDecodeFails(Data(), with: .wrongMagic, "empty")
        var newer = data
        newer.replaceSubrange(8..<10, with: [2, 0])
        expectDecodeFails(newer, with: .unsupportedVersion(2))
    }

    @Test func aTruncatedFileFailsWhereverItIsCut() async throws {
        let (_, data) = try await validFile()
        #expect(throws: Never.self) { try EtchNotebookFile.decode(data) }
        // Cut in the header, in the first entry's name and length, in its data, and one byte short of the end.
        for cut in [10, 13, 15, 20, 30, 40, data.count / 2, data.count - 1] {
            do {
                _ = try EtchNotebookFile.decode(data.prefix(cut))
                Issue.record("cut at \(cut) of \(data.count) decoded")
            } catch let error as EtchNotebookFileError {
                guard case .truncated = error else {
                    Issue.record("cut at \(cut) of \(data.count) failed as \(error), not as truncated")
                    continue
                }
            }
        }
        expectDecodeFails(data + Data([0]), with: .trailingBytes(1))
    }

    @Test func missingAndDuplicateEntriesAreNamed() async throws {
        let (_, data) = try await validFile()
        let entries = try EtchNotebookFile.decode(data)
        let manifest = try #require(entries.first { $0.name == EtchNotebookFile.manifestName })

        let noManifest = try EtchNotebookFile.encode(entries.filter { $0.name != EtchNotebookFile.manifestName })
        expectDecodeFails(noManifest, with: .missingEntry("manifest.json"))

        let pdfName = try #require(entries.first { $0.name.hasSuffix(".pdf") }).name
        let noPDF = entries.filter { $0.name != pdfName }
        #expect(throws: EtchNotebookFileError.missingEntry(pdfName)) {
            try EtchNotebookTransfer.restore(noPDF, library: LibrarySnapshot())
        }

        expectDecodeFails(try EtchNotebookFile.encode(entries + [manifest]), with: .duplicateEntry("manifest.json"))

        let drawing = try #require(entries.first { $0.name.hasPrefix("drawings/") })
        let damaged = entries.map { $0.name == drawing.name ? EtchNotebookFile.Entry(name: $0.name, data: Data("not ink".utf8)) : $0 }
        #expect(throws: EtchNotebookFileError.unreadableDrawing(drawing.name)) {
            try EtchNotebookTransfer.restore(damaged, library: LibrarySnapshot())
        }

        let badManifest = entries.map { $0.name == EtchNotebookFile.manifestName ? EtchNotebookFile.Entry(name: $0.name, data: Data("{".utf8)) : $0 }
        #expect(throws: EtchNotebookFileError.self) { try EtchNotebookTransfer.restore(badManifest, library: LibrarySnapshot()) }
    }

    @Test func anAssetNamedOutsideTheNotebookIsRefused() throws {
        var notebook = Notebook.make(name: "Escape")
        notebook.pages[0].backgroundAsset = PageBackgroundAsset(kind: .image, filename: "../../library.json", pageIndex: nil)
        let entries: [EtchNotebookFile.Entry] = [
            .init(name: EtchNotebookFile.manifestName, data: try EtchNotebookFile.encoder().encode(EtchNotebookManifest(exportedAt: .now, notebook: notebook))),
            .init(name: "assets/../../library.json", data: Data("{}".utf8)),
        ]
        #expect(throws: EtchNotebookFileError.badEntryName("assets/../../library.json")) {
            try EtchNotebookTransfer.restore(entries, library: LibrarySnapshot())
        }
    }

    // A damaged file changes nothing: no notebook, no files, and the writer is told why.
    @Test func aDamagedFileImportsNothing() async throws {
        let (binder, data) = try await validFile()
        let notebooks = binder.store.library.notebooks
        let folders = notebookDirectories(binder)
        let entries = try EtchNotebookFile.decode(data)
        let drawing = try #require(entries.first { $0.name.hasPrefix("drawings/") })
        // Every page's ink is checked before anything is written, so a damaged page leaves no half-made notebook.
        let damaged = try EtchNotebookFile.encode(entries.map {
            $0.name == drawing.name ? EtchNotebookFile.Entry(name: $0.name, data: Data("not ink".utf8)) : $0
        })
        for (name, bytes) in [("cut.etch", data.prefix(data.count - 7)), ("damaged.etch", damaged), ("slides.etch", Data("%PDF-1.7".utf8))] {
            let url = try folder("etch-bad").appendingPathComponent(name)
            try Data(bytes).write(to: url)
            binder.store.presentedError = nil
            #expect(await binder.store.importEtchNotebook(from: url) == nil, "\(name)")
            #expect(binder.store.library.notebooks == notebooks, "\(name)")
            #expect(notebookDirectories(binder) == folders, "\(name) left no files behind")
            #expect(binder.store.presentedError?.title == "Could not import \(name)")
        }
    }

    // MARK: Opening from another app

    @Test func aHandedOverFileIsImportedOpenedAndCleanedUp() async throws {
        let (binder, data) = try await validFile()
        let inbox = TestScratch.directory("etch-inbox").appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appendingPathComponent("Linear Maps.etch")
        try data.write(to: url)
        let before = binder.store.library.notebooks.count

        binder.store.openIncomingFile(url)

        #expect(await waitUntil { binder.store.library.notebooks.count == before + 1 })
        let added = try #require(binder.store.library.notebooks.last)
        #expect(await waitUntil { binder.store.selectedNotebookID == added.id }, "it opens")
        #expect(!FileManager.default.fileExists(atPath: url.path), "the Inbox copy is removed")
        #expect(binder.store.pendingImport == nil, "an Etch notebook skips the PDF folder question")
    }
}
