import Foundation
import OSLog
import PencilKit

// The library on Etch's own server (a Cloudflare Worker over R2, cloud/worker), in place of iCloud, so it can be read
// and edited from a browser on any device. The same file tree and the same promises as FileSyncRemote: listings are
// complete, nothing but tombstones is deleted, and a write over a version this iPad hadn't seen keeps that version as
// a conflict for the engine to merge. Each page's PencilKit file is mirrored as portable ink for the web.
actor WorkerSyncRemote: SyncRemote {
    enum Failure: Error, LocalizedError, Equatable {
        case signedOut
        case refused(path: String, status: Int, message: String)
        case unreachable(code: Int, message: String)
        case unreadable(path: String, reason: String)

        var errorDescription: String? {
            switch self {
            case .signedOut: "Sign in to Etch to sync notebooks."
            case .refused(let path, let status, let message): "Etch's server refused \(path) (HTTP \(status)): \(message)"
            case .unreachable(let code, let message): "Couldn't reach Etch's server (URLError \(code)): \(message)"
            case .unreadable(let path, let reason): "Etch's server sent something unreadable for \(path): \(reason)"
            }
        }
    }

    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "sync-worker")

    private let baseURL: URL
    private let token: @Sendable () -> String?
    private let session: URLSession
    // The version of each file this iPad last listed, read or wrote: sent as If-Match, so the server keeps any newer
    // version this write would replace.
    private var etags: [String: String] = [:]
    // The conflict versions of each file this iPad read: only those are resolved, so one set aside after the read
    // waits for the next round.
    private var readVersions: [String: [String]] = [:]

    init(baseURL: URL, session: URLSession = .shared, token: @escaping @Sendable () -> String?) {
        self.baseURL = baseURL
        self.session = session
        self.token = token
    }

    static func inkPath(forDrawing path: String) -> String? {
        path.hasSuffix(".drawing") ? String(path.dropLast(".drawing".count)) + ".ink.json" : nil
    }

    func accountStatus() async -> SyncAccountStatus {
        guard token() != nil else { return .noAccount }
        do {
            _ = try await send("GET", "v1/account", path: "account")
            return .available
        } catch Failure.signedOut {
            return .noAccount
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    private struct Listing: Decodable {
        struct Entry: Decodable {
            let path: String
            let size: Int
            let modified: String
            let etag: String
            let conflicts: Bool
        }
        let files: [Entry]
    }

    // The library's version on the server: it goes up with every change from any device, and asking costs no storage
    // operations, so an open iPad can ask often and sync only when it moved.
    func libraryVersion() async throws -> Int {
        struct Version: Decodable { let version: Int }
        let data = try await send("GET", "v1/version", path: "the library version").data
        guard let reply = try? JSONDecoder().decode(Version.self, from: data) else { throw Failure.unreadable(path: "the library version", reason: "not a number") }
        return reply.version
    }

    func listFiles() async throws -> [String: RemoteFile] {
        let data = try await send("GET", "v1/files", path: "the file list").data
        let listing: Listing
        do {
            listing = try JSONDecoder().decode(Listing.self, from: data)
        } catch {
            throw Failure.unreadable(path: "the file list", reason: String(describing: error))
        }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var files: [String: RemoteFile] = [:]
        for entry in listing.files {
            etags[entry.path] = entry.etag
            let modified = dates.date(from: entry.modified) ?? ISO8601DateFormatter().date(from: entry.modified)
            files[entry.path] = RemoteFile(path: entry.path, stamp: modified.map { FileStamp(size: entry.size, modified: $0) },
                                           isDownloaded: true, hasConflictVersions: entry.conflicts)
        }
        Self.logger.info("Listed \(files.count) files on Etch's server, \(listing.files.filter(\.conflicts).count) with conflict versions")
        await repairMirrors(in: files)
        return files
    }

    // Pages whose portable ink is missing or older than their ink, from a mirror write that failed or a page synced
    // before mirroring: written again, a few each round so a listing stays quick.
    static let mirrorRepairsPerRound = 5

    static func staleMirrors(in files: [String: RemoteFile]) -> [String] {
        files.keys.sorted().filter { path in
            guard let inkPath = inkPath(forDrawing: path), let drawn = files[path]?.stamp?.modified else { return false }
            guard let mirrored = files[inkPath]?.stamp?.modified else { return true }
            return mirrored < drawn
        }
    }

    private func repairMirrors(in files: [String: RemoteFile]) async {
        let stale = Self.staleMirrors(in: files)
        guard !stale.isEmpty else { return }
        Self.logger.notice("\(stale.count) pages' portable ink is behind their ink; mirroring up to \(Self.mirrorRepairsPerRound) again")
        for path in stale.prefix(Self.mirrorRepairsPerRound) {
            guard let inkPath = Self.inkPath(forDrawing: path) else { continue }
            do {
                let (data, _) = try await send("GET", "v1/files/\(path)", path: path)
                await mirrorInk(data, to: inkPath)
            } catch {
                Self.logger.error("Couldn't read \(path, privacy: .public) to mirror it again: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func read(_ path: String) async throws -> Data {
        let (data, response) = try await send("GET", "v1/files/\(path)", path: path)
        if let etag = response.value(forHTTPHeaderField: "etag") { etags[path] = etag }
        return data
    }

    private struct Written: Decodable {
        let etag: String
        let size: Int
        let modified: String
        let conflicted: Bool
    }

    func write(_ data: Data, to path: String) async throws -> FileStamp? {
        var headers: [String: String] = [:]
        if let etag = etags[path] { headers["if-match"] = etag }
        let reply = try await send("PUT", "v1/files/\(path)", path: path, body: data, headers: headers).data
        guard let written = try? JSONDecoder().decode(Written.self, from: reply) else {
            throw Failure.unreadable(path: path, reason: "the write's reply: \(String(decoding: reply.prefix(300), as: UTF8.self))")
        }
        etags[path] = written.etag
        if written.conflicted { Self.logger.notice("Writing \(path, privacy: .public) kept a version another device wrote meanwhile") }
        if let inkPath = Self.inkPath(forDrawing: path) { await mirrorInk(data, to: inkPath) }
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return dates.date(from: written.modified).map { FileStamp(size: written.size, modified: $0) }
    }

    // The web reads this; a page that fails to convert is logged and still synced as PencilKit data.
    private func mirrorInk(_ drawingData: Data, to path: String) async {
        do {
            let ink = try PortableInk.data(for: PKDrawing(data: drawingData))
            _ = try await send("PUT", "v1/files/\(path)", path: path, body: ink)
        } catch {
            Self.logger.error("Couldn't mirror \(path, privacy: .public) as portable ink: \(String(describing: error), privacy: .public)")
        }
    }

    func removeTombstone(_ path: String) async throws {
        _ = try await send("DELETE", "v1/files/\(path)", path: path)
        etags[path] = nil
    }

    // The server always holds the whole file.
    func startDownloading(_ path: String) async {}

    private struct Versions: Decodable { let versions: [String] }

    func conflictVersions(of path: String) async throws -> [Data] {
        let data = try await send("GET", "v1/conflicts/\(path)", path: path).data
        guard let versions = try? JSONDecoder().decode(Versions.self, from: data) else {
            throw Failure.unreadable(path: path, reason: "its conflict list")
        }
        readVersions[path] = versions.versions
        var bodies: [Data] = []
        for version in versions.versions {
            bodies.append(try await send("GET", "v1/conflicts/\(path)", path: path, query: [URLQueryItem(name: "version", value: version)]).data)
        }
        Self.logger.info("Read \(bodies.count) conflict versions of \(path, privacy: .public)")
        return bodies
    }

    func markConflictVersionsResolved(of path: String) async throws {
        guard let versions = readVersions.removeValue(forKey: path) else {
            Self.logger.notice("Not resolving conflicts of \(path, privacy: .public): this iPad hasn't read them")
            return
        }
        _ = try await send("DELETE", "v1/conflicts/\(path)", path: path,
                           query: [URLQueryItem(name: "versions", value: versions.joined(separator: ","))])
    }

    private func send(_ method: String, _ route: String, path: String, body: Data? = nil, headers: [String: String] = [:],
                      query: [URLQueryItem] = []) async throws -> (data: Data, response: HTTPURLResponse) {
        guard let token = token() else { throw Failure.signedOut }
        var components = URLComponents(url: baseURL.appending(path: route), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 60)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let started = ContinuousClock.now
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            Self.logger.error("\(method, privacy: .public) \(path, privacy: .public) didn't reach Etch's server: URLError \(error.code.rawValue)")
            throw Failure.unreachable(code: error.code.rawValue, message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreadable(path: path, reason: "the reply wasn't HTTP") }
        Self.logger.debug("\(method, privacy: .public) \(path, privacy: .public): HTTP \(http.statusCode), \(data.count) bytes in \(String(describing: ContinuousClock.now - started), privacy: .public)")
        switch http.statusCode {
        case 200..<300:
            return (data, http)
        case 401:
            throw Failure.signedOut
        default:
            struct Envelope: Decodable { let error: String? }
            let message = (try? JSONDecoder().decode(Envelope.self, from: data))?.error ?? String(decoding: data.prefix(300), as: UTF8.self)
            Self.logger.error("\(method, privacy: .public) \(path, privacy: .public) refused: HTTP \(http.statusCode) \(message, privacy: .public)")
            throw Failure.refused(path: path, status: http.statusCode, message: message)
        }
    }
}
