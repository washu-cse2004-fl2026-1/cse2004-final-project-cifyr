import Foundation
import Testing
@testable import Etch

// The settings page writes the same keys the editor, the math readers and the gesture trace read, so a change made
// there is the change those parts see, and what was saved before the page existed shows up on it.
@MainActor
struct EtchSettingsTests {
    private func makeDefaults() -> UserDefaults {
        let name = "EtchSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeStores() -> (key: MathKeyStore, token: MathKeyStore, gemini: MathKeyStore) {
        let suffix = UUID().uuidString
        return (MathKeyStore(service: "com.cadenwarren.etch.settings-tests.key.\(suffix)"),
                MathKeyStore(service: "com.cadenwarren.etch.settings-tests.token.\(suffix)", account: "tunnel-token"),
                MathKeyStore(service: "com.cadenwarren.etch.settings-tests.gemini.\(suffix)"))
    }

    @Test func readsWhatWasSavedBeforeThePageExisted() {
        let defaults = makeDefaults()
        defaults.set("left", forKey: WritingHand.storageKey)
        defaults.set("ollama", forKey: MathEngine.storageKey)
        defaults.set("mac.tail1234.ts.net", forKey: MathEngine.ollamaURLKey)
        defaults.set("qwen-test", forKey: MathEngine.ollamaModelKey)
        defaults.set(true, forKey: InkGestureTrace.enabledKey)
        let stores = makeStores()

        let settings = EtchSettings(defaults: defaults, keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)

        #expect(settings.writingHand == .left)
        #expect(settings.mathEngine == .ollama)
        #expect(settings.ollamaURL == "mac.tail1234.ts.net")
        #expect(settings.ollamaModel == "qwen-test")
        #expect(settings.gestureDiagnostics)
    }

    @Test func freshDefaultsMatchTheOldSheet() {
        let defaults = makeDefaults()
        let stores = makeStores()

        let settings = EtchSettings(defaults: defaults, keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)

        #expect(settings.writingHand == .right)
        #expect(settings.mathEngine == .claude)
        #expect(settings.ollamaModel == OllamaMathReader.defaultModel)
        #expect(!settings.gestureDiagnostics)
        #expect(defaults.object(forKey: WritingHand.storageKey) == nil, "showing a hand never chooses one, so first launch still asks")
    }

    @Test func changesLandOnTheKeysTheAppReads() throws {
        let defaults = makeDefaults()
        let stores = makeStores()
        let settings = EtchSettings(defaults: defaults, keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)

        settings.writingHand = .left
        settings.mathEngine = .ollama
        settings.ollamaURL = "https://mac.example.com/api/"
        settings.ollamaModel = "llava-test"
        settings.gestureDiagnostics = true

        #expect(defaults.string(forKey: WritingHand.storageKey) == "left")
        #expect(MathEngine.current(defaults) == .ollama)
        let server = try #require(MathEngine.ollamaServer(defaults, token: nil))
        #expect(server.baseURL.absoluteString == "https://mac.example.com")
        #expect(server.model == "llava-test")
        #expect(InkGestureTrace(defaults: defaults).isEnabled)
    }

    @Test func secretsGoToTheChosenEnginesKeychainItem() throws {
        let defaults = makeDefaults()
        let stores = makeStores()
        defer {
            try? stores.key.delete()
            try? stores.token.delete()
            try? stores.gemini.delete()
        }
        let settings = EtchSettings(defaults: defaults, keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)
        #expect(!settings.hasSecret)

        settings.secretDraft = "  sk-ant-test  "
        #expect(settings.canSaveSecret)
        settings.saveSecret()
        #expect(settings.hasSecret)
        #expect(settings.secretDraft.isEmpty, "a saved key is never shown again")
        #expect(try stores.key.load() == "sk-ant-test")
        #expect(try stores.token.load() == nil, "the Anthropic key isn't the tunnel token")

        settings.mathEngine = .ollama
        #expect(!settings.hasSecret, "Ollama has its own token")
        settings.secretDraft = "tunnel-secret"
        settings.saveSecret()
        #expect(try stores.token.load() == "tunnel-secret")

        settings.removeSecret()
        #expect(!settings.hasSecret)
        #expect(try stores.token.load() == nil)
        #expect(try stores.key.load() == "sk-ant-test", "removing the token leaves the key")

        settings.mathEngine = .gemini
        #expect(!settings.hasSecret, "Gemini has its own key")
        settings.secretDraft = "gemini-secret"
        settings.saveSecret()
        #expect(settings.hasSecret)
        #expect(try stores.gemini.load() == "gemini-secret")
        #expect(try stores.key.load() == "sk-ant-test", "the Gemini key isn't the Anthropic key")
    }

    @Test func theGeminiModelIsSavedWhereTheReaderLooks() {
        let defaults = makeDefaults()
        let stores = makeStores()
        let settings = EtchSettings(defaults: defaults, keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)
        #expect(settings.geminiModel == GeminiMathReader.defaultModel)
        settings.geminiModel = "gemini-3.5-flash-lite"
        #expect(MathEngine.geminiModel(defaults) == "gemini-3.5-flash-lite")
        settings.geminiModel = "  "
        #expect(MathEngine.geminiModel(defaults) == GeminiMathReader.defaultModel, "a blank model falls back")
    }

    @Test func switchingEnginesDropsAHalfTypedSecret() {
        let stores = makeStores()
        let settings = EtchSettings(defaults: makeDefaults(), keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)
        settings.secretDraft = "half typed"

        settings.mathEngine = .ollama

        #expect(settings.secretDraft.isEmpty)
        #expect(!settings.canSaveSecret)
    }

    @Test func flagsAnAddressThatCantBeUsed() {
        let stores = makeStores()
        let settings = EtchSettings(defaults: makeDefaults(), keyStore: stores.key, tokenStore: stores.token, geminiKeyStore: stores.gemini)

        #expect(settings.ollamaURLProblem == nil, "empty isn't a problem yet")
        settings.ollamaURL = "http://192.168.1.4:11434"
        #expect(settings.ollamaURLProblem != nil, "plain http off the tailnet is refused")
        settings.ollamaURL = "mac.tail1234.ts.net"
        #expect(settings.ollamaURLProblem == nil)
    }
}
