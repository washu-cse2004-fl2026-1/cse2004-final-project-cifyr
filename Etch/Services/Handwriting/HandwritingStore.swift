import OSLog
import PencilKit
import Synchronization

private let storeLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting")

// The device's learned hand: read once, kept in memory, saved as JSON in Application Support after each lesson.
// Learning runs off the main actor; reading `hand` is a lock and a copy, cheap enough for a tap. Sync carries each
// device's own hand as handwriting/<device>.json, and the hand that writes is every device's put together, so the
// phone writes typed text in the hand the iPad learned.
final class HandwritingStore: Sendable {
    static let shared = HandwritingStore(url: defaultURL, device: LearnerStore.shared.device)
    static let syncFolder = "handwriting"

    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Handwriting", isDirectory: true)
            .appendingPathComponent("profile.json")
    }

    // A profile at its caps is a few hundred KB; anything far past that isn't one of ours.
    static let maximumFileBytes = 4_000_000

    let url: URL?
    let device: String
    private let state: Mutex<HandwritingProfile>
    private let others: Mutex<[String: HandwritingProfile]>
    // All the hands put together, rebuilt after a lesson or a pull rather than on every tap, with the glyph shapes
    // worked out from them.
    private let combined = Mutex<(generation: Int, hand: (profile: HandwritingProfile, shapes: HandwritingShapeCache)?)>((0, nil))
    // Saves happen one at a time and always write the newest profile, so a slow save can't land after a newer one.
    private let saving = Mutex(())
    private let observer: HandwritingObserver

    // A saved hand was set aside at launch (an older version, or unreadable): pages already read for it are read again.
    let startedFresh: Bool
    // The file was there but couldn't be read (still locked before the first unlock, say): saving would replace it.
    private let readFailed: Bool

    // A nil `url` keeps the profile in memory only (tests, previews).
    init(url: URL?, device: String = UUID().uuidString, observeIdle: Duration = .seconds(4)) {
        self.url = url
        self.device = device
        let loaded = Self.load(from: url)
        state = Mutex(loaded.profile)
        others = Mutex(Self.loadOthers(from: url))
        startedFresh = loaded.outcome == .setAside
        readFailed = loaded.outcome == .readFailed
        observer = HandwritingObserver(idle: observeIdle)
    }

    enum LoadOutcome { case loaded, none, setAside, readFailed }

    // Every device's hand together: what writes typed text and answers.
    var profile: HandwritingProfile { combinedHand().profile }
    // What this device learned itself, the part it uploads.
    var ownProfile: HandwritingProfile { state.withLock { $0 } }
    var hand: HandwritingHand? {
        let combined = combinedHand()
        return HandwritingHand(combined.profile, shapes: combined.shapes)
    }

    private func combinedHand() -> (profile: HandwritingProfile, shapes: HandwritingShapeCache) {
        let current = combined.withLock { $0 }
        let generation = current.generation
        if let cached = current.hand { return cached }
        let own = ownProfile
        let theirs = others.withLock { $0 }.sorted { $0.key < $1.key }.map(\.value)
        let merged = (profile: HandwritingProfile.merged([own] + theirs), shapes: HandwritingShapeCache())
        // Kept only if nothing was learned or pulled meanwhile, or this older merge would hide it.
        combined.withLock { if $0.generation == generation { $0.hand = merged } }
        return merged
    }

    private func dropCombined() {
        combined.withLock { $0 = ($0.generation + 1, nil) }
    }

    @discardableResult
    func learn(_ lines: [HandwritingLine]) -> [HandwritingLearnReport] {
        guard !lines.isEmpty else { return [] }
        let reports = state.withLock { profile in lines.map { profile.learn($0) } }
        if reports.contains(where: { !$0.learned.isEmpty }) {
            dropCombined()
            save()
        }
        return reports
    }

    // Learns from ink whose text is known, off the main actor. Returns the task so tests can wait for it.
    @discardableResult
    func teach(strokes: [PKStroke], text: String, source: HandwritingLine.Source) -> Task<HandwritingLearnReport?, Never> {
        let inks = strokes.map(HandwritingInk.init)
        storeLog.info("Learning from \(inks.count) strokes labeled \(text, privacy: .private) (\(source.rawValue, privacy: .public))")
        return Task.detached(priority: .utility) { [self] in
            guard let line = HandwritingSegmenter.align(inks, text: text, source: source) else { return nil }
            return learn([line]).first
        }
    }

    // Plain writing, read by Vision once the writer pauses; only confident readings teach the hand.
    func observe(_ strokes: [PKStroke], pageID: UUID) {
        guard !strokes.isEmpty else { return }
        let inks = strokes.map(HandwritingInk.init)
        let observer = observer
        Task { await observer.add(inks, pageID: pageID, store: self) }
    }

    func reset() {
        storeLog.notice("Resetting the learned hand")
        state.withLock { $0 = HandwritingProfile() }
        others.withLock { $0 = [:] }
        dropCombined()
        save()
        saveOthers()
    }

    // MARK: Sync

    var ownPath: String { "\(Self.syncFolder)/\(device).json" }

    // Sorted keys, so an unchanged hand encodes to the same bytes and isn't uploaded again.
    func ownData() -> Data? {
        let own = ownProfile
        guard !own.isEmpty else { return nil }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(own)
        } catch {
            storeLog.error("Couldn't encode this device's hand for sync: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    func otherDevice(at path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == Self.syncFolder, parts[1].hasSuffix(".json") else { return nil }
        let device = String(parts[1].dropLast(".json".count))
        return device.isEmpty || device == self.device ? nil : device
    }

    func absorb(_ data: Data, from path: String) {
        guard let device = otherDevice(at: path) else {
            storeLog.notice("Not another device's hand: \(path, privacy: .public)")
            return
        }
        guard data.count <= Self.maximumFileBytes else {
            storeLog.error("Hand file \(path, privacy: .public) is \(data.count) bytes; ignoring it")
            return
        }
        let profile: HandwritingProfile
        do {
            profile = try JSONDecoder().decode(HandwritingProfile.self, from: data)
        } catch {
            storeLog.error("Couldn't decode hand file \(path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            return
        }
        guard profile.version == HandwritingProfile.currentVersion else {
            storeLog.notice("Hand file \(path, privacy: .public) is version \(profile.version); this build reads \(HandwritingProfile.currentVersion)")
            return
        }
        others.withLock { $0[device] = profile }
        dropCombined()
        storeLog.info("Took device \(device, privacy: .public)'s hand: \(profile.sampleCount) samples of \(profile.glyphCount) characters")
        saveOthers()
    }

    private static func othersURL(_ url: URL?) -> URL? {
        url?.deletingLastPathComponent().appendingPathComponent("others.json")
    }

    private func saveOthers() {
        guard let target = Self.othersURL(url) else { return }
        let snapshot = others.withLock { $0 }
        saving.withLock { _ in
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: target, options: [.atomic])
            } catch {
                storeLog.error("Couldn't save other devices' hands to \(target.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
    }

    private static func loadOthers(from url: URL?) -> [String: HandwritingProfile] {
        guard let target = othersURL(url), let data = try? Data(contentsOf: target) else { return [:] }
        do {
            return try JSONDecoder().decode([String: HandwritingProfile].self, from: data)
                .filter { $0.value.version == HandwritingProfile.currentVersion }
        } catch {
            storeLog.error("Couldn't read other devices' hands at \(target.path, privacy: .public); sync brings them again: \(String(reflecting: error), privacy: .public)")
            return [:]
        }
    }

    // MARK: Persistence

    private func save() {
        guard let url else { return }
        guard !readFailed else {
            storeLog.error("Not saving the learned hand: the one at \(url.path, privacy: .public) couldn't be read at launch, and this would replace it")
            return
        }
        saving.withLock { _ in
            // Only this device's own hand: others.json holds the rest, and load() reads this file back as the own hand.
            let profile = ownProfile
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(profile)
                try data.write(to: url, options: [.atomic])
                storeLog.debug("Saved the learned hand (\(profile.sampleCount) samples, \(data.count) bytes) to \(url.path, privacy: .public)")
            } catch {
                storeLog.error("Couldn't save the learned hand to \(url.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
    }

    private static func load(from url: URL?) -> (profile: HandwritingProfile, outcome: LoadOutcome) {
        guard let url else { return (HandwritingProfile(), .none) }
        let data: Data
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= maximumFileBytes else {
                storeLog.error("Learned hand at \(url.path, privacy: .public) is \(size) bytes, over the \(maximumFileBytes) cap; starting fresh")
                setAside(url, reason: "oversized")
                return (HandwritingProfile(), .setAside)
            }
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            storeLog.info("No learned hand yet at \(url.path, privacy: .public)")
            return (HandwritingProfile(), .none)
        } catch {
            storeLog.error("Couldn't read the learned hand at \(url.path, privacy: .public); leaving it as it is: \(String(reflecting: error), privacy: .public)")
            return (HandwritingProfile(), .readFailed)
        }
        do {
            let profile = try JSONDecoder().decode(HandwritingProfile.self, from: data)
            guard profile.version == HandwritingProfile.currentVersion else {
                storeLog.notice("Learned hand is version \(profile.version), this build reads \(HandwritingProfile.currentVersion); starting fresh")
                setAside(url, reason: "v\(profile.version)")
                return (HandwritingProfile(), .setAside)
            }
            storeLog.info("Loaded the learned hand: \(profile.sampleCount) samples of \(profile.glyphs.count) characters from \(profile.linesLearned) lines")
            return (profile, .loaded)
        } catch {
            storeLog.error("Couldn't decode the learned hand at \(url.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            setAside(url, reason: "unreadable")
            return (HandwritingProfile(), .setAside)
        }
    }

    // Kept beside the new one instead of overwritten, so a bad upgrade loses nothing.
    private static func setAside(_ url: URL, reason: String) {
        let destination = url.deletingPathExtension().appendingPathExtension("\(reason)-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            storeLog.error("Couldn't move \(url.path, privacy: .public) aside to \(destination.lastPathComponent, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }
}

// Collects plain writing per page and has Vision read it once the writer has paused, so reading never competes with
// a stroke in progress.
actor HandwritingObserver {
    static let batchLimit = 80
    // Vision reads a block of writing around the latest stroke, not the whole page.
    static let reach = CGSize(width: 900, height: 360)

    private let idle: Duration
    private var pending: [UUID: [HandwritingInk]] = [:]
    // Per page: writing on another page mustn't keep this one's batch from being read.
    private var generations: [UUID: Int] = [:]

    init(idle: Duration) { self.idle = idle }

    func add(_ inks: [HandwritingInk], pageID: UUID, store: HandwritingStore) {
        // Built apart and stored once: trimming `pending[pageID]` with an argument that read `pending` again was an
        // overlapping access, and the iPad aborted on it once a page held more than batchLimit strokes.
        var batch = pending[pageID, default: []] + inks
        if batch.count > Self.batchLimit { batch.removeFirst(batch.count - Self.batchLimit) }
        pending[pageID] = batch
        let mine = generations[pageID, default: 0] + 1
        generations[pageID] = mine
        Task {
            try? await Task.sleep(for: idle)
            await flush(pageID: pageID, generation: mine, store: store)
        }
    }

    func pendingCount(_ pageID: UUID) -> Int { pending[pageID]?.count ?? 0 }

    private func flush(pageID: UUID, generation mine: Int, store: HandwritingStore) async {
        guard mine == generations[pageID], let inks = pending.removeValue(forKey: pageID) else { return }
        let batch = Self.writing(in: inks)
        guard batch.count >= 3 else { return }
        let lines = await Task.detached(priority: .background) { HandwritingSegmenter.transcribe(batch) }.value
        guard !lines.isEmpty else { return }
        let reports = store.learn(lines)
        storeLog.info("Plain writing taught the hand \(reports.reduce(0) { $0 + $1.learned.count }) letters from \(lines.count) lines")
    }

    // Writing-sized strokes near the latest one: loops, long lines and underlines are gestures or rules, not letters.
    static func writing(in inks: [HandwritingInk]) -> [HandwritingInk] {
        guard let last = inks.last else { return [] }
        let center = CGPoint(x: last.bounds.midX, y: last.bounds.midY)
        let near = inks.filter { abs($0.bounds.midX - center.x) <= reach.width && abs($0.bounds.midY - center.y) <= reach.height }
        guard let height = HandwritingMath.median(near.map { max($0.bounds.height, 1) }) else { return [] }
        return near.filter { $0.bounds.height <= height * 3 && $0.bounds.width <= max(height * 5, 40) }
    }
}

extension HandwritingStore: LearnerSyncing {}
