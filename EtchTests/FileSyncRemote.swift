import Foundation
@testable import Etch

// A sync remote as files in a directory, read and written through NSFileCoordinator the way iCloud's container was:
// it keeps the engine honest about placeholders and set-aside writes, which the in-memory remote doesn't model.
actor FileSyncRemote: SyncRemote {
    private let root: URL
    private let fileManager = FileManager.default

    init(rootURL: URL) {
        root = rootURL
    }

    func accountStatus() async -> SyncAccountStatus { .available }

    private func url(for path: String) throws -> URL {
        root.appendingPathComponent(path, isDirectory: false)
    }

    func listFiles() async throws -> [String: RemoteFile] {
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
            throw SyncError.serverUnavailable("Couldn't list the folder at \(root.path).")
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
