import Foundation

struct LocalSnapshot: Sendable {
    var library: LibrarySnapshot
    // The notebook in the editor. Outside safe points sync only pushes it: the editor holds its pages in memory and
    // would save over ink pulled underneath it.
    var openNotebookID: UUID?
}

// This iPad's side of a sync. The library stays the source of truth: sync reads it, and changes it only through
// `commit`, which keeps anything edited while the sync ran.
protocol SyncLocal: Sendable {
    func snapshot(flushingInk: Bool) async throws -> LocalSnapshot
    func drawingStamp(notebookID: UUID, pageID: UUID) async -> FileStamp?
    func readDrawing(notebookID: UUID, pageID: UUID) async throws -> Data?
    // Nil when the page has ink waiting to save; sync leaves the page for next time instead of writing under it.
    func writeDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> FileStamp?
    func assetNames(notebookID: UUID) async throws -> Set<String>
    func readAsset(notebookID: UUID, filename: String) async throws -> Data
    func writeAsset(_ data: Data, notebookID: UUID, filename: String) async throws
    // Lays `merged` over the library as it is now (SyncMerge.rebase) and saves it. Returns the ids left alone
    // because they changed since `expected` was taken. `touched` notebooks had ink written under them.
    func commit(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID>
}

struct AppStoreSyncLocal: SyncLocal {
    let store: AppStore
    let repository: NoteRepository

    func snapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        try await store.syncSnapshot(flushingInk: flushingInk)
    }

    // NoteRepository keeps a notebook's files as Notebooks/<id>/Drawings and Notebooks/<id>/Assets; the asset URL
    // is its public way to that folder.
    private func notebookDirectory(_ notebookID: UUID) async throws -> URL {
        try await repository.assetURL(notebookID: notebookID, filename: "sync")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func assetsDirectory(_ notebookID: UUID) async throws -> URL {
        try await notebookDirectory(notebookID).appendingPathComponent("Assets", isDirectory: true)
    }

    func drawingStamp(notebookID: UUID, pageID: UUID) async -> FileStamp? {
        guard let directory = try? await notebookDirectory(notebookID) else { return nil }
        return FileStamp(url: directory.appendingPathComponent("Drawings/\(pageID.uuidString).drawing"))
    }

    func readDrawing(notebookID: UUID, pageID: UUID) async throws -> Data? {
        try await repository.loadDrawing(notebookID: notebookID, pageID: pageID)
    }

    func writeDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> FileStamp? {
        guard await !store.hasPendingInk(notebookID: notebookID, pageID: pageID) else {
            SyncLog.logger.info("Page \(pageID.uuidString, privacy: .public) of notebook \(notebookID.uuidString, privacy: .public) has ink waiting to save; leaving its synced ink for later")
            return nil
        }
        // Through the repository, so the page's previous ink is kept as a version when the pulled copy is much
        // smaller.
        try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID)
        return await drawingStamp(notebookID: notebookID, pageID: pageID)
    }

    func assetNames(notebookID: UUID) async throws -> Set<String> {
        let directory = try await assetsDirectory(notebookID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter(SyncPaths.isSafeFilename))
    }

    func readAsset(notebookID: UUID, filename: String) async throws -> Data {
        guard SyncPaths.isSafeFilename(filename) else { throw SyncError.unsafeFilename(filename) }
        return try Data(contentsOf: try await assetsDirectory(notebookID).appendingPathComponent(filename))
    }

    // Asset names are unique per import, so a file already here is the same file and is never replaced.
    func writeAsset(_ data: Data, notebookID: UUID, filename: String) async throws {
        guard SyncPaths.isSafeFilename(filename) else { throw SyncError.unsafeFilename(filename) }
        let directory = try await assetsDirectory(notebookID)
        let url = directory.appendingPathComponent(filename)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func commit(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID> {
        try await store.applySyncedLibrary(expected: expected, merged: merged, touched: touched, reloadOpenNotebook: reloadOpenNotebook)
    }
}
