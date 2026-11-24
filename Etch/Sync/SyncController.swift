import SwiftUI

// Sync with Etch's own server (cloud/worker), on while the writer is signed in to their Etch account, for a settings
// page to bind to: Text(sync.statusText); Button("Sync now") { sync.syncNow() }; sync.account for signing in and out.
// Rounds run at launch, on leaving and returning to the app, a few seconds after an edit, and while open whenever the
// server's library version (polled every 20 s, free) moves, with a full round every 10 minutes regardless. It replaced
// iCloud, which never synced on a device: the app is signed by a free team, which can't use iCloud.
@MainActor
final class SyncController: ObservableObject {
    static let enabledKey = "etch.sync.server"
    static let lastSyncedKey = "etch.sync.server.lastSyncedAt"

    enum Status: Equatable, Sendable {
        case off
        case waitingForLibrary
        case syncing
        case upToDate
        case waitingForDownloads(Int)
        // The open notebook changed on another iPad; it comes in when Etch is next left or reopened.
        case holdingOpenNotebook
        case noAccount
        case unavailable(String)
        case failed(String)
    }

    @Published var isEnabled: Bool {
        didSet { enabledChanged(from: oldValue) }
    }
    @Published private(set) var status: Status
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var lastError: String?
    // Conflicts from the most recent round that had any, as logged.
    @Published private(set) var lastConflicts: [String] = []

    // Sign Out is uploading this iPad's changes first.
    @Published private(set) var isSigningOut = false
    // An account switch that couldn't set the old library aside; sync stays off rather than merge the two.
    @Published private(set) var accountProblem: String?

    var isSyncing: Bool { status == .syncing }

    // This iPad keeps one library per account (AppStore and NoteRepository in the app). Nil: tests that don't sign in.
    struct AccountLibraries {
        var owner: @MainActor () async -> NoteRepository.Owner?
        var claim: @MainActor (NoteRepository.Owner) async -> Void
        var switchTo: @MainActor (NoteRepository.Owner) async throws -> Void
    }

    enum AccountChange: Equatable {
        // A library that never synced: its notebooks join the account.
        case claim
        case same
        // Another account's library: set aside, never merged.
        case switchLibrary
    }

    static func accountChange(owner: String?, signingIn: String) -> AccountChange {
        guard let owner else { return .claim }
        return owner == signingIn ? .same : .switchLibrary
    }

    enum SignOutResult: Equatable {
        case signedOut
        // The last upload didn't finish; signing out anyway leaves those changes on this iPad for the next sign-in.
        case notUploaded(String)
    }

    var statusText: String {
        switch status {
        case .off:
            "Off"
        case .waitingForLibrary:
            "Waiting for the library to open"
        case .syncing:
            "Syncing"
        case .upToDate:
            lastSyncedAt.map { "Up to date, last synced \($0.formatted(.relative(presentation: .named)))" } ?? "Up to date"
        case .waitingForDownloads(let count):
            "Waiting for \(count) \(count == 1 ? "file" : "files") to download"
        case .holdingOpenNotebook:
            "Synced. Changes to the open notebook arrive the next time you leave or open Etch."
        case .noAccount:
            "Sign in with Google to sync notebooks."
        case .unavailable(let reason):
            reason
        case .failed(let message):
            "Sync failed: \(message)"
        }
    }

    private let engine: SyncEngine?
    private let defaults: UserDefaults
    private let periodicInterval: Duration
    private let fullRoundInterval: TimeInterval
    private let editDelay: Duration
    private let libraryVersion: (@Sendable () async throws -> Int)?
    // The server's version when the last good round began; a poll that finds another one means another device wrote.
    private var syncedVersion: Int?
    private var editSync: Task<Void, Never>?
    private var firstUnsentEdit: Date?
    private let maxEditWait: Duration = .seconds(4)
    private let watchesICloud: Bool
    private let libraries: AccountLibraries?
    private let carriedFiles: [URL]
    // Notebooks shared with this account; nil in tests and builds without a server.
    let shared: SharedSync?
    private let logger = SyncLog.logger
    private var libraryLoaded = false
    private var running: Task<Void, Never>?
    private var pending: (safePoint: Bool, reason: String)?
    private var periodic: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var lastRoundStarted: Date?
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    // Nil in test runs. Signing in turns sync on; signing out turns it off.
    let account: EtchAccount?

