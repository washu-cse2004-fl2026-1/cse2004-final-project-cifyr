import Foundation
import Testing
@testable import Etch

// Asked for on 2026-11-23: the general settings follow the account (writing hand, how math is worked out, the guide
// done); the tool, color and width in hand don't.
struct SettingsSyncTests {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    // Each test device's own Keychain items, so nothing here touches the app's saved keys.
    private static func testSecrets() -> [String: MathKeyStore] {
        let suffix = UUID().uuidString
        return Dictionary(uniqueKeysWithValues: SettingsSyncStore.secretKeys.map {
            ($0, MathKeyStore(service: "com.cadenwarren.etch.settings-sync-tests.\($0).\(suffix)"))
        })
    }

    private func device(_ name: String, clock: Clock, secrets: [String: MathKeyStore] = testSecrets()) -> (SettingsSyncStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "EtchSettingsSync-\(name)-\(UUID().uuidString)")!
        return (SettingsSyncStore(defaults: defaults, device: name, secrets: secrets, now: { clock.now }, applyOnMain: false), defaults)
    }

    private func exchange(_ from: SettingsSyncStore, to: SettingsSyncStore) throws {
        to.absorb(try #require(from.ownData()), from: from.ownPath)
    }

    @Test func aSettingChangedOnOneDeviceReachesTheOther() throws {
        let clock = Clock()
        let (ipad, ipadDefaults) = device("ipad", clock: clock)
        let (phone, phoneDefaults) = device("phone", clock: clock)
        ipadDefaults.set(WritingHand.right.rawValue, forKey: WritingHand.storageKey)
        phoneDefaults.set(WritingHand.right.rawValue, forKey: WritingHand.storageKey)
        _ = ipad.ownData()
        _ = phone.ownData()

        clock.now += 60
        ipadDefaults.set(WritingHand.left.rawValue, forKey: WritingHand.storageKey)
        ipadDefaults.set(true, forKey: "hasCompletedInkGuide")
        try exchange(ipad, to: phone)
        #expect(phoneDefaults.string(forKey: WritingHand.storageKey) == WritingHand.left.rawValue)
        #expect(phoneDefaults.bool(forKey: "hasCompletedInkGuide"))

        // Taken, not changed here: the phone's file doesn't claim the change as its own, newer one.
        try exchange(phone, to: ipad)
        #expect(ipadDefaults.string(forKey: WritingHand.storageKey) == WritingHand.left.rawValue)
    }

    // The iPad chose Gemini before settings synced at all; a phone installed later starts on Ollama by itself.
    @Test func aNewDevicesDefaultsDontOverrideWhatWasChosen() throws {
        let clock = Clock()
        let (ipad, ipadDefaults) = device("ipad", clock: clock)
        ipadDefaults.set(MathEngine.gemini.rawValue, forKey: MathEngine.storageKey)
        ipadDefaults.set(WritingHand.left.rawValue, forKey: WritingHand.storageKey)
        _ = ipad.ownData()

        clock.now += 3_600
        let (phone, phoneDefaults) = device("phone", clock: clock)
        phoneDefaults.set(MathEngine.ollama.rawValue, forKey: MathEngine.storageKey)
        try exchange(phone, to: ipad)
        #expect(ipadDefaults.string(forKey: MathEngine.storageKey) == MathEngine.gemini.rawValue, "the phone only ever had its default")
        try exchange(ipad, to: phone)
        #expect(phoneDefaults.string(forKey: MathEngine.storageKey) == MathEngine.gemini.rawValue)
        #expect(phoneDefaults.string(forKey: WritingHand.storageKey) == WritingHand.left.rawValue)
    }

    @Test func theNewerOfTwoChangesWins() throws {
        let clock = Clock()
        let (ipad, ipadDefaults) = device("ipad", clock: clock)
        let (phone, phoneDefaults) = device("phone", clock: clock)
        for defaults in [ipadDefaults, phoneDefaults] { defaults.set(WritingHand.right.rawValue, forKey: WritingHand.storageKey) }
        _ = ipad.ownData()
        _ = phone.ownData()
        clock.now += 10
        ipadDefaults.set(WritingHand.left.rawValue, forKey: WritingHand.storageKey)
        _ = ipad.ownData()
        clock.now += 10
        phoneDefaults.set(WritingHand.right.rawValue, forKey: WritingHand.storageKey)
        phoneDefaults.set(WritingHand.left.rawValue, forKey: WritingHand.storageKey)
        phoneDefaults.set(WritingHand.right.rawValue, forKey: WritingHand.storageKey)
        _ = phone.ownData()
        try exchange(ipad, to: phone)
        #expect(phoneDefaults.string(forKey: WritingHand.storageKey) == WritingHand.left.rawValue, "the phone never changed it from what it had")
    }

    @Test func onlyTheSettingsFolderIsAnotherDevicesAndOnlyNamedSettingsTravel() throws {
        let clock = Clock()
        let (store, defaults) = device("ipad", clock: clock)
        #expect(store.otherDevice(at: "settings/phone.json") == "phone")
        #expect(store.otherDevice(at: "settings/ipad.json") == nil)
        #expect(store.otherDevice(at: "handwriting/phone.json") == nil)
        defaults.set("https://mac.example.ts.net", forKey: MathEngine.ollamaURLKey)
        let file = try JSONDecoder().decode(SettingsSyncStore.File.self, from: #require(store.ownData()))
        #expect(Set(file.settings.keys).isSubset(of: Set(SettingsSyncStore.keys + SettingsSyncStore.secretKeys)))
        #expect(!SettingsSyncStore.keys.contains { $0.lowercased().contains("key") && $0 != MathEngine.storageKey },
                "secrets go only through the Keychain, never as a UserDefaults setting")
    }
}

