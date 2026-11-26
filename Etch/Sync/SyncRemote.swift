import Foundation

// The cloud side of a sync, as a tree of files under one root. Nothing here deletes a notebook's files: deletions
// travel as tombstone files, and only tombstones are ever removed (when an edit brings their item back).
protocol SyncRemote: Sendable {
    func accountStatus() async -> SyncAccountStatus
    // Every file found under the root, keyed by relative path. It can be partial (the server may not know of a file
    // yet), so a missing entry means "unknown", never "deleted".
    func listFiles() async throws -> [String: RemoteFile]
    func read(_ path: String) async throws -> Data
    func write(_ data: Data, to path: String) async throws -> FileStamp?
    func removeTombstone(_ path: String) async throws
    func startDownloading(_ path: String) async
    // Copies kept when two devices wrote the same file at once; the current file is one of the writes.
    func conflictVersions(of path: String) async throws -> [Data]
    func markConflictVersionsResolved(of path: String) async throws
}
