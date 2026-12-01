import Foundation
import OSLog

enum RepositoryError: LocalizedError {
    case unsupportedLibraryVersion(Int)
    case missingNotebook(UUID)
    case importFailed(URL, Error)

    var errorDescription: String? {
        switch self {
        case .unsupportedLibraryVersion(let version):
            "This library uses unsupported data version \(version)."
        case .missingNotebook(let id):
            "Notebook \(id.uuidString) no longer exists."
        case .importFailed(let url, let error):
            "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}

actor NoteRepository {
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "storage")
    private let fileManager: FileManager
    private let rootURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    // Folders made (or found) since this repository opened; making them again on every save costs a call each.
    private var knownDirectories: Set<URL> = []
    // When each page's newest kept version was taken (distantPast for none), so most saves skip listing its folder.
    private var newestVersionDates: [URL: Date] = [:]
    // The newest library snapshot written, by its caller's number. This actor runs queued calls highest priority
    // first, so a snapshot taken earlier on a lower-priority task can arrive after a newer one; it is dropped.
    private var newestLibrarySequence: UInt64 = 0
    // False after library.json failed to decode and the backup was loaded instead: copying it over the backup then
    // would leave no good copy if the next write dies.
    private var primaryLibraryReads = true

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.rootURL = rootURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Etch Library", isDirectory: true)

        let encoder = JSONEncoder()
        // Compact: the library is rewritten on every notebook switch, and nobody reads it by eye.
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func loadLibrary() throws -> LibrarySnapshot {
        try prepareRoot()
        let url = rootURL.appendingPathComponent("library.json")
        let backupURL = rootURL.appendingPathComponent("library.backup.json")
        logger.debug("Loading library metadata from \(url.path, privacy: .private)")
        guard fileManager.fileExists(atPath: url.path) else {
            // A save that died between the backup and the new copy leaves only the backup.
            guard fileManager.fileExists(atPath: backupURL.path) else { return LibrarySnapshot() }
            logger.error("library.json is missing but its backup exists; loading the backup")
            return try decodeLibrary(at: backupURL)
        }

        do {
            return try decodeLibrary(at: url)
        } catch {
            guard fileManager.fileExists(atPath: backupURL.path) else { throw error }
            logger.error("Primary library metadata failed to load; trying the backup: \(String(reflecting: error), privacy: .public)")
            let snapshot = try decodeLibrary(at: backupURL)
            primaryLibraryReads = false
            return snapshot
        }
    }

    // `sequence` numbers snapshots in the order they were taken; nil always writes.
    func saveLibrary(_ snapshot: LibrarySnapshot, sequence: UInt64? = nil) throws {
        if let sequence, sequence <= newestLibrarySequence {
            logger.info("Dropping library snapshot \(sequence): newer snapshot \(self.newestLibrarySequence) is already written")
            return
        }
        try prepareRoot()
        logger.debug("Saving library snapshot \(sequence.map(String.init) ?? "unnumbered", privacy: .public) with \(snapshot.notebooks.count) notebooks and \(snapshot.folders.count) folders")
        let data = try encoder.encode(snapshot)
        let libraryURL = rootURL.appendingPathComponent("library.json")
        let backupURL = rootURL.appendingPathComponent("library.backup.json")
        if !primaryLibraryReads {
            logger.error("Keeping library.backup.json as it is: library.json didn't decode, so it isn't copied over the backup")
        } else if fileManager.fileExists(atPath: libraryURL.path) {
            // A file copy instead of reading the old library in and writing it out again. Losing the old backup first
            // is safe: library.json is still whole until the write below replaces it atomically.
            if fileManager.fileExists(atPath: backupURL.path) { try fileManager.removeItem(at: backupURL) }
            try fileManager.copyItem(at: libraryURL, to: backupURL)
        }
        try data.write(to: libraryURL, options: .atomic)
        primaryLibraryReads = true
        if let sequence { newestLibrarySequence = sequence }
    }

    func saveDrawing(_ data: Data, notebookID: UUID, pageID: UUID, now: Date = .now) throws {
        logger.debug("Saving \(data.count) drawing bytes for notebook \(notebookID.uuidString, privacy: .public), page \(pageID.uuidString, privacy: .public)")
        func write() throws {
            let directory = try notebookDirectory(id: notebookID)
                .appendingPathComponent("Drawings", isDirectory: true)
            try ensureDirectory(directory)
            let url = directory.appendingPathComponent("\(pageID.uuidString).drawing")
            do {
                try keepVersion(of: url, replacingWith: data.count, pageID: pageID, in: directory, now: now)
            } catch {
                // A missed version shouldn't stop the save itself.
                logger.error("Could not keep a version of page \(pageID.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
                forgetFolders()
            }
            try data.write(to: url, options: .atomic)
        }
        do {
            try write()
        } catch {
            // A folder removed behind this repository's back is made again: forget the ones known and try once more.
            logger.error("Saving page \(pageID.uuidString, privacy: .public) failed; retrying with folders checked again: \(String(reflecting: error), privacy: .public)")
            forgetFolders()
            try write()
        }
    }

    // Older copies of a page, newest first, so ink lost to a bad save can be brought back.
    func drawingVersions(notebookID: UUID, pageID: UUID) throws -> [URL] {
        let directory = try notebookDirectory(id: notebookID)
            .appendingPathComponent("Drawings/Versions/\(pageID.uuidString)", isDirectory: true)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "drawing" }
            .sorted(by: Self.newerVersion)
    }

    // Plain name order puts "...Z-02.drawing" before "...Z.drawing", the older copy of the same second; this compares
    // the stamp, then the suffix as a number.
    static func newerVersion(_ lhs: URL, _ rhs: URL) -> Bool {
        let left = versionKey(lhs), right = versionKey(rhs)
        return left.stamp != right.stamp ? left.stamp > right.stamp : left.suffix > right.suffix
    }

    private static func versionKey(_ url: URL) -> (stamp: String, suffix: Int) {
        let name = url.deletingPathExtension().lastPathComponent
        guard let dash = name.firstIndex(of: "-") else { return (name, 1) }
        return (String(name[..<dash]), Int(name[name.index(after: dash)...]) ?? 1)
    }

    static let versionsKept = 8
    static let versionInterval: TimeInterval = 10 * 60

    // Copies the page as it stands before it's replaced: every ten minutes of writing, and whenever a save would
    // drop more than half of it, the shape of a page wiped by mistake.
    private func keepVersion(of url: URL, replacingWith newSize: Int, pageID: UUID, in directory: URL, now: Date) throws {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let oldSize = (attributes[.size] as? NSNumber)?.intValue, oldSize > 0 else { return }
        let versions = directory.appendingPathComponent("Versions/\(pageID.uuidString)", isDirectory: true)
        let shrinks = oldSize > 2048 && newSize < oldSize / 2
        let due = now.timeIntervalSince(try newestVersionDate(in: versions)) >= Self.versionInterval
        guard shrinks || due else { return }
        try ensureDirectory(versions)
        let existing = try fileManager.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "drawing" }
        let stamp = now.formatted(Self.versionStamp)
        var name = "\(stamp).drawing"
        var suffix = 1
        while fileManager.fileExists(atPath: versions.appendingPathComponent(name).path) {
            suffix += 1
            name = "\(stamp)-\(String(format: "%02d", suffix)).drawing"
        }
        try fileManager.copyItem(at: url, to: versions.appendingPathComponent(name))
        newestVersionDates[versions] = now
        logger.info("Kept a \(oldSize) byte version of page \(pageID.uuidString, privacy: .public) (\(shrinks ? "save drops most of it" : "periodic", privacy: .public))")
        for old in (existing + [versions.appendingPathComponent(name)])
            .sorted(by: Self.newerVersion)
            .dropFirst(Self.versionsKept) {
            try fileManager.removeItem(at: old)
        }
    }

    // Listed once per page; after that the cache follows the versions this repository takes.
    private func newestVersionDate(in versions: URL) throws -> Date {
        if let cached = newestVersionDates[versions] { return cached }
        var newest = Date.distantPast
        if fileManager.fileExists(atPath: versions.path) {
            let names = try fileManager.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "drawing" }
                .sorted(by: Self.newerVersion)
            if let parsed = names.first.flatMap({
                try? Self.versionStamp.parse(String($0.deletingPathExtension().lastPathComponent.prefix { $0 != "-" }))
            }) {
                newest = parsed
            }
        }
        newestVersionDates[versions] = newest
        return newest
    }