// Asked for on 2026-11-23: the Anthropic key, the Ollama token and the Gemini key follow the account too, saved into each
// device's own Keychain. Each test device has Keychain items of its own, removed when the test ends.
struct SettingsSecretSyncTests {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private struct Device {
        let store: SettingsSyncStore
        let defaults: UserDefaults
        let secrets: [String: MathKeyStore]

        func secret(_ key: String) throws -> String? { try secrets[key]?.load() }
        func save(_ key: String, _ value: String) throws { try #require(secrets[key]).save(value) }
        func remove(_ key: String) throws { try #require(secrets[key]).delete() }
        func cleanUp() { for store in secrets.values { try? store.delete() } }
    }

    private func device(_ name: String, clock: Clock) -> Device {
        let suffix = UUID().uuidString
        let secrets = Dictionary(uniqueKeysWithValues: SettingsSyncStore.secretKeys.map {
            ($0, MathKeyStore(service: "com.cadenwarren.etch.settings-secret-tests.\(name).\($0).\(suffix)"))
        })
        let defaults = UserDefaults(suiteName: "EtchSecretSync-\(name)-\(suffix)")!
        let store = SettingsSyncStore(defaults: defaults, device: name, secrets: secrets, now: { clock.now }, applyOnMain: false)
        return Device(store: store, defaults: defaults, secrets: secrets)
    }

    private func exchange(_ from: Device, to: Device) throws {
        to.store.absorb(try #require(from.store.ownData()), from: from.store.ownPath)
    }

    @Test func aKeySavedOnOneDeviceIsSavedOnTheOther() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock), phone = device("phone", clock: clock)
        defer { ipad.cleanUp(); phone.cleanUp() }
        _ = ipad.store.ownData()
        _ = phone.store.ownData()

        clock.now += 60
        try ipad.save("anthropicKey", "sk-ant-test-one")
        try ipad.save("ollamaToken", "tunnel-token-one")
        try ipad.save("geminiKey", "gemini-key-one")
        try exchange(ipad, to: phone)
        #expect(try phone.secret("anthropicKey") == "sk-ant-test-one")
        #expect(try phone.secret("ollamaToken") == "tunnel-token-one")
        #expect(try phone.secret("geminiKey") == "gemini-key-one")

        // Taken, not changed here: the phone's file carries the iPad's time, so it doesn't win anything back.
        let file = try JSONDecoder().decode(SettingsSyncStore.File.self, from: #require(phone.store.ownData()))
        #expect(file.settings["anthropicKey"]?.at == clock.now)
        try exchange(phone, to: ipad)
        #expect(try ipad.secret("anthropicKey") == "sk-ant-test-one")
    }

    @Test func aRemovedKeyIsRemovedEverywhere() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock), phone = device("phone", clock: clock)
        defer { ipad.cleanUp(); phone.cleanUp() }
        try ipad.save("geminiKey", "gemini-key-one")
        _ = ipad.store.ownData()
        try exchange(ipad, to: phone)
        #expect(try phone.secret("geminiKey") == "gemini-key-one")

