import PencilKit
import Testing
import UIKit
@testable import Etch

// MARK: Fakes

// One iPad's library and files, in memory. Stamps move on every write, as file modification dates do.
actor MemoryLocal: SyncLocal {
    var library: LibrarySnapshot
    var openNotebookID: UUID?
    private(set) var drawings: [String: (data: Data, stamp: FileStamp)] = [:]
    private(set) var assets: [UUID: [String: Data]] = [:]
    private(set) var reloadedOpenNotebook = 0
    private(set) var commits = 0
    var pendingInk: Set<String> = []
    // Ink the writer saves to a page right after sync writes it, before the round ends.
    var savedRightAfterPull: [String: Data] = [:]
    var editDuringRound: (@Sendable (inout LibrarySnapshot) -> Void)?
    private var tick = 0

    init(_ library: LibrarySnapshot = LibrarySnapshot()) {
        self.library = library
    }

    func setOpen(_ id: UUID?) { openNotebookID = id }
    func setPendingInk(_ keys: Set<String>) { pendingInk = keys }
    func setSavedRightAfterPull(_ ink: [String: Data]) { savedRightAfterPull = ink }
    func setEditDuringRound(_ edit: (@Sendable (inout LibrarySnapshot) -> Void)?) { editDuringRound = edit }
    func add(_ notebook: Notebook) { library.notebooks.append(notebook) }
    func edit(_ change: (inout LibrarySnapshot) -> Void) { change(&library) }

    private func nextStamp(_ data: Data) -> FileStamp {
        tick += 1
        return FileStamp(size: data.count, modified: Date(timeIntervalSince1970: 1_800_000_000 + Double(tick)))
    }

    func draw(_ data: Data, notebookID: UUID, pageID: UUID) {
        drawings[SyncState.drawingKey(notebookID, pageID)] = (data, nextStamp(data))
    }

    func drawing(_ notebookID: UUID, _ pageID: UUID) -> Data? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.data
    }

    func addAsset(_ data: Data, notebookID: UUID, filename: String) {
        assets[notebookID, default: [:]][filename] = data
    }

    func asset(_ notebookID: UUID, _ filename: String) -> Data? { assets[notebookID]?[filename] }

    func snapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        LocalSnapshot(library: library, openNotebookID: openNotebookID)
    }

    func drawingStamp(notebookID: UUID, pageID: UUID) async -> FileStamp? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.stamp
    }

    func readDrawing(notebookID: UUID, pageID: UUID) async throws -> Data? {
        drawings[SyncState.drawingKey(notebookID, pageID)]?.data
    }

    func writeDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> FileStamp? {
        let key = SyncState.drawingKey(notebookID, pageID)
        guard !pendingInk.contains(key) else { return nil }
        let stamp = nextStamp(data)
        drawings[key] = (data, stamp)
        if let mine = savedRightAfterPull.removeValue(forKey: key) { draw(mine, notebookID: notebookID, pageID: pageID) }
        return stamp
    }

    func assetNames(notebookID: UUID) async throws -> Set<String> { Set(assets[notebookID].map { Array($0.keys) } ?? []) }

    func readAsset(notebookID: UUID, filename: String) async throws -> Data {
        guard let data = assets[notebookID]?[filename] else { throw CocoaError(.fileNoSuchFile) }
        return data
    }

    func writeAsset(_ data: Data, notebookID: UUID, filename: String) async throws {
        assets[notebookID, default: [:]][filename] = data
    }

    func commit(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID> {
        commits += 1
        if let editDuringRound {
            self.editDuringRound = nil
            editDuringRound(&library)
        }
        let (rebased, skipped) = SyncMerge.rebase(current: library, expected: expected, merged: merged)
        library = rebased
        if reloadOpenNotebook, let open = openNotebookID, touched.contains(open) { reloadedOpenNotebook += 1 }
        return skipped
    }
}

// iCloud as a dictionary of files, with switches for the ways it misbehaves.
actor MemoryRemote: SyncRemote {
    private(set) var files: [String: (data: Data, stamp: FileStamp)] = [:]
    var notDownloaded: Set<String> = []
    var hiddenFromListing: Set<String> = []
    var account: SyncAccountStatus = .available
    var offline = false
    var conflictVersionsByPath: [String: [Data]] = [:]
    // Writes the server refuses, as Cloudflare does a body over 100 MB.
    var refusedWrites: Set<String> = []
    // Runs once as a file is read, before its data comes back: the writer saving a page while its cloud ink downloads.
    var beforeRead: [String: @Sendable () async -> Void] = [:]
    private(set) var downloadRequests: [String] = []
    private(set) var writes: [String] = []
    private var tick = 0

    func setAccount(_ status: SyncAccountStatus) { account = status }
    func setOffline(_ value: Bool) { offline = value }
    func setNotDownloaded(_ paths: Set<String>) { notDownloaded = paths }
    func setHidden(_ paths: Set<String>) { hiddenFromListing = paths }
    func setRefused(_ paths: Set<String>) { refusedWrites = paths }
    func setConflictVersions(_ versions: [Data], for path: String) { conflictVersionsByPath[path] = versions }
    func setBeforeRead(_ path: String, _ hook: @escaping @Sendable () async -> Void) { beforeRead[path] = hook }
    func data(_ path: String) -> Data? { files[path]?.data }
    func put(_ data: Data, at path: String) {
        tick += 1
        files[path] = (data, FileStamp(size: data.count, modified: Date(timeIntervalSince1970: 1_900_000_000 + Double(tick))))
    }
    func drop(_ path: String) { files[path] = nil }
    func paths(withPrefix prefix: String) -> [String] { files.keys.filter { $0.hasPrefix(prefix) }.sorted() }

    func document(_ notebookID: UUID) throws -> RemoteNotebookDocument? {
        try files[SyncPaths.notebook(notebookID)].map { try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: $0.data) }
    }

    func putDocument(_ document: RemoteNotebookDocument) throws {
        put(try SyncCoding.encoder().encode(document), at: SyncPaths.notebook(document.notebook.id))
    }

    func accountStatus() async -> SyncAccountStatus { account }

    private(set) var listings = 0

    func listFiles() async throws -> [String: RemoteFile] {
        if offline { throw URLError(.notConnectedToInternet) }
        listings += 1
        var listing: [String: RemoteFile] = [:]
        for (path, file) in files where !hiddenFromListing.contains(path) {
            let downloaded = !notDownloaded.contains(path)
            listing[path] = RemoteFile(path: path, stamp: downloaded ? file.stamp : nil, isDownloaded: downloaded,
                                       hasConflictVersions: conflictVersionsByPath[path]?.isEmpty == false)
        }
        return listing
    }

    private(set) var reads: [String] = []

    func read(_ path: String) async throws -> Data {
        if offline { throw URLError(.notConnectedToInternet) }
        reads.append(path)
        guard !notDownloaded.contains(path) else { throw SyncError.notDownloaded(path: path) }
        if let hook = beforeRead.removeValue(forKey: path) { await hook() }
        guard let file = files[path] else { throw CocoaError(.fileNoSuchFile) }
        return file.data
    }

    func write(_ data: Data, to path: String) async throws -> FileStamp? {
        if refusedWrites.contains(path) { throw URLError(.dataLengthExceedsMaximum) }
        put(data, at: path)
        writes.append(path)
        return files[path]?.stamp
    }

    func removeTombstone(_ path: String) async throws {
        #expect(path.hasPrefix("tombstones/"))
        files[path] = nil
    }

    func startDownloading(_ path: String) async { downloadRequests.append(path) }

    func conflictVersions(of path: String) async throws -> [Data] { conflictVersionsByPath[path] ?? [] }

    func markConflictVersionsResolved(of path: String) async throws { conflictVersionsByPath[path] = nil }
}

