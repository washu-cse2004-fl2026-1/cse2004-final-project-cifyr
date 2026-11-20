import Foundation
import OSLog

enum GeminiMathError: Error, Equatable, LocalizedError {
    case missingKey
    case invalidImage(String)
    case badKey(status: Int, message: String)
    // The free tier's per-minute or per-day allowance is used up.
    case rateLimited(message: String)
    case http(status: Int, code: String?, message: String)
    case network(code: Int, message: String)
    case blocked(reason: String)
    case truncated
    case decoding(reason: String, raw: String)

    var errorDescription: String? {
        switch self {
        case .missingKey: "No Gemini API key is saved."
        case .invalidImage(let reason): "The math picture can't be sent: \(reason)"
        case .badKey(let status, let message): "Gemini rejected the API key (HTTP \(status)): \(message)"
        case .rateLimited(let message): "Gemini's limit for this key is used up: \(message)"
        case .http(let status, let code, let message): "Gemini answered HTTP \(status) \(code ?? "unknown"): \(message)"
        case .network(let code, let message): "Couldn't reach Gemini (URLError \(code)): \(message)"
        case .blocked(let reason): "Gemini declined to read the picture: \(reason)"
        case .truncated: "Gemini stopped before finishing the JSON."
        case .decoding(let reason, let raw): "Couldn't decode Gemini's reply: \(reason). Raw: \(raw.prefix(2000))"
        }
    }
}

// Reads handwritten math with Google's Gemini Flash through the Gemini API, on the writer's own key. On the free tier
// Google may use the pictures to improve its products. Same prompt and schema as ClaudeMathReader, so MathVerifier
// treats every reader the same.
struct GeminiMathReader: Sendable {
    // On the writer's free key (2026-11-18), 3.6 and 3.8 Flash turned requests away for "high demand" while Flash-Lite
    // read 20 of their 22 real problems right, none wrong, in about 2.3 s each.
    static let defaultModel = "gemini-3.5-flash-lite"
    static let keyStore = MathKeyStore(service: "com.cadenwarren.etch.gemini", account: "api-key")
    static let keyHeader = "x-goog-api-key"
    static let baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-gemini")

    let model: String
    let key: String
    let endpoint: URL
    let session: URLSession
    let timeout: TimeInterval
    // What the iPad has learned about the writer (LearnerProfile.note), sent with each read for the worked steps.
    let learner: String?

    // `endpoint` is Google's own except in measurements, which put a recording proxy in front of it.
    init(model: String = GeminiMathReader.defaultModel, key: String, endpoint: URL = GeminiMathReader.baseURL, session: URLSession = .shared,
         timeout: TimeInterval = 12, learner: String? = nil) {
        self.model = model
        self.key = key
        self.endpoint = endpoint
        self.session = session
        self.timeout = timeout
        self.learner = learner
    }

    // Free models it may also ask, in order. On 2026-11-19 each of these, the chosen one included, turned requests away
    // for "high demand" for minutes at a time while another answered in under 2 s; each has its own free quota.
    // gemini-flash-lite-latest isn't here: it's another name for 3.5 Flash-Lite and its 429s named that model's daily
    // quota, so racing it against the default asked the same model twice.
    static let fallbackModels = ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3-flash-preview"]

    var models: [String] { [model] + Self.fallbackModels.filter { $0 != model } }

