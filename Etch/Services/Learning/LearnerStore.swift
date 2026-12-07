import Foundation
import OSLog
import Synchronization

private let learnerLog = Logger(subsystem: "com.cadenwarren.etch", category: "learner")

// What sync needs of the learner profile: this device's file, and the others' as they come.
protocol LearnerSyncing: Sendable {
    var ownPath: String { get }
    func ownData() -> Data?
    func otherDevice(at path: String) -> String?
    func absorb(_ data: Data, from path: String)
}

extension LearnerStore: LearnerSyncing {}

// The learner profile on this iPad: its own part, which only it writes, and a copy of each other device's part, pulled
// by sync. Every device writes only learner/<its id>.json, so two iPads never write the same file and nothing
// conflicts; the profile the reader is told about is all the parts added up.
final class LearnerStore: Sendable {
    static let shared = LearnerStore(directory: defaultDirectory)

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Learner", isDirectory: true)
    }

    static let syncFolder = "learner"
    // A profile at its skill cap is tens of KB; anything far past that isn't one of ours.
    static let maximumFileBytes = 1_000_000

    struct Own: Codable, Equatable, Sendable {
        var device: String
        var profile: LearnerProfile
    }

    let directory: URL?
    private let state: Mutex<(own: Own, others: [String: LearnerProfile])>
    // Which files have changes not yet written. A write is queued only when none is waiting, and it writes the state as
    // it is when it runs, so a burst of changes costs one write per file, off the main thread.
    private let unsaved = Mutex<(own: Bool, others: Bool)>((false, false))
    private let writes = DispatchQueue(label: "com.cadenwarren.etch.learner-save", qos: .utility)
    private let clock: @Sendable () -> Date

    // A nil `directory` keeps everything in memory only (tests, previews).
    init(directory: URL?, clock: @escaping @Sendable () -> Date = { .now }) {
        self.directory = directory
        self.clock = clock
        let own = Self.load(Own.self, from: directory?.appendingPathComponent("self.json"))
            ?? Own(device: UUID().uuidString, profile: LearnerProfile())
        let others = Self.load([String: LearnerProfile].self, from: directory?.appendingPathComponent("others.json")) ?? [:]
        state = Mutex((own, others))
        learnerLog.info("Learner profile loaded: \(own.profile.skills.count) skills here, \(others.count) other devices, device \(own.device, privacy: .public)")
    }

    var device: String { state.withLock { $0.own.device } }
    var profile: LearnerProfile { state.withLock { LearnerProfile.merged([$0.own.profile] + $0.others.values.sorted { ($0.updatedAt ?? .distantPast) < ($1.updatedAt ?? .distantPast) }) } }
    var note: String { profile.note }

    func saw(_ skills: [String]) { change("saw", skills) { $0.saw(skills, at: $1) } }
    func explained(_ skills: [String]) { change("explained", skills) { $0.explained(skills, at: $1) } }
    func kept(_ skills: [String]) { change("kept", skills) { $0.kept(skills, at: $1) } }
    func erased(_ skills: [String]) { change("erased", skills) { $0.erased(skills, at: $1) } }

    private func change(_ what: String, _ skills: [String], _ apply: (inout LearnerProfile, Date) -> Void) {
        guard !skills.isEmpty else { return }
        let now = clock()
        let changed = state.withLock { state -> Bool in
            let before = state.own.profile
            apply(&state.own.profile, now)
            return state.own.profile != before
        }
        guard changed else { return }
        learnerLog.info("Learner \(what, privacy: .public): \(skills.joined(separator: ", "), privacy: .public)")
        save(own: true)
    }

    // MARK: Sync

    var ownPath: String { "\(Self.syncFolder)/\(device).json" }

    // This device's part as it goes to the server; the same profile always encodes to the same bytes.
    func ownData() -> Data? {
        let profile = state.withLock { $0.own.profile }
        do {
            return try Self.encoder.encode(profile)
        } catch {
            learnerLog.error("Couldn't encode this device's learner profile: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    // The device a synced path belongs to, or nil when it isn't another device's learner file.
    func otherDevice(at path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == Self.syncFolder, parts[1].hasSuffix(".json") else { return nil }
        let device = String(parts[1].dropLast(".json".count))
        return device.isEmpty || device == self.device ? nil : device
    }

    // Another device's part, pulled by sync.
    func absorb(_ data: Data, from path: String) {
        guard let device = otherDevice(at: path) else {
            learnerLog.notice("Not another device's learner file: \(path, privacy: .public)")
            return
        }
        guard data.count <= Self.maximumFileBytes else {
            learnerLog.error("Learner file \(path, privacy: .public) is \(data.count) bytes; ignoring it")
            return
        }
        let profile: LearnerProfile
        do {
            profile = try Self.decoder.decode(LearnerProfile.self, from: data)
        } catch {
            learnerLog.error("Couldn't decode learner file \(path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            return
        }
        guard profile.version == LearnerProfile.currentVersion else {
            learnerLog.notice("Learner file \(path, privacy: .public) is version \(profile.version); this build reads \(LearnerProfile.currentVersion)")
            return
        }
        state.withLock { $0.others[device] = profile }
        learnerLog.info("Took device \(device, privacy: .public)'s learner profile: \(profile.skills.count) skills")
        save(others: true)
    }

    // MARK: Persistence

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // Only the file that changed is written: this device's own part on a change, the others' on a sync.
    private func save(own: Bool = false, others: Bool = false) {
        guard let directory else { return }
        let idle = unsaved.withLock { pending -> Bool in
            let idle = !pending.own && !pending.others
            pending = (pending.own || own, pending.others || others)
            return idle
        }
        guard idle else { return }
        writes.async { [self] in
            let which = unsaved.withLock { pending in
                defer { pending = (false, false) }
                return pending
            }
            let (ownState, othersState) = state.withLock { ($0.own, $0.others) }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if which.own { try Self.encoder.encode(ownState).write(to: directory.appendingPathComponent("self.json"), options: [.atomic]) }
                if which.others { try Self.encoder.encode(othersState).write(to: directory.appendingPathComponent("others.json"), options: [.atomic]) }
                learnerLog.debug("Saved the learner profile (own \(which.own), others \(which.others)) to \(directory.path, privacy: .public)")
            } catch {
                learnerLog.error("Couldn't save the learner profile (own \(which.own), others \(which.others)) to \(directory.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
    }

    // Blocks until every change so far is on disk; for tests and for reading the files straight after a change.
    func flush() { writes.sync {} }

    private static func load<Value: Decodable>(_ type: Value.Type, from url: URL?) -> Value? {
        guard let url else { return nil }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= maximumFileBytes * 8 else {
                learnerLog.error("\(url.path, privacy: .public) is \(size) bytes; starting fresh")
                setAside(url)
                return nil
            }
            return try decoder.decode(type, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            learnerLog.info("No learner file yet at \(url.path, privacy: .public)")
            return nil
        } catch {
            // Moved aside rather than left to be written over by the fresh start; what synced is on the server anyway.
            learnerLog.error("Couldn't read \(url.path, privacy: .public); starting fresh: \(String(reflecting: error), privacy: .public)")
            setAside(url)
            return nil
        }
    }

    private static func setAside(_ url: URL) {
        let destination = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            learnerLog.error("Couldn't move \(url.path, privacy: .public) aside: \(String(reflecting: error), privacy: .public)")
        }
    }
}
