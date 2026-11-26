import Foundation
import PencilKit
import Testing
@testable import Etch

// The iPad's side of Etch's own sync server. A stand-in server in memory answers like cloud/worker does (its own tests
// cover the real one), so these check what the iPad sends and how it reads the replies. Set ETCH_SYNC_URL and
// ETCH_SYNC_TOKEN to run the live check against `wrangler dev`.
final class FakeEtchServer: URLProtocol {
    struct Stored { var data: Data; var etag: String; var modified: Date; var writer: String? = nil }
    nonisolated(unsafe) static var files: [String: Stored] = [:]
    nonisolated(unsafe) static var conflicts: [String: [Data]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var token = "session-token"
    // Notebooks shared with the signed-in account; their files sit in `files` under "@<owner>/".
    nonisolated(unsafe) static var inbox: [[String: String]] = []
    private static let lock = NSLock()

    static func reset() {
        lock.withLock { files = [:]; conflicts = [:]; requests = []; inbox = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "sync.etch.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func reply(_ status: Int, _ body: Data = Data(), headers: [String: String] = [:]) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func json(_ object: Any, _ status: Int = 200) {
        reply(status, try! JSONSerialization.data(withJSONObject: object))
    }

    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var body = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 65_536)
            while stream.hasBytesAvailable { let n = stream.read(buffer, maxLength: 65_536); if n <= 0 { break }; body.append(buffer, count: n) }
            buffer.deallocate()
            stream.close()
            request.httpBody = body
        }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        Self.requests.append(request)
        guard request.value(forHTTPHeaderField: "authorization") == "Bearer \(Self.token)" else { return json(["error": "Sign in first"], 401) }
        let route = request.url!.path, method = request.httpMethod ?? "GET"
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if route == "/v1/account" { return json(["userID": "apple.test"]) }
        if route == "/v1/files" {
            return json(["files": Self.files.sorted { $0.key < $1.key }.map { path, file in
                var entry: [String: Any] = ["path": path, "size": file.data.count, "modified": stamp.string(from: file.modified), "etag": file.etag,
                                            "conflicts": !(Self.conflicts[path] ?? []).isEmpty]
                if let writer = file.writer { entry["writer"] = writer }
                return entry
            }])
        }
        if route.hasPrefix("/v1/files/") {
            let path = String(route.dropFirst("/v1/files/".count))
            switch method {
            case "GET":
                guard let file = Self.files[path] else { return json(["error": "No file"], 404) }
                return reply(200, file.data, headers: ["etag": file.etag])
            case "PUT":
                var conflicted = false
                if let current = Self.files[path], let base = request.value(forHTTPHeaderField: "if-match"), base != current.etag {
                    Self.conflicts[path, default: []].append(current.data)
                    conflicted = true
                }
                let file = Stored(data: request.httpBody ?? Data(), etag: "\"\(UUID().uuidString)\"", modified: Date(),
                                  writer: request.value(forHTTPHeaderField: "x-etch-writer"))
                Self.files[path] = file
                return json(["etag": file.etag, "size": file.data.count, "modified": stamp.string(from: file.modified), "conflicted": conflicted])
            case "DELETE":
                guard path.hasPrefix("tombstones/") else { return json(["error": "Only tombstones are ever deleted"], 403) }
                Self.files[path] = nil
                return reply(204)
            default: break
            }
        }
        if route.hasPrefix("/v1/conflicts/") {
            let path = String(route.dropFirst("/v1/conflicts/".count))
            let versions = Self.conflicts[path] ?? []
            if method == "DELETE" {
                let only = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "versions" }?.value?
                    .split(separator: ",").compactMap { Int($0) } ?? Array(versions.indices)
                Self.conflicts[path] = versions.indices.filter { !only.contains($0) }.map { versions[$0] }
                if Self.conflicts[path]?.isEmpty == true { Self.conflicts[path] = nil }
                return json(["resolved": only.count])
            }
            if let version = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "version" })?.value,
               let index = Int(version), versions.indices.contains(index) {
                return reply(200, versions[index])
            }
            return json(["versions": versions.indices.map(String.init)])
        }
        if route == "/v1/shared" { return json(["notebooks": Self.inbox]) }
        if route.hasPrefix("/v1/shared/") {
            let rest = route.dropFirst("/v1/shared/".count).split(separator: "/", maxSplits: 3).map(String.init)
            guard rest.count >= 3, Self.inbox.contains(where: { $0["owner"] == rest[0] && $0["notebookID"] == rest[1] }) else {
                return json(["error": "This notebook isn't shared with you"], 403)
            }
            let prefix = "@\(rest[0])/"
            if rest.count == 3 {
                return json(["files": Self.files.filter { $0.key.hasPrefix(prefix + "notebooks/\(rest[1])/") }.sorted { $0.key < $1.key }.map { key, file in
                    ["path": String(key.dropFirst(prefix.count)), "size": file.data.count, "modified": stamp.string(from: file.modified),
                     "etag": file.etag, "conflicts": false] as [String: Any]
                }])
            }
            let key = prefix + rest[3]
            if method == "GET" {
                guard let file = Self.files[key] else { return json(["error": "No file"], 404) }
                return reply(200, file.data, headers: ["etag": file.etag])
            }
            if method == "PUT" {
                guard Self.inbox.first(where: { $0["notebookID"] == rest[1] })?["role"] == "edit" else { return json(["error": "view only"], 403) }
                let file = Stored(data: request.httpBody ?? Data(), etag: "\"\(UUID().uuidString)\"", modified: Date())
                Self.files[key] = file
                return json(["etag": file.etag, "size": file.data.count, "modified": stamp.string(from: file.modified), "conflicted": false])
            }
        }
        json(["error": "No route"], 404)
    }
}