    // File names sort in time order: 20261102T133000Z.drawing.
    private static let versionStamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .gmt)

    func loadDrawing(notebookID: UUID, pageID: UUID) throws -> Data? {
        let url = try notebookDirectory(id: notebookID)
            .appendingPathComponent("Drawings", isDirectory: true)
            .appendingPathComponent("\(pageID.uuidString).drawing")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            LibraryFileProtection.logReadFailure(error, url: url, logger: logger)
            throw error
        }
    }

    func importAsset(from sourceURL: URL, notebookID: UUID) throws -> String {
        logger.info("Importing \(sourceURL.lastPathComponent, privacy: .public) into notebook \(notebookID.uuidString, privacy: .public)")
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        do {
            let directory = try notebookDirectory(id: notebookID)
                .appendingPathComponent("Assets", isDirectory: true)
            try ensureDirectory(directory)
            let ext = sourceURL.pathExtension.isEmpty ? "asset" : sourceURL.pathExtension
            let filename = "\(UUID().uuidString).\(ext)"
            let target = directory.appendingPathComponent(filename)
            try fileManager.copyItem(at: sourceURL, to: target)
            // A copy keeps the source's protection, and files other apps hand over are often .complete: unreadable
            // while the iPad is locked, so sync and live writing would fail on them.
            try LibraryFileProtection.apply(to: target, fileManager: fileManager)
            return filename
        } catch {
            throw RepositoryError.importFailed(sourceURL, error)
        }
    }

    func saveAsset(_ data: Data, fileExtension: String, notebookID: UUID) throws -> String {
        let directory = try notebookDirectory(id: notebookID).appendingPathComponent("Assets", isDirectory: true)
        try ensureDirectory(directory)
        let filename = "\(UUID().uuidString).\(fileExtension)"
        try data.write(to: directory.appendingPathComponent(filename), options: LibraryFileProtection.writeOptions)
        logger.info("Saved \(data.count) byte asset \(filename, privacy: .public) for notebook \(notebookID.uuidString, privacy: .public)")
        return filename
    }

    func assetURL(notebookID: UUID, filename: String) throws -> URL {
        try notebookDirectory(id: notebookID)
            .appendingPathComponent("Assets", isDirectory: true)
            .appendingPathComponent(filename)
    }

    // Nil when the page has no file or the asset isn't here (a synced one still downloading).
    func loadAsset(notebookID: UUID, filename: String) throws -> Data? {
        guard SyncPaths.isSafeFilename(filename) else { throw SyncError.unsafeFilename(filename) }
        let url = try assetURL(notebookID: notebookID, filename: filename)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            LibraryFileProtection.logReadFailure(error, url: url, logger: logger)
            throw error
        }
    }

    // Keeps the name the pages already use, unlike saveAsset; a notebook file restores assets under their own names.
    func writeAsset(_ data: Data, filename: String, notebookID: UUID) throws {
        guard SyncPaths.isSafeFilename(filename) else { throw SyncError.unsafeFilename(filename) }
        let directory = try notebookDirectory(id: notebookID).appendingPathComponent("Assets", isDirectory: true)
        try ensureDirectory(directory)
        try data.write(to: directory.appendingPathComponent(filename), options: LibraryFileProtection.writeOptions)
        logger.debug("Wrote \(data.count) byte asset \(filename, privacy: .public) for notebook \(notebookID.uuidString, privacy: .public)")
    }

    // Copied-in files (every notebook's Assets, and `inbox`) given the library's protection class. Only those folders
    // are walked: everything else here is written by this app and already has the container's default class.
    func relaxImportedFileProtection(inbox: URL) -> (changed: Int, failed: Int) {
        let notebooks = rootURL.appendingPathComponent("Notebooks", isDirectory: true)
        let ids = (try? fileManager.contentsOfDirectory(at: notebooks, includingPropertiesForKeys: nil)) ?? []
        let folders = ids.map { $0.appendingPathComponent("Assets", isDirectory: true) } + [inbox]
        let result = LibraryFileProtection.relax(folders: folders, fileManager: fileManager, logger: logger)
        logger.info("File protection checked under \(folders.count) folders: \(result.changed) relaxed, \(result.failed) failed")
        return result
    }

    // Any files at all under this id, in the binder or left behind (sync removes a notebook but keeps its files).
    func hasNotebookFiles(id: UUID) -> Bool {
        fileManager.fileExists(atPath: notebookFilesURL(id: id).path)
    }

    // Only for a notebook this launch was making and never recorded in the library: an import that failed partway.
    func discardUnrecordedNotebookFiles(id: UUID) {
        let directory = notebookFilesURL(id: id)
        do {
            if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
            knownDirectories = knownDirectories.filter { !$0.path.hasPrefix(directory.path) }
            newestVersionDates = newestVersionDates.filter { !$0.key.path.hasPrefix(directory.path) }
            logger.info("Removed the partial files of notebook \(id.uuidString, privacy: .public)")
        } catch {
            logger.error("Couldn't remove the partial files of notebook \(id.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    func exportURL(filename: String) throws -> URL {
        let directory = rootURL.appendingPathComponent("Exports", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(filename)
    }

    // MARK: Accounts

    // Which Etch account this library syncs with; nil before it ever synced.
    struct Owner: Codable, Equatable, Sendable {
        var userID: String
        var email: String?
    }

    private var ownerURL: URL { rootURL.appendingPathComponent("account.json") }
    private var accountsURL: URL { rootURL.deletingLastPathComponent().appendingPathComponent("Etch Accounts", isDirectory: true) }

    private static func accountFolderName(_ userID: String) -> String {
        String(userID.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
    }

    func owner() -> Owner? {
        guard let data = try? Data(contentsOf: ownerURL) else { return nil }
        do {
            return try decoder.decode(Owner.self, from: data)
        } catch {
            logger.error("The library's account record doesn't read; treating the library as unclaimed: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    func setOwner(_ owner: Owner) throws {
        try prepareRoot()
        try encoder.encode(owner).write(to: ownerURL, options: .atomic)
        logger.info("This library now syncs with account \(owner.userID, privacy: .private)")
    }

    // Sets this library aside for its account under "Etch Accounts" and opens the one kept for `account`, or an
    // empty one. `carrying`: files outside the library that belong to it (sync's state), moved with it both ways.
    func switchLibrary(to account: Owner, carrying: [URL]) throws {
        let current = owner()
        let leaving = accountsURL.appendingPathComponent(Self.accountFolderName(current?.userID ?? "unclaimed-\(UUID().uuidString)"), isDirectory: true)
        var parked = leaving.appendingPathComponent("Library", isDirectory: true)
        try fileManager.createDirectory(at: leaving, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: parked.path) {
            // Never written over: an older copy for the same account stays beside this one.
            parked = leaving.appendingPathComponent("Library \(Date.now.formatted(Self.versionStamp))", isDirectory: true)
        }
        if fileManager.fileExists(atPath: rootURL.path) {
            try fileManager.moveItem(at: rootURL, to: parked)
        } else {
            try fileManager.createDirectory(at: parked, withIntermediateDirectories: true)
        }
        for file in carrying where fileManager.fileExists(atPath: file.path) {
            try fileManager.moveItem(at: file, to: parked.appendingPathComponent("carried-\(file.lastPathComponent)"))
        }
        logger.notice("Set the library of \(current?.userID ?? "no account", privacy: .private) aside at \(parked.lastPathComponent, privacy: .public)")

        let kept = accountsURL.appendingPathComponent(Self.accountFolderName(account.userID), isDirectory: true).appendingPathComponent("Library", isDirectory: true)
        if fileManager.fileExists(atPath: kept.path) {
            try fileManager.moveItem(at: kept, to: rootURL)
            for file in carrying {
                let saved = rootURL.appendingPathComponent("carried-\(file.lastPathComponent)")
                guard fileManager.fileExists(atPath: saved.path) else { continue }
                try fileManager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: saved, to: file)
            }
            logger.notice("Opened the library kept on this iPad for \(account.userID, privacy: .private)")
        } else {
            logger.notice("No library kept here for \(account.userID, privacy: .private); starting an empty one for sync to fill")
        }
        forgetFolders()
        primaryLibraryReads = true
        try setOwner(account)
    }

    // MARK: Recently deleted

    private var trashURL: URL { rootURL.appendingPathComponent("Recently Deleted", isDirectory: true) }

    // The notebook's folder and what it was, set aside under "Recently Deleted" until `purgeTrash` clears it.
    func moveToTrash(_ notebook: Notebook, deletedAt: Date = .now) throws {
        let source = rootURL.appendingPathComponent("Notebooks", isDirectory: true).appendingPathComponent(notebook.id.uuidString, isDirectory: true)
        var entry = trashURL.appendingPathComponent(notebook.id.uuidString, isDirectory: true)
        // Deleted, brought back by sync and deleted again: the earlier copy stays beside this one.
        if fileManager.fileExists(atPath: entry.path) {
            entry = trashURL.appendingPathComponent("\(notebook.id.uuidString) \(deletedAt.formatted(Self.versionStamp))", isDirectory: true)
        }
        try fileManager.createDirectory(at: entry, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: source.path) {
            try fileManager.moveItem(at: source, to: entry.appendingPathComponent("Notebook", isDirectory: true))
        }
        try encoder.encode(DeletedNotebook(notebook: notebook, deletedAt: deletedAt, entry: entry.lastPathComponent))
            .write(to: entry.appendingPathComponent("deleted.json"), options: .atomic)
        knownDirectories = knownDirectories.filter { !$0.path.hasPrefix(source.path) }
        newestVersionDates = newestVersionDates.filter { !$0.key.path.hasPrefix(source.path) }
        logger.info("Moved notebook \(notebook.id.uuidString, privacy: .public) to Recently Deleted as \(entry.lastPathComponent, privacy: .public)")
    }

    // Newest first. An entry that doesn't read is left on disk and skipped.
    func trash() -> [DeletedNotebook] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: trashURL.path) else { return [] }
        var found: [DeletedNotebook] = []
        for name in names {
            let url = trashURL.appendingPathComponent(name, isDirectory: true).appendingPathComponent("deleted.json")
            do {
                var deleted = try decoder.decode(DeletedNotebook.self, from: Data(contentsOf: url))
                deleted.entry = name
                found.append(deleted)
            } catch {
                logger.error("Recently Deleted entry \(name, privacy: .public) doesn't read: \(String(reflecting: error), privacy: .public)")
            }
        }
        return found.sorted { $0.deletedAt > $1.deletedAt }
    }

    // Puts the notebook's files back. Files sync wrote for it since are kept over the deleted copy's.
    func restoreFromTrash(_ deleted: DeletedNotebook) throws -> Notebook {
        let entry = trashURL.appendingPathComponent(deleted.entry, isDirectory: true)
        let saved = entry.appendingPathComponent("Notebook", isDirectory: true)
        let target = rootURL.appendingPathComponent("Notebooks", isDirectory: true).appendingPathComponent(deleted.notebook.id.uuidString, isDirectory: true)
        if fileManager.fileExists(atPath: saved.path) {
            if fileManager.fileExists(atPath: target.path) {
                let kept = try mergeMissing(from: saved, into: target)
                logger.notice("Notebook \(deleted.notebook.id.uuidString, privacy: .public) had files written since it was deleted; \(kept) of the deleted copy's were kept beside them")
            } else {
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: saved, to: target)
            }
        }
        try fileManager.removeItem(at: entry)
        forgetFolders()
        logger.info("Restored notebook \(deleted.notebook.id.uuidString, privacy: .public) from Recently Deleted")
        return deleted.notebook
    }

    private func mergeMissing(from source: URL, into target: URL) throws -> Int {
        var moved = 0
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        for name in try fileManager.contentsOfDirectory(atPath: source.path) {
            let from = source.appendingPathComponent(name), to = target.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: to.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { moved += try mergeMissing(from: from, into: to) }
            } else {
                try fileManager.moveItem(at: from, to: to)
                moved += 1
            }
        }
        return moved
    }

    // Removes entries deleted before `cutoff`; returns how many went.
    @discardableResult
    func purgeTrash(deletedBefore cutoff: Date) -> Int {
        var removed = 0
        for deleted in trash() where deleted.deletedAt < cutoff {
            do {
                try fileManager.removeItem(at: trashURL.appendingPathComponent(deleted.entry, isDirectory: true))
                removed += 1
                logger.info("Cleared notebook \(deleted.notebook.id.uuidString, privacy: .public) from Recently Deleted (deleted \(deleted.deletedAt.formatted(.iso8601), privacy: .public))")
            } catch {
                logger.error("Couldn't clear Recently Deleted entry \(deleted.entry, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
        return removed
    }

    private func prepareRoot() throws {
        try ensureDirectory(rootURL)
    }

    private func ensureDirectory(_ url: URL) throws {
        guard !knownDirectories.contains(url) else { return }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        knownDirectories.insert(url)
    }

    private func forgetFolders() {
        knownDirectories.removeAll()
        newestVersionDates.removeAll()
    }

    private func decodeLibrary(at url: URL) throws -> LibrarySnapshot {
        let snapshot = try decoder.decode(LibrarySnapshot.self, from: Data(contentsOf: url))
        guard snapshot.version == 1 else {
            throw RepositoryError.unsupportedLibraryVersion(snapshot.version)
        }
        return snapshot
    }

    // Where a notebook's files are, without making the folder: sync asks about notebooks deleted here too.
    func notebookFilesURL(id: UUID) -> URL {
        rootURL.appendingPathComponent("Notebooks", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func notebookDirectory(id: UUID) throws -> URL {
        try prepareRoot()
        let directory = rootURL.appendingPathComponent("Notebooks", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try ensureDirectory(directory)
        return directory
    }
}