    // `engine` nil: test runs, where syncing a throwaway library into the writer's iCloud must never happen.
    // `periodicInterval`: how often an open iPad asks whether the library moved. Each answer is a Worker request and
    // no R2 operation; a round (two list calls, plus the files that changed) runs only when it moved.
    init(engine: SyncEngine?, defaults: UserDefaults = .standard, periodicInterval: Duration = .seconds(20), watchesICloud: Bool = false,
         account: EtchAccount? = nil, libraryVersion: (@Sendable () async throws -> Int)? = nil,
         fullRoundInterval: TimeInterval = 10 * 60, editDelay: Duration = .seconds(8),
         libraries: AccountLibraries? = nil, carriedFiles: [URL] = [], shared: SharedSync? = nil) {
        self.shared = shared
        self.engine = engine
        self.account = account
        self.libraries = libraries
        self.carriedFiles = carriedFiles
        self.libraryVersion = libraryVersion
        self.fullRoundInterval = fullRoundInterval
        self.editDelay = editDelay
        self.defaults = defaults
        self.periodicInterval = periodicInterval
        self.watchesICloud = watchesICloud
        let enabled = defaults.bool(forKey: Self.enabledKey)
        isEnabled = enabled
        status = enabled ? .waitingForLibrary : .off
        lastSyncedAt = defaults.object(forKey: Self.lastSyncedKey) as? Date
        if enabled, engine == nil { status = .unavailable("Sync is off in test runs.") }
        account?.onChange = { [weak self] session in
            guard let self else { return }
            self.logger.notice("Etch account \(session == nil ? "signed out" : "signed in", privacy: .public); sync turns \(session == nil ? "off" : "on", privacy: .public)")
            guard let session else {
                self.isEnabled = false
                return
            }
            guard self.libraries != nil, self.libraryLoaded else {
                self.enableSync()
                return
            }
            Task { await self.signedIn(session) }
        }
        // A session saved earlier keeps sync on; none keeps it off, whatever was stored.
        if let account, (account.session != nil) != isEnabled { isEnabled = account.session != nil }
    }

    // The app's one controller, for pages presented outside the root view's environment (the settings sheet).
    private(set) static weak var current: SyncController?

    static func live(store: AppStore, repository: NoteRepository, isTestRun: Bool) -> SyncController {
        let controller = makeLive(store: store, repository: repository, isTestRun: isTestRun)
        current = controller
        return controller
    }

    private static func makeLive(store: AppStore, repository: NoteRepository, isTestRun: Bool) -> SyncController {
        let underXCTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isTestRun, !underXCTest else {
            SyncLog.logger.info("Sync disabled for this test run")
            return SyncController(engine: nil)
        }
        guard let url = (Bundle.main.object(forInfoDictionaryKey: "EtchSyncURL") as? String).flatMap(URL.init(string:)) else {
            SyncLog.logger.error("No EtchSyncURL in Info.plist; sync is off")
            return SyncController(engine: nil)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let stateURL = support.appendingPathComponent("EtchSync/state.json")
        let sharedStateURL = support.appendingPathComponent("EtchSync/shared-state.json")
        let remote = WorkerSyncRemote(baseURL: url) { EtchAccount.currentToken() }
        let appLocal = AppStoreSyncLocal(store: store, repository: repository)
        let engine = SyncEngine(
            local: ScopedSyncLocal(base: appLocal, sharedOnly: false),
            remote: remote,
            stateStore: SyncStateStore(url: stateURL),
            deviceName: UIDevice.current.name,
            learner: LearnerStore.shared,
            handwriting: HandwritingStore.shared,
            settings: SettingsSyncStore.shared,
            // One person's devices edit a page together the way people do in a shared notebook: stroke by stroke.
            mergesAllInk: true
        )
        let cache = SharedInboxCache()
        let sharedEngine = SyncEngine(
            local: ScopedSyncLocal(base: appLocal, sharedOnly: true, origins: { await cache.origins }),
            remote: WorkerSyncRemote(baseURL: url, scope: .shared({ await cache.entries })) { EtchAccount.currentToken() },
            stateStore: SyncStateStore(url: sharedStateURL),
            deviceName: UIDevice.current.name,
            mergesAllInk: true
        )
        let shared = SharedSync(client: remote, engine: sharedEngine, cache: cache,
                                reconcile: { await store.reconcileShared($0) }, hasSharedNotebooks: { store.hasSharedNotebooks })
        let libraries = AccountLibraries(
            owner: { await store.libraryOwner() },
            claim: { owner in
                // The account's own notebooks on the server: this device joins them rather than starting the account.
                let joining = await (try? remote.listFiles())?.keys.contains { $0.hasPrefix("notebooks/") && $0.hasSuffix("/notebook.json") } ?? false
                await store.claimLibrary(for: owner, joiningExisting: joining)
            },
            switchTo: { try await store.switchAccountLibrary(to: $0, carrying: [stateURL, sharedStateURL]) }
        )
        let controller = SyncController(engine: engine, account: EtchAccount(), libraryVersion: { try await remote.libraryVersion() },
                                        libraries: libraries, carriedFiles: [stateURL, sharedStateURL], shared: shared)
        store.onLocalChange = { [weak controller] in controller?.localChanged() }
        store.onPeerSaved = { [weak controller] in controller?.peerSaved() }
        return controller
    }

    // An edit was saved: it goes up once the writer pauses, so a burst of strokes is one round, not one each. Someone
    // writing without a pause still sends within `maxEditWait` of the first edit: waiting for the pause, nothing went
    // up while they wrote, and the other devices saw nothing until they stopped (found in review, 2026-11-23).
    func localChanged(now: Date = .now) {
        guard isEnabled, engine != nil, libraryLoaded else { return }
        let first = firstUnsentEdit ?? now
        firstUnsentEdit = first
        let wait = Self.editWait(editDelay: editDelay, maxEditWait: maxEditWait, waited: now.timeIntervalSince(first))
        editSync?.cancel()
        editSync = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.firstUnsentEdit = nil
            self.requestSync("edited", safePoint: false)
        }
    }