struct SyncDevice {
    let local: MemoryLocal
    let engine: SyncEngine
    let stateURL: URL

    init(_ name: String, _ remote: any SyncRemote, _ library: LibrarySnapshot = LibrarySnapshot()) {
        local = MemoryLocal(library)
        stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("sync-tests-\(UUID().uuidString)/state.json")
        engine = SyncEngine(local: local, remote: remote, stateStore: SyncStateStore(url: stateURL), deviceName: name)
    }

    @discardableResult
    func sync(safePoint: Bool = true) async throws -> SyncReport {
        try await engine.run(safePoint: safePoint)
    }

    func notebook(_ id: UUID) async -> Notebook? {
        await local.library.notebooks.first { $0.id == id }
    }
}

private let day = Date(timeIntervalSince1970: 1_790_000_000)

private func ink(_ text: String) -> Data { Data("ink:\(text)".utf8) }

private func twoPageNotebook(_ name: String) -> Notebook {
    var notebook = Notebook.make(name: name, now: day)
    notebook.pages.append(.make(order: 1, now: day))
    return notebook
}

// MARK: Engine

struct SyncEngineTests {
    @Test func firstSyncUploadsEverythingAndASecondIPadPullsIt() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Biology", now: day)
        let page = notebook.pages[0].id
        let folder = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(folders: [folder], notebooks: [notebook]))
        await a.local.draw(ink("cells"), notebookID: notebook.id, pageID: page)
        await a.local.addAsset(Data([1, 2, 3]), notebookID: notebook.id, filename: "scan.png")

        let first = try await a.sync()
        #expect(first.pushed == 4, "folder, notebook, page ink and asset")
        #expect(first.isComplete)

        let b = SyncDevice("B", remote)
        let pulled = try await b.sync()
        #expect(pulled.pulled == 2, "page ink and asset; metadata comes with the commit")
        #expect(await b.local.library.folders == [folder])
        #expect(await b.notebook(notebook.id)?.name == "Biology")
        #expect(await b.local.drawing(notebook.id, page) == ink("cells"))
        #expect(await b.local.asset(notebook.id, "scan.png") == Data([1, 2, 3]))

        let againA = try await a.sync()
        let againB = try await b.sync()
        #expect(againA.pushed + againA.pulled + againB.pushed + againB.pulled == 0, "settled: nothing moves twice")
    }

    // A commit rewrites library.json, which wakes sync for another round: a round that found nothing new mustn't.
    @Test func aRoundThatChangesNothingCommitsNothing() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Biology", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("cells"), notebookID: notebook.id, pageID: notebook.pages[0].id)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        let (settledA, settledB) = (await a.local.commits, await b.local.commits)

        try await a.sync()
        try await b.sync()
        #expect(await a.local.commits == settledA)
        #expect(await b.local.commits == settledB)

        await a.local.edit { $0.notebooks[0].name = "Cells" }
        try await a.sync()
        try await b.sync()
        #expect(await b.local.commits == settledB + 1, "a change from elsewhere is still committed")
        #expect(await b.notebook(notebook.id)?.name == "Cells")
    }

    @Test func editsToDifferentPagesMergeWithoutConflict() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Physics")
        let (first, second) = (notebook.pages[0].id, notebook.pages[1].id)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.draw(ink("A on page 1"), notebookID: notebook.id, pageID: first)
        await b.local.draw(ink("B on page 2"), notebookID: notebook.id, pageID: second)
        try await a.sync()
        let report = try await b.sync()
        try await a.sync()

        #expect(report.conflicts.isEmpty)
        for device in [a, b] {
            #expect(await device.local.drawing(notebook.id, first) == ink("A on page 1"))
            #expect(await device.local.drawing(notebook.id, second) == ink("B on page 2"))
            #expect(await device.notebook(notebook.id)?.pages.count == 2)
        }
    }

    @Test func samePageEditedOnBothIPadsKeepsBothInkAsAConflictedCopy() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Chemistry", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("v1"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.draw(ink("A's edit"), notebookID: notebook.id, pageID: page)
        await b.local.draw(ink("B's edit"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let report = try await b.sync()
        try await a.sync()

        #expect(report.conflicts.contains { $0.contains(page.uuidString) && $0.contains("both sides") })
        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages)
            #expect(pages.count == 2)
            #expect(pages.map(\.order) == [0, 1])
            #expect(pages[1].title == "Page 2 (conflicted copy)")
            let inks = await [device.local.drawing(notebook.id, pages[0].id), device.local.drawing(notebook.id, pages[1].id)]
            #expect(inks == [ink("B's edit"), ink("A's edit")], "the page keeps the side that found the conflict; the copy has the other")
        }
        #expect(await remote.data(SyncPaths.drawing(notebook.id, page)) == ink("B's edit"))
    }

    @Test func deleteReachesAnIPadThatDidNotChangeTheNotebook() async throws {
        let remote = MemoryRemote()
        let doomed = Notebook.make(name: "Old", now: day)
        let kept = Notebook.make(name: "Kept", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [doomed, kept]))
        await a.local.draw(ink("old notes"), notebookID: doomed.id, pageID: doomed.pages[0].id)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { $0.notebooks.removeAll { $0.id == doomed.id } }
        let deleting = try await a.sync()
        #expect(deleting.deletedInCloud == [doomed.id])
        #expect(await remote.data(SyncPaths.tombstone(.notebook, doomed.id)) != nil)
        #expect(await remote.data(SyncPaths.notebook(doomed.id)) != nil, "the cloud copy stays; only a delete record is added")

        let applying = try await b.sync()
        #expect(applying.deletedHere == [doomed.id])
        #expect(await b.notebook(doomed.id) == nil)
        #expect(await b.notebook(kept.id) != nil)
        #expect(await b.local.drawing(doomed.id, doomed.pages[0].id) == ink("old notes"), "files stay on disk for recovery")
    }

    @Test func notebookEditedHereSurvivesADeleteFromAnotherIPad() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Lab", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { $0.notebooks.removeAll { $0.id == notebook.id } }
        try await a.sync()
        await b.local.draw(ink("results"), notebookID: notebook.id, pageID: page)
        let report = try await b.sync()

        #expect(report.deletedHere.isEmpty)
        #expect(await b.notebook(notebook.id) != nil)
        #expect(await remote.data(SyncPaths.tombstone(.notebook, notebook.id)) == nil, "the delete record is withdrawn")
        try await a.sync()
        #expect(await a.notebook(notebook.id) != nil, "and the notebook comes back where it was deleted")
        #expect(await a.local.drawing(notebook.id, page) == ink("results"))
    }

    // Found in review: the deleted notebook's old ink stayed on disk here, so its pulls were skipped as if just saved,
    // and the next round pushed the old ink over the other iPad's as a conflict.
    @Test func aNotebookBackFromADeleteTakesTheNewerInk() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Lab", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("old"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { $0.notebooks.removeAll { $0.id == notebook.id } }
        try await a.sync()
        await b.local.draw(ink("results"), notebookID: notebook.id, pageID: page)
        try await b.sync()
        let first = try await a.sync()
        let second = try await a.sync()
        try await b.sync()

        #expect(first.conflicts.isEmpty && second.conflicts.isEmpty)
        #expect(await a.local.drawing(notebook.id, page) == ink("results"))
        #expect(await remote.data(SyncPaths.drawing(notebook.id, page)) == ink("results"))
        #expect(await b.local.drawing(notebook.id, page) == ink("results"))
        #expect(await a.notebook(notebook.id)?.pages.count == 1, "no conflicted copy")
    }

    // Found in review: assets go up first, and one the server refused failed the notebook, so its ink never synced.
    @Test func anAssetTheServerRefusesDoesntHoldBackTheInk() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Lecture", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("notes"), notebookID: notebook.id, pageID: page)
        await a.local.addAsset(Data([1, 2, 3]), notebookID: notebook.id, filename: "huge.pdf")
        await remote.setRefused([SyncPaths.asset(notebook.id, "huge.pdf")])

        let report = try await a.sync()
        #expect(report.failures.count == 1 && report.failures[0].contains("huge.pdf"), "\(report.failures)")
        #expect(!report.isComplete)
        #expect(await remote.data(SyncPaths.drawing(notebook.id, page)) == ink("notes"))
        #expect(try await remote.document(notebook.id) != nil)

        await remote.setRefused([])
        let retried = try await a.sync()
        #expect(retried.isComplete)
        #expect(await remote.data(SyncPaths.asset(notebook.id, "huge.pdf")) == Data([1, 2, 3]))
    }

    @Test func notebookMissingFromTheCloudIsUploadedAgainNotDeleted() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Calculus")
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()

        // A listing that doesn't show the notebook yet, then one where the file is gone without a delete record.
        await remote.setHidden([SyncPaths.notebook(notebook.id)])
        try await a.sync()
        #expect(await a.notebook(notebook.id) != nil)
        await remote.setHidden([])
        await remote.drop(SyncPaths.notebook(notebook.id))
        try await a.sync()
        #expect(await a.notebook(notebook.id)?.pages.count == 2)
        #expect(try await remote.document(notebook.id) != nil)

        // A cloud copy that lost a page without recording its deletion (a raced write) doesn't remove it here.
        var shorter = try #require(try await remote.document(notebook.id))
        shorter.notebook.pages.removeLast()
        try await remote.putDocument(shorter)
        try await a.sync()
        #expect(await a.notebook(notebook.id)?.pages.count == 2)
        #expect(try await remote.document(notebook.id)?.notebook.pages.count == 2)
    }

    @Test func pageDeletionTravelsAsARecordAndYieldsToAnEdit() async throws {
        let remote = MemoryRemote()
        var notebook = twoPageNotebook("Essays")
        notebook.pages.append(.make(order: 2, now: day))
        let (second, third) = (notebook.pages[1].id, notebook.pages[2].id)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { library in
            library.notebooks[0].pages.removeAll { $0.id == second || $0.id == third }
        }
        await b.local.draw(ink("draft"), notebookID: notebook.id, pageID: third)
        try await a.sync()
        #expect(try await remote.document(notebook.id)?.deletedIDs.keys.sorted { $0.uuidString < $1.uuidString } == [second, third].sorted { $0.uuidString < $1.uuidString })
        try await b.sync()
        try await a.sync()

        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages)
            #expect(!pages.contains { $0.id == second }, "unchanged on B, so the delete applies")
            #expect(pages.contains { $0.id == third }, "written on B, so it's kept")
            #expect(pages.map(\.title) == ["Page 1", "Page 2"])
        }
        #expect(try await remote.document(notebook.id)?.deletedIDs[third] == nil)
    }

    // Each iPad deletes the page the other kept. Both deletes applying would leave a notebook with no page to write on,
    // which the app never allows; the pages come back instead, ink and all.
    @Test func deletesFromBothIPadsNeverLeaveANotebookWithoutPages() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Lab")
        let (first, second) = (notebook.pages[0].id, notebook.pages[1].id)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("first"), notebookID: notebook.id, pageID: first)
        await a.local.draw(ink("second"), notebookID: notebook.id, pageID: second)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { $0.notebooks[0].pages.removeAll { $0.id == first } }
        await b.local.edit { $0.notebooks[0].pages.removeAll { $0.id == second } }
        try await a.sync()
        try await b.sync()
        try await a.sync()
        try await b.sync()

        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages)
            #expect(!pages.isEmpty, "a notebook keeps at least one page")
            #expect(pages.map(\.order) == Array(pages.indices))
            for page in pages {
                #expect(await device.local.drawing(notebook.id, page.id) != nil, "page \(page.title) has its ink")
            }
        }
        let onA = try #require(await a.notebook(notebook.id)?.pages.map(\.id))
        #expect(await b.notebook(notebook.id)?.pages.map(\.id) == onA, "both iPads settle on the same pages")
        let document = try #require(try await remote.document(notebook.id))
        #expect(!document.notebook.pages.isEmpty)
        #expect(document.notebook.pages.allSatisfy { document.deletedIDs[$0.id] == nil })
    }

    @Test func offlineRoundChangesNothingAndTheNextOneCatchesUp() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Offline", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await remote.setOffline(true)

        await #expect(throws: URLError.self) { try await a.sync() }
        #expect(await a.local.library.notebooks == [notebook])
        #expect(await remote.writes.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: a.stateURL.path))

        await remote.setOffline(false)
        let report = try await a.sync()
        #expect(report.pushed == 1)
        #expect(try await remote.document(notebook.id) != nil)
    }

    @Test func noICloudAccountStopsTheRoundWithAClearError() async throws {
        let remote = MemoryRemote()
        await remote.setAccount(.noAccount)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [Notebook.make(name: "Mine", now: day)]))
        do {
            try await a.sync()
            Issue.record("expected the round to stop")
        } catch SyncError.noAccount {
            #expect(SyncError.noAccount.localizedDescription.contains("Sign in with Google"))
        }
        #expect(await remote.writes.isEmpty)
    }

    @Test func filesStillDownloadingAreAskedForAndWaitedOn() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Big", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("lots"), notebookID: notebook.id, pageID: page)
        try await a.sync()

        let path = SyncPaths.drawing(notebook.id, page)
        await remote.setNotDownloaded([path])
        let b = SyncDevice("B", remote)
        let waiting = try await b.sync()
        #expect(waiting.waitingForDownload == [path])
        #expect(await remote.downloadRequests.contains(path))
        #expect(await b.notebook(notebook.id) == nil, "the notebook arrives whole, not as empty pages")

        await remote.setNotDownloaded([])
        try await b.sync()
        #expect(await b.local.drawing(notebook.id, page) == ink("lots"))
    }

    // Asked on the iPad (2026-11-23): one person's devices work like a shared doc, so an open notebook takes the
    // cloud's ink as it comes instead of waiting for the app to be left.
    @Test func openNotebookTakesCloudInkAsItComes() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Open")
        let (first, second) = (notebook.pages[0].id, notebook.pages[1].id)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.setOpen(notebook.id)

        await b.local.draw(ink("B live"), notebookID: notebook.id, pageID: second)
        try await b.sync(safePoint: false)
        try await a.sync()
        #expect(await a.local.drawing(notebook.id, second) == ink("B live"))

        await a.local.draw(ink("A later"), notebookID: notebook.id, pageID: first)
        try await a.sync()
        let report = try await b.sync(safePoint: false)
        #expect(report.heldOpenNotebook == nil)
        #expect(await b.local.drawing(notebook.id, first) == ink("A later"))
        #expect(await b.local.reloadedOpenNotebook == 0, "the editor isn't rebuilt: the ink reaches it as strokes")
    }

    @Test func aPageAddedElsewhereReachesTheOpenNotebook() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Open", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.setOpen(notebook.id)

        await a.local.edit { library in
            guard let index = library.notebooks.firstIndex(where: { $0.id == notebook.id }) else { return }
            library.notebooks[index].pages.append(.make(order: 1, now: day.addingTimeInterval(60)))
            library.notebooks[index].updatedAt = day.addingTimeInterval(60)
        }
        try await a.sync()
        let report = try await b.sync(safePoint: false)
        #expect(report.heldOpenNotebook == nil)
        #expect(await b.notebook(notebook.id)?.pages.count == 2)
    }

    @Test func anOpenNotebookDeletedElsewhereWaitsForASafePoint() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Open", now: day)
        let keep = Notebook.make(name: "Keep", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook, keep]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.setOpen(notebook.id)

        await a.local.edit { $0.notebooks.removeAll { $0.id == notebook.id } }
        try await a.sync()
        let held = try await b.sync(safePoint: false)
        #expect(held.heldOpenNotebook == notebook.id, "not pulled out from under the writer")
        #expect(await b.notebook(notebook.id) != nil)
        let safe = try await b.sync(safePoint: true)
        #expect(safe.heldOpenNotebook == nil)
        #expect(await b.notebook(notebook.id) == nil)
    }

    // Found in review (2026-11-23): every round read every notebook.json one after another.
    @Test func aRoundReadsOnlyTheNotebooksThatChanged() async throws {
        let remote = MemoryRemote()
        let (one, two) = (Notebook.make(name: "One", now: day), Notebook.make(name: "Two", now: day))
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [one, two]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        let before = await remote.reads.count
        try await b.sync()
        let quiet = await remote.reads.dropFirst(before)
        #expect(!quiet.contains(SyncPaths.notebook(one.id)) && !quiet.contains(SyncPaths.notebook(two.id)), "nothing changed: \(Array(quiet))")

        await a.local.edit { library in
            guard let index = library.notebooks.firstIndex(where: { $0.id == one.id }) else { return }
            library.notebooks[index].name = "One, renamed"
            library.notebooks[index].updatedAt = day.addingTimeInterval(60)
        }
        try await a.sync()
        let next = await remote.reads.count
        try await b.sync()
        let changed = await remote.reads.dropFirst(next)
        #expect(changed.contains(SyncPaths.notebook(one.id)))
        #expect(!changed.contains(SyncPaths.notebook(two.id)))
        #expect(await b.notebook(one.id)?.name == "One, renamed")
    }

    @Test func pageWithInkWaitingToSaveIsLeftAlone() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Busy", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.draw(ink("from A"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        await b.local.setPendingInk([SyncState.drawingKey(notebook.id, page)])
        let waiting = try await b.sync()
        #expect(await b.local.drawing(notebook.id, page) == nil)
        #expect(waiting.inkLeftForLater, "so the next round comes a moment later, not at the next edit")

        // The pending ink lands; next round both sides changed, so both are kept.
        await b.local.setPendingInk([])
        await b.local.draw(ink("from B"), notebookID: notebook.id, pageID: page)
        try await b.sync()
        let pages = try #require(await b.notebook(notebook.id)?.pages)
        let inks = await Set(pages.asyncMap { await b.local.drawing(notebook.id, $0.id) })
        #expect(inks == [ink("from A"), ink("from B")])
    }

    @Test func inkSavedOverAPulledPageMidRoundIsKeptToo() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Race", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("v1"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.draw(ink("A v2"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        // The editor on B still showed v1 and saved v1 plus a stroke just after sync wrote A's v2.
        await b.local.setSavedRightAfterPull([SyncState.drawingKey(notebook.id, page): ink("v1 + B stroke")])
        try await b.sync()
        try await b.sync()

        let pages = try #require(await b.notebook(notebook.id)?.pages)
        let inks = await Set(pages.asyncMap { await b.local.drawing(notebook.id, $0.id) })
        #expect(inks == [ink("A v2"), ink("v1 + B stroke")])
    }

    // The writer saves a page (a save landing, or an editor's flush) after the round read its ink but before the
    // cloud's newer ink is pulled onto it. The pull would replace the writer's ink; it waits, and the next round keeps
    // both sides.
    @Test func inkSavedJustBeforeAPullIsNeverWrittenOver() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Race", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("v1"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.draw(ink("A v2"), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let local = b.local
        await remote.setBeforeRead(SyncPaths.drawing(notebook.id, page)) {
            await local.draw(ink("v1 + B stroke"), notebookID: notebook.id, pageID: page)
        }
        try await b.sync()
        #expect(await b.local.drawing(notebook.id, page) == ink("v1 + B stroke"), "the writer's save isn't replaced")
        try await b.sync()
        try await a.sync()

        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages)
            let inks = await Set(pages.asyncMap { await device.local.drawing(notebook.id, $0.id) })
            #expect(inks == [ink("A v2"), ink("v1 + B stroke")], "both sides' ink on \(pages.count) pages")
        }
    }

    @Test func editMadeWhileARoundRunsIsKeptAndMergedNextRound() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Draft", now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        await a.local.edit { $0.notebooks[0].layoutMode = .canvas }
        try await a.sync()
        await b.local.setEditDuringRound { $0.notebooks[0].name = "Final" }
        let report = try await b.sync()
        #expect(report.skippedWhileEditing == [notebook.id])
        #expect(await b.notebook(notebook.id)?.name == "Final")

        try await b.sync()
        try await a.sync()
        for device in [a, b] {
            #expect(await device.notebook(notebook.id)?.name == "Final")
            #expect(await device.notebook(notebook.id)?.layoutMode == .canvas)
        }
    }

    @Test func aSectionsInkTravelsWithIt() {
        let base = NotebookFolder(id: UUID(), name: "Physics", parentID: nil, createdAt: day)
        var local = base
        local.inkKey = "red"
        var conflicts: [String] = []
        #expect(SyncMerge.mergeFolder(base: base, local: local, remote: base, conflicts: &conflicts).inkKey == "red")
        #expect(SyncMerge.mergeFolder(base: base, local: base, remote: local, conflicts: &conflicts).inkKey == "red")
        #expect(conflicts.isEmpty)
    }

    @Test func manyNotebooksMissingLocallyPauseSyncInsteadOfDeletingThem() async throws {
        let remote = MemoryRemote()
        let notebooks = (0..<6).map { Notebook.make(name: "N\($0)", now: day) }
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: notebooks))
        try await a.sync()

        await a.local.edit { $0.notebooks = [] }
        do {
            try await a.sync()
            Issue.record("expected the round to stop")
        } catch SyncError.tooManyLocalDeletions(let missing, let synced) {
            #expect(missing == 6 && synced == 6)
        }
        #expect(await remote.paths(withPrefix: "tombstones/").isEmpty)
    }

    @Test func eachIPadsQuickNotesSurviveAndOneStaysQuickNotes() async throws {
        let remote = MemoryRemote()
        let older = Notebook.make(name: "Quick Notes", isQuickNote: true, now: day)
        let newer = Notebook.make(name: "Quick Notes", isQuickNote: true, now: day.addingTimeInterval(86_400))
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [older]))
        let b = SyncDevice("B", remote, LibrarySnapshot(notebooks: [newer]))
        await a.local.draw(ink("A's quick"), notebookID: older.id, pageID: older.pages[0].id)
        await b.local.draw(ink("B's quick"), notebookID: newer.id, pageID: newer.pages[0].id)

        try await a.sync()
        try await b.sync()
        try await a.sync()

        for device in [a, b] {
            let library = await device.local.library
            #expect(library.notebooks.count == 2)
            #expect(library.notebooks.filter(\.isQuickNote).map(\.id) == [older.id])
            #expect(library.notebooks.first { $0.id == newer.id }?.name == "Quick Notes from 2026-09-22")
            #expect(await device.local.drawing(newer.id, newer.pages[0].id) == ink("B's quick"))
        }
        let settled = try await a.sync()
        #expect(settled.pushed + settled.pulled == 0)
    }

    @Test func folderDeletedElsewhereMovesItsNotebooksUp() async throws {
        let remote = MemoryRemote()
        let parent = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: day)
        let folder = NotebookFolder(id: UUID(), name: "Bio", parentID: parent.id, createdAt: day)
        let notebook = Notebook.make(name: "Cells", folderID: folder.id, now: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(folders: [parent, folder], notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        // B makes a notebook in the folder that A is deleting; A's iPad never saw it.
        let late = Notebook.make(name: "Late", folderID: folder.id, now: day)
        await b.local.edit { $0.notebooks.append(late) }
        await a.local.edit { library in
            library.folders.removeAll { $0.id == folder.id }
            library.notebooks[0].folderID = parent.id
        }
        try await a.sync()
        try await b.sync()
        try await a.sync()

        for device in [a, b] {
            let library = await device.local.library
            #expect(library.folders.map(\.id) == [parent.id])
            #expect(library.notebooks.allSatisfy { $0.folderID == parent.id })
            #expect(library.notebooks.count == 2)
        }
    }

    @Test func simultaneousICloudWritesOfAPageBecomeConflictedCopies() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Versions", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("current"), notebookID: notebook.id, pageID: page)
        try await a.sync()

        let path = SyncPaths.drawing(notebook.id, page)
        await remote.setConflictVersions([ink("lost race"), ink("current")], for: path)
        let report = try await a.sync()

        #expect(report.conflicts.contains { $0.contains("simultaneous") })
        let pages = try #require(await a.notebook(notebook.id)?.pages)
        #expect(pages.count == 2)
        #expect(await a.local.drawing(notebook.id, pages[1].id) == ink("lost race"))
        #expect(await remote.conflictVersionsByPath[path] == nil, "marked resolved once copied")
    }

    // Two iPads wrote notebook.json at once: the server kept one and set the other aside. The rename, new page and
    // reorder in the set-aside write used to be dropped.
    @Test func aSetAsideNotebookWriteKeepsItsRenameAndNewPage() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Algebra")
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()

        let path = SyncPaths.notebook(notebook.id)
        var theirs = try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: #require(await remote.data(path)))
        theirs.notebook.name = "Algebra II"
        theirs.notebook.pages.reverse()
        let added = NotePage.make(order: 2, now: day)
        theirs.notebook.pages.append(added)
        for index in theirs.notebook.pages.indices { theirs.notebook.pages[index].order = index }
        await remote.setConflictVersions([try SyncCoding.encoder().encode(theirs)], for: path)

        try await a.sync()
        let merged = try #require(await a.notebook(notebook.id))
        #expect(merged.name == "Algebra II")
        #expect(merged.pages.map(\.id) == [notebook.pages[1].id, notebook.pages[0].id, added.id])
        let uploaded = try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: #require(await remote.data(path)))
        #expect(uploaded.notebook.name == "Algebra II", "the merge goes back up")
        #expect(uploaded.notebook.pages.count == 3)
        #expect(await remote.conflictVersionsByPath[path] == nil)
    }

    @Test func pagesReorderedOnOneIPadStayReorderedOnTheOther() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Order")
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.edit { library in
            library.notebooks[0].pages[0].order = 1
            library.notebooks[0].pages[1].order = 0
        }
        try await b.sync()
        try await a.sync()
        try await b.sync()

        let expected = [notebook.pages[1].id, notebook.pages[0].id]
        for device in [a, b] {
            let pages = try #require(await device.notebook(notebook.id)?.pages).sorted { $0.order < $1.order }
            #expect(pages.map(\.id) == expected)
        }
    }

    @Test func aSetAsideWriteNeverUndoesTheCurrentOnesChange() async throws {
        let remote = MemoryRemote()
        let notebook = twoPageNotebook("Algebra")
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let path = SyncPaths.notebook(notebook.id)
        let base = try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: #require(await remote.data(path)))

        var current = base
        current.notebook.name = "Current"
        var aside = base
        aside.notebook.name = "Aside"
        aside.notebook.pages.removeLast()
        let folded = SyncMerge.foldSetAside(aside, into: current, base: base)
        #expect(folded.document.notebook.name == "Current", "both renamed: the current write stays")
        #expect(folded.document.notebook.pages.count == 2, "a page missing from the set-aside write isn't deleted")
        #expect(folded.conflicts.count == 1)
    }

    @Test func aSetAsideFolderRenameIsKept() async throws {
        let remote = MemoryRemote()
        let folder = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: day)
        let a = SyncDevice("A", remote, LibrarySnapshot(folders: [folder]))
        try await a.sync()
        var renamed = folder
        renamed.name = "College"
        await remote.setConflictVersions([try SyncCoding.encoder().encode(renamed)], for: SyncPaths.folder(folder.id))

        try await a.sync()
        #expect(await a.local.library.folders.first?.name == "College")
        let uploaded = try SyncCoding.decoder().decode(NotebookFolder.self, from: #require(await remote.data(SyncPaths.folder(folder.id))))
        #expect(uploaded.name == "College")
    }
}

