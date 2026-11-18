import Foundation
import OSLog

// Every setting the settings page shows, read from and written to the keys the rest of the app already uses
// (WritingHand, MathEngine, InkGestureTrace), so the editor's @AppStorage sees each change and nothing saved before
// the page existed is lost. Secrets go to the Keychain through MathKeyStore and are never read back into the UI.
@MainActor
final class EtchSettings: ObservableObject {
    @Published var writingHand: WritingHand {
        didSet { write(writingHand.rawValue, WritingHand.storageKey) }
    }
    @Published var mathEngine: MathEngine {
        didSet {
            write(mathEngine.rawValue, MathEngine.storageKey)
            // A half-typed key for one engine must not be saved as the other's token.
            secretDraft = ""
            problem = nil
        }
    }
    @Published var ollamaURL: String {
        didSet { write(ollamaURL, MathEngine.ollamaURLKey) }
    }
    @Published var ollamaModel: String {
        didSet { write(ollamaModel, MathEngine.ollamaModelKey) }
    }
    @Published var geminiModel: String {
        didSet { write(geminiModel, MathEngine.geminiModelKey) }
    }
    @Published var gestureDiagnostics: Bool {
        didSet { write(gestureDiagnostics, InkGestureTrace.enabledKey) }
    }
    @Published var secretDraft = ""
    @Published private(set) var hasKey = false
    @Published private(set) var hasToken = false
    @Published private(set) var hasGeminiKey = false
    @Published private(set) var problem: String?

    private let defaults: UserDefaults
    private let keyStore: MathKeyStore
    private let tokenStore: MathKeyStore
    private let geminiKeyStore: MathKeyStore
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "settings")

    init(defaults: UserDefaults = .standard, keyStore: MathKeyStore = MathKeyStore(), tokenStore: MathKeyStore = MathEngine.tokenStore,
         geminiKeyStore: MathKeyStore = GeminiMathReader.keyStore) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.tokenStore = tokenStore
        self.geminiKeyStore = geminiKeyStore
        // An unchosen hand reads as right, as the old sheet showed it; it's only written once the writer picks one,
        // so first launch still asks.
        writingHand = defaults.string(forKey: WritingHand.storageKey).flatMap(WritingHand.init(rawValue:)) ?? .right
        mathEngine = MathEngine.current(defaults)
        ollamaURL = defaults.string(forKey: MathEngine.ollamaURLKey) ?? ""
        ollamaModel = defaults.string(forKey: MathEngine.ollamaModelKey) ?? OllamaMathReader.defaultModel
        geminiModel = MathEngine.geminiModel(defaults)
        gestureDiagnostics = defaults.bool(forKey: InkGestureTrace.enabledKey)
        refreshSecrets()
    }

    var isOllama: Bool { mathEngine == .ollama }
    var isGemini: Bool { mathEngine == .gemini }
    var hasSecret: Bool {
        switch mathEngine {
        case .claude: hasKey
        case .ollama: hasToken
        case .gemini: hasGeminiKey
        }
    }

    private var secretStore: MathKeyStore {
        switch mathEngine {
        case .claude: keyStore
        case .ollama: tokenStore
        case .gemini: geminiKeyStore
        }
    }
    var canSaveSecret: Bool { !secretDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // Shown under the address while it can't be used; nil for an empty or usable one.
    var ollamaURLProblem: String? {
        guard !ollamaURL.isEmpty, MathEngine.normalizedURL(ollamaURL) == nil else { return nil }
        return "Use the Mac's Tailscale name (….ts.net) or an https address."
    }

    func refreshSecrets() {
        do {
            hasKey = try keyStore.hasKey()
            hasToken = try tokenStore.hasKey()
            hasGeminiKey = try geminiKeyStore.hasKey()
        } catch {
            logger.error("Reading saved math secrets failed: \(String(reflecting: error), privacy: .public)")
            problem = "Couldn't read the Keychain: \(error.localizedDescription)"
        }
    }

    func saveSecret() {
        let secret = secretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { return }
        logger.info("Saving the \(self.mathEngine.rawValue, privacy: .public) secret from settings")
        do {
            try secretStore.save(secret)
            secretDraft = ""
            problem = nil
            refreshSecrets()
        } catch {
            logger.error("Saving the \(self.mathEngine.rawValue, privacy: .public) secret failed: \(String(reflecting: error), privacy: .public)")
            problem = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func removeSecret() {
        logger.info("Removing the \(self.mathEngine.rawValue, privacy: .public) secret from settings")
        do {
            try secretStore.delete()
            problem = nil
            refreshSecrets()
        } catch {
            logger.error("Removing the \(self.mathEngine.rawValue, privacy: .public) secret failed: \(String(reflecting: error), privacy: .public)")
            problem = "Couldn't remove: \(error.localizedDescription)"
        }
    }

    private func write(_ value: Any, _ key: String) {
        // Never the value itself: the address can carry a tailnet name, and it's logged on every keystroke.
        logger.debug("Setting \(key, privacy: .public) changed")
        defaults.set(value, forKey: key)
    }
}
