import Foundation
import OSLog
import Synchronization

// Which reader the "=" uses for math the device can't do, and where the writer's Ollama is. The tunnel token is a
// secret and lives in the Keychain; the address and model are plain settings.
enum MathEngine: String, CaseIterable, Identifiable, Sendable {
    case claude, ollama, gemini

    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: "Claude"
        case .ollama: "Ollama"
        case .gemini: "Gemini"
        }
    }

    // Read ahead of the tap: the writer's own Mac, and Gemini on a free key, cost nothing per read; Claude does.
    var readsAhead: Bool { self != .claude }

    static let storageKey = "mathEngine"
    static let ollamaURLKey = "mathOllamaURL"
    static let ollamaModelKey = "mathOllamaModel"
    static let geminiModelKey = "mathGeminiModel"
    static let tokenStore = MathKeyStore(service: "com.cadenwarren.etch.ollama", account: "tunnel-token")
    // The writer's Mac through Tailscale Funnel: public https, so it answers on any network without Tailscale on the
    // iPad. The proxy behind it turns away any request without the tunnel token.
    static let defaultOllamaURL = "https://cadens-macbook-pro.tail104c7c.ts.net"
    static let defaultsAdoptedKey = "mathDefaultsAdopted"
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-engine")

    // Once per install, asked for on the iPad: Ollama on the writer's Mac without typing its address. An unset engine
    // becomes Ollama, and an empty or ngrok address (campus Wi-Fi breaks ngrok's TLS) becomes the Funnel one; anything
    // chosen afterwards stays.
    static func adoptDefaults(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: defaultsAdoptedKey) else { return }
        defaults.set(true, forKey: defaultsAdoptedKey)
        if defaults.string(forKey: storageKey) == nil {
            defaults.set(MathEngine.ollama.rawValue, forKey: storageKey)
            logger.info("No math engine chosen yet; using Ollama")
        }
        let saved = defaults.string(forKey: ollamaURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if saved.isEmpty || saved.contains("ngrok") {
            defaults.set(defaultOllamaURL, forKey: ollamaURLKey)
            logger.info("Ollama address \(saved.isEmpty ? "unset" : saved, privacy: .public) replaced by \(defaultOllamaURL, privacy: .public)")
        }
    }

    static func current(_ defaults: UserDefaults = .standard) -> MathEngine {
        defaults.string(forKey: storageKey).flatMap(MathEngine.init(rawValue:)) ?? .claude
    }

    // Nil until an https address is saved; the address may be pasted with or without a trailing slash or /api.
    static func ollamaServer(_ defaults: UserDefaults = .standard, token: String?) -> OllamaMathReader.Server? {
        guard let text = defaults.string(forKey: ollamaURLKey), let url = normalizedURL(text) else { return nil }
        let model = defaults.string(forKey: ollamaModelKey)?.trimmingCharacters(in: .whitespaces)
        return OllamaMathReader.Server(baseURL: url, model: model?.isEmpty == false ? model! : OllamaMathReader.defaultModel, token: token)
    }

    // A Gemini key copied into the app's container from the writer's Mac (xcrun devicectl) is moved into the Keychain,
    // the file is removed, and math switches to Gemini; nothing to type on the iPad. Returns whether a key was taken.
    static let droppedGeminiKeyURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Etch/gemini-key")

    @discardableResult
    static func adoptDroppedGeminiKey(at url: URL? = droppedGeminiKeyURL, store: MathKeyStore = GeminiMathReader.keyStore,
                                      defaults: UserDefaults = .standard) -> Bool {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return false }
        do {
            let key = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            try store.save(key)
            try FileManager.default.removeItem(at: url)
            defaults.set(MathEngine.gemini.rawValue, forKey: storageKey)
            logger.info("Took the Gemini key dropped at \(url.lastPathComponent, privacy: .public) (\(key.count) characters) into the Keychain; math now uses Gemini")
            return true
        } catch {
            logger.error("Couldn't take the dropped Gemini key at \(url.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
            return false
        }
    }

    static func geminiModel(_ defaults: UserDefaults = .standard) -> String {
        let model = defaults.string(forKey: geminiModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return model.isEmpty ? GeminiMathReader.defaultModel : model
    }

    // What to do when the Mac can't be reached, for the address in settings: the route decides the likely cause.
    static func unreachableHint(_ defaults: UserDefaults = .standard) -> String {
        let host = defaults.string(forKey: ollamaURLKey).flatMap(normalizedURL)?.host() ?? ""
        if isTailnet(host) { return "Can't reach the Mac: is Tailscale on here, and the Mac awake?" }
        if host.contains("ngrok") { return "Can't reach the Mac: this network may block ngrok; use Tailscale" }
        return "Can't reach Ollama on the Mac"
    }

    static func normalizedURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/api") { trimmed.removeLast(4) }
        if !trimmed.contains("://") { trimmed = (isTailnet(trimmed) ? "http://" : "https://") + trimmed }
        // https, except a Tailscale name: tailnet traffic is already encrypted end to end, and Info.plist lets
        // App Transport Security load ts.net over http. Plain http anywhere else would cross the network in the clear.
        guard let url = URL(string: trimmed), let host = url.host(), url.scheme == "https" || (url.scheme == "http" && isTailnet(host))
        else { return nil }
        return url
    }

    static func isTailnet(_ host: String) -> Bool {
        let name = host.split(separator: "/").first.map(String.init)?.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
        return name.hasSuffix(".ts.net")
    }
}

