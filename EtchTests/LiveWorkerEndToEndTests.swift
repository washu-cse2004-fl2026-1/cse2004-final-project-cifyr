import Foundation
import PencilKit
import Testing
@testable import Etch

// Two iPads writing live through the real worker running under `wrangler dev`. Skipped unless ETCH_LIVE_E2E names a
// JSON file with {owner, ownerToken, friendToken, notebook} for a notebook the owner shared with the friend to edit.
@MainActor
struct LiveWorkerEndToEndTests {
    struct Setup: Decodable {
        let owner: String
        let ownerToken: String
        let friendToken: String
        let notebook: String
    }

    nonisolated static let setup: Setup? = ProcessInfo.processInfo.environment["ETCH_LIVE_E2E"]
        .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        .flatMap { try? JSONDecoder().decode(Setup.self, from: $0) }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test(.enabled(if: setup != nil, "set ETCH_LIVE_E2E to run against wrangler dev"))
    func twoIPadsWriteTogetherThroughTheWorker() async throws {
        let setup = try #require(Self.setup)
        let base = URL(string: ProcessInfo.processInfo.environment["ETCH_LIVE_URL"] ?? "http://127.0.0.1:8799")!
        let notebook = try #require(UUID(uuidString: setup.notebook))
        let ownerToken = setup.ownerToken, friendToken = setup.friendToken
        let owner = LiveSession(baseURL: base, owner: setup.owner, notebookID: notebook) { ownerToken }
        let friend = LiveSession(baseURL: base, owner: setup.owner, notebookID: notebook) { friendToken }
        var arrived: [PKStroke] = []
        var erased: [UUID] = []
        friend.onStrokes = { _, strokes, _ in arrived += strokes }
        owner.onErase = { _, ids in erased += ids }
        owner.connect()
        await waitUntil { owner.isLive }
        friend.connect()
        await waitUntil { friend.isLive && owner.peers.count == 1 }
        #expect(owner.isLive && friend.isLive, "both joined: \(owner.status) \(friend.status)")
        #expect(owner.peers.first?.role == "edit")

        let page = UUID()
        let written = InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 100, y: 100))
        owner.sendStrokes(written, pageID: page)
        await waitUntil { arrived.count == written.count }
        #expect(arrived.map(\.id) == written.map(\.id), "the same strokes, ids and all")

        friend.sendPoints([CGPoint(x: 1, y: 2), CGPoint(x: 3, y: 4)], stroke: "k", pageID: page, color: .red, width: 3)
        await waitUntil { !owner.drawingNow.isEmpty }
        #expect(owner.drawingNow.values.first?.points.count == 2)
        friend.sendErase([written[0].id], pageID: page)
        await waitUntil { !erased.isEmpty }
        #expect(erased == [written[0].id])

        friend.disconnect()
        await waitUntil { owner.peers.isEmpty }
        #expect(owner.peers.isEmpty, "leaving is seen")
        owner.disconnect()
    }

    @Test(.enabled(if: setup != nil, "set ETCH_LIVE_E2E to run against wrangler dev"))
    func aSharedNotebookSyncsThroughItsOwnersLibrary() async throws {
        let setup = try #require(Self.setup)
        let base = URL(string: ProcessInfo.processInfo.environment["ETCH_LIVE_URL"] ?? "http://127.0.0.1:8799")!
        let notebook = try #require(UUID(uuidString: setup.notebook))
        let ownerToken = setup.ownerToken, friendToken = setup.friendToken
        let own = WorkerSyncRemote(baseURL: base) { ownerToken }
        let inbox = WorkerSyncRemote(baseURL: base) { friendToken }
        let entries = try await inbox.sharedWithMe()
        #expect(entries.map(\.notebookID) == [notebook])
        let shared = WorkerSyncRemote(baseURL: base, scope: .shared({ entries })) { friendToken }

        let page = SyncPaths.drawing(notebook, UUID())
        let ink = PKDrawing(strokes: InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 50, y: 50))).dataRepresentation()
        _ = try await own.write(ink, to: page)
        let listed = try await shared.listFiles()
        #expect(listed[page] != nil, "the friend sees the owner's page: \(listed.keys.sorted())")
        #expect(try await shared.read(page) == ink)
        let more = PKDrawing(strokes: InkGestureSynthesizer.handwriting("cd", origin: CGPoint(x: 50, y: 150))).dataRepresentation()
        _ = try await shared.write(more, to: page)
        #expect(try await own.read(page) == more, "the friend's write is in the owner's library")
        #expect(try await own.listFiles().keys.contains(page))
    }
}
