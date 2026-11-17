import Foundation

// The cloud side of a sync, as a tree of files under one root. Nothing here deletes a notebook's files: deletions
// travel as tombstone files, and only tombstones are ever removed (when an edit brings their item back).
protocol SyncRemote: Sendable {
    func accountStatus() async -> SyncAccountStatus
    // Every file found under the root, keyed by relative path. It can be partial (iCloud may not know of a file
    // yet), so a missing entry means "unknown", never "deleted".
    func listFiles() async throws -> [String: RemoteFile]
    func read(_ path: String) async throws -> Data
    func write(_ data: Data, to path: String) async throws -> FileStamp?
    func removeTombstone(_ path: String) async throws
    func startDownloading(_ path: String) async
    // Copies iCloud kept when two devices wrote the same file at once; the current file is one of the writes.
    func conflictVersions(of path: String) async throws -> [Data]
    func markConflictVersionsResolved(of path: String) async throws
}

// Files in a directory, read and written through NSFileCoordinator so iCloud sees every change. Pointed at the
// app's iCloud container in the app, and at a temporary folder in tests.
actor FileSyncRemote: SyncRemote {
    private let resolveRoot: @Sendable () -> URL?
    private let requiresAccount: Bool
    private var root: URL?
    private let fileManager = FileManager.default

    init(rootURL: URL) {
        resolveRoot = { rootURL }
        requiresAccount = false
    }

    private init(resolveRoot: @escaping @Sendable () -> URL?, requiresAccount: Bool) {
        self.resolveRoot = resolveRoot
        self.requiresAccount = requiresAccount
    }

    // Kept out of the container's Documents folder, so the files don't show in the Files app for hand editing.
    static func iCloud(containerIdentifier: String) -> FileSyncRemote {
        FileSyncRemote(resolveRoot: {
            FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier)?
                .appendingPathComponent("EtchSync/v1", isDirectory: true)
        }, requiresAccount: true)
    }

    func accountStatus() async -> SyncAccountStatus {
        if requiresAccount, fileManager.ubiquityIdentityToken == nil { return .noAccount }
        guard resolvedRoot() != nil else {
            return .unavailable("iCloud Drive is off for Etch, or this build isn't signed for iCloud.")
        }
        return .available
    }

    private func resolvedRoot() -> URL? {
        if let root { return root }
        // The container lookup can take a moment the first time; it runs here, off the main thread.
        root = resolveRoot()
        if let root {
            SyncLog.logger.info("Sync root is \(root.path, privacy: .private)")
        }
        return root
    }

    private func requireRoot() throws -> URL {
        guard let root = resolvedRoot() else {
            throw SyncError.iCloudUnavailable("iCloud Drive is off for Etch, or this build isn't signed for iCloud.")
        }
        return root
    }

    private func url(for path: String) throws -> URL {
        try requireRoot().appendingPathComponent(path, isDirectory: false)
    }

    func listFiles() async throws -> [String: RemoteFile] {
        let root = try requireRoot()
        if !fileManager.fileExists(atPath: root.path) {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        return try Self.enumerate(root: root, fileManager: fileManager)
    }

    // Synchronous: directory enumerators can't be iterated from async code.
    private static func enumerate(root: URL, fileManager: FileManager) throws -> [String: RemoteFile] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
            .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey,
        ]
        let rootComponents = root.resolvingSymlinksInPath().pathComponents
        // A folder that can't be read leaves its files out of this listing, which only delays them.
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { url, error in
            SyncLog.logger.error("Listing iCloud files skipped \(url.lastPathComponent, privacy: .public): \(String(reflecting: error), privacy: .public)")
            return true
        }) else {
            throw SyncError.iCloudUnavailable("Couldn't list the iCloud folder at \(root.path).")
        }
        var files: [String: RemoteFile] = [:]
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            var components = Array(url.resolvingSymlinksInPath().pathComponents.dropFirst(rootComponents.count))
            guard let name = components.last else { continue }
            // Older iCloud placeholders stand in for a file not yet downloaded as ".name.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                components[components.count - 1] = String(name.dropFirst().dropLast(".icloud".count))
                let path = components.joined(separator: "/")
                files[path] = RemoteFile(path: path, stamp: nil, isDownloaded: false, hasConflictVersions: false)
                continue
            }
            guard !name.hasPrefix(".") else { continue }
            let path = components.joined(separator: "/")
            let status = values.ubiquitousItemDownloadingStatus
            let stamp = values.fileSize.flatMap { size in values.contentModificationDate.map { FileStamp(size: size, modified: $0) } }
            files[path] = RemoteFile(
                path: path,
                stamp: stamp,
                isDownloaded: status == nil || status == .current,
                hasConflictVersions: values.ubiquitousItemHasUnresolvedConflicts ?? false
            )
        }
        return files
    }

    func read(_ path: String) async throws -> Data {
        let url = try url(for: path)
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(SyncError.notDownloaded(path: path))
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readURL in
            result = Result { try Data(contentsOf: readURL) }
        }
        if let coordinationError { throw SyncError.unreadableRemote(path: path, underlying: coordinationError) }
        do {
            return try result.get()
        } catch {
            throw SyncError.unreadableRemote(path: path, underlying: error)
        }
    }

    func write(_ data: Data, to path: String) async throws -> FileStamp? {
        let url = try url(for: path)
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writeURL in
            result = Result {
                try FileManager.default.createDirectory(at: writeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: writeURL, options: .atomic)
            }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
        return FileStamp(url: url)
    }

    func removeTombstone(_ path: String) async throws {
        precondition(path.hasPrefix("tombstones/"), "sync only ever removes tombstones, not \(path)")
        let url = try url(for: path)
        guard fileManager.fileExists(atPath: url.path) else { return }
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { deleteURL in
            result = Result { try FileManager.default.removeItem(at: deleteURL) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    func startDownloading(_ path: String) async {
        do {
            try fileManager.startDownloadingUbiquitousItem(at: try url(for: path))
        } catch {
            SyncLog.logger.error("Couldn't start downloading \(path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    func conflictVersions(of path: String) async throws -> [Data] {
        let url = try url(for: path)
        return try (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map { version in
            do {
                return try Data(contentsOf: version.url)
            } catch {
                throw SyncError.unreadableRemote(path: "\(path) (conflict version from \(version.localizedNameOfSavingComputer ?? "another device"))", underlying: error)
            }
        }
    }

    // Marked resolved, not removed: iCloud keeps the old versions, and sync has already copied them onto pages.
    func markConflictVersionsResolved(of path: String) async throws {
        let url = try url(for: path)
        for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] {
            version.isResolved = true
        }
    }
}
