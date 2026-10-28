import Foundation
import PencilKit
import Testing
import UIKit
@testable import Etch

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

    @Test func notebookWithoutLayoutModeMigratesToPages() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let notebook = Notebook.make(name: "Legacy", paper: .ruled, now: Date(timeIntervalSince1970: 1_700_000_000))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(LibrarySnapshot(notebooks: [notebook]))
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var notebooks = try #require(json["notebooks"] as? [[String: Any]])
        notebooks[0].removeValue(forKey: "layoutMode")
        json["notebooks"] = notebooks
        try JSONSerialization.data(withJSONObject: json).write(to: root.appendingPathComponent("library.json"))

        let loaded = try await NoteRepository(rootURL: root).loadLibrary()

        #expect(loaded.notebooks.first?.layoutMode == .pages)
    }

    @Test func previewCacheCanBeInvalidated() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let expected = Data([1, 2, 3, 4])

        try await repository.saveFirstPagePreview(expected, notebookID: notebookID)
        #expect(try await repository.loadFirstPagePreview(notebookID: notebookID) == expected)

        try await repository.invalidateFirstPagePreview(notebookID: notebookID)
        #expect(try await repository.loadFirstPagePreview(notebookID: notebookID) == nil)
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

    @Test func corruptPrimaryMetadataFallsBackToLastSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let first = LibrarySnapshot(notebooks: [Notebook.make(name: "Recover Me", now: fixedDate)])
        let second = LibrarySnapshot(notebooks: [Notebook.make(name: "Newer Copy", now: fixedDate)])
        try await repository.saveLibrary(first)
        try await repository.saveLibrary(second)
        try Data("not-json".utf8).write(to: root.appendingPathComponent("library.json"), options: .atomic)

        let recovered = try await repository.loadLibrary()

        #expect(recovered == first)
    }

    @Test func pencilKitDrawingRoundTripPreservesStrokes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        let points = [
            PKStrokePoint(location: CGPoint(x: 20, y: 30), timeOffset: 0, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2),
            PKStrokePoint(location: CGPoint(x: 140, y: 160), timeOffset: 0.2, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        ]
        let stroke = PKStroke(
            ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1_700_000_000))
        )
        let expected = PKDrawing(strokes: [stroke])

        try await repository.saveDrawing(expected.dataRepresentation(), notebookID: notebookID, pageID: pageID)
        let data = try #require(await repository.loadDrawing(notebookID: notebookID, pageID: pageID))
        let loaded = try PKDrawing(data: data)

        #expect(loaded.strokes.count == 1)
        #expect(loaded.bounds == expected.bounds)
    }
}