extension Sequence {
    func asyncMap<T>(_ transform: (Element) async -> T) async -> [T] {
        var result: [T] = []
        for element in self { result.append(await transform(element)) }
        return result
    }
}

// Real dates have fractions of a second; saved ones keep whole seconds. Compared as they were, every round re-read
// every page, re-uploaded notebooks made this session, and undid deletes from other iPads.
struct SyncDatePrecisionTests {
    private static let now = Date(timeIntervalSince1970: 1_790_000_000.437_215)

    @Test func aSettledLibraryWithFractionalDatesReadsAndWritesNothing() async throws {
        let remote = MemoryRemote()
        var notebook = Notebook.make(name: "Made today", now: Self.now)
        notebook.updatedAt = Self.now.addingTimeInterval(12.918_4)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("notes"), notebookID: notebook.id, pageID: notebook.pages[0].id)
        try await a.sync()
        let writes = await remote.writes.count, reads = await remote.reads.count
        let again = try await a.sync()
        #expect(again.pushed + again.pulled == 0)
        #expect(await remote.writes.count == writes, "notebook.json isn't uploaded again")
        let pageReads = await remote.reads.dropFirst(reads).filter { $0.hasSuffix(".drawing") }
        #expect(pageReads.isEmpty, "no page is downloaded again to compare: \(pageReads)")
    }

    @Test func aStampKeepsItsFractionThroughTheStateFile() throws {
        let stamp = FileStamp(size: 10, modified: Date(timeIntervalSinceReferenceDate: 815_000_000.123_456_789))
        let decoded = try SyncCoding.decoder().decode(FileStamp.self, from: SyncCoding.encoder().encode(stamp))
        #expect(decoded == stamp)
        let old = try SyncCoding.decoder().decode(FileStamp.self, from: Data(#"{"modified":"2026-11-18T10:00:00Z","size":10}"#.utf8))
        #expect(old.size == 10, "state files from before still read")
    }

    @Test func aDeleteElsewhereRemovesANotebookMadeThisSession() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Scratch", now: Self.now)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.edit { $0.notebooks.removeAll { $0.id == notebook.id } }
        try await b.sync()

        let report = try await a.sync()
        #expect(report.deletedHere == [notebook.id], "not taken for an edit here and brought back")
        #expect(await remote.data(SyncPaths.tombstone(.notebook, notebook.id)) != nil)
    }

    @Test func pullingOverThisIPadsInkKeepsItWhenTheServerSetItAside() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Shared", now: day)
        let page = notebook.pages[0].id
        let b = SyncDevice("B", remote, LibrarySnapshot(notebooks: [notebook]))
        await b.local.draw(ink("B's ink"), notebookID: notebook.id, pageID: page)
        try await b.sync()
        // Another iPad wrote over a version it hadn't seen: its ink is current, and B's was kept as a conflict version.
        let path = SyncPaths.drawing(notebook.id, page)
        await remote.put(ink("A's ink"), at: path)
        await remote.setConflictVersions([ink("B's ink")], for: path)

        try await b.sync()
        let pages = try #require(await b.notebook(notebook.id)?.pages)
        let inks = await pages.asyncMap { await b.local.drawing(notebook.id, $0.id) }
        #expect(inks.contains(ink("A's ink")))
        #expect(inks.contains(ink("B's ink")), "B's own ink is on a page of its own, not deleted with the conflict version")
    }
}

