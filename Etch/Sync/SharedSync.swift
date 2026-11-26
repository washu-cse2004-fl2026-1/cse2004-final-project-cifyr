import Foundation
import OSLog

// This iPad's library as one sync engine sees it. The account's own engine never sees a notebook shared from someone
// else (or it would copy it into this account), and the shared engine sees only those, with no folders.
struct ScopedSyncLocal: SyncLocal {
    let base: any SyncLocal
    let sharedOnly: Bool
    // Shared scope: what each notebook shared here is, from the inbox; one missing is no longer shared.
    var origins: @Sendable () async -> [UUID: SharedOrigin] = { [:] }

    func snapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        var snapshot = try await base.snapshot(flushingInk: flushingInk)
        snapshot.library.notebooks.removeAll { ($0.sharedFrom != nil) != sharedOnly }
        if sharedOnly { snapshot.library.folders = [] }
        return snapshot
    }

    func drawingStamp(notebookID: UUID, pageID: UUID) async -> FileStamp? { await base.drawingStamp(notebookID: notebookID, pageID: pageID) }
    func readDrawing(notebookID: UUID, pageID: UUID) async throws -> Data? { try await base.readDrawing(notebookID: notebookID, pageID: pageID) }
    func writeDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> FileStamp? {
        try await base.writeDrawing(data, notebookID: notebookID, pageID: pageID)
    }
    func assetNames(notebookID: UUID) async throws -> Set<String> { try await base.assetNames(notebookID: notebookID) }
    func readAsset(notebookID: UUID, filename: String) async throws -> Data { try await base.readAsset(notebookID: notebookID, filename: filename) }
    func writeAsset(_ data: Data, notebookID: UUID, filename: String) async throws {
        try await base.writeAsset(data, notebookID: notebookID, filename: filename)
    }

    func commit(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID> {
        guard sharedOnly else {
            return try await base.commit(expected: expected, merged: merged, touched: touched, reloadOpenNotebook: reloadOpenNotebook)
        }
        let origins = await origins()
        var stamped = merged
        stamped.folders = []
        // Each keeps who shared it; one the inbox no longer lists isn't added, or it would read as this account's own.
        stamped.notebooks = merged.notebooks.compactMap { notebook in
            guard let origin = origins[notebook.id] else {
                SyncLog.logger.notice("Shared notebook \(notebook.id.uuidString, privacy: .public) left the inbox during the round; not adding it")
                return nil
            }
            var notebook = notebook
            notebook.sharedFrom = origin
            notebook.isQuickNote = false
            return notebook
        }
        return try await base.commit(expected: expected, merged: stamped, touched: touched, reloadOpenNotebook: reloadOpenNotebook)
    }
}

// Keeps what the shared engine's remote and local read between rounds.
actor SharedInboxCache {
    private(set) var entries: [SharedNotebookEntry] = []

    func set(_ entries: [SharedNotebookEntry]) { self.entries = entries }
    var origins: [UUID: SharedOrigin] { Dictionary(entries.map { ($0.notebookID, $0.origin) }, uniquingKeysWith: { first, _ in first }) }
}

// Notebooks shared with this account: the inbox read each round, notebooks no longer shared taken off this iPad, and a
// second engine syncing the rest in their owners' libraries with ink merged stroke by stroke.
@MainActor
final class SharedSync: ObservableObject {
    @Published private(set) var entries: [SharedNotebookEntry] = []
    // Why shared notebooks aren't syncing, for settings (an old session without an email, mostly).
    @Published private(set) var problem: String?

    private let client: WorkerSyncRemote
    private let engine: SyncEngine
    private let cache: SharedInboxCache
    private let reconcile: @MainActor ([SharedNotebookEntry]) async -> Void
    private let hasSharedNotebooks: @MainActor () -> Bool
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "shared-sync")
    private var lastVersion: Int?
    private var lastVersionCheck: Date?
    static let versionCheckInterval: TimeInterval = 60
    private var lastInboxRead: Date?
    // Shares change rarely; an edit round reuses the inbox read within this long, a safe point always reads it.
    static let inboxInterval: TimeInterval = 60

    init(client: WorkerSyncRemote, engine: SyncEngine, cache: SharedInboxCache,
         reconcile: @escaping @MainActor ([SharedNotebookEntry]) async -> Void, hasSharedNotebooks: @escaping @MainActor () -> Bool) {
        self.client = client
        self.engine = engine
        self.cache = cache
        self.reconcile = reconcile
        self.hasSharedNotebooks = hasSharedNotebooks
    }

    var api: WorkerSyncRemote { client }

    // After each round of the account's own library. Failures here are reported, never thrown into that round.
    func run(safePoint: Bool, now: Date = .now) async -> SyncReport? {
        if safePoint || lastInboxRead.map({ now.timeIntervalSince($0) >= Self.inboxInterval }) ?? true {
            guard await readInbox(now: now) else { return nil }
        }
        guard !entries.isEmpty || hasSharedNotebooks() else { return nil }
        do {
            let report = try await engine.run(safePoint: safePoint)
            if let failure = report.failures.first { problem = failure }
            return report
        } catch {
            logger.error("Shared notebooks' sync round failed: \(String(reflecting: error), privacy: .public)")
            problem = error.localizedDescription
            return nil
        }
    }

    // False when it couldn't be read, with the reason in `problem`.
    private func readInbox(now: Date) async -> Bool {
        let inbox: [SharedNotebookEntry]
        do {
            inbox = try await client.sharedWithMe()
            problem = nil
        } catch WorkerSyncRemote.Failure.refused(_, 403, let message) {
            logger.notice("The server won't list shared notebooks: \(message, privacy: .public)")
            problem = message
            return false
        } catch {
            logger.error("Couldn't read the notebooks shared with this account: \(String(reflecting: error), privacy: .public)")
            problem = error.localizedDescription
            return false
        }
        lastInboxRead = now
        if inbox != entries { logger.info("\(inbox.count) notebooks are shared with this account") }
        entries = inbox
        await cache.set(inbox)
        await reconcile(inbox)
        return true
    }

    // Whether any library a shared notebook lives in changed; asked at most once a minute, and not at all with none.
    func versionMoved(now: Date = .now) async -> Bool {
        guard !entries.isEmpty else { return false }
        if let lastVersionCheck, now.timeIntervalSince(lastVersionCheck) < Self.versionCheckInterval { return false }
        lastVersionCheck = now
        do {
            let version = try await client.sharedVersion()
            defer { lastVersion = version }
            return lastVersion != nil && lastVersion != version
        } catch {
            logger.notice("Couldn't ask whether shared notebooks changed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