    // The chosen model and the next race; the first good reading wins and the other is cancelled. When both are busy
    // or fail, the rest are tried one at a time. A rejected key or picture stops at once: no model would take it.
    func read(image: Data, hint: MathHint) async throws -> MathReading {
        let started = ContinuousClock.now
        do {
            try ClaudeMathReader.validatePNG(image)
        } catch let ClaudeMathError.invalidImage(reason) {
            throw GeminiMathError.invalidImage(reason)
        }
        let models = self.models
        Self.logger.info("Gemini math read starting: racing \(models.prefix(2).joined(separator: " and "), privacy: .public), hint \(String(describing: hint), privacy: .public), \(image.count) PNG bytes")
        var errors: [Error] = []
        do {
            let launch = Launch()
            return try await withThrowingTaskGroup(of: MathReading.self) { group in
                for model in models.prefix(2) {
                    await launch.claim(model)
                    group.addTask { try await self.readOnce(image: image, hint: hint, model: model) }
                }
                // A slow answer is the free tier's queue, not the picture: the next model joins after `hedge`, the one
                // after that a `hedge` later, unless a failure already brought it in.
                for (index, model) in models.dropFirst(2).enumerated() {
                    group.addTask {
                        try await Task.sleep(for: Self.hedge * (index + 1))
                        guard await launch.claim(model) else { throw Launch.AlreadyAsked() }
                        Self.logger.notice("No answer in \(String(describing: Self.hedge * (index + 1)), privacy: .public); asking \(model, privacy: .public) too")
                        return try await self.readOnce(image: image, hint: hint, model: model)
                    }
                }
                var waiting = models.dropFirst(2)
                // A model that says it can't read the picture loses to one still reading: on the iPad one read a "13"
                // as "(3" and gave up. It's the answer only if nothing better comes.
                var unreadable: MathReading?, unreadableCount = 0, finished = 0
                // Every model asked has answered or failed: the next one is asked now rather than at its hedge, and
                // with none left the read ends instead of waiting for hedges that would find nothing to ask.
                func askNextOrStop(after reason: String) async -> Bool {
                    guard await launch.count == finished else { return false }
                    while let next = waiting.popFirst() {
                        guard await launch.claim(next) else { continue }
                        Self.logger.notice("\(reason, privacy: .public); asking \(next, privacy: .public)")
                        group.addTask { try await self.readOnce(image: image, hint: hint, model: next) }
                        return false
                    }
                    group.cancelAll()
                    return true
                }
                while true {
                    do {
                        guard let reading = try await group.next() else { break }
                        finished += 1
                        if !reading.readable {
                            unreadable = unreadable ?? reading
                            unreadableCount += 1
                            // Two that agree it isn't readable settle it (prose before an "="), without the hedges.
                            if unreadableCount >= 2 {
                                group.cancelAll()
                                return reading
                            }
                            Self.logger.notice("A Gemini model couldn't read it (\(reading.latex, privacy: .public)); waiting for the others")
                            if await askNextOrStop(after: "A Gemini model couldn't read it") { break }
                            continue
                        }
                        group.cancelAll()
                        Self.logger.info("Gemini math read finished in \(String(describing: ContinuousClock.now - started), privacy: .public)")
                        return reading
                    } catch let error as GeminiMathError where !Self.isWorthAnotherModel(error) {
                        group.cancelAll()
                        throw error
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch is Launch.AlreadyAsked {
                        continue
                    } catch {
                        finished += 1
                        errors.append(error)
                        if await askNextOrStop(after: "A Gemini model failed (\(error.localizedDescription))") { break }
                    }
                }
                if let unreadable { return unreadable }
                throw Self.mostTelling(errors)
            }
        } catch let error as GeminiMathError {
            Self.logger.error("Every Gemini model failed after \(String(describing: ContinuousClock.now - started), privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    static let hedge: Duration = .seconds(3)

    // Which models a read has asked, so a hedge and a fallback never ask the same one twice.
    private actor Launch {
        struct AlreadyAsked: Error {}
        private var asked: Set<String> = []

        @discardableResult
        func claim(_ model: String) -> Bool { asked.insert(model).inserted }
        var count: Int { asked.count }
    }

    // One model's per-minute 429 says little when the others were only busy, and a busy model says more than a timeout.
    static func mostTelling(_ errors: [Error]) -> Error {
        let gemini = errors.compactMap { $0 as? GeminiMathError }
        if let busy = gemini.first(where: { if case .http(let status, _, _) = $0 { status >= 500 } else { false } }),
           !gemini.allSatisfy({ if case .rateLimited = $0 { true } else { false } }) {
            return busy
        }
        return errors.last ?? GeminiMathError.decoding(reason: "no model was asked", raw: "")
    }

    static func isWorthAnotherModel(_ error: GeminiMathError) -> Bool {
        switch error {
        case .badKey, .invalidImage, .missingKey: false
        default: true
        }
    }

    private func readOnce(image: Data, hint: MathHint, model: String) async throws -> MathReading {
        let started = ContinuousClock.now
        let request = makeRequest(image: image, hint: hint, model: model)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            Self.logger.error("Network failure asking \(model, privacy: .public): URLError \(error.code.rawValue) \(error.localizedDescription, privacy: .public)")
            throw GeminiMathError.network(code: error.code.rawValue, message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GeminiMathError.decoding(reason: "the response wasn't HTTP", raw: String(decoding: data, as: UTF8.self))
        }
        Self.logger.info("\(model, privacy: .public) answered HTTP \(http.statusCode) in \(String(describing: ContinuousClock.now - started), privacy: .public), \(data.count) bytes")
        guard http.statusCode == 200 else { throw Self.httpError(status: http.statusCode, body: data) }
        let reading = OllamaMathReader.filledIn(OllamaMathReader.reclassified(try Self.decodeReading(from: data), hint: hint))
        Self.logger.info("\(model, privacy: .public) read it: readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public)")
        return reading
    }

    // Opens (or keeps open) the HTTPS connection reads go over, with a request for the model's details: no picture and
    // no quota for generating.
    func warm() async throws {
        let started = ContinuousClock.now
        var request = URLRequest(url: endpoint.appending(path: model), timeoutInterval: 10)
        request.setValue(key, forHTTPHeaderField: Self.keyHeader)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw Self.httpError(status: status, body: data) }
        Self.logger.info("Warmed the connection to Gemini for \(model, privacy: .public) in \(String(describing: ContinuousClock.now - started), privacy: .public)")
    }

    func makeRequest(image: Data, hint: MathHint, model: String? = nil) -> URLRequest {
        let model = model ?? self.model
        let body = Self.requestBody(image: image, hint: hint, model: model, learner: learner).serialized()
        var request = URLRequest(url: endpoint.appending(path: "\(model):generateContent"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: Self.keyHeader)
        request.httpBody = body
        Self.logger.debug("Built Gemini request: \(body.count) body bytes, timeout \(timeout, privacy: .public) s")
        return request
    }

    static func requestBody(image: Data, hint: MathHint, model: String, learner: String? = nil) -> JSONValue {
        .object([
            ("systemInstruction", .object([("parts", .array([.object([("text", .string(ClaudeMathPrompt.system))])]))])),
            ("contents", .array([
                .object([
                    ("role", .string("user")),
                    ("parts", .array([
                        .object([("inlineData", .object([("mimeType", .string("image/png")), ("data", .string(image.base64EncodedString()))]))]),
                        .object([("text", .string(ClaudeMathPrompt.request(for: hint, learner: learner)))]),
                    ])),
                ]),
            ])),
            ("generationConfig", .object([
                ("responseMimeType", .string("application/json")),
                ("responseJsonSchema", ClaudeMathSchema.reading),
                ("maxOutputTokens", .int(4096)),
                ("thinkingConfig", thinking(for: model)),
            ])),
        ])
    }

    // As little thinking as each model allows: the iPad checks the answer, and every thought token is wait. 3.8 Flash
    // has no "minimal"; the 2.5 models take a budget instead of a level.
    static func thinking(for model: String) -> JSONValue {
        if model.hasPrefix("gemini-2.5") { return .object([("thinkingBudget", .int(0))]) }
        if model.hasPrefix("gemini-3.8") { return .object([("thinkingLevel", .string("low"))]) }
        return .object([("thinkingLevel", .string("minimal"))])
    }

    static func httpError(status: Int, body: Data) -> GeminiMathError {
        struct Envelope: Decodable {
            struct Detail: Decodable { let reason: String? }
            struct Failure: Decodable { let code: Int?; let message: String?; let status: String?; let details: [Detail]? }
            let error: Failure?
        }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: body)
        let raw = String(decoding: body, as: UTF8.self)
        let message = envelope?.error?.message ?? (raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: status) : String(raw.prefix(500)))
        let code = envelope?.error?.status
        let reasons = envelope?.error?.details?.compactMap(\.reason) ?? []
        logger.error("Gemini HTTP \(status) \(code ?? "unknown", privacy: .public) \(reasons.joined(separator: ","), privacy: .public): \(message, privacy: .public)")
        if reasons.contains(where: { $0.hasPrefix("API_KEY") }) || status == 401 || (status == 403 && code == "PERMISSION_DENIED") {
            return .badKey(status: status, message: message)
        }
        if status == 429 { return .rateLimited(message: message) }
        return .http(status: status, code: code, message: message)
    }

    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { let text: String?; let thought: Bool? }
                let parts: [Part]?
            }
            let content: Content?
            let finishReason: String?
        }
        struct Feedback: Decodable { let blockReason: String? }
        struct Usage: Decodable {
            let promptTokenCount: Int?
            let candidatesTokenCount: Int?
            let thoughtsTokenCount: Int?
        }
        let candidates: [Candidate]?
        let promptFeedback: Feedback?
        let usageMetadata: Usage?
        let modelVersion: String?
    }

    static func decodeReading(from data: Data) throws -> MathReading {
        let raw = String(decoding: data, as: UTF8.self)
        let response: Response
        do {
            response = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            logger.error("Couldn't decode Gemini's response envelope: \(String(describing: error), privacy: .public)")
            throw GeminiMathError.decoding(reason: "response envelope: \(error)", raw: raw)
        }
        let usage = response.usageMetadata
        logger.info("Gemini \(response.modelVersion ?? "?", privacy: .public): finish \(response.candidates?.first?.finishReason ?? "nil", privacy: .public), tokens in \(usage?.promptTokenCount ?? -1) out \(usage?.candidatesTokenCount ?? -1) thinking \(usage?.thoughtsTokenCount ?? 0)")
        if let reason = response.promptFeedback?.blockReason { throw GeminiMathError.blocked(reason: reason) }
        guard let candidate = response.candidates?.first else {
            throw GeminiMathError.decoding(reason: "no candidates", raw: raw)
        }
        switch candidate.finishReason {
        case "STOP", nil: break
        case "MAX_TOKENS": throw GeminiMathError.truncated
        case let reason?: throw GeminiMathError.blocked(reason: reason)
        }
        let text = (candidate.content?.parts ?? []).filter { $0.thought != true }.compactMap(\.text).joined()
        logger.debug("Gemini's reading JSON: \(text)")
        do {
            return try JSONDecoder().decode(MathReading.self, from: Data(OllamaMathReader.jsonObject(in: text).utf8)).normalizingLatex()
        } catch {
            logger.error("Gemini's JSON didn't decode into MathReading: \(String(describing: error), privacy: .public)")
            throw GeminiMathError.decoding(reason: String(describing: error), raw: text)
        }
    }
}