// MARK: Merge rules

struct SyncMergeTests {
    @Test func fieldPickFollowsTheSideThatChanged() {
        var conflicts: [String] = []
        #expect(SyncMerge.pick("name", base: "a", local: "a", remote: "b", conflicts: &conflicts) == "b")
        #expect(SyncMerge.pick("name", base: "a", local: "c", remote: "a", conflicts: &conflicts) == "c")
        #expect(conflicts.isEmpty)
        #expect(SyncMerge.pick("name", base: "a", local: "c", remote: "b", conflicts: &conflicts) == "c")
        #expect(SyncMerge.pick("name", base: nil, local: "c", remote: "b", conflicts: &conflicts) == "c")
        #expect(conflicts.count == 2)
    }

    @Test func drawingActionsNeverTreatAMissingFileAsDeleted() {
        #expect(SyncMerge.drawingAction(DrawingHashes(base: "a", local: "a", remote: "b")) == .pull)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: "a", local: "b", remote: "a")) == .push)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: "a", local: "b", remote: "c")) == .conflict)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: "a", local: nil, remote: "a")) == .pull)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: "a", local: "a", remote: nil)) == .push)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: nil, local: "b", remote: "c")) == .conflict)
        #expect(SyncMerge.drawingAction(DrawingHashes(base: nil, local: "b", remote: "b")) == .none)
    }