@Suite(.serialized)
struct WorkerSyncRemoteTests {
    private func remote(token: String? = FakeEtchServer.token) -> WorkerSyncRemote {
        FakeEtchServer.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeEtchServer.self]
        return WorkerSyncRemote(baseURL: URL(string: "https://sync.etch.test")!, session: URLSession(configuration: configuration)) { token }
    }

    private static let page: Data = {
        let points = (0..<8).map { PKStrokePoint(location: CGPoint(x: 10 + Double($0) * 5, y: 20), timeOffset: Double($0) * 0.01,
                                                  size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2) }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 1_790_000_000)))])
            .dataRepresentation()
    }()

    @Test func aSignedOutIPadHasNoAccountAndSendsNothing() async {
        let remote = remote(token: nil)
        #expect(await remote.accountStatus() == .noAccount)
        await #expect(throws: WorkerSyncRemote.Failure.signedOut) { try await remote.listFiles() }
        #expect(FakeEtchServer.requests.isEmpty)
    }

    // Asking the account first cost every round a GET; the listing says signed out just as well.
    @Test func aRejectedSessionReadsAsSignedOutFromTheListing() async {
        let remote = remote(token: "stale")
        #expect(await remote.accountStatus() == .available)
        #expect(FakeEtchServer.requests.isEmpty, "a session is taken at its word until the server is asked for something")
        await #expect(throws: WorkerSyncRemote.Failure.signedOut) { try await remote.listFiles() }
    }

    @Test func aRoundSendsNoAccountRequest() async throws {
        let remote = remote()
        let engine = SyncEngine(local: MemoryLocal(LibrarySnapshot()), remote: remote,
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("account-\(UUID().uuidString)/state.json")),
                                deviceName: "A")
        _ = try await engine.run(safePoint: true)
        #expect(!FakeEtchServer.requests.isEmpty)
        #expect(!FakeEtchServer.requests.contains { $0.url?.path == "/v1/account" })
    }

    @Test func filesGoUpAndComeBackWithTheirStamps() async throws {
        let remote = remote()
        #expect(await remote.accountStatus() == .available)
        let stamp = try await remote.write(Data("{\"name\":\"Math\"}".utf8), to: "folders/F1.json")
        #expect(stamp?.size == 15)
        let listed = try await remote.listFiles()
        #expect(listed["folders/F1.json"]?.stamp?.size == 15)
        #expect(listed["folders/F1.json"]?.isDownloaded == true && listed["folders/F1.json"]?.hasConflictVersions == false)
        #expect(try await remote.read("folders/F1.json") == Data("{\"name\":\"Math\"}".utf8))
        #expect(FakeEtchServer.requests.allSatisfy { $0.value(forHTTPHeaderField: "authorization") == "Bearer session-token" })
    }

    @Test func eachPageIsMirroredAsPortableInkForTheWeb() async throws {
        let remote = remote()
        _ = try await remote.write(Self.page, to: "notebooks/N1/drawings/P1.drawing")
        let ink = try #require(FakeEtchServer.files["notebooks/N1/drawings/P1.ink.json"])
        let back = try PortableInk.drawing(from: ink.data)
        #expect(back.strokes.count == 1)
        #expect(FakeEtchServer.files["notebooks/N1/drawings/P1.drawing"]?.data == Self.page)
    }

    // Found in review: a mirror write that failed was only logged, and the web showed the old ink until the page changed.
    @Test func aMissingOrStaleMirrorIsWrittenAgainAtTheNextListing() async throws {
        let remote = remote()
        _ = try await remote.write(Self.page, to: "notebooks/N1/drawings/P1.drawing")
        _ = try await remote.write(Self.page, to: "notebooks/N1/drawings/P2.drawing")
        FakeEtchServer.files["notebooks/N1/drawings/P1.ink.json"] = nil
        FakeEtchServer.files["notebooks/N1/drawings/P2.ink.json"]?.modified = Date(timeIntervalSince1970: 1_000)
        _ = try await remote.listFiles()
        #expect(FakeEtchServer.files["notebooks/N1/drawings/P1.ink.json"] != nil)
        #expect((FakeEtchServer.files["notebooks/N1/drawings/P2.ink.json"]?.modified ?? .distantPast) > Date(timeIntervalSince1970: 1_000))
        let listed = try await remote.listFiles()
        #expect(WorkerSyncRemote.staleMirrors(in: listed).isEmpty)
        let puts = FakeEtchServer.requests.filter { $0.httpMethod == "PUT" }.count
        _ = try await remote.listFiles()
        #expect(FakeEtchServer.requests.filter { $0.httpMethod == "PUT" }.count == puts, "nothing to repair, nothing sent")
    }

    @Test func aWriteNamesTheVersionItReplaces() async throws {
        let remote = remote()
        _ = try await remote.write(Data("one".utf8), to: "notebooks/N1/notebook.json")
        let first = FakeEtchServer.files["notebooks/N1/notebook.json"]!.etag
        // Another device (the web) writes meanwhile.
        FakeEtchServer.files["notebooks/N1/notebook.json"] = .init(data: Data("web".utf8), etag: "\"web\"", modified: Date())
        _ = try await remote.write(Data("two".utf8), to: "notebooks/N1/notebook.json")
        let put = try #require(FakeEtchServer.requests.last { $0.httpMethod == "PUT" })
        #expect(put.value(forHTTPHeaderField: "if-match") == first, "sent as a write over what this iPad last saw")

        let listed = try await remote.listFiles()
        #expect(listed["notebooks/N1/notebook.json"]?.hasConflictVersions == true)
        #expect(try await remote.conflictVersions(of: "notebooks/N1/notebook.json") == [Data("web".utf8)], "the web's edit is kept")
        try await remote.markConflictVersionsResolved(of: "notebooks/N1/notebook.json")
        #expect(try await remote.listFiles()["notebooks/N1/notebook.json"]?.hasConflictVersions == false)
    }

    @Test func onlyTombstonesAreRemovedAndARefusalSaysWhy() async throws {
        let remote = remote()
        _ = try await remote.write(Data("{}".utf8), to: "tombstones/notebook-N1.json")
        try await remote.removeTombstone("tombstones/notebook-N1.json")
        #expect(FakeEtchServer.files["tombstones/notebook-N1.json"] == nil)
        await #expect(throws: WorkerSyncRemote.Failure.refused(path: "notebooks/N1/notebook.json", status: 403, message: "Only tombstones are ever deleted")) {
            try await remote.removeTombstone("notebooks/N1/notebook.json")
        }
    }

    @Test func theDrawingsInkPathSitsBesideIt() {
        #expect(WorkerSyncRemote.inkPath(forDrawing: "notebooks/A/drawings/B.drawing") == "notebooks/A/drawings/B.ink.json")
        #expect(WorkerSyncRemote.inkPath(forDrawing: "notebooks/A/notebook.json") == nil)
    }
}