    nonisolated static func editWait(editDelay: Duration, maxEditWait: Duration, waited: TimeInterval) -> Duration {
        let left = maxEditWait - .milliseconds(Int(waited * 1000))
        return max(.zero, min(editDelay, left))
    }

    func syncNow() {
        requestSync("asked from settings", safePoint: false)
    }

    // A device put changes to the open notebook on the server and the worker told its room: fetched now, not at the
    // next poll.
    func peerSaved() {
        guard isEnabled, engine != nil, libraryLoaded else { return }
        requestSync("another device saved", safePoint: false)
    }

    // Signed in again after the server refused the old session: sync was on all along, so it just goes now.
    private func enableSync() {
        if isEnabled, status == .noAccount { syncNow() }
        isEnabled = true
    }

    // Sync starts only once the library is the signed-in account's own.
    private func signedIn(_ session: EtchSession) async {
        guard let libraries else {
            enableSync()
            return
        }
        let owner = await libraries.owner()
        let signingIn = NoteRepository.Owner(userID: session.userID, email: session.email)
        switch Self.accountChange(owner: owner?.userID, signingIn: session.userID) {
        case .claim:
            logger.notice("Library had no account; it now syncs with the one signed in")
            await libraries.claim(signingIn)
        case .same:
            break
        case .switchLibrary:
            logger.notice("Another account signed in; setting this library aside instead of merging it")
            isEnabled = false
            while let current = running { await current.value }
            do {
                try await libraries.switchTo(signingIn)
                accountProblem = nil
            } catch {
                logger.error("Couldn't switch to the new account's library; sync stays off: \(String(reflecting: error), privacy: .public)")
                accountProblem = "Couldn't open this account's notebooks (\(error.localizedDescription)). Sync is off so the two accounts' notebooks don't mix."
                return
            }
        }
        enableSync()
    }

    // Uploads what this iPad has before the session goes, so nothing waits on an iPad that's no longer signed in.
    @discardableResult
    func signOut(force: Bool = false) async -> SignOutResult {
        guard let account else { return .signedOut }
        if !force, isEnabled, libraryLoaded, let engine {
            isSigningOut = true
            defer { isSigningOut = false }
            editSync?.cancel()
            while let current = running { await current.value }
            logger.info("Uploading before signing out")
            let round = Task { try await engine.run(safePoint: true) }
            running = Task { _ = try? await round.value }
            status = .syncing
            defer { running = nil }
            do {
                var report = try await round.value
                // Edited while it ran: once more picks those up.
                if !report.skippedWhileEditing.isEmpty { report = try await engine.run(safePoint: true) }
                if let shared, let sharedReport = await shared.run(safePoint: true) { report.failures += sharedReport.failures }
                lastSyncedAt = report.finishedAt
                defaults.set(report.finishedAt, forKey: Self.lastSyncedKey)
                guard report.failures.isEmpty, report.waitingForDownload.isEmpty, report.skippedWhileEditing.isEmpty else {
                    let why = report.failures.first ?? "some changes are still on their way"
                    logger.error("Not signing out yet: the last upload didn't finish: \(why, privacy: .public)")
                    status = .failed(why)
                    return .notUploaded(why)
                }
                status = .upToDate
            } catch {
                logger.error("Not signing out yet: the last upload failed: \(String(reflecting: error), privacy: .public)")
                status = .failed(error.localizedDescription)
                return .notUploaded(error.localizedDescription)
            }
        }
        account.signOut()
        return .signedOut
    }

