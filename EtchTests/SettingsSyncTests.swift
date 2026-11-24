import Foundation
import Testing
@testable import Etch

// Asked for on 2026-11-23: the general settings follow the account (writing hand, how math is worked out, the guide
// done); the tool, color and width in hand don't.
struct SettingsSyncTests {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func device(_ name: String, clock: Clock) -> (SettingsSyncStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "EtchSettingsSync-\(name)-\(UUID().uuidString)")!
        return (SettingsSyncStore(defaults: defaults, device: name, now: { clock.now }, applyOnMain: false), defaults)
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

    @Test func onlyTheSettingsFolderIsAnotherDevicesAndNoSecretTravels() throws {
        let clock = Clock()
        let (store, defaults) = device("ipad", clock: clock)
        #expect(store.otherDevice(at: "settings/phone.json") == "phone")
        #expect(store.otherDevice(at: "settings/ipad.json") == nil)
        #expect(store.otherDevice(at: "handwriting/phone.json") == nil)
        defaults.set("https://mac.example.ts.net", forKey: MathEngine.ollamaURLKey)
        let file = try JSONDecoder().decode(SettingsSyncStore.File.self, from: #require(store.ownData()))
        #expect(Set(file.settings.keys).isSubset(of: Set(SettingsSyncStore.keys)))
        #expect(!SettingsSyncStore.keys.contains { $0.lowercased().contains("key") && $0 != MathEngine.storageKey }, "no key or token is a synced setting")
    }
}
