import Foundation
import PencilKit
import Testing
@testable import Etch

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