// Two iPads syncing through the real Worker (`wrangler dev` in cloud/worker): the whole engine, not a stand-in.
// TEST_RUNNER_ETCH_SYNC_URL is the dev server, TEST_RUNNER_ETCH_SYNC_TOKEN a session token it accepts.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ETCH_SYNC_URL"] != nil))
struct WorkerSyncLiveTests {
    private func device(_ name: String, _ library: LibrarySnapshot = LibrarySnapshot()) throws -> SyncDevice {
        let environment = ProcessInfo.processInfo.environment
        let url = try #require(environment["ETCH_SYNC_URL"].flatMap(URL.init(string:)))
        let token = environment["ETCH_SYNC_TOKEN"]
        return SyncDevice(name, WorkerSyncRemote(baseURL: url) { token }, library)
    }

    private static let day = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func aNotebookGoesUpAndASecondIPadPullsIt() async throws {
        let notebook = Notebook.make(name: "Live \(UUID().uuidString.prefix(6))", now: Self.day)
        let page = notebook.pages[0].id
        let a = try device("A", LibrarySnapshot(notebooks: [notebook]))
        let ink = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: (0..<6).map {
            PKStrokePoint(location: CGPoint(x: 10 + Double($0) * 8, y: 30), timeOffset: Double($0) * 0.01, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2)
        }, creationDate: Self.day))]).dataRepresentation()
        await a.local.draw(ink, notebookID: notebook.id, pageID: page)
        let first = try await a.sync()
        #expect(first.isComplete, "\(first)")

        let b = try device("B")
        try await b.sync()
        #expect(await b.notebook(notebook.id)?.name == notebook.name)
        #expect(await b.local.drawing(notebook.id, page) == ink)
    }

    @Test func thePageBothIPadsEditedKeepsBothInks() async throws {
        let notebook = Notebook.make(name: "Live conflict \(UUID().uuidString.prefix(6))", now: Self.day)
        let page = notebook.pages[0].id
        let a = try device("A", LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(Data("ink:v1".utf8), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = try device("B")
        try await b.sync()

        await a.local.draw(Data("ink:A".utf8), notebookID: notebook.id, pageID: page)
        await b.local.draw(Data("ink:B".utf8), notebookID: notebook.id, pageID: page)
        try await a.sync()
        try await b.sync()
        try await a.sync()
        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages)
            var inks = Set<Data?>()
            for page in pages { inks.insert(await device.local.drawing(notebook.id, page.id)) }
            #expect(inks == [Data("ink:A".utf8), Data("ink:B".utf8)], "both edits kept on \(device.local)")
        }
    }
}