    @Test func newPagesFromTheOtherSideLandAfterTheirNeighbours() {
        let ids = (0..<4).map { _ in UUID() }
        struct Item: Identifiable, Equatable { let id: UUID }
        let base = [Item(id: ids[0]), Item(id: ids[1])]
        let local = [Item(id: ids[0]), Item(id: ids[2]), Item(id: ids[1])]
        let remote = [Item(id: ids[0]), Item(id: ids[1]), Item(id: ids[3])]
        let merged = SyncMerge.mergeKeyed(base: base, local: local, remote: remote, tombstones: [],
                                          localUnchanged: { _ in true }, remoteUnchanged: { _ in true },
                                          mergeBoth: { _, mine, _ in mine })
        #expect(merged.items.map(\.id) == [ids[0], ids[2], ids[1], ids[3]])
    }

    @Test func rebaseKeepsWhatTheWriterChangedMeanwhile() {
        let notebook = Notebook.make(name: "One", now: day)
        let other = Notebook.make(name: "Two", now: day)
        let expected = LibrarySnapshot(notebooks: [notebook, other])
        var merged = expected
        merged.notebooks[0].name = "One (synced)"
        merged.notebooks[1].name = "Two (synced)"
        var current = expected
        current.notebooks[1].name = "Two (renamed by hand)"
        current.notebooks[0].lastOpenedAt = day.addingTimeInterval(60)

        let (library, skipped) = SyncMerge.rebase(current: current, expected: expected, merged: merged)
        #expect(skipped == [other.id])
        #expect(library.notebooks[0].name == "One (synced)")
        #expect(library.notebooks[0].lastOpenedAt == day.addingTimeInterval(60), "opening it isn't an edit")
        #expect(library.notebooks[1].name == "Two (renamed by hand)")
    }
}

