import Foundation
import Testing
@testable import Etch

// Libraries saved by earlier builds must keep opening: a notebook with the old spine "cover", folders with no color.
struct LibraryModelCodingTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func json(_ library: LibrarySnapshot) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try #require(JSONSerialization.jsonObject(with: try encoder.encode(library)) as? [String: Any])
    }

    private func decode(_ json: [String: Any]) throws -> LibrarySnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LibrarySnapshot.self, from: try JSONSerialization.data(withJSONObject: json))
    }

    @Test func notebookSavedWithASpineStillDecodesAndDropsIt() throws {
        let notebook = Notebook.make(name: "Old Spine", paper: .ruled, now: fixedDate)
        var stored = try json(LibrarySnapshot(notebooks: [notebook]))
        var notebooks = try #require(stored["notebooks"] as? [[String: Any]])
        notebooks[0]["cover"] = "plum"
        stored["notebooks"] = notebooks

        let loaded = try decode(stored)

        #expect(loaded.notebooks == [notebook], "the old cover key is skipped, everything else kept")
        let resaved = try #require(try json(loaded)["notebooks"] as? [[String: Any]])
        #expect(resaved[0]["cover"] == nil, "a notebook saved now has no spine")
    }

    // Every field round-trips, made with the memberwise init the custom decoder no longer hides.
    @Test func aNotebookRoundTripsWithEveryField() throws {
        let origin = SharedOrigin(owner: "google.owner", ownerEmail: "o@x.com", role: .view)
        let notebook = Notebook(id: UUID(), name: "Physics", folderID: UUID(), kind: .pdf, layoutMode: .canvas,
                                pages: [.make(order: 0, now: fixedDate)], sourcePDFFile: "slides.pdf", isQuickNote: false,
                                createdAt: fixedDate, updatedAt: fixedDate.addingTimeInterval(60), lastOpenedAt: fixedDate.addingTimeInterval(120),
                                isShared: true, sharedFrom: origin)
        #expect(try decode(json(LibrarySnapshot(notebooks: [notebook]))).notebooks == [notebook])

        var stored = try json(LibrarySnapshot(notebooks: [Notebook.make(name: "Older", now: fixedDate)]))
        var notebooks = try #require(stored["notebooks"] as? [[String: Any]])
        for key in ["layoutMode", "isShared", "sharedFrom", "lastOpenedAt"] { notebooks[0][key] = nil }
        stored["notebooks"] = notebooks
        let older = try #require(try decode(stored).notebooks.first)
        #expect(older.layoutMode == .pages && !older.isShared && older.sharedFrom == nil, "missing fields take their defaults")
    }

    @Test func folderSavedBeforeColorsDecodesUncolored() throws {
        let folder = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: fixedDate)
        var stored = try json(LibrarySnapshot(folders: [folder]))
        var folders = try #require(stored["folders"] as? [[String: Any]])
        folders[0].removeValue(forKey: "inkKey")
        stored["folders"] = folders

        let loaded = try decode(stored)

        #expect(loaded.folders.first?.inkKey == nil)
        #expect(loaded.folders.first?.ink == nil)
        #expect(loaded.ink(forFolder: folder.id) == nil, "no color means the plain graphite names")
    }

    @Test func folderColorRoundTrips() throws {
        var folder = NotebookFolder(id: UUID(), name: "Physics", parentID: nil, createdAt: fixedDate)
        folder.inkKey = InkNamedColor.red.key
        let library = LibrarySnapshot(folders: [folder])

        let loaded = try decode(try json(library))

        #expect(loaded == library)
        #expect(loaded.folders.first?.ink == .red)
    }

    @Test func unknownInkKeyReadsAsNoColor() {
        var folder = NotebookFolder(id: UUID(), name: "Odd", parentID: nil, createdAt: fixedDate)
        folder.inkKey = "not a color"
        #expect(folder.ink == nil)
    }

    @Test func notebooksTakeTheNearestColoredFolder() throws {
        var school = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: fixedDate)
        school.inkKey = InkNamedColor.blue.key
        let biology = NotebookFolder(id: UUID(), name: "Biology", parentID: school.id, createdAt: fixedDate)
        var chemistry = NotebookFolder(id: UUID(), name: "Chemistry", parentID: school.id, createdAt: fixedDate)
        chemistry.inkKey = InkNamedColor.red.key
        let library = LibrarySnapshot(folders: [school, biology, chemistry])

        #expect(library.ink(forFolder: biology.id) == .blue, "an uncolored folder letters in its parent's ink")
        #expect(library.ink(forFolder: chemistry.id) == .red, "its own color wins")
        #expect(library.ink(forFolder: nil) == nil, "loose sheets stay graphite")
        #expect(library.ink(forFolder: UUID()) == nil, "a folder that's gone stays graphite")
    }

    @Test func folderParentCycleEndsWithoutAColor() {
        let firstID = UUID(), secondID = UUID()
        let first = NotebookFolder(id: firstID, name: "A", parentID: secondID, createdAt: fixedDate)
        let second = NotebookFolder(id: secondID, name: "B", parentID: firstID, createdAt: fixedDate)
        #expect(LibrarySnapshot(folders: [first, second]).ink(forFolder: firstID) == nil)
    }

    @Test func folderInkChoicesAllResolveFromTheirKeys() {
        #expect((8...10).contains(NotebookFolder.inkChoices.count), "a larger palette than the island's four inks")
        #expect(Array(NotebookFolder.inkChoices.prefix(ShapeFill.inks.count)) == ShapeFill.inks, "the original inks come first")
        #expect(Set(NotebookFolder.inkChoices.map(\.key)).count == NotebookFolder.inkChoices.count, "no ink offered twice")
        for ink in NotebookFolder.inkChoices {
            var folder = NotebookFolder(id: UUID(), name: ink.name, parentID: nil, createdAt: fixedDate)
            folder.inkKey = ink.key
            #expect(folder.ink == ink, "\(ink.key) is saved by key and read back as the same ink")
        }
    }

    // Folders colored before the palette grew keep their ink, and the new inks save and load like the old ones.
    @Test func savedFolderInkKeysStillDecode() throws {
        for key in ["black", "blue", "red", "forestgreen", "teal", "burgundy"] {
            var folder = NotebookFolder(id: UUID(), name: "MTX", parentID: nil, createdAt: fixedDate)
            folder.inkKey = key
            let decoded = try JSONDecoder().decode(NotebookFolder.self, from: JSONEncoder().encode(folder))
            #expect(decoded.ink?.key == key, "\(key) reads back")
        }
    }

    @MainActor
    @Test func storeColorsAFolderAndKeepsItAcrossALoad() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let folderID = try #require(await store.createFolder(name: "Lab"))

        await store.setFolderInk(id: folderID, inkKey: InkNamedColor.red.key)
        let reloaded = try await NoteRepository(rootURL: root).loadLibrary()
        #expect(reloaded.folders.first { $0.id == folderID }?.ink == .red)

        await store.setFolderInk(id: folderID, inkKey: nil)
        let cleared = try await NoteRepository(rootURL: root).loadLibrary()
        #expect(cleared.folders.first { $0.id == folderID }?.inkKey == nil)
    }
}