// Notebooks shared with this account sync from their owners' libraries, with the same library paths as one's own.
@Suite(.serialized)
struct SharedRemoteTests {
    private let notebook = UUID()
    private let owner = "google.owner"

    private func remote(role: String = "edit") -> (shared: WorkerSyncRemote, own: WorkerSyncRemote) {
        FakeEtchServer.reset()
        FakeEtchServer.inbox = [["owner": owner, "ownerEmail": "o@x.com", "notebookID": notebook.uuidString, "name": "Physics", "role": role]]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeEtchServer.self]
        let session = URLSession(configuration: configuration)
        let own = WorkerSyncRemote(baseURL: URL(string: "https://sync.etch.test")!, session: session) { FakeEtchServer.token }
        let entries = [SharedNotebookEntry(owner: owner, ownerEmail: "o@x.com", notebookID: notebook, name: "Physics", role: role == "edit" ? .edit : .view)]
        let shared = WorkerSyncRemote(baseURL: URL(string: "https://sync.etch.test")!, session: session,
                                      scope: .shared({ entries })) { FakeEtchServer.token }
        return (shared, own)
    }

    @Test func aSharedNotebooksFilesReadAndWriteInItsOwnersLibrary() async throws {
        let (shared, own) = remote()
        let page = "notebooks/\(notebook.uuidString)/drawings/\(UUID().uuidString).drawing"
        FakeEtchServer.files["@\(owner)/\(page)"] = .init(data: Data("ink".utf8), etag: "\"1\"", modified: Date())
        FakeEtchServer.files["@\(owner)/folders/F.json"] = .init(data: Data("{}".utf8), etag: "\"2\"", modified: Date())

        let listed = try await shared.listFiles()
        #expect(Array(listed.keys) == [page], "only the shared notebook, under its library path")
        #expect(try await shared.read(page) == Data("ink".utf8))
        _ = try await shared.write(Data("more".utf8), to: page)
        #expect(FakeEtchServer.files["@\(owner)/\(page)"]?.data == Data("more".utf8))
        #expect(FakeEtchServer.files[page] == nil, "nothing landed in this account's own library")

        await #expect(throws: WorkerSyncRemote.Failure.self) { try await shared.write(Data(), to: "folders/F.json") }
        #expect(try await own.sharedWithMe().map(\.notebookID) == [notebook])
    }

    @Test func aViewerCantWrite() async throws {
        let (shared, _) = remote(role: "view")
        _ = try await shared.listFiles()
        await #expect(throws: WorkerSyncRemote.Failure.self) {
            try await shared.write(Data(), to: "notebooks/\(notebook.uuidString)/drawings/X.drawing")
        }
    }
}