    func libraryDidLoad() {
        libraryLoaded = true
        // A library from before accounts were recorded, or a switch cut short by a quit: settled before any round.
        if let session = account?.session, libraries != nil {
            Task { await self.signedIn(session) }
            return
        }
        guard isEnabled else { return }
        startWatching()
        startPeriodic()
        requestSync("launch", safePoint: true)
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        guard isEnabled, engine != nil else { return }
        switch phase {
        case .active:
            startPeriodic()
            // Launch already ran a round a moment ago.
            if let lastRoundStarted, Date.now.timeIntervalSince(lastRoundStarted) < 3 { return }
            requestSync("returned to the app", safePoint: true)
        case .background:
            periodic?.cancel()
            periodic = nil
            guard libraryLoaded else { return }
            if backgroundTask == .invalid {
                backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Etch sync") { [weak self] in
                    MainActor.assumeIsolated {
                        self?.logger.error("Ran out of background time during a sync; it finishes next launch")
                        self?.endBackgroundTask()
                    }
                }
            }
            requestSync("left the app", safePoint: true)
        default:
            break
        }
    }

    private func enabledChanged(from oldValue: Bool) {
        guard oldValue != isEnabled else { return }
        defaults.set(isEnabled, forKey: Self.enabledKey)
        logger.notice("Sync turned \(self.isEnabled ? "on" : "off", privacy: .public)")
        if isEnabled {
            guard engine != nil else {
                status = .unavailable("Sync is off in test runs.")
                return
            }
            status = libraryLoaded ? .syncing : .waitingForLibrary
            startWatching()
            startPeriodic()
            // The first round on: everything here goes up and merges with whatever the server already has.
            requestSync("turned on", safePoint: false)
        } else {
            stopWatching()
            periodic?.cancel()
            periodic = nil
            retry?.cancel()
            retry = nil
            pending = nil
            status = .off
        }
    }

    private func requestSync(_ reason: String, safePoint: Bool) {
        guard isEnabled, let engine else { return }
        guard libraryLoaded else {
            status = .waitingForLibrary
            logger.debug("Sync for \(reason, privacy: .public) waits for the library to load")
            return
        }
        if running != nil {
            pending = (safePoint || pending?.safePoint == true, reason)
            logger.debug("Sync for \(reason, privacy: .public) queued behind the running round")
            return
        }
        running = Task { [weak self] in
            await self?.runRounds(first: (safePoint, reason), engine: engine)
        }
    }

    private func runRounds(first: (safePoint: Bool, reason: String), engine: SyncEngine) async {
        var next: (safePoint: Bool, reason: String)? = first
        while let round = next, isEnabled {
            await runRound(engine: engine, safePoint: round.safePoint, reason: round.reason)
            next = pending
            pending = nil
        }
        running = nil
        endBackgroundTask()
    }

    private func runRound(engine: SyncEngine, safePoint: Bool, reason: String) async {
        lastRoundStarted = .now
        // Read before the round, so a write another device makes during it still shows as a change afterwards.
        let startVersion = try? await libraryVersion?()
        status = .syncing
        logger.info("Sync round for \(reason, privacy: .public), safe point \(safePoint)")
        EventLog.shared.record("sync.start", ["reason": reason, "safePoint": safePoint])
        let roundStarted = Date()
        do {
            var report = try await engine.run(safePoint: safePoint)
            if let shared, let sharedReport = await shared.run(safePoint: safePoint) {
                report.conflicts += sharedReport.conflicts
                report.failures += sharedReport.failures.map { "shared: \($0)" }
                report.skippedWhileEditing.formUnion(sharedReport.skippedWhileEditing)
                if report.heldOpenNotebook == nil { report.heldOpenNotebook = sharedReport.heldOpenNotebook }
            }
            // Also after a failure: a lasting one (a full bucket, an unreadable notebook) would otherwise start a round
            // at every poll. Edits and the periodic full round still retry it.
            syncedVersion = startVersion
            EventLog.shared.record("sync.end", ["reason": reason, "pushed": report.pushed, "pulled": report.pulled, "conflicts": report.conflicts,
                                                "failures": report.failures, "waiting": report.waitingForDownload.count,
                                                "skipped": report.skippedWhileEditing.count, "inkLeftForLater": report.inkLeftForLater,
                                                "held": report.heldOpenNotebook?.uuidString ?? "", "seconds": Date().timeIntervalSince(roundStarted)])
            await account?.renewIfNeeded()
            lastSyncedAt = report.finishedAt
            defaults.set(report.finishedAt, forKey: Self.lastSyncedKey)
            if !report.conflicts.isEmpty { lastConflicts = report.conflicts }
            if let failure = report.failures.first {
                status = .failed(failure)
                lastError = report.failures.joined(separator: "\n")
            } else if !report.waitingForDownload.isEmpty {
                status = .waitingForDownloads(report.waitingForDownload.count)
                lastError = nil
                scheduleRetry(after: .seconds(20), reason: "downloads pending")
            } else if report.heldOpenNotebook != nil {
                status = .holdingOpenNotebook
                lastError = nil
            } else {
                status = .upToDate
                lastError = nil
            }
            if !report.skippedWhileEditing.isEmpty {
                scheduleRetry(after: .seconds(10), reason: "edited while syncing")
            }
            if report.inkLeftForLater {
                scheduleRetry(after: .seconds(3), reason: "cloud ink waited for a page to save")
            }
        } catch SyncError.noAccount, WorkerSyncRemote.Failure.signedOut {
            status = .noAccount
            lastError = SyncError.noAccount.localizedDescription
            account?.sessionRejected()
        } catch SyncError.iCloudUnavailable(let reason) {
            status = .unavailable(reason)
            lastError = reason
        } catch {
            syncedVersion = startVersion
            EventLog.shared.record("sync.error", ["reason": reason, "message": error.localizedDescription, "detail": String(reflecting: error).prefix(1000).description])
            logger.error("Sync round for \(reason, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
            status = .failed(error.localizedDescription)
            lastError = error.localizedDescription
        }
    }

    private func scheduleRetry(after delay: Duration, reason: String) {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.requestSync(reason, safePoint: false)
        }
    }

    // Asks the server whether the library moved since the last good round; a full round runs every so often anyway.
    private func pollForChanges() async {
        guard isEnabled, running == nil else { return }
        if lastRoundStarted.map({ Date.now.timeIntervalSince($0) >= fullRoundInterval }) ?? true {
            requestSync("full round due", safePoint: false)
            return
        }
        if let shared, await shared.versionMoved() {
            logger.info("A library a shared notebook lives in moved; syncing")
            requestSync("shared notebook changed elsewhere", safePoint: false)
            return
        }
        guard let libraryVersion else { return }
        do {
            let version = try await libraryVersion()
            guard version != syncedVersion else { return }
            logger.info("The server's library moved (\(self.syncedVersion.map(String.init) ?? "unknown", privacy: .public) to \(version)); syncing")
            requestSync("library changed elsewhere", safePoint: false)
        } catch {
            logger.notice("Couldn't ask the server whether the library changed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func startPeriodic() {
        guard periodic == nil, engine != nil, isEnabled else { return }
        periodic = Task { [weak self, periodicInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: periodicInterval)
                guard !Task.isCancelled, let self else { return }
                await self.pollForChanges()
            }
        }
    }

    // iCloud tells the app about changed files through a metadata query; the account change notice covers signing
    // in or out while Etch runs.
    private func startWatching() {
        guard watchesICloud, query == nil else { return }
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDataScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSMetadataQueryDidUpdate, object: query, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logger.debug("iCloud reported changed files")
                self?.scheduleRetry(after: .seconds(5), reason: "iCloud files changed")
            }
        })
        observers.append(center.addObserver(forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logger.notice("iCloud account changed")
                self?.scheduleRetry(after: .seconds(2), reason: "iCloud account changed")
            }
        })
        if !query.start() {
            logger.error("The iCloud metadata query didn't start; sync still runs on launch, app switches and every \(String(describing: self.periodicInterval), privacy: .public)")
        }
        self.query = query
    }

    private func stopWatching() {
        query?.stop()
        query = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
