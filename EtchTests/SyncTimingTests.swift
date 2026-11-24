import Foundation
import Testing
@testable import Etch

// How often an open iPad syncs: soon after an edit, once per burst; when the server's library version moves; and a full
// round now and then regardless. Each round lists the library, a billable operation, so rounds that find nothing new
// mustn't run every few seconds.
@MainActor
struct SyncTimingTests {
    actor ServerVersion {
        var value = 0
        var asked = 0
        func read() -> Int { asked += 1; return value }
        func set(_ version: Int) { value = version }
    }

    private func makeController(remote: MemoryRemote, version: ServerVersion, poll: Duration = .milliseconds(40),
                                fullRound: TimeInterval = 3600) throws -> (SyncController, MemoryLocal) {
        let defaults = try #require(UserDefaults(suiteName: "SyncTimingTests-\(UUID().uuidString)"))
        let local = MemoryLocal(LibrarySnapshot(notebooks: [Notebook.make(name: "Mine", now: Date(timeIntervalSince1970: 1_790_000_000))]))
        let engine = SyncEngine(local: local, remote: remote,
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("timing-\(UUID().uuidString)/state.json")),
                                deviceName: "Test")
        let controller = SyncController(engine: engine, defaults: defaults, periodicInterval: poll,
                                        libraryVersion: { await version.read() }, fullRoundInterval: fullRound, editDelay: .milliseconds(60))
        return (controller, local)
    }

    private func settle(_ controller: SyncController) async throws {
        for _ in 0..<100 where controller.isSyncing { try await Task.sleep(for: .milliseconds(10)) }
    }

    // Found in review (2026-11-23): writing without a pause sent nothing until the writer stopped.
    @Test func writingWithoutAPauseStillSendsEveryFewSeconds() {
        let wait = { (waited: TimeInterval) in
            SyncController.editWait(editDelay: .seconds(8), maxEditWait: .seconds(4), waited: waited)
        }
        #expect(wait(0) == .seconds(4), "the first edit waits no longer than the cap")
        #expect(wait(3) == .seconds(1), "a later one doesn't push the round further off")
        #expect(wait(10) == .zero)
        #expect(SyncController.editWait(editDelay: .seconds(1), maxEditWait: .seconds(4), waited: 0) == .seconds(1))
    }

    @Test func aBurstOfEditsIsOneRound() async throws {
        let remote = MemoryRemote()
        let (controller, _) = try makeController(remote: remote, version: ServerVersion(), poll: .seconds(60))
        controller.isEnabled = true
        controller.libraryDidLoad()
        try await Task.sleep(for: .milliseconds(150))
        try await settle(controller)
        let afterLaunch = await remote.listings
        for _ in 0..<10 {
            controller.localChanged()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await remote.listings == afterLaunch, "nothing goes up while the writer is still writing")
        try await Task.sleep(for: .milliseconds(200))
        try await settle(controller)
        #expect(await remote.listings == afterLaunch + 1, "the burst is one round")
    }

    @Test func anIdleIPadOnlyAsksAndSyncsWhenTheServerMoved() async throws {
        let remote = MemoryRemote()
        let version = ServerVersion()
        await version.set(5)
        let (controller, _) = try makeController(remote: remote, version: version)
        controller.isEnabled = true
        controller.libraryDidLoad()
        try await Task.sleep(for: .milliseconds(100))
        try await settle(controller)
        let settled = await remote.listings
        try await Task.sleep(for: .milliseconds(300))
        #expect(await remote.listings == settled, "no round while nothing changed")
        #expect(await version.asked > 3, "but it kept asking")

        await version.set(6)
        try await Task.sleep(for: .milliseconds(150))
        try await settle(controller)
        #expect(await remote.listings == settled + 1, "another device wrote: one round")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await remote.listings == settled + 1)
        controller.isEnabled = false
    }

    @Test func aFullRoundRunsNowAndThenAnyway() async throws {
        let remote = MemoryRemote()
        let (controller, _) = try makeController(remote: remote, version: ServerVersion(), poll: .milliseconds(40), fullRound: 0.2)
        controller.isEnabled = true
        controller.libraryDidLoad()
        try await Task.sleep(for: .milliseconds(100))
        try await settle(controller)
        let first = await remote.listings
        try await Task.sleep(for: .milliseconds(500))
        try await settle(controller)
        #expect(await remote.listings > first, "the safety round ran though the version never moved")
        #expect(await remote.listings <= first + 4, "but not every poll")
        controller.isEnabled = false
    }
}