// Answers the shared inbox on its own host and counts the reads, apart from FakeEtchServer, which other suites reset.
final class InboxCounter: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0
    static var reads: Int { lock.withLock { count } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "inbox.etch.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        if request.url?.path == "/v1/shared" { Self.lock.withLock { Self.count += 1 } }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"notebooks":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
struct SharedInboxThrottleTests {
    @Test func theInboxIsReadOnceAMinuteExceptAtSafePoints() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InboxCounter.self]
        let session = URLSession(configuration: configuration)
        let base = URL(string: "https://inbox.etch.test")!
        let cache = SharedInboxCache()
        let engine = SyncEngine(local: MemoryLocal(LibrarySnapshot()),
                                remote: WorkerSyncRemote(baseURL: base, session: session, scope: .shared({ await cache.entries })) { "token" },
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("inbox-\(UUID().uuidString)/state.json")),
                                deviceName: "A")
        let shared = SharedSync(client: WorkerSyncRemote(baseURL: base, session: session) { "token" }, engine: engine, cache: cache,
                                reconcile: { _ in }, hasSharedNotebooks: { false })
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let before = InboxCounter.reads
        _ = await shared.run(safePoint: false, now: start)
        #expect(InboxCounter.reads == before + 1)
        _ = await shared.run(safePoint: false, now: start.addingTimeInterval(30))
        #expect(InboxCounter.reads == before + 1, "an edit round within the minute reuses the inbox")
        _ = await shared.run(safePoint: true, now: start.addingTimeInterval(31))
        #expect(InboxCounter.reads == before + 2, "a safe point always reads it")
        _ = await shared.run(safePoint: false, now: start.addingTimeInterval(92))
        #expect(InboxCounter.reads == before + 3)
    }
}

// The web app writes a page as portable ink, marked "web"; the iPad reads that back as the page's ink and merges it.
@Suite(.serialized)
struct WebEditTests {
    private static let day = Date(timeIntervalSince1970: 1_790_000_000)

