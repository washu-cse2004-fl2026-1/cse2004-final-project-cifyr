import Foundation
import OSLog
import Synchronization

private let settingsLog = Logger(subsystem: "com.cadenwarren.etch", category: "settings-sync")

// The settings that follow the account to every device (asked for on 2026-11-23): the writing hand, how math is worked
// out (engine, model, the Mac's address; never a key or token, which stay in this device's Keychain) and whether the
// ink guide is done. What's in hand right now (tool, color, width) and where the island sits stay with the device.
// Each device writes only settings/<its id>.json, every setting with when it last changed there, so no two devices
// write one file; the newest change of each setting wins everywhere.
final class SettingsSyncStore: Sendable {
    static let shared = SettingsSyncStore(defaults: .standard, device: LearnerStore.shared.device)
    static let syncFolder = "settings"
    static let boolKeys: Set<String> = ["hasCompletedInkGuide"]
    static let keys = [WritingHand.storageKey, MathEngine.storageKey, MathEngine.ollamaURLKey, MathEngine.ollamaModelKey,
                       MathEngine.geminiModelKey] + boolKeys.sorted()
    static let ownKey = "Etch.SyncedSettings"
    // What a fresh install sets by itself (MathEngine.adoptDefaults and the readers' defaults). Seen for the first time,
    // one of these counts as the oldest value, so a new device never overrides a choice made on another; any other
    // value was chosen, and counts from when it was first seen.
    static let installDefaults: [String: String] = [
        MathEngine.storageKey: MathEngine.ollama.rawValue,
        MathEngine.ollamaURLKey: MathEngine.defaultOllamaURL,
        MathEngine.ollamaModelKey: OllamaMathReader.defaultModel,
        MathEngine.geminiModelKey: GeminiMathReader.defaultModel,
        "hasCompletedInkGuide": "false",
    ]
    static let maximumFileBytes = 100_000

    struct Entry: Codable, Equatable, Sendable {
        var value: String
        var at: Date
    }

    struct File: Codable, Equatable, Sendable {
        var device: String
        var settings: [String: Entry]
    }

    let device: String
    // UserDefaults is safe to use from any thread; it just isn't marked Sendable.
    private nonisolated(unsafe) let defaults: UserDefaults
    private let own: Mutex<[String: Entry]>
    // Values from another device being written into UserDefaults on the main thread; until they land, the old value
    // still there isn't a change made here.
    private let arriving = Mutex<[String: String]>([:])
    private let now: @Sendable () -> Date
    private let applyOnMain: Bool

    init(defaults: UserDefaults, device: String, now: @escaping @Sendable () -> Date = { .now }, applyOnMain: Bool = true) {
        self.defaults = defaults
        self.device = device
        self.now = now
        self.applyOnMain = applyOnMain
        let saved = defaults.data(forKey: Self.ownKey).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        own = Mutex(saved)
    }

    var ownPath: String { "\(Self.syncFolder)/\(device).json" }

    private func current(_ key: String) -> String? {
        if Self.boolKeys.contains(key) { return defaults.object(forKey: key) == nil ? nil : (defaults.bool(forKey: key) ? "true" : "false") }
        return defaults.string(forKey: key)
    }

    // Stamps what changed here since last time; see `installDefaults` for a value seen the first time.
    private func refresh() -> [String: Entry] {
        let pending = arriving.withLock { $0 }
        return own.withLock { entries in
            var changed = false
            for key in Self.keys {
                guard let value = current(key) else { continue }
                if let entry = entries[key] {
                    guard entry.value != value, pending[key] != entry.value else { continue }
                    settingsLog.info("Setting \(key, privacy: .public) changed on this device")
                    entries[key] = Entry(value: value, at: now())
                } else {
                    entries[key] = Entry(value: value, at: Self.installDefaults[key] == value ? .distantPast : now())
                }
                changed = true
            }
            if changed, let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.ownKey) }
            return entries
        }
    }

    func ownData() -> Data? {
        let entries = refresh()
        guard !entries.isEmpty else { return nil }
        do {
            return try JSONEncoder().encode(File(device: device, settings: entries))
        } catch {
            settingsLog.error("Couldn't encode this device's settings for sync: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    func otherDevice(at path: String) -> String? {
        let parts = path.split(separator: "/")
        guard parts.count == 2, parts[0] == Self.syncFolder, parts[1].hasSuffix(".json") else { return nil }
        let device = String(parts[1].dropLast(".json".count))
        return device.isEmpty || device == self.device ? nil : device
    }

    // Takes each setting another device changed more recently than this one did.
    func absorb(_ data: Data, from path: String) {
        guard data.count <= Self.maximumFileBytes else {
            settingsLog.error("Settings at \(path, privacy: .public) are \(data.count) bytes; not ours, skipped")
            return
        }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            settingsLog.error("Settings at \(path, privacy: .public) didn't read: \(String(reflecting: error), privacy: .public)")
            return
        }
        refresh()
        var taken: [String: String] = [:]
        own.withLock { entries in
            for key in Self.keys {
                guard let theirs = file.settings[key] else { continue }
                if let mine = entries[key], mine.at >= theirs.at { continue }
                entries[key] = theirs
                if current(key) != theirs.value { taken[key] = theirs.value }
            }
            if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.ownKey) }
        }
        guard !taken.isEmpty else { return }
        settingsLog.info("Took \(taken.count) settings from device \(file.device, privacy: .public): \(taken.keys.sorted().joined(separator: ", "), privacy: .public)")
        arriving.withLock { $0.merge(taken) { $1 } }
        let landing = taken
        let apply: @Sendable () -> Void = { [self] in
            for (key, value) in landing {
                if Self.boolKeys.contains(key) { defaults.set(value == "true", forKey: key) } else { defaults.set(value, forKey: key) }
            }
            arriving.withLock { pending in for key in landing.keys { pending[key] = nil } }
        }
        // On the main thread, where the editor's @AppStorage watches these keys.
        if applyOnMain { DispatchQueue.main.async(execute: apply) } else { apply() }
    }
}

extension SettingsSyncStore: LearnerSyncing {}
