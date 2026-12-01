import Foundation
import OSLog
import PencilKit

// The library on Etch's own server (a Cloudflare Worker over R2, cloud/worker), so it can be read and edited from a
// browser on any device. Listings are complete, nothing but tombstones is deleted, and a write over a version this iPad
// hadn't seen keeps that version as a conflict for the engine to merge. Each page's PencilKit file is mirrored as
// portable ink for the web, and a page the web edited (its portable ink written by "web" after the PencilKit file) is
// read back as that page's ink.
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

    // Whose files this remote syncs: the signed-in account's own library, or the notebooks shared with it, each read
    // and written in its owner's library (one engine syncs all of them; notebook IDs don't collide).
    enum Scope: Sendable {
        case own
        case shared(@Sendable () async -> [SharedNotebookEntry])
    }

    private let baseURL: URL
    private let scope: Scope
    // Shared scope: which library each notebook lives in, from the last listing.
    private var owners: [UUID: String] = [:]
    private let token: @Sendable () -> String?
    private let session: URLSession
    // The version of each file this iPad last listed, read or wrote: sent as If-Match, so the server keeps any newer
    // version this write would replace.
    private var etags: [String: String] = [:]
    // The conflict versions of each file this iPad read: only those are resolved, so one set aside after the read
    // waits for the next round.
    private var readVersions: [String: [String]] = [:]
    // From the last listing: pages whose newest ink is the web's portable ink, by PencilKit path; and pages whose
    // PencilKit file and portable ink each have conflict versions.
    private var webInk: [String: String] = [:]
    private var drawingConflicts: Set<String> = []
    private var inkConflicts: Set<String> = []

    init(baseURL: URL, session: URLSession = .shared, scope: Scope = .own, token: @escaping @Sendable () -> String?) {
        self.baseURL = baseURL
        self.scope = scope
        self.session = session
        self.token = token
    }

    static func inkPath(forDrawing path: String) -> String? {
        path.hasSuffix(".drawing") ? String(path.dropLast(".drawing".count)) + ".ink.json" : nil
    }

    // No request: a session the server no longer takes shows as `signedOut` from the round's listing, so asking first
    // only cost every round a GET.
    func accountStatus() async -> SyncAccountStatus {
        token() == nil ? .noAccount : .available
    }

    private struct Listing: Decodable {
        struct Entry: Decodable {
            let path: String
            let size: Int
            let modified: String
            let etag: String
            let conflicts: Bool
            let writer: String?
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
        var entries: [Listing.Entry] = []
        switch scope {
        case .own:
            entries = try await listing("v1/files")
        case .shared(let notebooks):
            owners = [:]
            for notebook in await notebooks() {
                owners[notebook.notebookID] = notebook.owner
                do {
                    entries += try await listing("v1/shared/\(notebook.owner)/\(notebook.notebookID.uuidString)/files")
                } catch Failure.refused(_, 403, let message) {
                    // Unshared between the inbox and this listing: left out, and the next round's inbox drops it.
                    Self.logger.notice("Shared notebook \(notebook.notebookID.uuidString, privacy: .public) refused its listing: \(message, privacy: .public)")
                }
            }
        }
        let listing = Listing(files: entries)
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
        files = takeWebEdits(listing.files, into: files)
        if case .own = scope { await repairMirrors(in: files) }
        return files
    }

    // PencilKit gives a stroke rebuilt from portable ink a new id, and the stroke merge goes by id: each stroke the web
    // kept is taken from the page's PencilKit file instead, so only the strokes the web added are new.
    static func drawing(fromWebInk data: Data, keeping original: PKDrawing?) throws -> PKDrawing {
        let ink = try JSONDecoder().decode(PortableInk.self, from: data)
        let rebuilt = try ink.drawing()
        let originals = Dictionary((original?.strokes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let strokes = zip(ink.strokes, rebuilt.strokes).map { originals[$0.id] ?? $1 }
        logger.debug("Web ink: \(strokes.count) strokes, \(ink.strokes.filter { originals[$0.id] != nil }.count) kept from the PencilKit file")
        return PKDrawing(strokes: strokes)
    }

    // The page's PencilKit file on the server, nil when only the web has written it.
    private func currentDrawing(_ path: String) async throws -> PKDrawing? {
        guard etags[path] != nil || drawingConflicts.contains(path) else { return nil }
        do {
            return try PKDrawing(data: try await send("GET", try route("files", path), path: path).data)
        } catch Failure.refused(_, 404, _) {
            return nil
        }
    }

    static func drawingPath(forInk path: String) -> String? {
        path.hasSuffix(".ink.json") ? String(path.dropLast(".ink.json".count)) + ".drawing" : nil
    }

    // A page the web wrote stands in the listing as its PencilKit file with the portable ink's stamp, so the engine
    // reads it as a new remote version and merges it; the web's conflict versions join the PencilKit file's.
    private func takeWebEdits(_ entries: [Listing.Entry], into listed: [String: RemoteFile]) -> [String: RemoteFile] {
        var files = listed
        webInk = [:]
        drawingConflicts = Set(listed.values.filter { $0.hasConflictVersions && $0.path.hasSuffix(".drawing") }.map(\.path))
        inkConflicts = []
        for entry in entries {
            guard let drawing = Self.drawingPath(forInk: entry.path), let ink = files[entry.path] else { continue }
            if entry.conflicts { inkConflicts.insert(drawing) }
            let fromWeb: Bool = {
                guard entry.writer == "web", let written = ink.stamp?.modified else { return false }
                // The iPad wrote the page after the web did; its mirror is only behind, and repairing catches it up.
                guard let drawn = listed[drawing]?.stamp?.modified else { return true }
                return written >= drawn
            }()
            if fromWeb { webInk[drawing] = entry.path }
            guard fromWeb || entry.conflicts else { continue }
            let current = files[drawing]
            files[drawing] = RemoteFile(path: drawing, stamp: fromWeb ? ink.stamp : current?.stamp, isDownloaded: true,
                                        hasConflictVersions: (current?.hasConflictVersions ?? false) || entry.conflicts)
        }
        if !webInk.isEmpty || !inkConflicts.isEmpty {
            Self.logger.notice("\(self.webInk.count) pages were edited on the web, \(self.inkConflicts.count) have web conflict versions")
        }
        return files
    }

    private func listing(_ route: String) async throws -> [Listing.Entry] {
        let data = try await send("GET", route, path: "the file list").data
        do {
            return try JSONDecoder().decode(Listing.self, from: data).files
        } catch {
            throw Failure.unreadable(path: "the file list", reason: String(describing: error))
        }
    }

    // The API route for a library path: the account's own files, or the shared notebook's in its owner's library.
    private func route(_ kind: String, _ path: String) throws -> String {
        guard case .shared = scope else { return "v1/\(kind)/\(path)" }
        let parts = path.split(separator: "/")
        let notebook: UUID? = switch (parts.first, parts.count) {
        case ("notebooks", 3...): UUID(uuidString: String(parts[1]))
        case ("tombstones", 2): UUID(uuidString: String(parts[1].dropFirst("notebook-".count).dropLast(".json".count)))
        default: nil
        }
        guard let notebook, let owner = owners[notebook] else {
            throw Failure.refused(path: path, status: 403, message: "not part of a notebook shared with this account")
        }
        return "v1/shared/\(owner)/\(notebook.uuidString)/\(kind)/\(path)"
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
                let (data, _) = try await send("GET", try route("files", path), path: path)
                await mirrorInk(data, to: inkPath)
            } catch {
                Self.logger.error("Couldn't read \(path, privacy: .public) to mirror it again: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func read(_ path: String) async throws -> Data {
        if let inkPath = webInk[path] {
            let (ink, _) = try await send("GET", try route("files", inkPath), path: inkPath)
            do {
                let drawing = try Self.drawing(fromWebInk: ink, keeping: try await currentDrawing(path))
                Self.logger.info("Read \(path, privacy: .public) from the web's portable ink: \(drawing.strokes.count) strokes")
                return drawing.dataRepresentation()
            } catch {
                // The web's write can't become ink here; the page keeps its PencilKit file until the web writes again.
                Self.logger.error("The web's ink for \(path, privacy: .public) didn't convert: \(String(describing: error), privacy: .public)")
                webInk[path] = nil
                if etags[path] == nil { throw Failure.unreadable(path: inkPath, reason: String(describing: error)) }
            }
        }
        let (data, response) = try await send("GET", try route("files", path), path: path)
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
        let reply = try await send("PUT", try route("files", path), path: path, body: data, headers: headers).data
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

    // The web reads this; a page that fails to convert is logged and still synced as PencilKit data. Sent over the
    // version last seen, so a web edit that landed meanwhile is kept as a conflict for the next round to merge.
    private func mirrorInk(_ drawingData: Data, to path: String) async {
        do {
            let ink = try PortableInk.data(for: PKDrawing(data: drawingData))
            let reply = try await send("PUT", try route("files", path), path: path, body: ink, headers: etags[path].map { ["if-match": $0] } ?? [:]).data
            if let written = try? JSONDecoder().decode(Written.self, from: reply) {
                etags[path] = written.etag
                if written.conflicted { Self.logger.notice("Mirroring \(path, privacy: .public) kept a web edit that landed meanwhile") }
            }
        } catch {
            Self.logger.error("Couldn't mirror \(path, privacy: .public) as portable ink: \(String(describing: error), privacy: .public)")
        }
    }

    func removeTombstone(_ path: String) async throws {
        _ = try await send("DELETE", try route("files", path), path: path)
        etags[path] = nil
    }

    // The server always holds the whole file.
    func startDownloading(_ path: String) async {}

    private struct Versions: Decodable { let versions: [String] }

    func conflictVersions(of path: String) async throws -> [Data] {
        let inkPath = inkConflicts.contains(path) ? Self.inkPath(forDrawing: path) : nil
        var bodies: [Data] = []
        if drawingConflicts.contains(path) || inkPath == nil {
            bodies += try await readConflicts(of: path)
        }
        if let inkPath {
            let original = try await currentDrawing(path)
            for ink in try await readConflicts(of: inkPath) {
                do {
                    bodies.append(try Self.drawing(fromWebInk: ink, keeping: original).dataRepresentation())
                } catch {
                    Self.logger.error("A conflict version of \(inkPath, privacy: .public) didn't convert; leaving it out: \(String(describing: error), privacy: .public)")
                }
            }
        }
        Self.logger.info("Read \(bodies.count) conflict versions of \(path, privacy: .public)")
        return bodies
    }

    private func readConflicts(of path: String) async throws -> [Data] {
        let data = try await send("GET", try route("conflicts", path), path: path).data
        guard let versions = try? JSONDecoder().decode(Versions.self, from: data) else {
            throw Failure.unreadable(path: path, reason: "its conflict list")
        }
        readVersions[path] = versions.versions
        var bodies: [Data] = []
        for version in versions.versions {
            bodies.append(try await send("GET", try route("conflicts", path), path: path, query: [URLQueryItem(name: "version", value: version)]).data)
        }
        return bodies
    }

    func markConflictVersionsResolved(of path: String) async throws {
        var resolved = false
        for target in [path] + (Self.inkPath(forDrawing: path).map { [$0] } ?? []) {
            guard let versions = readVersions.removeValue(forKey: target) else { continue }
            resolved = true
            _ = try await send("DELETE", try route("conflicts", target), path: target,
                               query: [URLQueryItem(name: "versions", value: versions.joined(separator: ","))])
        }
        if !resolved { Self.logger.notice("Not resolving conflicts of \(path, privacy: .public): this iPad hasn't read them") }
    }

    // MARK: Sharing

    struct Member: Codable, Equatable, Sendable {
        let email: String
        let role: ShareRole
    }

    private struct Members: Decodable { let members: [Member] }

    func members(of notebookID: UUID) async throws -> [Member] {
        try decode(Members.self, from: await send("GET", "v1/shares/\(notebookID.uuidString)", path: "who it's shared with").data, what: "the member list").members
    }

    func share(_ notebookID: UUID, name: String, with email: String, role: ShareRole) async throws -> [Member] {
        let body = try JSONEncoder().encode(["email": email, "role": role.rawValue, "name": name])
        Self.logger.info("Sharing notebook \(notebookID.uuidString, privacy: .public) to \(role.rawValue, privacy: .public)")
        return try decode(Members.self, from: await send("PUT", "v1/shares/\(notebookID.uuidString)", path: "the share", body: body,
                                                         headers: ["content-type": "application/json"]).data, what: "the member list").members
    }

    func unshare(_ notebookID: UUID, from email: String) async throws -> [Member] {
        Self.logger.info("Unsharing notebook \(notebookID.uuidString, privacy: .public)")
        return try decode(Members.self, from: await send("DELETE", "v1/shares/\(notebookID.uuidString)", path: "the share",
                                                         query: [URLQueryItem(name: "email", value: email)]).data, what: "the member list").members
    }

    private struct Inbox: Decodable { let notebooks: [SharedNotebookEntry] }

    func sharedWithMe() async throws -> [SharedNotebookEntry] {
        try decode(Inbox.self, from: await send("GET", "v1/shared", path: "notebooks shared with you").data, what: "the shared list").notebooks
    }

    // One number for every library a shared notebook lives in: it changes whenever any of them does.
    func sharedVersion() async throws -> Int {
        struct Versions: Decodable { let versions: [String: Int] }
        let versions = try decode(Versions.self, from: await send("GET", "v1/shared/versions", path: "shared versions").data, what: "shared versions").versions
        return versions.sorted { $0.key < $1.key }.reduce(17) { $0 &* 31 &+ $1.key.hashValue &* 7 &+ $1.value }
    }

    func leave(owner: String, notebookID: UUID) async throws {
        Self.logger.info("Leaving shared notebook \(notebookID.uuidString, privacy: .public)")
        _ = try await send("DELETE", "v1/shared/\(owner)/\(notebookID.uuidString)", path: "leaving the notebook")
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, what: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw Failure.unreadable(path: what, reason: String(describing: error))
        }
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
        request.setValue(InstallID.id, forHTTPHeaderField: "x-etch-device")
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
            if method == "PUT" { OwnPushes.record(path: path) }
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

// A notebook someone shared with the signed-in account, as the server's inbox lists it.
struct SharedNotebookEntry: Codable, Equatable, Hashable, Sendable {
    let owner: String
    let ownerEmail: String?
    let notebookID: UUID
    let name: String
    let role: ShareRole

    var origin: SharedOrigin { SharedOrigin(owner: owner, ownerEmail: ownerEmail, role: role) }
}

// A stable id for this install, sent on file writes and the live socket so the worker doesn't echo a save back to the
// device that made it.
enum InstallID {
    static let id: String = {
        let key = "etch.deviceID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let made = UUID().uuidString
        UserDefaults.standard.set(made, forKey: key)
        return made
    }()
}

// When this device last pushed each notebook, for ignoring the notice an older worker sends back without a device id.
enum OwnPushes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pushed: [String: Date] = [:]

    static func record(path: String, at date: Date = Date()) {
        guard path.hasPrefix("notebooks/") else { return }
        let parts = path.split(separator: "/")
        guard parts.count > 1 else { return }
        lock.lock()
        pushed[parts[1].uppercased()] = date
        lock.unlock()
    }

    static func last(notebook: UUID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return pushed[notebook.uuidString.uppercased()]
    }
}