// MARK: Real files and the app's store

struct FileSyncRemoteTests {
    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("file-remote-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func listsFilesAndPlaceholdersByTheirRealPaths() async throws {
        let root = temporaryFolder()
        let remote = FileSyncRemote(rootURL: root)
        let id = UUID()
        _ = try await remote.write(Data("{}".utf8), to: SyncPaths.folder(id))
        let notebookFolder = root.appendingPathComponent("notebooks/\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: notebookFolder, withIntermediateDirectories: true)
        try Data().write(to: notebookFolder.appendingPathComponent(".notebook.json.icloud"))

        let listing = try await remote.listFiles()
        #expect(listing[SyncPaths.folder(id)]?.isDownloaded == true)
        #expect(listing[SyncPaths.folder(id)]?.stamp?.size == 2)
        #expect(listing[SyncPaths.notebook(id)]?.isDownloaded == false)
        #expect(try await remote.read(SyncPaths.folder(id)) == Data("{}".utf8))
        #expect(await remote.accountStatus() == .available)
    }

    @Test func twoIPadsSyncThroughAFolder() async throws {
        let root = temporaryFolder()
        let notebook = Notebook.make(name: "Shared", now: day)
        let a = SyncDevice("A", FileSyncRemote(rootURL: root), LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(ink("over the wire"), notebookID: notebook.id, pageID: notebook.pages[0].id)
        try await a.sync()
        let b = SyncDevice("B", FileSyncRemote(rootURL: root))
        try await b.sync()
        #expect(await b.local.drawing(notebook.id, notebook.pages[0].id) == ink("over the wire"))
        let settled = try await b.sync()
        #expect(settled.pushed + settled.pulled == 0)
    }
}

@MainActor
struct AppStoreSyncTests {
    private func temporaryFolder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    private func engine(for store: AppStore, repository: NoteRepository, cloud: URL, name: String) -> SyncEngine {
        SyncEngine(
            local: AppStoreSyncLocal(store: store, repository: repository),
            remote: FileSyncRemote(rootURL: cloud),
            stateStore: SyncStateStore(url: temporaryFolder("state-\(name)").appendingPathComponent("state.json")),
            deviceName: name
        )
    }

    @Test func notebookWrittenOnOneIPadOpensOnAnother() async throws {
        let cloud = temporaryFolder("cloud")
        let repositoryA = NoteRepository(rootURL: temporaryFolder("library-a"))
        let storeA = AppStore(repository: repositoryA)
        await storeA.load()
        let id = try #require(await storeA.createNotebook(name: "Chemistry"))
        let page = try #require(storeA.library.notebooks.first { $0.id == id }?.pages.first?.id)
        let drawing = PKDrawing(strokes: InkGestureSynthesizer.handwriting("salt", origin: CGPoint(x: 100, y: 100)))
        await storeA.saveDrawingImmediately(notebookID: id, pageID: page, drawing: drawing)
        let syncA = engine(for: storeA, repository: repositoryA, cloud: cloud, name: "A")
        try await syncA.run(safePoint: true)

        let rootB = temporaryFolder("library-b")
        let repositoryB = NoteRepository(rootURL: rootB)
        let storeB = AppStore(repository: repositoryB)
        await storeB.load()
        let syncB = engine(for: storeB, repository: repositoryB, cloud: cloud, name: "B")
        let report = try await syncB.run(safePoint: true)
        try await syncA.run(safePoint: true)

        #expect(report.failures.isEmpty)
        #expect(storeB.library.notebooks.contains { $0.id == id && $0.name == "Chemistry" })
        #expect(await storeB.loadDrawing(notebookID: id, pageID: page).strokes.count == drawing.strokes.count)
        #expect(storeB.library.notebooks.filter(\.isQuickNote).count == 1)
        #expect(storeA.library.notebooks.filter(\.isQuickNote).count == 1)
        #expect(Set(storeA.library.notebooks.map(\.id)) == Set(storeB.library.notebooks.map(\.id)))
        let reloaded = try await NoteRepository(rootURL: rootB).loadLibrary()
        #expect(reloaded.notebooks.contains { $0.id == id }, "the merged library is saved, not only in memory")
    }

    // The open notebook's editor holds its pages in memory: sync's ink reaches it as the strokes added and erased, and
    // a save of the page before the editor takes them still includes them, or the next round would read them as erased.
    @Test func syncedInkReachesTheOpenEditorAndSurvivesASaveBeforeItsTaken() async throws {
        let cloud = temporaryFolder("cloud")
        let repositoryA = NoteRepository(rootURL: temporaryFolder("library-a"))
        let storeA = AppStore(repository: repositoryA)
        await storeA.load()
        let id = try #require(await storeA.createNotebook(name: "Physics"))
        let page = try #require(storeA.library.notebooks.first { $0.id == id }?.pages.first?.id)
        let first = InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 100, y: 100))
        await storeA.saveDrawingImmediately(notebookID: id, pageID: page, drawing: PKDrawing(strokes: first))
        let syncA = engine(for: storeA, repository: repositoryA, cloud: cloud, name: "A")
        try await syncA.run(safePoint: true)

        let repositoryB = NoteRepository(rootURL: temporaryFolder("library-b"))
        let storeB = AppStore(repository: repositoryB)
        await storeB.load()
        let syncB = engine(for: storeB, repository: repositoryB, cloud: cloud, name: "B")
        try await syncB.run(safePoint: true)
        let editor = UUID()
        var absorbed: [(page: UUID, added: [PKStroke], erased: [UUID])] = []
        storeB.setSyncedInkHandler(owner: editor, notebookID: id) { absorbed.append(($0, $1, $2)) }

        let more = InkGestureSynthesizer.handwriting("cd", origin: CGPoint(x: 300, y: 100))
        await storeA.saveDrawingImmediately(notebookID: id, pageID: page, drawing: PKDrawing(strokes: Array(first.dropFirst()) + more))
        try await syncA.run(safePoint: true)
        try await syncB.run(safePoint: false)
        #expect(absorbed.count == 1)
        #expect(absorbed.first?.added.map(\.id) == more.map(\.id))
        #expect(absorbed.first?.erased == [first[0].id])

        // The editor, not having taken it yet, saves its page with a new stroke.
        let mine = InkGestureSynthesizer.handwriting("e", origin: CGPoint(x: 500, y: 100))
        await storeB.saveDrawingImmediately(notebookID: id, pageID: page, drawing: PKDrawing(strokes: first + mine))
        let saved = Set(await storeB.loadDrawing(notebookID: id, pageID: page).strokes.map(\.id))
        #expect(saved == Set((Array(first.dropFirst()) + more + mine).map(\.id)), "the synced strokes are kept and the erase holds")

        // Taken, they aren't laid over the page again.
        storeB.syncedInkTaken(notebookID: id, pageID: page)
        await storeB.saveDrawingImmediately(notebookID: id, pageID: page, drawing: PKDrawing(strokes: mine))
        #expect(await storeB.loadDrawing(notebookID: id, pageID: page).strokes.map(\.id) == mine.map(\.id))
        storeB.clearSyncedInkHandler(owner: editor)
    }

