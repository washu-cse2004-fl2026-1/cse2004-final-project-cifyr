import Foundation
import Testing
@testable import Onda

struct NoteRepositoryTests {
    @Test func libraryRoundTripPreservesFoldersPagesAndMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let folder = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: fixedDate)
        let notebook = Notebook.make(name: "Linear Algebra", folderID: folder.id, paper: .grid, now: fixedDate)
        let expected = LibrarySnapshot(folders: [folder], notebooks: [notebook])

        try await repository.saveLibrary(expected)
        let loaded = try await repository.loadLibrary()

        #expect(loaded == expected)
        #expect(loaded.notebooks.first?.pages.first?.paper == .grid)
    }

    @Test func drawingRoundTripIsIndependentFromLibraryMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        let drawingData = Data([0x4f, 0x4e, 0x44, 0x41])

        try await repository.saveDrawing(drawingData, notebookID: notebookID, pageID: pageID)

        #expect(try await repository.loadDrawing(notebookID: notebookID, pageID: pageID) == drawingData)
        #expect(try await repository.loadLibrary() == LibrarySnapshot())
    }

    @Test func missingDrawingReturnsNilWithoutDamagingLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebook = Notebook.make(name: "Research", now: Date(timeIntervalSince1970: 1_700_000_000))
        let snapshot = LibrarySnapshot(notebooks: [notebook])
        try await repository.saveLibrary(snapshot)

        let drawing = try await repository.loadDrawing(notebookID: notebook.id, pageID: UUID())
        let reloaded = try await repository.loadLibrary()

        #expect(drawing == nil)
        #expect(reloaded == snapshot)
    }

    @Test func importedAssetIsCopiedIntoNotebookStorage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        let expected = Data([1, 2, 3, 4, 5])
        try expected.write(to: source)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()

        let filename = try await repository.importAsset(from: source, notebookID: notebookID)
        let storedURL = try await repository.assetURL(notebookID: notebookID, filename: filename)

        #expect(storedURL.pathExtension == "png")
        #expect(try Data(contentsOf: storedURL) == expected)
    }
}
