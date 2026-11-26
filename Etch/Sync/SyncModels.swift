import CryptoKit
import Foundation
import OSLog

enum SyncLog {
    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "sync")
}

// Size and modification date of a file: when both match what the last sync saw, its contents are taken as unchanged
// without reading it.
struct FileStamp: Codable, Equatable, Sendable {
    var size: Int
    var modified: Date

    init(size: Int, modified: Date) {
        self.size = size
        self.modified = modified
    }

    init?(url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        self.init(size: size, modified: modified)
    }

    private enum CodingKeys: String, CodingKey { case size, modified }

    // The date as seconds, to the full precision it was read with: an ISO 8601 date keeps whole seconds, and a stamp
    // saved that way never again matched the file's own, so every round re-read every page. Older state files wrote
    // the ISO date, which still reads.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(size, forKey: .size)
        try container.encode(modified.timeIntervalSinceReferenceDate, forKey: .modified)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        size = try container.decode(Int.self, forKey: .size)
        if let seconds = try? container.decode(Double.self, forKey: .modified) {
            modified = Date(timeIntervalSinceReferenceDate: seconds)
        } else {
            modified = try container.decode(Date.self, forKey: .modified)
        }
    }
}

enum SyncAccountStatus: Equatable, Sendable {
    case available
    case noAccount
    case unavailable(String)
}

struct RemoteFile: Equatable, Sendable {
    let path: String
    let stamp: FileStamp?
    // False while the remote holds only a placeholder, or a copy older than the newest one it knows of.
    let isDownloaded: Bool
    let hasConflictVersions: Bool
}

// A notebook as stored in the cloud. `deletedIDs` holds pages and placed images removed on purpose; anything simply
// missing from `notebook` is never taken as deleted, since a write that lost a race can drop it.
struct RemoteNotebookDocument: Codable, Equatable, Sendable {
    var notebook: Notebook
    var deletedIDs: [UUID: Date] = [:]
    var savedBy: String = ""
}

struct SyncTombstone: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case folder
        case notebook
    }

    var kind: Kind
    var id: UUID
    var deletedAt: Date
    var deletedBy: String
}

// Paths inside the sync root, shared by every remote. Notebooks are split per file so two iPads editing different
// pages never write the same file.
enum SyncPaths {
    static func folder(_ id: UUID) -> String { "folders/\(id.uuidString).json" }
    static func notebookDirectory(_ id: UUID) -> String { "notebooks/\(id.uuidString)/" }
    static func notebook(_ id: UUID) -> String { "notebooks/\(id.uuidString)/notebook.json" }
    static func drawing(_ notebookID: UUID, _ pageID: UUID) -> String {
        "notebooks/\(notebookID.uuidString)/drawings/\(pageID.uuidString).drawing"
    }
    static func asset(_ notebookID: UUID, _ filename: String) -> String {
        "notebooks/\(notebookID.uuidString)/assets/\(filename)"
    }
    static func tombstone(_ kind: SyncTombstone.Kind, _ id: UUID) -> String { "tombstones/\(kind.rawValue)-\(id.uuidString).json" }

    // Asset names come from other devices; one with a slash or dot-dot could write outside the notebook's folder.
    static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\") && name != "." && name != ".." && !name.hasPrefix(".")
    }
}

enum SyncHash {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum SyncCoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // As it reads back after a save or a sync: dates cut to whole seconds.
    static func roundTripped<Value: Codable>(_ value: Value) -> Value {
        do {
            return try decoder().decode(Value.self, from: encoder().encode(value))
        } catch {
            SyncLog.logger.error("Couldn't round-trip a \(String(describing: Value.self), privacy: .public) through sync's JSON: \(String(reflecting: error), privacy: .public)")
            return value
        }
    }
}

enum SyncError: LocalizedError {
    case libraryNotReady
    case noAccount
    case serverUnavailable(String)
    case unreadableRemote(path: String, underlying: Error)
    case notDownloaded(path: String)
    case tooManyLocalDeletions(missing: Int, synced: Int)
    case unsafeFilename(String)

    var errorDescription: String? {
        switch self {
        case .libraryNotReady:
            "The library isn't open yet, or couldn't be read, so nothing was synced."
        case .noAccount:
            "Sign in with Google in Etch's settings to sync notebooks."
        case .serverUnavailable(let reason):
            reason
        case .unreadableRemote(let path, let underlying):
            "Couldn't read \(path) from Etch's server: \(underlying.localizedDescription)"
        case .notDownloaded(let path):
            "\(path) hasn't downloaded from Etch's server yet."
        case .tooManyLocalDeletions(let missing, let synced):
            "\(missing) of \(synced) synced notebooks are missing on this iPad. Sync paused rather than delete them from Etch's server."
        case .unsafeFilename(let name):
            "Skipped a file with an unsafe name: \(name)"
        }
    }
}

// What both sides agreed on after the last sync that touched each item: the base for three-way merges.
struct SyncState: Codable, Equatable, Sendable {
    struct Drawing: Codable, Equatable, Sendable {
        var hash: String
        var local: FileStamp?
        var remote: FileStamp?
        // Shared pages only: each stroke's id and fingerprint as synced, so a merge knows what either side erased.
        var strokes: [String: String]? = nil
    }

    var version = 1
    var folders: [UUID: NotebookFolder] = [:]
    var notebooks: [UUID: RemoteNotebookDocument] = [:]
    // Keyed "notebookID/pageID".
    var drawings: [String: Drawing] = [:]
    var lastSyncedAt: Date?
    // Other devices' learner files as last read, and the hash of this device's as last written.
    var learnerStamps: [String: FileStamp]?
    var learnerHash: String?
    // What each of this device's own files (learner, hand) held when last pushed, by path.
    var ownHashes: [String: String]?

    static func drawingKey(_ notebookID: UUID, _ pageID: UUID) -> String { "\(notebookID.uuidString)/\(pageID.uuidString)" }
}

actor SyncStateStore {
    private let url: URL

    init(url: URL) {
        self.url = url
    }

    // A state file that can't be read starts from no base: nothing is deleted on either side and differences become
    // conflicted copies, so losing it costs duplicates, never ink. The unreadable file is kept beside it.
    func load() -> SyncState {
        guard FileManager.default.fileExists(atPath: url.path) else { return SyncState() }
        do {
            return try SyncCoding.decoder().decode(SyncState.self, from: Data(contentsOf: url))
        } catch {
            SyncLog.logger.error("Sync state at \(self.url.path, privacy: .public) is unreadable; starting from no base: \(String(reflecting: error), privacy: .public)")
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return SyncState()
        }
    }

    func save(_ state: SyncState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SyncCoding.encoder().encode(state).write(to: url, options: .atomic)
    }
}
