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

    @Test func aSaveThatDropsMostOfAPageKeepsTheOldCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let full = Data(repeating: 1, count: 4096)
        let fuller = Data(repeating: 2, count: 4200)

        try await repository.saveDrawing(full, notebookID: notebookID, pageID: pageID, now: start)
        #expect(try await repository.drawingVersions(notebookID: notebookID, pageID: pageID).isEmpty, "nothing to keep yet")
        try await repository.saveDrawing(fuller, notebookID: notebookID, pageID: pageID, now: start.addingTimeInterval(1))
        try await repository.saveDrawing(fuller, notebookID: notebookID, pageID: pageID, now: start.addingTimeInterval(2))
        #expect(try await repository.drawingVersions(notebookID: notebookID, pageID: pageID).count == 1, "one version per ten minutes")

        try await repository.saveDrawing(Data(repeating: 3, count: 100), notebookID: notebookID, pageID: pageID, now: start.addingTimeInterval(3))
        let versions = try await repository.drawingVersions(notebookID: notebookID, pageID: pageID)
        #expect(versions.count == 2)
        #expect(try Data(contentsOf: versions[0]) == fuller, "the page as it was before the wipe")
        #expect(try await repository.loadDrawing(notebookID: notebookID, pageID: pageID)?.count == 100)
    }

    @Test func keepsOnlyTheNewestVersions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        for index in 0..<12 {
            let data = Data(repeating: UInt8(index), count: 3000)
            try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID, now: start.addingTimeInterval(Double(index) * 660))
        }

        let versions = try await repository.drawingVersions(notebookID: notebookID, pageID: pageID)
        #expect(versions.count == NoteRepository.versionsKept)
        #expect(try Data(contentsOf: versions[0]).first == 10, "newest first: the copy replaced by the last save")
    }

    // Found in review: "...Z-2.drawing" sorted before "...Z.drawing", so two copies kept in one second were listed (and
    // pruned) oldest first.
    @Test func copiesKeptInOneSecondListNewestFirstAndPruneTheOldest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        let second = Date(timeIntervalSince1970: 1_800_000_000)

        // Each full page followed by a near-empty one keeps a copy of the full page, all stamped the same second.
        let kept = NoteRepository.versionsKept + 1
        for index in 0..<kept {
            try await repository.saveDrawing(Data(repeating: UInt8(index), count: 3000), notebookID: notebookID, pageID: pageID, now: second)
            try await repository.saveDrawing(Data(repeating: 255, count: 100), notebookID: notebookID, pageID: pageID, now: second)
        }

        let versions = try await repository.drawingVersions(notebookID: notebookID, pageID: pageID)
        #expect(versions.count == NoteRepository.versionsKept)
        let firstBytes = try versions.map { try Data(contentsOf: $0).first }
        #expect(firstBytes == (1..<kept).reversed().map { UInt8($0) }, "newest first, and the oldest copy is the one dropped")
        #expect(versions.allSatisfy { !$0.lastPathComponent.hasSuffix("Z-2.drawing") }, "suffixes are zero-padded")
    }

    // The repository remembers the folders it made; one removed behind its back must not cost a save.
    @Test func aDrawingsFolderRemovedMeanwhileIsMadeAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let notebookID = UUID()
        let pageID = UUID()
        try await repository.saveDrawing(Data(repeating: 1, count: 3000), notebookID: notebookID, pageID: pageID)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Notebooks/\(notebookID.uuidString)"))

        try await repository.saveDrawing(Data(repeating: 2, count: 3000), notebookID: notebookID, pageID: pageID)
        #expect(try await repository.loadDrawing(notebookID: notebookID, pageID: pageID) == Data(repeating: 2, count: 3000))
    }

    @Test func savingTheLibraryKeepsThePreviousOneAsItsBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let first = LibrarySnapshot(notebooks: [Notebook.make(name: "First", now: fixedDate)])
        let second = LibrarySnapshot(notebooks: first.notebooks + [Notebook.make(name: "Second", now: fixedDate)])
        let third = LibrarySnapshot(notebooks: second.notebooks + [Notebook.make(name: "Third", now: fixedDate)])
        for snapshot in [first, second, third] { try await repository.saveLibrary(snapshot) }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(LibrarySnapshot.self, from: Data(contentsOf: root.appendingPathComponent("library.backup.json")))
        #expect(backup == second)
        #expect(try await repository.loadLibrary() == third)
    }

    // A save that dies after backing up the library but before writing the new one leaves only the backup.
    @Test func aMissingLibraryFileLoadsItsBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let first = LibrarySnapshot(notebooks: [Notebook.make(name: "Backed Up", now: fixedDate)])
        try await repository.saveLibrary(first)
        try await repository.saveLibrary(LibrarySnapshot(notebooks: first.notebooks + [Notebook.make(name: "Second", now: fixedDate)]))
        try FileManager.default.removeItem(at: root.appendingPathComponent("library.json"))

        #expect(try await repository.loadLibrary() == first)
    }

    @Test func aLibrarySnapshotOlderThanTheOneWrittenIsDropped() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let older = LibrarySnapshot(notebooks: [Notebook.make(name: "Older")])
        let newer = LibrarySnapshot(notebooks: [Notebook.make(name: "Newer")])

        try await repository.saveLibrary(newer, sequence: 2)
        try await repository.saveLibrary(older, sequence: 1)
        #expect(try await repository.loadLibrary().notebooks.map(\.name) == ["Newer"])

        let newest = LibrarySnapshot(notebooks: [Notebook.make(name: "Newest")])
        try await repository.saveLibrary(newest, sequence: 3)
        #expect(try await repository.loadLibrary().notebooks.map(\.name) == ["Newest"])
    }
}