    @Test func aSaveTheRoomHearsOfSyncsNow() async throws {
        let defaults = try #require(UserDefaults(suiteName: "EtchSyncTests-\(UUID().uuidString)"))
        let remote = MemoryRemote()
        let local = MemoryLocal(LibrarySnapshot(notebooks: [Notebook.make(name: "Mine", now: day)]))
        let engine = SyncEngine(local: local, remote: remote,
                                stateStore: SyncStateStore(url: temporaryFolder("state").appendingPathComponent("state.json")),
                                deviceName: "Test")
        let controller = SyncController(engine: engine, defaults: defaults)
        controller.libraryDidLoad()
        controller.isEnabled = true
        try await waitUntil { controller.status == .upToDate }

        let before = controller.lastSyncedAt
        let added = Notebook.make(name: "Written meanwhile", now: day)
        await local.add(added)
        controller.peerSaved()
        try await waitUntil { controller.lastSyncedAt != before && controller.status == .upToDate }
        #expect(try await remote.document(added.id) != nil, "a peer's save started a round at once")
    }

    @Test func libraryThatFailedToLoadIsNeverSynced() async throws {
        let root = temporaryFolder("broken")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: root.appendingPathComponent("library.json"))
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        store.presentedError = nil
        let cloud = temporaryFolder("cloud")
        do {
            try await engine(for: store, repository: repository, cloud: cloud, name: "A").run(safePoint: true)
            Issue.record("expected the round to stop")
        } catch SyncError.libraryNotReady {}
        #expect(!FileManager.default.fileExists(atPath: cloud.appendingPathComponent("tombstones").path))
    }

    @Test func toggleIsOffByDefaultPersistsAndReportsStatus() async throws {
        let defaults = try #require(UserDefaults(suiteName: "EtchSyncTests-\(UUID().uuidString)"))
        let remote = MemoryRemote()
        await remote.setAccount(.noAccount)
        let local = MemoryLocal(LibrarySnapshot(notebooks: [Notebook.make(name: "Mine", now: day)]))
        let engine = SyncEngine(local: local, remote: remote,
                                stateStore: SyncStateStore(url: temporaryFolder("state").appendingPathComponent("state.json")),
                                deviceName: "Test")
        let controller = SyncController(engine: engine, defaults: defaults)
        #expect(!controller.isEnabled)
        #expect(controller.status == .off)
        controller.libraryDidLoad()

        controller.isEnabled = true
        #expect(defaults.bool(forKey: SyncController.enabledKey))
        try await waitUntil { controller.status == .noAccount }
        #expect(controller.statusText.contains("Sign in with Google"))

        await remote.setAccount(.available)
        controller.syncNow()
        try await waitUntil { controller.status == .upToDate }
        #expect(controller.lastSyncedAt != nil)
        let id = await local.library.notebooks[0].id
        #expect(try await remote.document(id) != nil)

        controller.isEnabled = false
        #expect(controller.status == .off)
        #expect(!defaults.bool(forKey: SyncController.enabledKey))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(condition())
    }
}

