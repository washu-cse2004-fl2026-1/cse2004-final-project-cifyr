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

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.rootURL = rootURL ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Etch Library", isDirectory: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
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
        guard fileManager.fileExists(atPath: url.path) else { return LibrarySnapshot() }

        do {
            return try decodeLibrary(at: url)
        } catch {
            guard fileManager.fileExists(atPath: backupURL.path) else { throw error }
            logger.error("Primary library metadata failed to load; trying the backup: \(String(reflecting: error), privacy: .public)")
            return try decodeLibrary(at: backupURL)
        }
    }

    func saveLibrary(_ snapshot: LibrarySnapshot) throws {
        try prepareRoot()
        logger.debug("Saving library with \(snapshot.notebooks.count) notebooks and \(snapshot.folders.count) folders")
        let data = try encoder.encode(snapshot)
        let libraryURL = rootURL.appendingPathComponent("library.json")
        let backupURL = rootURL.appendingPathComponent("library.backup.json")
        if fileManager.fileExists(atPath: libraryURL.path) {
            try Data(contentsOf: libraryURL).write(to: backupURL, options: .atomic)
        }
        try data.write(to: libraryURL, options: .atomic)
    }

    func saveDrawing(_ data: Data, notebookID: UUID, pageID: UUID) throws {
        logger.debug("Saving \(data.count) drawing bytes for notebook \(notebookID.uuidString, privacy: .public), page \(pageID.uuidString, privacy: .public)")
        let directory = try notebookDirectory(id: notebookID)
            .appendingPathComponent("Drawings", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(pageID.uuidString).drawing"), options: .atomic)
    }

    func loadDrawing(notebookID: UUID, pageID: UUID) throws -> Data? {
        let url = try notebookDirectory(id: notebookID)
            .appendingPathComponent("Drawings", isDirectory: true)
            .appendingPathComponent("\(pageID.uuidString).drawing")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    func saveFirstPagePreview(_ data: Data, notebookID: UUID) throws {
        let url = try firstPagePreviewURL(notebookID: notebookID)
        logger.debug("Saving \(data.count) preview bytes for notebook \(notebookID.uuidString, privacy: .public)")
        try data.write(to: url, options: .atomic)
    }

    func loadFirstPagePreview(notebookID: UUID) throws -> Data? {
        let url = try firstPagePreviewURL(notebookID: notebookID)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return data.isEmpty ? nil : data
    }

    func invalidateFirstPagePreview(notebookID: UUID) throws {
        let url = try firstPagePreviewURL(notebookID: notebookID)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try Data().write(to: url, options: .atomic)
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
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let ext = sourceURL.pathExtension.isEmpty ? "asset" : sourceURL.pathExtension
            let filename = "\(UUID().uuidString).\(ext)"
            try fileManager.copyItem(at: sourceURL, to: directory.appendingPathComponent(filename))
            return filename
        } catch {
            throw RepositoryError.importFailed(sourceURL, error)
        }
    }

    func saveAsset(_ data: Data, fileExtension: String, notebookID: UUID) throws -> String {
        let directory = try notebookDirectory(id: notebookID).appendingPathComponent("Assets", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = "\(UUID().uuidString).\(fileExtension)"
        try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
        logger.info("Saved \(data.count) byte asset \(filename, privacy: .public) for notebook \(notebookID.uuidString, privacy: .public)")
        return filename
    }

    func assetURL(notebookID: UUID, filename: String) throws -> URL {
        try notebookDirectory(id: notebookID)
            .appendingPathComponent("Assets", isDirectory: true)
            .appendingPathComponent(filename)
    }

    func exportURL(filename: String) throws -> URL {
        let directory = rootURL.appendingPathComponent("Exports", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(filename)
    }

    private func prepareRoot() throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    private func decodeLibrary(at url: URL) throws -> LibrarySnapshot {
        let snapshot = try decoder.decode(LibrarySnapshot.self, from: Data(contentsOf: url))
        guard snapshot.version == 1 else {
            throw RepositoryError.unsupportedLibraryVersion(snapshot.version)
        }
        return snapshot
    }

    private func notebookDirectory(id: UUID) throws -> URL {
        try prepareRoot()
        let directory = rootURL.appendingPathComponent("Notebooks", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func firstPagePreviewURL(notebookID: UUID) throws -> URL {
        let directory = try notebookDirectory(id: notebookID)
            .appendingPathComponent("Previews", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("first-page.png")
    }
}