    private func session() -> URLSession {
        FakeEtchServer.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeEtchServer.self]
        return URLSession(configuration: configuration)
    }

    private func remote(_ session: URLSession) -> WorkerSyncRemote {
        WorkerSyncRemote(baseURL: URL(string: "https://sync.etch.test")!, session: session) { FakeEtchServer.token }
    }

    // As the app syncs with Etch's server: every page merges stroke by stroke.
    private func device(_ name: String, _ session: URLSession, _ library: LibrarySnapshot = LibrarySnapshot()) -> (local: MemoryLocal, engine: SyncEngine) {
        let local = MemoryLocal(library)
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("web-edit-tests-\(UUID().uuidString)/state.json")
        return (local, SyncEngine(local: local, remote: remote(session), stateStore: SyncStateStore(url: state), deviceName: name, mergesAllInk: true))
    }

    private static func stroke(y: Double) -> PKStroke {
        let points = (0..<6).map { PKStrokePoint(location: CGPoint(x: 10 + Double($0) * 8, y: y), timeOffset: Double($0) * 0.01,
                                                 size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2) }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: day))
    }

    // Where each stroke starts, to find a web stroke: PencilKit gives one rebuilt from portable ink a new id.
    private static func rows(_ drawing: PKDrawing) -> [Int] {
        drawing.strokes.compactMap { $0.path.first.map { Int($0.location.y.rounded()) } }.sorted()
    }

    // What the web app does: read the portable ink, add a stroke, write it back marked as the web's.
    private static func webAdds(_ stroke: PKStroke, to inkPath: String, at time: Date = Date().addingTimeInterval(1)) throws {
        var ink = FakeEtchServer.files[inkPath].map { try? JSONDecoder().decode(PortableInk.self, from: $0.data) } ?? nil
        ink = ink ?? PortableInk(drawing: PKDrawing())
        ink!.strokes += PortableInk(drawing: PKDrawing(strokes: [stroke])).strokes
        FakeEtchServer.files[inkPath] = .init(data: try JSONEncoder().encode(ink!), etag: "\"web-\(UUID().uuidString)\"", modified: time, writer: "web")
    }

    @Test func aPageTheWebEditedReadsBackAsItsInk() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P1.drawing", ink = "notebooks/N1/drawings/P1.ink.json"
        _ = try await remote.write(PKDrawing(strokes: [Self.stroke(y: 20)]).dataRepresentation(), to: drawing)
        let original = try PKDrawing(data: try #require(FakeEtchServer.files[drawing]).data)
        try Self.webAdds(Self.stroke(y: 60), to: ink)

        let listed = try await remote.listFiles()
        #expect(listed[drawing]?.stamp == listed[ink]?.stamp, "the page shows as changed, with the web's stamp")
        let back = try PKDrawing(data: try await remote.read(drawing))
        #expect(Self.rows(back) == [20, 60], "the web's stroke joins the page")
        #expect(back.strokes.first?.id == original.strokes.first?.id, "the stroke the web kept keeps its id, so the merge sees one stroke")
    }

    @Test func theIPadsOwnMirrorIsntTakenForAWebEdit() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P1.drawing"
        let page = PKDrawing(strokes: [Self.stroke(y: 20)]).dataRepresentation()
        _ = try await remote.write(page, to: drawing)
        let listed = try await remote.listFiles()
        #expect(listed[drawing]?.stamp?.size == page.count, "its own stamp, not the mirror's")
        #expect(try await remote.read(drawing) == page, "the PencilKit file itself, untouched")
    }

    @Test func aWebEditTheIPadAlreadyWroteOverIsLeftForTheMirrorRepair() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P1.drawing", ink = "notebooks/N1/drawings/P1.ink.json"
        let page = PKDrawing(strokes: [Self.stroke(y: 20)]).dataRepresentation()
        _ = try await remote.write(page, to: drawing)
        try Self.webAdds(Self.stroke(y: 60), to: ink, at: Date(timeIntervalSinceNow: -60))
        #expect(try await remote.read(drawing) == page)
        _ = try await remote.listFiles()
        #expect(FakeEtchServer.files[ink]?.writer == nil, "mirrored again from the newer PencilKit file")
    }

    @Test func aPageOnlyTheWebHasInkOnAppearsAsAPage() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P9.drawing"
        try Self.webAdds(Self.stroke(y: 20), to: "notebooks/N1/drawings/P9.ink.json")
        let listed = try await remote.listFiles()
        #expect(listed[drawing] != nil)
        #expect(try PKDrawing(data: try await remote.read(drawing)).strokes.count == 1)
    }

    @Test func unreadableWebInkLeavesThePageAsItWas() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P1.drawing"
        let page = PKDrawing(strokes: [Self.stroke(y: 20)]).dataRepresentation()
        _ = try await remote.write(page, to: drawing)
        FakeEtchServer.files["notebooks/N1/drawings/P1.ink.json"] = .init(data: Data("{\"format\":\"other\"}".utf8), etag: "\"w\"", modified: Date().addingTimeInterval(1), writer: "web")
        _ = try await remote.listFiles()
        #expect(try await remote.read(drawing) == page)
    }

    @Test func aWebEditThatLandsDuringTheMirrorIsKeptAndMerged() async throws {
        let remote = remote(session())
        let drawing = "notebooks/N1/drawings/P1.drawing", ink = "notebooks/N1/drawings/P1.ink.json"
        _ = try await remote.write(PKDrawing(strokes: [Self.stroke(y: 20)]).dataRepresentation(), to: drawing)
        _ = try await remote.listFiles()
        // The web writes between this iPad's listing and its next write of the page.
        try Self.webAdds(Self.stroke(y: 90), to: ink)
        _ = try await remote.write(PKDrawing(strokes: [Self.stroke(y: 20), Self.stroke(y: 40)]).dataRepresentation(), to: drawing)
        let mirror = try #require(FakeEtchServer.requests.last { $0.httpMethod == "PUT" && $0.url!.path.hasSuffix(".ink.json") })
        #expect(mirror.value(forHTTPHeaderField: "if-match")?.hasPrefix("\"web-") == false, "sent over the version the listing saw")
        #expect(FakeEtchServer.conflicts[ink]?.count == 1, "the web's edit is kept")

        let listed = try await remote.listFiles()
        #expect(listed[drawing]?.hasConflictVersions == true)
        let versions = try await remote.conflictVersions(of: drawing)
        #expect(try versions.map { Self.rows(try PKDrawing(data: $0)) }.contains([20, 90]), "the web's version, with its stroke")
        try await remote.markConflictVersionsResolved(of: drawing)
        #expect(FakeEtchServer.conflicts[ink] == nil)
    }

    @Test func theWebsStrokeReachesTheIPadAndAnotherDeviceThroughSync() async throws {
        let session = session()
        let notebook = Notebook.make(name: "Web", now: Self.day)
        let page = notebook.pages[0].id
        let a = device("A", session, LibrarySnapshot(notebooks: [notebook]))
        let mine = Self.stroke(y: 20)
        await a.local.draw(PKDrawing(strokes: [mine]).dataRepresentation(), notebookID: notebook.id, pageID: page)
        _ = try await a.engine.run(safePoint: true)

        let inkPath = "notebooks/\(notebook.id.uuidString)/drawings/\(page.uuidString).ink.json"
        try Self.webAdds(Self.stroke(y: 70), to: inkPath)
        // Meanwhile the iPad writes on the same page.
        let alsoMine = Self.stroke(y: 120)
        await a.local.draw(PKDrawing(strokes: [mine, alsoMine]).dataRepresentation(), notebookID: notebook.id, pageID: page)
        let round = try await a.engine.run(safePoint: true)
        #expect(round.isComplete, "\(round)")

        let merged = try PKDrawing(data: try #require(await a.local.drawing(notebook.id, page)))
        #expect(Self.rows(merged) == [20, 70, 120], "both sides' strokes on the iPad, none twice")
        #expect(Set(merged.strokes.map(\.id)).isSuperset(of: [mine.id, alsoMine.id]), "the iPad's own strokes keep their ids")
        let mirrored = try PortableInk.drawing(from: try #require(FakeEtchServer.files[inkPath]).data)
        #expect(Self.rows(mirrored) == [20, 70, 120], "and on the web")
        #expect(FakeEtchServer.files[inkPath]?.writer == nil, "the iPad's write clears the web's mark")

        let b = device("B", session)
        _ = try await b.engine.run(safePoint: true)
        let pulled = try PKDrawing(data: try #require(await b.local.drawing(notebook.id, page)))
        #expect(Self.rows(pulled) == [20, 70, 120])
        #expect(Set(pulled.strokes.map(\.id)) == Set(merged.strokes.map(\.id)), "the same strokes on both devices")
    }
}
