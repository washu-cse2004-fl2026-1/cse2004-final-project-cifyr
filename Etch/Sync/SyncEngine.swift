import Foundation
import PencilKit

struct SyncReport: Equatable, Sendable {
    var pushed = 0
    var pulled = 0
    var conflicts: [String] = []
    var deletedHere: [UUID] = []
    var deletedInCloud: [UUID] = []
    var waitingForDownload: Set<String> = []
    // The open notebook, when a change on the server waits for a safe point (launch, leaving or returning to the app): its
    // deletion, or a page changed on both sides that can't merge.
    var heldOpenNotebook: UUID?
    // Notebooks and folders edited while the sync ran; merged again next time.
    var skippedWhileEditing: Set<UUID> = []
    // Cloud ink for a page with ink still waiting to save here, left for a round a moment later.
    var inkLeftForLater = false
    var failures: [String] = []
    var finishedAt = Date.distantPast

    var isComplete: Bool { waitingForDownload.isEmpty && heldOpenNotebook == nil && skippedWhileEditing.isEmpty && failures.isEmpty }
}

// One sync round: list both sides, three-way merge each folder and notebook against the base saved by the last round,
// then write. Order matters for safety: ink and assets move first, the local library is committed next, cloud
// metadata after that, and a page's cloud ink is replaced by this iPad's side of a conflict only once the copy
// holding the other side is recorded on both sides. A round stopped at any point leaves duplicates at worst.
actor SyncEngine {
    private let local: any SyncLocal
    private let remote: any SyncRemote
    // Each notebook's document as last read, by the stamp the listing gave it: a round reads again only the ones that
    // changed, instead of every notebook.json one after another (found in review, 2026-11-23).
    private var documentCache: [String: (stamp: FileStamp, data: Data)] = [:]
    private let stateStore: SyncStateStore
    private let deviceName: String
    private let clock: @Sendable () -> Date
    private let learner: (any LearnerSyncing)?
    // The learned hand travels the same way: each device's own file, everyone else's read.
    private let handwriting: (any LearnerSyncing)?
    // And the account's general settings (SettingsSyncStore).
    private let settings: (any LearnerSyncing)?
    private let logger = SyncLog.logger
    // The engine for notebooks shared with this account: every page there merges stroke by stroke.
    private let mergesAllInk: Bool

    init(local: any SyncLocal, remote: any SyncRemote, stateStore: SyncStateStore, deviceName: String,
         learner: (any LearnerSyncing)? = nil, handwriting: (any LearnerSyncing)? = nil, settings: (any LearnerSyncing)? = nil,
         mergesAllInk: Bool = false, clock: @escaping @Sendable () -> Date = { .now }) {
        self.handwriting = handwriting
        self.settings = settings
        self.mergesAllInk = mergesAllInk
        self.local = local
        self.remote = remote
        self.stateStore = stateStore
        self.deviceName = deviceName
        self.learner = learner
        self.clock = clock
    }

    func accountStatus() async -> SyncAccountStatus {
        await remote.accountStatus()
    }

    private struct FolderPlan {
        let id: UUID
        var local: NotebookFolder?
        var remote: NotebookFolder?
        var merged: NotebookFolder?
        var upload = false
        var writeTombstone = false
        var removeTombstone = false
        var forgetBase = false
        var resolveConflicts = false
        // The server's copy is a merge of simultaneous writes, so it goes up again even when nothing changed here.
        var folded = false
    }

    private struct NotebookPlan {
        let id: UUID
        var local: Notebook?
        var remoteDocument: RemoteNotebookDocument?
        var hashes: [UUID: DrawingHashes] = [:]
        var localStamps: [UUID: FileStamp] = [:]
        var remoteStamps: [UUID: FileStamp] = [:]
        var conflictVersions: [UUID: [Data]] = [:]
        var merge: NotebookMerge?
        var versionCopies: [(copyID: UUID, data: Data)] = []
        var deleteHere = false
        var writeTombstone = false
        var removeTombstone = false
        var forgetBase = false
        var frozen = false
        var assetsToPush: [String] = []
        var assetsToPull: [String] = []
        var resolvePaths: [String] = []
        var conflictPushes: [UUID] = []
        var foldedSetAside = false
        // Shared notebooks: pages merged stroke by stroke, the set-aside writes to fold into each, and each page's
        // strokes at the last sync.
        var mergesInk = false
        var versionMerges: [UUID: [Data]] = [:]
        var baseStrokes: [UUID: [String: String]] = [:]
        var failed = false
    }

    private struct Listing {
        var files: [String: RemoteFile]
        var folderIDs: [UUID] = []
        var notebookIDs: [UUID] = []
        var tombstones: [SyncTombstone.Kind: Set<UUID>] = [:]
        var assets: [UUID: [String]] = [:]

        init(_ files: [String: RemoteFile]) {
            self.files = files
            for path in files.keys.sorted() {
                let parts = path.split(separator: "/").map(String.init)
                switch (parts.first, parts.count) {
                case ("folders", 2):
                    if let id = UUID(uuidString: String(parts[1].dropLast(".json".count))), parts[1].hasSuffix(".json") { folderIDs.append(id) }
                case ("notebooks", 3) where parts[2] == "notebook.json":
                    if let id = UUID(uuidString: parts[1]) { notebookIDs.append(id) }
                case ("notebooks", 4) where parts[2] == "assets":
                    if let id = UUID(uuidString: parts[1]), SyncPaths.isSafeFilename(parts[3]) { assets[id, default: []].append(parts[3]) }
                case ("tombstones", 2):
                    let name = parts[1]
                    for kind in [SyncTombstone.Kind.folder, .notebook] where name.hasPrefix("\(kind.rawValue)-") && name.hasSuffix(".json") {
                        let raw = name.dropFirst(kind.rawValue.count + 1).dropLast(".json".count)
                        if let id = UUID(uuidString: String(raw)) { tombstones[kind, default: []].insert(id) }
                    }
                default:
                    continue
                }
            }
        }

        func isTombstoned(_ kind: SyncTombstone.Kind, _ id: UUID) -> Bool { tombstones[kind]?.contains(id) == true }
    }

    // `safePoint`: the editor is about to be rebuilt or isn't in use (launch, leaving or returning to the app), so the
    // open notebook can be pulled into as well.
    func run(safePoint: Bool) async throws -> SyncReport {
        logger.info("Sync round starting; safe point \(safePoint), device \(self.deviceName, privacy: .public)")
        switch await remote.accountStatus() {
        case .available:
            break
        case .noAccount:
            logger.notice("Sync round skipped: not signed in")
            throw SyncError.noAccount
        case .unavailable(let reason):
            logger.error("Sync round skipped: server unavailable: \(reason, privacy: .public)")
            throw SyncError.serverUnavailable(reason)
        }

        let taken = try await local.snapshot(flushingInk: safePoint)
        // Saved and synced dates keep whole seconds, the library's in memory keep fractions: compared as they are, a
        // notebook made or edited this session never matched its cloud copy, so every round re-uploaded it and a
        // delete from another iPad was taken for an edit here.
        var snapshot = taken
        snapshot.library = SyncCoding.roundTripped(taken.library)
        var state = await stateStore.load()
        let listing: Listing
        do {
            listing = Listing(try await remote.listFiles())
        } catch {
            logger.error("Sync round stopped: listing server files failed: \(String(reflecting: error), privacy: .public)")
            throw error
        }
        logger.info("Sync sees \(snapshot.library.notebooks.count) local notebooks, \(snapshot.library.folders.count) local folders, \(listing.notebookIDs.count) cloud notebooks, \(listing.folderIDs.count) cloud folders, \(listing.files.count) cloud files; base has \(state.notebooks.count) notebooks")

        var report = SyncReport()
        let frozenID = safePoint ? nil : snapshot.openNotebookID

        var folderPlans = await planFolders(snapshot: snapshot, listing: listing, state: state, report: &report)
        var notebookPlans: [NotebookPlan] = []
        for id in orderedUnion(snapshot.library.notebooks.map(\.id), listing.notebookIDs, Array(state.notebooks.keys).sorted { $0.uuidString < $1.uuidString }, (listing.tombstones[.notebook] ?? []).sorted { $0.uuidString < $1.uuidString }) {
            if let plan = await planNotebook(id: id, snapshot: snapshot, listing: listing, state: state, frozenID: frozenID, report: &report) {
                notebookPlans.append(plan)
            }
        }

        let cloudDeletes = notebookPlans.filter(\.writeTombstone).count
        if cloudDeletes > 3, cloudDeletes * 2 > state.notebooks.count {
            logger.error("Sync stopped before deleting \(cloudDeletes) of \(state.notebooks.count) synced notebooks from the server: \(notebookPlans.filter(\.writeTombstone).map(\.id.uuidString).joined(separator: ", "), privacy: .public)")
            throw SyncError.tooManyLocalDeletions(missing: cloudDeletes, synced: state.notebooks.count)
        }

        adjustAcrossLibrary(folderPlans: &folderPlans, notebookPlans: &notebookPlans, snapshot: snapshot, listing: listing, frozenID: frozenID)

        // Ink and assets.
        var newDrawingBases: [String: SyncState.Drawing] = [:]
        var pulledPages: [(notebookID: UUID, pageID: UUID, hash: String, stamp: FileStamp)] = []
        var touched: Set<UUID> = []
        for index in notebookPlans.indices where notebookPlans[index].merge != nil {
            do {
                try await exchangeFiles(&notebookPlans[index], bases: &newDrawingBases, pulled: &pulledPages, touched: &touched, report: &report)
            } catch {
                notebookPlans[index].failed = true
                report.failures.append("notebook \(notebookPlans[index].id.uuidString): \(error.localizedDescription)")
                logger.error("Sync of notebook \(notebookPlans[index].id.uuidString, privacy: .public) stopped while moving ink or assets: \(String(reflecting: error), privacy: .public)")
            }
        }

        // The library on this iPad.
        let merged = mergedLibrary(snapshot: snapshot, folderPlans: folderPlans, notebookPlans: notebookPlans)
        var committed = false
        do {
            // A round that changed nothing here has nothing to commit: the commit would rewrite library.json and wake
            // sync for another round.
            if merged != snapshot.library || !touched.isEmpty {
                report.skippedWhileEditing = try await local.commit(expected: taken.library, merged: merged, touched: touched, reloadOpenNotebook: safePoint)
            }
            committed = true
            if !report.skippedWhileEditing.isEmpty {
                logger.notice("Edited while syncing, merged next time: \(report.skippedWhileEditing.map(\.uuidString).sorted().joined(separator: ", "), privacy: .public)")
            }
        } catch {
            report.failures.append("saving the merged library: \(error.localizedDescription)")
            logger.error("Sync couldn't save the merged library; cloud metadata left as it was: \(String(reflecting: error), privacy: .public)")
        }

        // Cloud metadata, then conflicted pages' cloud ink.
        if committed {
            for plan in folderPlans where !report.skippedWhileEditing.contains(plan.id) {
                do {
                    try await writeFolderMetadata(plan, state: &state, report: &report)
                } catch {
                    report.failures.append("folder \(plan.id.uuidString): \(error.localizedDescription)")
                    logger.error("Sync couldn't write folder \(plan.id.uuidString, privacy: .public) to the server: \(String(reflecting: error), privacy: .public)")
                }
            }
            for plan in notebookPlans where !plan.failed && !report.skippedWhileEditing.contains(plan.id) {
                do {
                    try await writeNotebookMetadata(plan, state: &state, bases: &newDrawingBases, report: &report)
                } catch {
                    report.failures.append("notebook \(plan.id.uuidString): \(error.localizedDescription)")
                    logger.error("Sync couldn't write notebook \(plan.id.uuidString, privacy: .public) to the server: \(String(reflecting: error), privacy: .public)")
                }
            }
        }

        await exchangeLearner(listing: listing, state: &state)

        // A pulled page that was written again before the round ended keeps its old base, so the next round sees
        // both sides changed and keeps both.
        for pulled in pulledPages {
            let key = SyncState.drawingKey(pulled.notebookID, pulled.pageID)
            let stamp = await local.drawingStamp(notebookID: pulled.notebookID, pageID: pulled.pageID)
            let data = stamp == pulled.stamp ? try? await local.readDrawing(notebookID: pulled.notebookID, pageID: pulled.pageID) : nil
            if data.map(SyncHash.of) != pulled.hash {
                logger.notice("Page \(pulled.pageID.uuidString, privacy: .public) changed here while its cloud ink was pulled; it will be merged again")
                newDrawingBases[key] = nil
            }
        }
        for (key, base) in newDrawingBases { state.drawings[key] = base }
        report.finishedAt = clock()
        state.lastSyncedAt = report.finishedAt
        do {
            try await stateStore.save(state)
        } catch {
            // Without the new base the next round redoes this one's merges: duplicates at worst.
            report.failures.append("saving sync state: \(error.localizedDescription)")
            logger.error("Sync couldn't save its state: \(String(reflecting: error), privacy: .public)")
        }
        logger.info("Sync round finished: \(report.pushed) up, \(report.pulled) down, \(report.conflicts.count) conflicts, \(report.deletedHere.count) deleted here, \(report.deletedInCloud.count) deleted on the server, \(report.waitingForDownload.count) waiting to download, held \(report.heldOpenNotebook?.uuidString ?? "nothing", privacy: .public), \(report.failures.count) failures")
        for conflict in report.conflicts {
            logger.notice("Sync conflict: \(conflict, privacy: .public)")
        }
        return report
    }

    // Each device writes only its own learner file, so there's nothing to merge: other devices' files are read when
    // they changed, this one's written when it did. A failure here is logged and left for the next round; it never
    // holds up the notebooks.
    private func exchangeLearner(listing: Listing, state: inout SyncState) async {
        if let learner { await exchange(learner, listing: listing, state: &state) }
        if let handwriting { await exchange(handwriting, listing: listing, state: &state) }
        if let settings { await exchange(settings, listing: listing, state: &state) }
    }

    private func exchange(_ learner: any LearnerSyncing, listing: Listing, state: inout SyncState) async {
        var stamps = state.learnerStamps ?? [:]
        for (path, file) in listing.files.sorted(by: { $0.key < $1.key }) where learner.otherDevice(at: path) != nil {
            guard file.isDownloaded, file.stamp == nil || stamps[path] != file.stamp else { continue }
            do {
                learner.absorb(try await remote.read(path), from: path)
                stamps[path] = file.stamp
                logger.info("Pulled the learner profile at \(path, privacy: .public)")
            } catch {
                logger.error("Couldn't pull the learner profile at \(path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
        state.learnerStamps = stamps
        guard let data = learner.ownData() else { return }
        let hash = SyncHash.of(data)
        let pushed = state.ownHashes?[learner.ownPath] ?? (learner.ownPath.hasPrefix(LearnerStore.syncFolder + "/") ? state.learnerHash : nil)
        guard hash != pushed || listing.files[learner.ownPath] == nil else { return }
        do {
            _ = try await remote.write(data, to: learner.ownPath)
            state.ownHashes = (state.ownHashes ?? [:]).merging([learner.ownPath: hash]) { $1 }
            logger.info("Pushed this iPad's learner profile to \(learner.ownPath, privacy: .public) (\(data.count) bytes)")
        } catch {
            logger.error("Couldn't push the learner profile to \(learner.ownPath, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    // MARK: Planning

    private func planFolders(snapshot: LocalSnapshot, listing: Listing, state: SyncState, report: inout SyncReport) async -> [FolderPlan] {
        let localFolders = Dictionary(snapshot.library.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plans: [FolderPlan] = []
        let ids = orderedUnion(snapshot.library.folders.map(\.id), listing.folderIDs, Array(state.folders.keys).sorted { $0.uuidString < $1.uuidString }, (listing.tombstones[.folder] ?? []).sorted { $0.uuidString < $1.uuidString })
        for id in ids {
            var plan = FolderPlan(id: id, local: localFolders[id])
            let base = state.folders[id]
            let path = SyncPaths.folder(id)
            if let file = listing.files[path] {
                guard file.isDownloaded else {
                    await remote.startDownloading(path)
                    report.waitingForDownload.insert(path)
                    logger.info("Folder \(id.uuidString, privacy: .public) waits for its server file to download")
                    continue
                }
                do {
                    plan.remote = try SyncCoding.decoder().decode(NotebookFolder.self, from: await remote.read(path))
                    if file.hasConflictVersions {
                        // A rename or move in a set-aside write is kept unless the current write changed it too.
                        let versions = try await remote.conflictVersions(of: path)
                        var conflicts: [String] = []
                        for data in versions {
                            guard let other = try? SyncCoding.decoder().decode(NotebookFolder.self, from: data), let current = plan.remote else { continue }
                            plan.remote = SyncMerge.mergeFolder(base: base, local: current, remote: other, conflicts: &conflicts)
                            plan.folded = true
                        }
                        report.conflicts += conflicts.map { "folder \(id.uuidString) set-aside write: \($0)" }
                        logger.notice("Folder \(id.uuidString, privacy: .public) had \(versions.count) simultaneous writes; folded them into the current one")
                        plan.resolveConflicts = true
                    }
                } catch {
                    report.failures.append("folder \(id.uuidString): \(error.localizedDescription)")
                    logger.error("Folder \(id.uuidString, privacy: .public) on the server couldn't be read; leaving it: \(String(reflecting: error), privacy: .public)")
                    continue
                }
            }
            if listing.isTombstoned(.folder, id) {
                if let mine = plan.local {
                    if let base, base == mine {
                        logger.info("Folder \(id.uuidString, privacy: .public) was deleted on another device; removing it here")
                        plan.merged = nil
                        plan.forgetBase = true
                        report.deletedHere.append(id)
                    } else {
                        logger.notice("Folder \(id.uuidString, privacy: .public) was deleted elsewhere but changed here; keeping it")
                        var conflicts: [String] = []
                        plan.merged = plan.remote.map { SyncMerge.mergeFolder(base: base, local: mine, remote: $0, conflicts: &conflicts) } ?? mine
                        report.conflicts += conflicts.map { "folder \(id.uuidString) \($0)" }
                        plan.upload = plan.merged != plan.remote
                        plan.removeTombstone = true
                    }
                } else {
                    plan.forgetBase = base != nil
                }
            } else {
                switch (plan.local, plan.remote) {
                case let (mine?, theirs?):
                    var conflicts: [String] = []
                    plan.merged = SyncMerge.mergeFolder(base: base, local: mine, remote: theirs, conflicts: &conflicts)
                    report.conflicts += conflicts.map { "folder \(id.uuidString) \($0)" }
                    plan.upload = plan.merged != theirs || plan.folded
                case let (mine?, nil):
                    plan.merged = mine
                    plan.upload = true
                case let (nil, theirs?):
                    if let base, base == theirs {
                        logger.info("Folder \(id.uuidString, privacy: .public) was deleted here; recording the delete on the server")
                        plan.writeTombstone = true
                        plan.forgetBase = true
                        report.deletedInCloud.append(id)
                    } else {
                        plan.merged = theirs
                    }
                case (nil, nil):
                    plan.forgetBase = base != nil
                }
            }
            plans.append(plan)
        }
        return plans
    }

    private func planNotebook(id: UUID, snapshot: LocalSnapshot, listing: Listing, state: SyncState, frozenID: UUID?, report: inout SyncReport) async -> NotebookPlan? {
        var plan = NotebookPlan(id: id, local: snapshot.library.notebooks.first { $0.id == id })
        plan.frozen = id == frozenID
        let base = state.notebooks[id]
        let tombstoned = listing.isTombstoned(.notebook, id)
        let documentPath = SyncPaths.notebook(id)
        do {
            if let file = listing.files[documentPath] {
                guard file.isDownloaded else {
                    await remote.startDownloading(documentPath)
                    report.waitingForDownload.insert(documentPath)
                    logger.info("Notebook \(id.uuidString, privacy: .public) waits for its server file to download")
                    return nil
                }
                let data: Data
                if let stamp = file.stamp, let cached = documentCache[documentPath], cached.stamp == stamp {
                    data = cached.data
                } else {
                    data = try await remote.read(documentPath)
                    if let stamp = file.stamp { documentCache[documentPath] = (stamp, data) }
                }
                do {
                    plan.remoteDocument = try SyncCoding.decoder().decode(RemoteNotebookDocument.self, from: data)
                } catch {
                    // Possibly written by a newer Etch; never overwritten by this one.
                    throw SyncError.unreadableRemote(path: documentPath, underlying: error)
                }
                if file.hasConflictVersions {
                    // A write set aside may hold a rename, a reorder, a new page or a page deletion the current one
                    // lacks; without folding it in, the other device's change would be undone.
                    let decoder = SyncCoding.decoder()
                    for version in try await remote.conflictVersions(of: documentPath) {
                        guard let other = try? decoder.decode(RemoteNotebookDocument.self, from: version), let current = plan.remoteDocument else {
                            logger.error("Notebook \(id.uuidString, privacy: .public) has a set-aside write that doesn't read; skipping it")
                            continue
                        }
                        let folded = SyncMerge.foldSetAside(other, into: current, base: base)
                        plan.remoteDocument = folded.document
                        plan.foldedSetAside = true
                        report.conflicts += folded.conflicts.map { "notebook \(id.uuidString) \($0)" }
                    }
                    logger.notice("Notebook \(id.uuidString, privacy: .public) metadata had simultaneous writes; folded them into the current one")
                    plan.resolvePaths.append(documentPath)
                }
            }
            if plan.local == nil, plan.remoteDocument == nil {
                plan.forgetBase = base != nil
                return plan
            }

            // Ink hashes for every page either side or the base knows.
            var pageIDs: [UUID] = []
            var seen: Set<UUID> = []
            for page in (plan.local?.pages ?? []) + (plan.remoteDocument?.notebook.pages ?? []) + (base?.notebook.pages ?? []) where seen.insert(page.id).inserted {
                pageIDs.append(page.id)
            }
            var waiting = false
            for pageID in pageIDs {
                let key = SyncState.drawingKey(id, pageID)
                let drawingBase = state.drawings[key]
                if let strokes = drawingBase?.strokes { plan.baseStrokes[pageID] = strokes }
                var hashes = DrawingHashes(base: drawingBase?.hash)
                // A notebook deleted here keeps its files on disk: their stamp is read so a pull may replace them, but
                // their ink isn't this side's, or it would come back over newer ink as a conflict.
                if let stamp = await local.drawingStamp(notebookID: id, pageID: pageID) {
                    plan.localStamps[pageID] = stamp
                    if plan.local != nil, let drawingBase, drawingBase.local == stamp {
                        hashes.local = drawingBase.hash
                    } else if plan.local != nil {
                        hashes.local = try await local.readDrawing(notebookID: id, pageID: pageID).map(SyncHash.of)
                    }
                }
                let path = SyncPaths.drawing(id, pageID)
                if let file = listing.files[path] {
                    guard file.isDownloaded else {
                        await remote.startDownloading(path)
                        report.waitingForDownload.insert(path)
                        waiting = true
                        continue
                    }
                    if let stamp = file.stamp, let drawingBase, drawingBase.remote == stamp {
                        hashes.remote = drawingBase.hash
                    } else {
                        hashes.remote = SyncHash.of(try await remote.read(path))
                    }
                    if let stamp = file.stamp { plan.remoteStamps[pageID] = stamp }
                    if file.hasConflictVersions {
                        plan.conflictVersions[pageID] = try await remote.conflictVersions(of: path)
                        plan.resolvePaths.append(path)
                    }
                }
                plan.hashes[pageID] = hashes
            }
            if waiting {
                logger.info("Notebook \(id.uuidString, privacy: .public) waits for page ink to download")
                return nil
            }

            let localUnchanged: Bool = {
                guard let base, let mine = plan.local else { return false }
                return SyncMerge.comparable(mine) == SyncMerge.comparable(base.notebook)
                    && mine.pages.allSatisfy { plan.hashes[$0.id]?.local == plan.hashes[$0.id]?.base }
            }()
            let remoteUnchanged: Bool = {
                guard let base, let theirs = plan.remoteDocument else { return false }
                return SyncMerge.comparable(theirs.notebook) == SyncMerge.comparable(base.notebook)
                    && Set(theirs.deletedIDs.keys) == Set(base.deletedIDs.keys)
                    && theirs.notebook.pages.allSatisfy { plan.hashes[$0.id]?.remote == plan.hashes[$0.id]?.base }
                    && plan.conflictVersions.isEmpty
            }()

            // The open notebook takes the cloud's pages and ink as they come: the editor follows the library, and ink
            // written under its pages reaches it as strokes (SyncLocal.writeDrawing). Only deleting it waits.
            if plan.frozen, tombstoned {
                logger.info("Open notebook \(id.uuidString, privacy: .public) was deleted on the server; holding it until a safe point")
                report.heldOpenNotebook = id
                return nil
            }

            if tombstoned {
                guard let mine = plan.local else {
                    plan.forgetBase = base != nil
                    return plan
                }
                if localUnchanged {
                    logger.info("Notebook \(id.uuidString, privacy: .public) \(mine.name, privacy: .private) was deleted on another device and is unchanged here; removing it from the library (its files stay on disk)")
                    plan.deleteHere = true
                    plan.forgetBase = true
                    report.deletedHere.append(id)
                    return plan
                }
                logger.notice("Notebook \(id.uuidString, privacy: .public) was deleted on another device but changed here; keeping it and bringing it back on the server")
                report.conflicts.append("notebook \(id.uuidString) deleted elsewhere, edited here: kept")
                plan.removeTombstone = true
            } else if plan.local == nil, base != nil {
                if remoteUnchanged {
                    logger.info("Notebook \(id.uuidString, privacy: .public) was deleted here; recording the delete on the server")
                    plan.writeTombstone = true
                    plan.forgetBase = true
                    report.deletedInCloud.append(id)
                    return plan
                }
                logger.notice("Notebook \(id.uuidString, privacy: .public) was deleted here but changed on the server; bringing it back")
                report.conflicts.append("notebook \(id.uuidString) deleted here, edited elsewhere: restored")
            }

            plan.mergesInk = mergesAllInk || plan.local?.isShared == true || plan.local?.sharedFrom != nil || plan.remoteDocument?.notebook.isShared == true
            var merge = SyncMerge.mergeNotebook(base: base, local: plan.local, remote: plan.remoteDocument, drawings: plan.hashes, now: clock(),
                                                mergesInk: plan.mergesInk)
            // A page changed on both sides that can't merge stroke by stroke becomes a copy page: that waits.
            if plan.frozen, !plan.mergesInk, !plan.conflictVersions.isEmpty || merge.drawingActions.values.contains(.conflict) {
                logger.info("Open notebook \(id.uuidString, privacy: .public) has a page changed on both sides; holding it until a safe point")
                report.heldOpenNotebook = id
                return nil
            }
            // Writes the server kept aside go on pages of their own, after the page they were for; on a shared page they
            // merge into it.
            for (pageID, versions) in plan.conflictVersions where plan.mergesInk {
                plan.versionMerges[pageID] = versions
                merge.drawingActions[pageID] = .merge
                merge.conflicts.append("page \(pageID.uuidString) had \(versions.count) simultaneous writes; merging their strokes")
            }
            for (pageID, versions) in plan.conflictVersions where !plan.mergesInk {
                // This iPad's ink counts as kept only if the page isn't about to be pulled over: a version that is
                // this iPad's own write, set aside by the server, would otherwise be deleted with nothing left of it.
                let keepsLocal = merge.drawingActions[pageID] != .pull
                var known: Set<String> = Set([keepsLocal ? plan.hashes[pageID]?.local : nil, plan.hashes[pageID]?.remote].compactMap { $0 })
                for data in versions where known.insert(SyncHash.of(data)).inserted {
                    guard let copyID = insertCopy(after: pageID, in: &merge.notebook) else { continue }
                    plan.versionCopies.append((copyID, data))
                    merge.conflicts.append("page \(pageID.uuidString) had a simultaneous server write; it is on new page \(copyID.uuidString)")
                }
            }
            report.conflicts += merge.conflicts.map { "notebook \(id.uuidString) \($0)" }
            plan.merge = merge

            let cloudAssets = Set(listing.assets[id] ?? [])
            let localAssets = plan.local == nil ? [] : try await local.assetNames(notebookID: id)
            plan.assetsToPush = localAssets.subtracting(cloudAssets).sorted()
            for name in cloudAssets.subtracting(localAssets).sorted() {
                let path = SyncPaths.asset(id, name)
                if listing.files[path]?.isDownloaded == true {
                    plan.assetsToPull.append(name)
                } else {
                    await remote.startDownloading(path)
                    report.waitingForDownload.insert(path)
                    waiting = true
                }
            }
            if waiting {
                logger.info("Notebook \(id.uuidString, privacy: .public) waits for \(cloudAssets.subtracting(localAssets).count) assets to download")
                return nil
            }
            logger.debug("Planned notebook \(id.uuidString, privacy: .public): \(merge.drawingActions.values.filter { $0 == .push }.count) pages up, \(merge.drawingActions.values.filter { $0 == .pull }.count) down, \(merge.conflictCopies.count) conflicts, \(plan.assetsToPush.count)/\(plan.assetsToPull.count) assets up/down")
            return plan
        } catch {
            report.failures.append("notebook \(id.uuidString): \(error.localizedDescription)")
            logger.error("Sync skipped notebook \(id.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    private func insertCopy(after pageID: UUID, in notebook: inout Notebook) -> UUID? {
        guard let index = notebook.pages.firstIndex(where: { $0.id == pageID }) else { return nil }
        let source = notebook.pages[index]
        let now = clock()
        let copy = NotePage(
            id: UUID(),
            title: source.title.hasSuffix(SyncMerge.conflictSuffix) ? source.title : source.title + SyncMerge.conflictSuffix,
            order: source.order,
            paper: source.paper,
            size: source.size,
            backgroundAsset: source.backgroundAsset,
            createdAt: now,
            updatedAt: now,
            images: source.images.map { PageImage(id: UUID(), filename: $0.filename, frame: $0.frame) }
        )
        notebook.pages.insert(copy, at: index + 1)
        for position in notebook.pages.indices {
            notebook.pages[position].order = position
            notebook.pages[position].title = SyncMerge.numberedTitle(notebook.pages[position].title, index: position)
        }
        return copy.id
    }

    // Moves notebooks out of folders deleted elsewhere and settles which Quick Notes is the one, across every merged
    // notebook at once.
    private func adjustAcrossLibrary(folderPlans: inout [FolderPlan], notebookPlans: inout [NotebookPlan], snapshot: LocalSnapshot, listing: Listing, frozenID: UUID?) {
        var deletedFolders: [UUID: UUID?] = [:]
        let surviving = Set(folderPlans.compactMap(\.merged?.id))
            .union(snapshot.library.folders.map(\.id).filter { id in !folderPlans.contains { $0.id == id } })
        for id in listing.tombstones[.folder] ?? [] where !surviving.contains(id) {
            let plan = folderPlans.first { $0.id == id }
            let parent = plan?.local?.parentID ?? plan?.remote?.parentID ?? snapshot.library.folders.first { $0.id == id }?.parentID
            deletedFolders.updateValue(parent, forKey: id)
        }
        for plan in folderPlans where plan.writeTombstone {
            deletedFolders.updateValue(plan.remote?.parentID, forKey: plan.id)
        }

        var notebooks = notebookPlans.compactMap { $0.merge?.notebook }
        var folders = folderPlans.compactMap(\.merged)
        let moved = SyncMerge.reparent(notebooks: &notebooks, folders: &folders, deletedFolders: deletedFolders)
        let frozen: Set<UUID> = frozenID.map { [$0] } ?? []
        var everyNotebook = notebooks + snapshot.library.notebooks.filter { mine in
            !notebookPlans.contains { $0.id == mine.id && ($0.merge != nil || $0.deleteHere) }
        }
        let unplanned = Set(everyNotebook.map(\.id)).subtracting(notebooks.map(\.id))
        let demoted = SyncMerge.normalizeQuickNotes(&everyNotebook, frozen: frozen.union(unplanned))
        for id in demoted {
            logger.notice("Notebook \(id.uuidString, privacy: .public) is a second Quick Notes from another iPad; it becomes an ordinary notebook")
        }
        let adjusted = Dictionary(everyNotebook.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in notebookPlans.indices {
            guard let id = notebookPlans[index].merge?.notebook.id, let notebook = adjusted[id],
                  moved.contains(id) || demoted.contains(id) else { continue }
            notebookPlans[index].merge?.notebook = notebook
        }
        let adjustedFolders = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in folderPlans.indices where moved.contains(folderPlans[index].id) {
            folderPlans[index].merged = adjustedFolders[folderPlans[index].id]
            folderPlans[index].upload = folderPlans[index].merged != folderPlans[index].remote
        }
    }

    // MARK: Writing

    private func exchangeFiles(
        _ plan: inout NotebookPlan,
        bases: inout [String: SyncState.Drawing],
        pulled: inout [(notebookID: UUID, pageID: UUID, hash: String, stamp: FileStamp)],
        touched: inout Set<UUID>,
        report: inout SyncReport
    ) async throws {
        guard let merge = plan.merge else { return }
        let id = plan.id
        for name in plan.assetsToPush {
            // One asset the server won't take (a PDF over its size limit) is reported and tried again next round;
            // it doesn't hold back the notebook's ink and pages.
            do {
                let data = try await local.readAsset(notebookID: id, filename: name)
                _ = try await remote.write(data, to: SyncPaths.asset(id, name))
                report.pushed += 1
                logger.info("Uploaded asset \(name, privacy: .public) of notebook \(id.uuidString, privacy: .public) (\(data.count) bytes)")
            } catch {
                logger.error("Couldn't upload asset \(name, privacy: .public) of notebook \(id.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
                report.failures.append("asset \(name) of notebook \(id.uuidString): \(error.localizedDescription)")
            }
        }
        for name in plan.assetsToPull {
            let data = try await remote.read(SyncPaths.asset(id, name))
            try await local.writeAsset(data, notebookID: id, filename: name)
            report.pulled += 1
            logger.info("Downloaded asset \(name, privacy: .public) of notebook \(id.uuidString, privacy: .public) (\(data.count) bytes)")
            touched.insert(id)
        }

        for page in merge.notebook.pages {
            let key = SyncState.drawingKey(id, page.id)
            let hashes = plan.hashes[page.id] ?? DrawingHashes()
            switch merge.drawingActions[page.id] ?? .none {
            case .none:
                if let hash = hashes.local, hashes.remote == hash {
                    var strokes = hashes.base == hash ? plan.baseStrokes[page.id] : nil
                    if plan.mergesInk, strokes == nil, let data = try? await local.readDrawing(notebookID: id, pageID: page.id) {
                        strokes = InkMerge.fingerprints(of: data)
                    }
                    bases[key] = SyncState.Drawing(hash: hash, local: plan.localStamps[page.id], remote: plan.remoteStamps[page.id], strokes: strokes)
                }
            case .push:
                // Stamped before reading: if the page is saved again mid-push, the next round sees a newer stamp.
                let stamp = await local.drawingStamp(notebookID: id, pageID: page.id)
                guard let data = try await local.readDrawing(notebookID: id, pageID: page.id) else { continue }
                let remoteStamp = try await remote.write(data, to: SyncPaths.drawing(id, page.id))
                bases[key] = SyncState.Drawing(hash: SyncHash.of(data), local: stamp, remote: remoteStamp,
                                               strokes: plan.mergesInk ? InkMerge.fingerprints(of: data) : nil)
                report.pushed += 1
                logger.info("Uploaded page \(page.id.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public) (\(data.count) bytes)")
            case .pull:
                let data = try await remote.read(SyncPaths.drawing(id, page.id))
                // Saved here since the plan read it (a save landing, or an editor flushing as it closes): the pull
                // would write over that ink. Left for the next round, which sees both sides changed and keeps both.
                guard await local.drawingStamp(notebookID: id, pageID: page.id) == plan.localStamps[page.id] else {
                    logger.notice("Page \(page.id.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public) was saved here while its cloud ink downloaded; not pulling over it")
                    continue
                }
                guard let stamp = try await local.writeDrawing(data, notebookID: id, pageID: page.id) else {
                    report.inkLeftForLater = true
                    continue
                }
                let hash = SyncHash.of(data)
                bases[key] = SyncState.Drawing(hash: hash, local: stamp, remote: plan.remoteStamps[page.id],
                                               strokes: plan.mergesInk ? InkMerge.fingerprints(of: data) : nil)
                pulled.append((id, page.id, hash, stamp))
                touched.insert(id)
                report.pulled += 1
                logger.info("Downloaded page \(page.id.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public) (\(data.count) bytes)")
            case .merge:
                try await mergeInk(&plan, pageID: page.id, bases: &bases, pulled: &pulled, touched: &touched, report: &report)
            case .conflict:
                guard let copyID = merge.conflictCopies[page.id] else { continue }
                let data = try await remote.read(SyncPaths.drawing(id, page.id))
                try await placeCopy(data, notebookID: id, copyID: copyID, bases: &bases, pulled: &pulled)
                plan.conflictPushes.append(page.id)
                touched.insert(id)
                logger.notice("Page \(page.id.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public) changed on both sides; the server's ink is on page \(copyID.uuidString, privacy: .public)")
            }
        }
        for copy in plan.versionCopies {
            try await placeCopy(copy.data, notebookID: id, copyID: copy.copyID, bases: &bases, pulled: &pulled)
            touched.insert(id)
        }
    }

    // Both people's strokes on a shared page, written here and to the server. A save here since the plan read the page
    // leaves it for the next round, which reads it again.
    private func mergeInk(_ plan: inout NotebookPlan, pageID: UUID, bases: inout [String: SyncState.Drawing],
                          pulled: inout [(notebookID: UUID, pageID: UUID, hash: String, stamp: FileStamp)],
                          touched: inout Set<UUID>, report: inout SyncReport) async throws {
        let id = plan.id
        let path = SyncPaths.drawing(id, pageID)
        let stamp = await local.drawingStamp(notebookID: id, pageID: pageID)
        let mine = try await local.readDrawing(notebookID: id, pageID: pageID).map { try PKDrawing(data: $0) } ?? PKDrawing()
        let theirs = plan.hashes[pageID]?.remote == nil ? PKDrawing() : try PKDrawing(data: await remote.read(path))
        let base = plan.baseStrokes[pageID]
        // A set-aside write lost a race to the current one, which was written without seeing it: what it holds is
        // added to the server's side, and nothing missing from it counts as erased. Merged against this device's base
        // one by one, a version missing a stroke this device had synced erased that stroke (the iPad's own write, set
        // aside, lost its newest stroke that way).
        var remoteSide = theirs
        for version in plan.versionMerges[pageID] ?? [] {
            guard let other = try? PKDrawing(data: version) else {
                logger.error("A set-aside write of page \(pageID.uuidString, privacy: .public) doesn't read as ink; skipping it")
                continue
            }
            remoteSide = InkMerge.adding(other, to: remoteSide)
        }
        let merged = InkMerge.merge(base: base, local: mine, remote: remoteSide)
        let data = merged.dataRepresentation()
        guard await local.drawingStamp(notebookID: id, pageID: pageID) == stamp else {
            logger.notice("Shared page \(pageID.uuidString, privacy: .public) was saved here while merging; merging it next round")
            return
        }
        guard let written = try await local.writeDrawing(data, notebookID: id, pageID: pageID) else {
            report.inkLeftForLater = true
            return
        }
        let remoteStamp = try await remote.write(data, to: path)
        let hash = SyncHash.of(data)
        bases[SyncState.drawingKey(id, pageID)] = SyncState.Drawing(hash: hash, local: written, remote: remoteStamp, strokes: InkMerge.fingerprints(of: merged))
        pulled.append((id, pageID, hash, written))
        touched.insert(id)
        report.pushed += 1
        report.pulled += 1
        logger.info("Merged shared page \(pageID.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public): \(mine.strokes.count) + \(theirs.strokes.count) strokes -> \(merged.strokes.count)")
    }

    private func placeCopy(_ data: Data, notebookID: UUID, copyID: UUID, bases: inout [String: SyncState.Drawing], pulled: inout [(notebookID: UUID, pageID: UUID, hash: String, stamp: FileStamp)]) async throws {
        let remoteStamp = try await remote.write(data, to: SyncPaths.drawing(notebookID, copyID))
        guard let stamp = try await local.writeDrawing(data, notebookID: notebookID, pageID: copyID) else {
            logger.error("Conflicted copy page \(copyID.uuidString, privacy: .public) couldn't be written here; it is on the server and comes down next time")
            return
        }
        let hash = SyncHash.of(data)
        bases[SyncState.drawingKey(notebookID, copyID)] = SyncState.Drawing(hash: hash, local: stamp, remote: remoteStamp)
        pulled.append((notebookID, copyID, hash, stamp))
    }

    private func mergedLibrary(snapshot: LocalSnapshot, folderPlans: [FolderPlan], notebookPlans: [NotebookPlan]) -> LibrarySnapshot {
        var library = snapshot.library
        for plan in folderPlans {
            if let folder = plan.merged {
                if let index = library.folders.firstIndex(where: { $0.id == plan.id }) {
                    library.folders[index] = folder
                } else {
                    library.folders.append(folder)
                }
            } else if plan.local != nil, plan.forgetBase {
                library.folders.removeAll { $0.id == plan.id }
            }
        }
        for plan in notebookPlans where !plan.failed {
            if plan.deleteHere {
                library.notebooks.removeAll { $0.id == plan.id }
            } else if let notebook = plan.merge?.notebook {
                if let index = library.notebooks.firstIndex(where: { $0.id == plan.id }) {
                    library.notebooks[index] = notebook
                } else {
                    library.notebooks.append(notebook)
                }
            }
        }
        return library
    }

    private func writeFolderMetadata(_ plan: FolderPlan, state: inout SyncState, report: inout SyncReport) async throws {
        let path = SyncPaths.folder(plan.id)
        if plan.upload, let folder = plan.merged {
            _ = try await remote.write(try SyncCoding.encoder().encode(folder), to: path)
            report.pushed += 1
            logger.info("Uploaded folder \(plan.id.uuidString, privacy: .public)")
        }
        if plan.writeTombstone {
            try await writeTombstone(.folder, plan.id)
        }
        if plan.removeTombstone {
            try await remote.removeTombstone(SyncPaths.tombstone(.folder, plan.id))
            logger.info("Removed the delete record of folder \(plan.id.uuidString, privacy: .public)")
        }
        if plan.resolveConflicts {
            try await remote.markConflictVersionsResolved(of: path)
        }
        if let folder = plan.merged {
            state.folders[plan.id] = folder
        } else if plan.forgetBase {
            state.folders[plan.id] = nil
        }
    }

    private func writeNotebookMetadata(_ plan: NotebookPlan, state: inout SyncState, bases: inout [String: SyncState.Drawing], report: inout SyncReport) async throws {
        let id = plan.id
        if let merge = plan.merge {
            let document = RemoteNotebookDocument(notebook: SyncMerge.uploadable(merge.notebook), deletedIDs: merge.deletedIDs, savedBy: deviceName)
            if plan.foldedSetAside || plan.remoteDocument?.notebook != document.notebook || plan.remoteDocument?.deletedIDs != document.deletedIDs {
                _ = try await remote.write(try SyncCoding.encoder().encode(document), to: SyncPaths.notebook(id))
                report.pushed += 1
                logger.info("Uploaded notebook \(id.uuidString, privacy: .public) with \(document.notebook.pages.count) pages and \(document.deletedIDs.count) delete records")
            }
            if plan.removeTombstone {
                try await remote.removeTombstone(SyncPaths.tombstone(.notebook, id))
                logger.info("Removed the delete record of notebook \(id.uuidString, privacy: .public)")
            }
            state.notebooks[id] = document
            // The conflicted copies are recorded on both sides now, so this iPad's ink can replace the cloud's.
            for pageID in plan.conflictPushes {
                let stamp = await local.drawingStamp(notebookID: id, pageID: pageID)
                guard let data = try await local.readDrawing(notebookID: id, pageID: pageID) else { continue }
                let remoteStamp = try await remote.write(data, to: SyncPaths.drawing(id, pageID))
                bases[SyncState.drawingKey(id, pageID)] = SyncState.Drawing(hash: SyncHash.of(data), local: stamp, remote: remoteStamp)
                report.pushed += 1
                logger.info("Uploaded this iPad's side of conflicted page \(pageID.uuidString, privacy: .public) of notebook \(id.uuidString, privacy: .public)")
            }
            for path in plan.resolvePaths {
                try await remote.markConflictVersionsResolved(of: path)
            }
        }
        if plan.writeTombstone {
            try await writeTombstone(.notebook, id)
        }
        if plan.forgetBase {
            state.notebooks[id] = nil
            let prefix = id.uuidString + "/"
            for key in state.drawings.keys where key.hasPrefix(prefix) { state.drawings[key] = nil }
        }
    }

    private func writeTombstone(_ kind: SyncTombstone.Kind, _ id: UUID) async throws {
        let tombstone = SyncTombstone(kind: kind, id: id, deletedAt: clock(), deletedBy: deviceName)
        _ = try await remote.write(try SyncCoding.encoder().encode(tombstone), to: SyncPaths.tombstone(kind, id))
        logger.info("Recorded on the server that \(kind.rawValue, privacy: .public) \(id.uuidString, privacy: .public) was deleted")
    }

    private func orderedUnion(_ lists: [UUID]...) -> [UUID] {
        var seen: Set<UUID> = []
        return lists.flatMap { $0 }.filter { seen.insert($0).inserted }
    }
}