        clock.now += 60
        try ipad.remove("geminiKey")
        try exchange(ipad, to: phone)
        #expect(try phone.secret("geminiKey") == nil, "a removal is a change too")
        let file = try JSONDecoder().decode(SettingsSyncStore.File.self, from: #require(ipad.store.ownData()))
        #expect(file.settings["geminiKey"]?.value == "", "sent as removed")
    }

    // The iPad had its key before secrets synced; a phone set up later has none, and that's its install default.
    @Test func aNewDeviceWithNoKeysRemovesNothingElsewhere() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock)
        defer { ipad.cleanUp() }
        try ipad.save("anthropicKey", "sk-ant-test-one")
        _ = ipad.store.ownData()

        clock.now += 3_600
        let phone = device("phone", clock: clock)
        defer { phone.cleanUp() }
        try exchange(phone, to: ipad)
        #expect(try ipad.secret("anthropicKey") == "sk-ant-test-one", "the phone never had one; that isn't a removal")
        try exchange(ipad, to: phone)
        #expect(try phone.secret("anthropicKey") == "sk-ant-test-one")
    }

    @Test func theNewerOfTwoSecretsWins() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock), phone = device("phone", clock: clock)
        defer { ipad.cleanUp(); phone.cleanUp() }
        _ = ipad.store.ownData()
        _ = phone.store.ownData()
        clock.now += 10
        try ipad.save("ollamaToken", "older-token")
        _ = ipad.store.ownData()
        clock.now += 10
        try phone.save("ollamaToken", "newer-token")
        _ = phone.store.ownData()

        try exchange(ipad, to: phone)
        #expect(try phone.secret("ollamaToken") == "newer-token", "the iPad's is older")
        try exchange(phone, to: ipad)
        #expect(try ipad.secret("ollamaToken") == "newer-token")
    }

    // A key replaced on the phone after it took the iPad's is a change of its own, newer than the iPad's.
    @Test func aKeyChangedAfterOneArrivedTravelsBack() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock), phone = device("phone", clock: clock)
        defer { ipad.cleanUp(); phone.cleanUp() }
        try ipad.save("anthropicKey", "sk-ant-test-one")
        _ = ipad.store.ownData()
        try exchange(ipad, to: phone)

        clock.now += 30
        try phone.save("anthropicKey", "sk-ant-test-two")
        try exchange(phone, to: ipad)
        #expect(try ipad.secret("anthropicKey") == "sk-ant-test-two")
    }

    // What a device keeps of its own secrets (to notice a change) is a fingerprint; the secret is only in the Keychain.
    @Test func noSecretIsKeptInUserDefaults() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock)
        defer { ipad.cleanUp() }
        try ipad.save("anthropicKey", "sk-ant-test-secret-value")
        _ = ipad.store.ownData()
        let kept = try #require(ipad.defaults.data(forKey: SettingsSyncStore.ownKey))
        #expect(!String(decoding: kept, as: UTF8.self).contains("sk-ant-test-secret-value"))
        #expect(String(decoding: kept, as: UTF8.self).contains(SettingsSyncStore.fingerprint("sk-ant-test-secret-value")))
    }

    // An older app's file has no secrets at all; nothing here is removed because of it.
    @Test func aFileWithoutSecretsLeavesThemAlone() throws {
        let clock = Clock()
        let ipad = device("ipad", clock: clock)
        defer { ipad.cleanUp() }
        try ipad.save("geminiKey", "gemini-key-one")
        _ = ipad.store.ownData()
        clock.now += 60
        let old = SettingsSyncStore.File(device: "old", settings: [WritingHand.storageKey: .init(value: WritingHand.left.rawValue, at: clock.now)])
        ipad.store.absorb(try JSONEncoder().encode(old), from: "settings/old.json")
        #expect(try ipad.secret("geminiKey") == "gemini-key-one")
        #expect(ipad.defaults.string(forKey: WritingHand.storageKey) == WritingHand.left.rawValue)
    }
}