// Shared notebooks: two people write on one page at once, so their ink merges stroke by stroke instead of becoming
// a conflicted copy, and a stroke one of them erased stays erased.
struct SharedInkMergeTests {
    private func strokes(_ text: String, x: CGFloat) -> [PKStroke] {
        InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: x, y: 200))
    }

    private func data(_ strokes: [PKStroke]) -> Data { PKDrawing(strokes: strokes).dataRepresentation() }

    private func ids(_ data: Data?) throws -> Set<UUID> {
        Set(try PKDrawing(data: #require(data)).strokes.map(\.id))
    }

    @Test func bothSidesStrokesAreKeptAndAnEraseGoesThrough() async throws {
        let remote = MemoryRemote()
        var notebook = Notebook.make(name: "Lab", now: day)
        notebook.isShared = true
        let page = notebook.pages[0].id
        let first = strokes("ab", x: 100)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(data(first), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()

        let fromA = strokes("cd", x: 300), fromB = strokes("ef", x: 500)
        // A adds "cd"; B adds "ef" and erases A's first stroke.
        await a.local.draw(data(first + fromA), notebookID: notebook.id, pageID: page)
        await b.local.draw(data(Array(first.dropFirst()) + fromB), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let report = try await b.sync()
        try await a.sync()

        let expected = Set((Array(first.dropFirst()) + fromA + fromB).map(\.id))
        for device in [a, b] {
            #expect(await device.notebook(notebook.id)?.pages.count == 1, "no conflicted copy")
            #expect(try ids(await device.local.drawing(notebook.id, page)) == expected)
        }
        #expect(try ids(await remote.data(SyncPaths.drawing(notebook.id, page))) == expected)
        #expect(!report.conflicts.contains { $0.contains("conflicted") })
    }

    // Both devices writing on the open page: merged in the round, not held until the app is left.
    @Test func anOpenPageWrittenOnBothSidesMergesWithoutWaiting() async throws {
        let remote = MemoryRemote()
        var notebook = Notebook.make(name: "Lab", now: day)
        notebook.isShared = true
        let page = notebook.pages[0].id
        let first = strokes("ab", x: 100)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(data(first), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await b.local.setOpen(notebook.id)

        let fromA = strokes("cd", x: 300), fromB = strokes("ef", x: 500)
        await a.local.draw(data(first + fromA), notebookID: notebook.id, pageID: page)
        await b.local.draw(data(first + fromB), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let report = try await b.sync(safePoint: false)
        #expect(report.heldOpenNotebook == nil)
        let expected = Set((first + fromA + fromB).map(\.id))
        #expect(try ids(await b.local.drawing(notebook.id, page)) == expected)
        #expect(try ids(await remote.data(SyncPaths.drawing(notebook.id, page))) == expected)
    }

    @Test func anUnsharedPageStillKeepsBothAsACopy() async throws {
        let remote = MemoryRemote()
        let notebook = Notebook.make(name: "Mine", now: day)
        let page = notebook.pages[0].id
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(data(strokes("ab", x: 100)), notebookID: notebook.id, pageID: page)
        try await a.sync()
        let b = SyncDevice("B", remote)
        try await b.sync()
        await a.local.draw(data(strokes("cd", x: 100)), notebookID: notebook.id, pageID: page)
        await b.local.draw(data(strokes("ef", x: 100)), notebookID: notebook.id, pageID: page)
        try await a.sync()
        try await b.sync()
        #expect(await b.notebook(notebook.id)?.pages.count == 2)
    }

    @Test func aSetAsideWriteOfASharedPageMergesIn() async throws {
        let remote = MemoryRemote()
        var notebook = Notebook.make(name: "Lab", now: day)
        notebook.isShared = true
        let page = notebook.pages[0].id
        let mine = strokes("ab", x: 100), lost = strokes("xy", x: 400)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(data(mine), notebookID: notebook.id, pageID: page)
        try await a.sync()
        await remote.setConflictVersions([data(mine + lost)], for: SyncPaths.drawing(notebook.id, page))

        try await a.sync()
        #expect(await a.notebook(notebook.id)?.pages.count == 1)
        #expect(try ids(await a.local.drawing(notebook.id, page)) == Set((mine + lost).map(\.id)))
    }

    // Both devices write the same page in one round; the server keeps the later write and sets the earlier aside. The
    // device whose write was set aside had already counted its own stroke as synced, and lost it.
    @Test func aSetAsideWriteMissingAStrokeThisDeviceSyncedDoesntEraseIt() async throws {
        let remote = MemoryRemote()
        var notebook = Notebook.make(name: "Lab", now: day)
        notebook.isShared = true
        let page = notebook.pages[0].id
        let path = SyncPaths.drawing(notebook.id, page)
        let base = strokes("ab", x: 100), ipad = strokes("i", x: 300), phone = strokes("p", x: 500)
        let a = SyncDevice("A", remote, LibrarySnapshot(notebooks: [notebook]))
        await a.local.draw(data(base), notebookID: notebook.id, pageID: page)
        try await a.sync()
        await a.local.draw(data(base + ipad), notebookID: notebook.id, pageID: page)
        try await a.sync()
        // The phone's write lands over it without having seen it: current is the phone's, the iPad's is set aside.
        await remote.put(data(base + phone), at: path)
        await remote.setConflictVersions([data(base + ipad)], for: path)

        try await a.sync()
        let merged = try ids(await a.local.drawing(notebook.id, page))
        #expect(merged == Set((base + ipad + phone).map(\.id)), "the iPad keeps its own stroke and gains the phone's")
        #expect(try ids(await remote.data(path)) == merged)
    }

    @Test func addingNeverTakesAStrokeAway() {
        let current = PKDrawing(strokes: strokes("ab", x: 100))
        let extra = PKDrawing(strokes: [current.strokes[0]] + strokes("z", x: 400))
        let added = InkMerge.adding(extra, to: current)
        #expect(added.strokes.map(\.id) == [current.strokes[0].id] + extra.strokes.dropFirst().map(\.id) + current.strokes.dropFirst().map(\.id),
                "kept in order, the new stroke after the one it followed")
    }

    @Test func mergeRules() {
        let all = strokes("abcd", x: 100)
        let base = InkMerge.fingerprints(of: PKDrawing(strokes: all))
        let local = PKDrawing(strokes: Array(all.dropLast()))
        let remote = PKDrawing(strokes: Array(all.dropFirst()) + strokes("z", x: 600))
        let merged = InkMerge.merge(base: base, local: local, remote: remote)
        #expect(merged.strokes.map(\.id) == Array(all.dropFirst().dropLast()).map(\.id) + remote.strokes.suffix(from: all.count - 1).map(\.id))
        #expect(InkMerge.merge(base: nil, local: local, remote: remote).strokes.count == all.count + remote.strokes.count - (all.count - 1),
                "without a base nothing counts as erased")
    }

    @Test func undoOnASharedPageKeepsTheOtherPersonsInk() {
        let before = PKDrawing(strokes: strokes("ab", x: 100))
        let mine = strokes("c", x: 300)
        let after = PKDrawing(strokes: before.strokes + mine)
        let theirs = strokes("z", x: 500)
        let current = PKDrawing(strokes: after.strokes + theirs)
        let undone = InkMerge.replay(to: before, from: after, onto: current)
        #expect(undone.strokes.map(\.id) == (before.strokes + theirs).map(\.id))
        let redone = InkMerge.replay(to: after, from: before, onto: undone)
        #expect(Set(redone.strokes.map(\.id)) == Set(current.strokes.map(\.id)))
        #expect(InkMerge.replay(to: before, from: after, onto: after).strokes.map(\.id) == before.strokes.map(\.id))
    }
}

// The account's own engine and the shared one each see only their notebooks.
struct ScopedSyncTests {
    private let origin = SharedOrigin(owner: "google.owner", ownerEmail: "o@x.com", role: .edit)

    @Test func theAccountsOwnSyncNeverUploadsANotebookSharedFromSomeoneElse() async throws {
        let remote = MemoryRemote()
        let mine = Notebook.make(name: "Mine", now: day)
        var theirs = Notebook.make(name: "Theirs", now: day)
        theirs.sharedFrom = origin
        let local = MemoryLocal(LibrarySnapshot(notebooks: [mine, theirs]))
        let engine = SyncEngine(local: ScopedSyncLocal(base: local, sharedOnly: false), remote: remote,
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("scoped-\(UUID().uuidString)/s.json")),
                                deviceName: "A")
        try await engine.run(safePoint: true)
        #expect(await remote.data(SyncPaths.notebook(mine.id)) != nil)
        #expect(await remote.data(SyncPaths.notebook(theirs.id)) == nil)
        #expect(await local.library.notebooks.count == 2, "the shared one stays on this iPad")
    }

    @Test func theSharedSyncAddsWhatsSharedMarkedAsSuch() async throws {
        let ownerRemote = MemoryRemote()
        var shared = Notebook.make(name: "Physics", now: day)
        shared.isShared = true
        let unlisted = Notebook.make(name: "Not shared", now: day)
        let owner = SyncDevice("Owner", ownerRemote, LibrarySnapshot(notebooks: [shared, unlisted]))
        try await owner.sync()

        let mine = Notebook.make(name: "Mine", now: day)
        let local = MemoryLocal(LibrarySnapshot(notebooks: [mine]))
        let origins = [shared.id: origin]
        let engine = SyncEngine(local: ScopedSyncLocal(base: local, sharedOnly: true, origins: { origins }), remote: ownerRemote,
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("scoped-\(UUID().uuidString)/s.json")),
                                deviceName: "B", mergesAllInk: true)
        try await engine.run(safePoint: true)
        let library = await local.library
        #expect(library.notebooks.first { $0.id == shared.id }?.sharedFrom == origin)
        #expect(!library.notebooks.contains { $0.id == unlisted.id }, "only what the inbox lists")
        #expect(library.notebooks.contains { $0.id == mine.id }, "this account's own notebooks are left alone")
        #expect(await ownerRemote.data(SyncPaths.notebook(mine.id)) == nil, "and never sent to the owner")
        let uploaded = try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: #require(await ownerRemote.data(SyncPaths.notebook(shared.id))))
        #expect(uploaded.notebook.sharedFrom == nil)
    }
}
