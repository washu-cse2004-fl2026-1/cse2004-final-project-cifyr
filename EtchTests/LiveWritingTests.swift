import PencilKit
import Testing
import UIKit
@testable import Etch

// Writing together in a shared notebook: what each change to a page sends, what arrives from the others, and that
// nothing echoes back. A stand-in transport replaces the socket; cloud/worker's tests cover the room itself.
@MainActor
struct LiveWritingTests {
    private let page = UUID()

    private func strokes(_ text: String, x: CGFloat) -> [PKStroke] {
        InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: x, y: 200))
    }

    private final class Wire {
        var sent: [LiveMessage] = []
        var pages: [UUID: PKDrawing] = [:]
        var busy = false
    }

    private func liveWriting(role: ShareRole? = .edit) -> (LiveWriting, LiveSession, Wire) {
        var notebook = Notebook.make(name: "Lab")
        if let role { notebook.sharedFrom = SharedOrigin(owner: "google.owner", ownerEmail: "o@x.com", role: role) } else { notebook.isShared = true }
        let writing = LiveWriting()
        writing.start(notebook: notebook, baseURL: URL(string: "https://sync.etch.test"), userID: "google.me", connects: false)
        let live = writing.live!
        let wire = Wire()
        live.transport = { wire.sent.append($0) }
        live.handle(LiveMessage(t: "welcome", you: LivePeer(id: "me", name: "me", color: "#2F6FDE", role: role?.rawValue ?? "owner"),
                                peers: [LivePeer(id: "them", name: "sam", color: "#D2462F", role: "edit")]))
        writing.isBusy = { wire.busy }
        writing.drawing = { wire.pages[$0] }
        writing.apply = { drawing, page in
            wire.pages[page] = drawing
            writing.publish(drawing, pageID: page)
        }
        return (writing, live, wire)
    }

    @Test func pencilKitDataKeepsEachStrokesID() throws {
        let drawing = PKDrawing(strokes: strokes("ab", x: 100))
        #expect(try PKDrawing(data: drawing.dataRepresentation()).strokes.map(\.id) == drawing.strokes.map(\.id),
                "live strokes and synced pages are matched by id")
    }

    @Test func aNewStrokeAndAnEraseAreSentAndNothingElse() throws {
        let (writing, _, wire) = liveWriting()
        let start = PKDrawing(strokes: strokes("ab", x: 100))
        writing.seen(start, pageID: page)
        let added = strokes("c", x: 300)
        writing.publish(PKDrawing(strokes: start.strokes + added), pageID: page)
        let add = try #require(wire.sent.first { $0.t == "add" })
        let encoded = try #require(add.d)
        let data = try #require(Data(base64Encoded: encoded))
        #expect(try PKDrawing(data: data).strokes.map(\.id) == added.map(\.id))

        wire.sent = []
        writing.publish(PKDrawing(strokes: Array(start.strokes.dropFirst()) + added), pageID: page)
        #expect(wire.sent.map(\.t) == ["remove"])
        #expect(wire.sent.first?.ids == [start.strokes[0].id.uuidString])
    }

    @Test func theirStrokesLandOnThePageWithoutEchoing() throws {
        let (writing, live, wire) = liveWriting()
        let mine = PKDrawing(strokes: strokes("ab", x: 100))
        wire.pages[page] = mine
        writing.seen(mine, pageID: page)
        let theirs = strokes("z", x: 400)
        live.handle(LiveMessage(t: "add", page: page.uuidString, d: PKDrawing(strokes: theirs).dataRepresentation().base64EncodedString(), from: "them"))
        #expect(wire.pages[page]?.strokes.map(\.id) == (mine.strokes + theirs).map(\.id))
        #expect(wire.sent.isEmpty, "what arrived isn't sent back")
        #expect(live.recent.count == theirs.count, "tinted for a moment in their color")

        live.handle(LiveMessage(t: "remove", page: page.uuidString, ids: [mine.strokes[0].id.uuidString], from: "them"))
        #expect(wire.pages[page]?.strokes.map(\.id) == (Array(mine.strokes.dropFirst()) + theirs).map(\.id))
        #expect(wire.sent.isEmpty)
    }

    @Test func sentStrokesAlsoTravelAsPortableInkForTheWeb() throws {
        let (writing, _, wire) = liveWriting()
        writing.seen(PKDrawing(), pageID: page)
        let added = strokes("c", x: 300)
        writing.publish(PKDrawing(strokes: added), pageID: page)
        let ink = try #require(wire.sent.first { $0.t == "add" }?.k)
        #expect(ink.strokes.map(\.id) == added.map(\.id), "the web matches them to the page by these ids")
        let decoded = try JSONDecoder().decode(LiveMessage.self, from: JSONEncoder().encode(try #require(wire.sent.first)))
        #expect(decoded.k?.strokes.count == added.count)
    }

    @Test func strokesFromTheWebShowUntilSyncBringsThemAndArentAdded() throws {
        let (writing, live, wire) = liveWriting()
        let mine = PKDrawing(strokes: strokes("ab", x: 100))
        wire.pages[page] = mine
        writing.seen(mine, pageID: page)
        let web = PortableInk(drawing: PKDrawing(strokes: strokes("z", x: 400)))
        live.handle(LiveMessage(t: "add", page: page.uuidString, k: web, from: "them"))
        #expect(wire.pages[page] == mine, "the page's ink waits for sync, so no stroke comes in twice")
        #expect(live.recent.count == web.strokes.count)
        let shown = try #require(live.recent.first)
        #expect(shown.opacity(at: shown.arrived.addingTimeInterval(LiveSession.tintSeconds + 1)) > 0, "still showing after an iPad stroke's tint")
        #expect(shown.opacity(at: shown.arrived.addingTimeInterval(LiveSession.webStrokeSeconds)) == 0)
        live.settleRecent(now: shown.arrived.addingTimeInterval(LiveSession.webStrokeSeconds + 1))
        #expect(live.recent.isEmpty)
        #expect(wire.sent.isEmpty)
    }

    @Test func aRoomWithNobodyElseInItIsSentNothing() {
        let (writing, live, wire) = liveWriting()
        live.handle(LiveMessage(t: "leave", id: "them"))
        writing.seen(PKDrawing(), pageID: page)
        writing.publish(PKDrawing(strokes: strokes("a", x: 100)), pageID: page)
        writing.points(page: page, points: [CGPoint(x: 1, y: 1)], ended: false, color: .black, width: 3)
        #expect(wire.sent.isEmpty, "alone in the room, nothing spends the live budget")
    }

    // Alone, a page's strokes aren't worked out on each change; someone joining gets only what's written after.
    @Test func aPeerJoiningAfterSoloWritingIsSentOnlyWhatComesNext() throws {
        let (writing, live, wire) = liveWriting()
        live.handle(LiveMessage(t: "leave", id: "them"))
        let start = PKDrawing(strokes: strokes("ab", x: 100))
        writing.seen(start, pageID: page)
        let solo = PKDrawing(strokes: start.strokes + strokes("c", x: 300))
        wire.pages[page] = solo
        writing.publish(solo, pageID: page)
        #expect(wire.sent.isEmpty)

        live.handle(LiveMessage(t: "join", peer: LivePeer(id: "kim", name: "kim", color: "#2F9E44", role: "edit")))
        let next = strokes("d", x: 500)
        let after = PKDrawing(strokes: solo.strokes + next)
        wire.pages[page] = after
        writing.publish(after, pageID: page)
        let add = try #require(wire.sent.first { $0.t == "add" })
        let data = try #require(add.d.flatMap { Data(base64Encoded: $0) })
        #expect(try PKDrawing(data: data).strokes.map(\.id) == next.map(\.id), "what was written alone isn't sent again")
        #expect(!wire.sent.contains { $0.t == "remove" })

        wire.sent = []
        writing.publish(PKDrawing(strokes: Array(after.strokes.dropFirst())), pageID: page)
        #expect(wire.sent.filter { $0.t == "remove" }.first?.ids == [start.strokes[0].id.uuidString])
        #expect(!wire.sent.contains { $0.t == "add" })
    }

    @Test func aStrokeWhoseEndWasLostIsLetGo() {
        let (_, live, _) = liveWriting()
        live.handle(LiveMessage(t: "pts", page: page.uuidString, s: "k1", p: [1, 2, 3, 4], from: "them"))
        #expect(live.drawingNow.count == 1)
        live.settleRecent(now: Date().addingTimeInterval(LiveSession.quietStrokeSeconds + 1))
        #expect(live.drawingNow.isEmpty, "no ghost stroke left on the page")
    }

    @Test func theirInkWaitsWhileMineIsInFlight() async throws {
        let (writing, live, wire) = liveWriting()
        wire.pages[page] = PKDrawing()
        writing.seen(PKDrawing(), pageID: page)
        wire.busy = true
        live.handle(LiveMessage(t: "add", page: page.uuidString, d: PKDrawing(strokes: strokes("z", x: 400)).dataRepresentation().base64EncodedString(), from: "them"))
        #expect(wire.pages[page]?.strokes.isEmpty == true, "not while the pencil is down")
        wire.busy = false
        writing.applyQueued()
        #expect(wire.pages[page]?.strokes.isEmpty == false)
    }

    // Sync's ink for the open notebook goes on the page like live ink: never under a stroke in flight, never echoed.
    @Test func syncedInkWaitsForTheStrokeInFlightAndIsntSentBack() {
        let (writing, live, wire) = liveWriting()
        var taken: [UUID] = []
        writing.taken = { taken.append($0) }
        let mine = PKDrawing(strokes: strokes("a", x: 100))
        wire.pages[page] = mine
        writing.seen(mine, pageID: page)
        let theirs = strokes("b", x: 300)
        wire.busy = true
        writing.absorb(page: page, strokes: theirs, erased: [mine.strokes[0].id])
        #expect(wire.pages[page] == mine, "not while the pencil is down")
        #expect(taken.isEmpty)
        wire.busy = false
        writing.applyQueued()
        #expect(wire.pages[page]?.strokes.map(\.id) == theirs.map(\.id), "added and erased")
        #expect(taken == [page])
        #expect(!wire.sent.contains { $0.t == "add" || $0.t == "remove" }, "the room had it already")
        _ = live
    }

    // The worker tells the room when any device saves the notebook (cloud/worker's tests cover that side).
    // One write is several files, each announced: a burst asks for one round.
    @Test func aBurstOfSavedNoticesAsksForOneSync() async throws {
        let (writing, live, _) = liveWriting()
        var heard = 0
        writing.peerSaved = { heard += 1 }
        for _ in 0..<3 { live.handle(LiveMessage(t: "saved", from: "server")) }
        #expect(heard == 0, "waits a moment for the rest of the write")
        try await Task.sleep(for: .milliseconds(600))
        #expect(heard == 1)
    }

    @Test func ownSavedNoticeIsIgnoredAndAPeersSyncs() async throws {
        let (writing, live, _) = liveWriting()
        var heard = 0
        writing.peerSaved = { heard += 1 }
        live.handle(LiveMessage(t: "saved", from: "server", by: InstallID.id))
        try await Task.sleep(for: .milliseconds(600))
        #expect(heard == 0, "this device's own notice starts nothing")
        live.handle(LiveMessage(t: "saved", from: "server", by: "some-other-device"))
        try await Task.sleep(for: .milliseconds(600))
        #expect(heard == 1)
    }

    @Test func withoutADeviceIdANoticeJustAfterOwnPushIsIgnored() {
        let pushed = Date(timeIntervalSince1970: 1_000)
        let mine = InstallID.id
        #expect(LiveWriting.ownEchoReason(by: nil, device: mine, lastOwnPush: pushed, now: pushed.addingTimeInterval(1.9)) != nil)
        #expect(LiveWriting.ownEchoReason(by: nil, device: mine, lastOwnPush: pushed, now: pushed.addingTimeInterval(2.1)) == nil)
        #expect(LiveWriting.ownEchoReason(by: nil, device: mine, lastOwnPush: nil, now: pushed) == nil)
        #expect(LiveWriting.ownEchoReason(by: "peer", device: mine, lastOwnPush: pushed, now: pushed.addingTimeInterval(0.5)) == nil,
                "a named peer is never the fallback's business")
    }

    @Test func recordedPushesFeedTheFallbackPerNotebook() {
        let id = UUID()
        #expect(OwnPushes.last(notebook: id) == nil)
        OwnPushes.record(path: "notebooks/\(id.uuidString)/drawings/P.drawing")
        #expect(OwnPushes.last(notebook: id) != nil)
        OwnPushes.record(path: "folders/F.json")
        #expect(OwnPushes.last(notebook: UUID()) == nil)
    }

    // Found in review (2026-11-23): a stroke from the other device faded after 2 s while this page was busy under the
    // pencil, then popped back when the page took it; and blinked out between its "end" and its "add".
    @Test func theirStrokeStaysDrawnUntilThePageTakesIt() throws {
        let (writing, live, wire) = liveWriting()
        wire.pages[page] = PKDrawing()
        wire.busy = true
        live.handle(LiveMessage(t: "pts", page: page.uuidString, s: "k", p: [10, 10, 40, 40], c: "#222222", w: 3, from: "them"))
        live.handle(LiveMessage(t: "end", s: "k", from: "them"))
        #expect(live.drawingNow.count == 1, "lifted, but its finished stroke hasn't come yet")
        let stroke = InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 40, y: 40))
        live.handle(LiveMessage(t: "add", page: page.uuidString, d: PKDrawing(strokes: [stroke]).dataRepresentation().base64EncodedString(), from: "them"))
        #expect(live.drawingNow.isEmpty, "the finished stroke takes over from its points")
        let held = try #require(live.recent.first)
        let later = Date().addingTimeInterval(10)
        #expect(held.opacity(at: later) == 1, "still drawn while the page hasn't taken it")
        live.settleRecent(now: later)
        #expect(!live.recent.isEmpty)
        wire.busy = false
        writing.applyQueued()
        #expect(wire.pages[page]?.strokes.count == 1, "on the page now")
        #expect(live.recent.first.map { $0.opacity(at: Date().addingTimeInterval(1)) } == 0, "so its stand-in fades")
    }

    @Test func aViewerSendsNoInk() {
        let (writing, _, wire) = liveWriting(role: .view)
        writing.seen(PKDrawing(), pageID: page)
        writing.publish(PKDrawing(strokes: strokes("a", x: 100)), pageID: page)
        writing.points(page: page, points: [CGPoint(x: 1, y: 1)], ended: false, color: .black, width: 3)
        #expect(wire.sent.isEmpty)
        #expect(!writing.canWrite)
    }

    @Test func pointsStreamAboutTenTimesASecondThenEnd() {
        let (writing, live, wire) = liveWriting(role: nil)
        for index in 0..<30 {
            writing.points(page: page, points: [CGPoint(x: Double(index), y: 10)], ended: false, color: .black, width: 3)
        }
        let first = wire.sent.filter { $0.t == "pts" }
        #expect(first.count == 1, "batched: the rest wait for the next tenth of a second")
        writing.points(page: page, points: [], ended: true, color: .black, width: 3)
        #expect(wire.sent.last?.t == "end")
        let flat = wire.sent.filter { $0.t == "pts" }.flatMap { $0.p ?? [] }
        #expect(flat.count == 60, "every point reached the others by the lift")
        _ = live
    }

    @Test func theirStrokeInProgressShowsThenClears() {
        let (_, live, _) = liveWriting()
        live.handle(LiveMessage(t: "pts", page: page.uuidString, s: "k", p: [1, 2, 3, 4], c: "#D2462F", w: 3, from: "them"))
        live.handle(LiveMessage(t: "pts", page: page.uuidString, s: "k", p: [5, 6], from: "them"))
        #expect(live.drawingNow["them/k"]?.points.count == 3)
        live.handle(LiveMessage(t: "end", s: "k", from: "them"))
        #expect(live.drawingNow["them/k"]?.ended == true, "kept until its finished stroke comes")
        live.settleRecent(now: Date().addingTimeInterval(LiveSession.endedStrokeSeconds + 0.5))
        #expect(live.drawingNow.isEmpty, "and let go if that never comes")
        live.handle(LiveMessage(t: "leave", id: "them"))
        #expect(live.peers.isEmpty)
    }

    @Test func everyNotebookJoinsItsOwnersRoomOnceSignedIn() {
        var own = Notebook.make(name: "Mine")
        #expect(LiveWriting.room(for: own, userID: nil) == nil, "signed out: nobody to write with")
        #expect(LiveWriting.room(for: own, userID: "google.me")?.owner == "google.me", "unshared: this account's other devices")
        own.isShared = true
        #expect(LiveWriting.room(for: own, userID: "google.me")?.owner == "google.me")
        var theirs = Notebook.make(name: "Theirs")
        theirs.sharedFrom = SharedOrigin(owner: "google.them", ownerEmail: nil, role: .view)
        #expect(LiveWriting.room(for: theirs, userID: "google.me")?.owner == "google.them")
        #expect(LiveWriting.room(for: theirs, userID: "google.me")?.role == .view)
    }

    @Test func theIndexKeepsSharedNotebooksInTheirOwnPlace() {
        var theirs = Notebook.make(name: "Their physics")
        theirs.sharedFrom = SharedOrigin(owner: "google.them", ownerEmail: "sam@x.com", role: .edit)
        let mine = Notebook.make(name: "My notes")
        let library = LibrarySnapshot(notebooks: [Notebook.make(name: "Quick Notes", isQuickNote: true), mine, theirs])
        let groups = BinderIndex.groups(for: library, current: nil, place: .front, query: "")
        let shared = groups.first { $0.title == BinderIndex.sharedTitle }
        #expect(shared?.rows == [.notebook(theirs)])
        let loose = BinderIndex.groups(for: library, current: nil, place: .folder(nil), query: "").flatMap(\.rows)
        #expect(loose.contains(.notebook(mine)) && !loose.contains(.notebook(theirs)))
    }
}
