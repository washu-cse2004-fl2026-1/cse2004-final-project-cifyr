import Foundation
@testable import Etch

// One iPad's library and files, in memory. Stamps move on every write, as file modification dates do.
actor MemoryLocal: SyncLocal {
    var library: LibrarySnapshot
    var openNotebookID: UUID?
    private(set) var drawings: [String: (data: Data, stamp: FileStamp)] = [:]
    private(set) var assets: [UUID: [String: Data]] = [:]
    private(set) var reloadedOpenNotebook = 0
    private(set) var commits = 0
    var pendingInk: Set<String> = []
    // Ink the writer saves to a page right after sync writes it, before the round ends.
    var savedRightAfterPull: [String: Data] = [:]
    var editDuringRound: (@Sendable (inout LibrarySnapshot) -> Void)?
    private var tick = 0

    init(_ library: LibrarySnapshot = LibrarySnapshot()) {
        self.library = library
    }

    func setOpen(_ id: UUID?) { openNotebookID = id }
    func setPendingInk(_ keys: Set<String>) { pendingInk = keys }
    func setSavedRightAfterPull(_ ink: [String: Data]) { savedRightAfterPull = ink }
    func setEditDuringRound(_ edit: (@Sendable (inout LibrarySnapshot) -> Void)?) { editDuringRound = edit }
    func add(_ notebook: Notebook) { library.notebooks.append(notebook) }
    func edit(_ change: (inout LibrarySnapshot) -> Void) { change(&library) }

    private func nextStamp(_ data: Data) -> FileStamp {
        tick += 1
        return FileStamp(size: data.count, modified: Date(timeIntervalSince1970: 1_800_000_000 + Double(tick)))
    }

    func draw(_ data: Data, notebookID: UUID, pageID: UUID) {
        drawings[SyncState.drawingKey(notebookID, pageID)] = (data, nextStamp(data))
    }

    func drawing(_ notebookID: UUID, _ pageID: UUID) -> Data? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.data
    }

    func addAsset(_ data: Data, notebookID: UUID, filename: String) {
        assets[notebookID, default: [:]][filename] = data
    }

    func asset(_ notebookID: UUID, _ filename: String) -> Data? { assets[notebookID]?[filename] }

    func snapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        LocalSnapshot(library: library, openNotebookID: openNotebookID)
    }

    func drawingStamp(notebookID: UUID, pageID: UUID) async -> FileStamp? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.stamp
    }

    func readDrawing(notebookID: UUID, pageID: UUID) async throws -> Data? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.data
    }

    func writeDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> FileStamp? {
        let key = SyncState.drawingKey(notebookID, pageID)
        guard !pendingInk.contains(key) else { return nil }
        let stamp = nextStamp(data)
        drawings[key] = (data, stamp)
        if let mine = savedRightAfterPull.removeValue(forKey: key) { draw(mine, notebookID: notebookID, pageID: pageID) }
        return stamp
    }

    func assetNames(notebookID: UUID) async throws -> Set<String> { Set(assets[notebookID].map { Array($0.keys) } ?? []) }

    func readAsset(notebookID: UUID, filename: String) async throws -> Data {
        guard let data = assets[notebookID]?[filename] else { throw CocoaError(.fileNoSuchFile) }
        return data
    }

    func writeAsset(_ data: Data, notebookID: UUID, filename: String) async throws {
        assets[notebookID, default: [:]][filename] = data
    }

    func commit(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID> {
        commits += 1
        if let editDuringRound {
            self.editDuringRound = nil
            editDuringRound(&library)
        }
        let (rebased, skipped) = SyncMerge.rebase(current: library, expected: expected, merged: merged)
        library = rebased
        if reloadOpenNotebook, let open = openNotebookID, touched.contains(open) { reloadedOpenNotebook += 1 }
        return skipped
    }
}

// One iPad's sync engine over a MemoryLocal library, against any remote.
struct SyncDevice {
    let local: MemoryLocal
    let engine: SyncEngine
    let stateURL: URL

    init(_ name: String, _ remote: any SyncRemote, _ library: LibrarySnapshot = LibrarySnapshot()) {
        local = MemoryLocal(library)
        stateURL = TestScratch.directory("sync-tests").appendingPathComponent("state.json")
        engine = SyncEngine(local: local, remote: remote, stateStore: SyncStateStore(url: stateURL), deviceName: name)
    }

    @discardableResult
    func sync(safePoint: Bool = true) async throws -> SyncReport {
        try await engine.run(safePoint: safePoint)
    }

    func notebook(_ id: UUID) async -> Notebook? {
        await local.library.notebooks.first { $0.id == id }
    }
}