// Keeps the writer's model loaded while they write: at most one warm-up per `interval`, inside Ollama's 30-minute
// keep_alive, so a page of notes with no math for an hour still finds the model ready at the next "=".
@MainActor
final class MathWarmup {
    static let shared = MathWarmup()
    static let interval: TimeInterval = 20 * 60
    // Gemini has no model to load, only a connection to keep open: Google closes an idle one within minutes, and a
    // fresh one costs the first read its DNS and TLS setup.
    static let gemini = MathWarmup(interval: 45)

    let interval: TimeInterval

    init(interval: TimeInterval = MathWarmup.interval) {
        self.interval = interval
    }
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-warmup")

    private var lastStarted: TimeInterval?
    private var task: Task<Void, Never>?
    var isWarming: Bool { task != nil }

    // `now` is seconds of uptime. `makeWarm` runs only when a warm-up is due (it reads settings and the Keychain, too
    // slow for every stroke) and returns nil when no reader on the writer's Mac is set up. Returns whether one started.
    @discardableResult
    func warmIfIdle(now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                    _ makeWarm: () -> (@Sendable () async throws -> Void)?) -> Bool {
        if let lastStarted, now - lastStarted < interval { return false }
        guard task == nil else { return false }
        lastStarted = now
        guard let warm = makeWarm() else { return false }
        Self.logger.info("Warming the math model")
        task = Task { [weak self] in
            do {
                try await warm()
            } catch {
                Self.logger.notice("Couldn't warm the math model: \(error.localizedDescription, privacy: .public)")
            }
            self?.task = nil
        }
        return true
    }
}

// The reader each "=" asks for, kept per engine and learner note: building one read the Keychain on every "=". A
// changed setting or saved key drops them all.
@MainActor
final class MathReaders {
    static let shared = MathReaders()
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-engine")

    private struct Entry {
        let reader: MathSolver.Reader?
        let generation: Int
    }
    private var readers: [String: Entry] = [:]
    // Bumped as the notifications are posted, from any thread, so the next "=" sees a change at once.
    nonisolated private let generation = Generation()
    private(set) var builds = 0

    private final class Generation: Sendable {
        private let value = Mutex(0)
        var current: Int { value.withLock { $0 } }
        func bump() { value.withLock { $0 += 1 } }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let generation = generation
        // Never removed: the shared instance lives as long as the app, and tests' instances only bump a counter.
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in generation.bump() }
        let services = [MathKeyStore.defaultService, MathEngine.tokenStore.service, GeminiMathReader.keyStore.service]
        _ = center.addObserver(forName: MathKeyStore.didChange, object: nil, queue: nil) { note in
            if let service = note.userInfo?["service"] as? String, services.contains(service) { generation.bump() }
        }
    }

    // Nil when the chosen engine isn't set up, so the "=" falls back to sums the iPad can do itself. `explains` asks
    // for the worked steps too, pitched by what the iPad has learned about the writer.
    func reader(explains: Bool) -> MathSolver.Reader? {
        let note = explains ? LearnerStore.shared.note + "\n" + ClaudeMathPrompt.explainNote : ClaudeMathPrompt.answerOnlyNote
        let engine = MathEngine.current(defaults)
        let current = generation.current
        let key = "\(engine.rawValue)|\(note)"
        if let known = readers[key], known.generation == current { return known.reader }
        readers = readers.filter { $0.value.generation == current }
        if readers.count > 8 { readers = [:] }
        let reader = Self.make(engine, note: note, defaults: defaults)
        builds += 1
        readers[key] = Entry(reader: reader, generation: current)
        return reader
    }

    private static func make(_ engine: MathEngine, note: String, defaults: UserDefaults) -> MathSolver.Reader? {
        switch engine {
        case .claude:
            guard case .some(let key?) = secret(MathKeyStore(), named: "the Anthropic key") else { return nil }
            let reader = ClaudeMathReader(learner: note, keyProvider: { key })
            return { image, hint in try await reader.read(image: image, hint: hint) }
        case .ollama:
            guard case .some(let token) = secret(MathEngine.tokenStore, named: "the Ollama token") else { return nil }
            guard let server = MathEngine.ollamaServer(defaults, token: token) else {
                logger.info("Math engine is Ollama but no https address is saved")
                return nil
            }
            let reader = OllamaMathReader(server: server, learner: note)
            return { image, hint in try await reader.read(image: image, hint: hint) }
        case .gemini:
            guard case .some(let key?) = secret(GeminiMathReader.keyStore, named: "the Gemini key"), !key.isEmpty else {
                logger.info("Math engine is Gemini but no key is saved")
                return nil
            }
            let reader = GeminiMathReader(model: MathEngine.geminiModel(defaults), key: key, learner: note)
            return { image, hint in try await reader.read(image: image, hint: hint) }
        }
    }

    // What warms the chosen engine's connection or model ahead of the first "="; nil when it has none or isn't set up.
    static func warmer(_ engine: MathEngine, defaults: UserDefaults = .standard) -> (@Sendable () async throws -> Void)? {
        switch engine {
        case .claude:
            return nil
        case .ollama:
            guard case .some(let token) = secret(MathEngine.tokenStore, named: "the Ollama token"),
                  let server = MathEngine.ollamaServer(defaults, token: token) else { return nil }
            return { try await OllamaMathReader(server: server).warm() }
        case .gemini:
            guard case .some(let key?) = secret(GeminiMathReader.keyStore, named: "the Gemini key"), !key.isEmpty else { return nil }
            let reader = GeminiMathReader(model: MathEngine.geminiModel(defaults), key: key)
            return { try await reader.warm() }
        }
    }

    // The saved secret (an inner nil when none is saved), or nil when the Keychain couldn't be read.
    static func secret(_ store: MathKeyStore, named what: String) -> String?? {
        do {
            return .some(try store.load())
        } catch {
            logger.error("Couldn't read \(what, privacy: .public) from the Keychain: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
