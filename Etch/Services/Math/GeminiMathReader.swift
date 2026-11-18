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

    // `endpoint` is Google's own except in measurements, which put a recording proxy in front of it.
    init(model: String = GeminiMathReader.defaultModel, key: String, endpoint: URL = GeminiMathReader.baseURL, session: URLSession = .shared,
         timeout: TimeInterval = 60) {
        self.model = model
        self.key = key
        self.endpoint = endpoint
        self.session = session
        self.timeout = timeout
    }

    func read(image: Data, hint: MathHint) async throws -> MathReading {
        let started = ContinuousClock.now
        Self.logger.info("Gemini math read starting: \(model, privacy: .public), hint \(String(describing: hint), privacy: .public), \(image.count) PNG bytes")
        do {
            try ClaudeMathReader.validatePNG(image)
        } catch let ClaudeMathError.invalidImage(reason) {
            throw GeminiMathError.invalidImage(reason)
        }
        let request = makeRequest(image: image, hint: hint)
        var data = Data()
        var response = URLResponse()
        do {
            // One retry for a dropped connection or Google's brief 503s.
            for attempt in 1...2 {
                do {
                    (data, response) = try await session.data(for: request)
                    if attempt == 1, let http = response as? HTTPURLResponse, [500, 503].contains(http.statusCode) {
                        Self.logger.notice("Gemini answered HTTP \(http.statusCode); trying once more")
                        try await Task.sleep(for: .milliseconds(500))
                        continue
                    }
                    break
                } catch let error as URLError where attempt == 1 && OllamaMathReader.transient.contains(error.code) {
                    Self.logger.notice("Connection to Gemini dropped (URLError \(error.code.rawValue)); trying once more")
                }
            }
        } catch let error as URLError {
            Self.logger.error("Network failure talking to Gemini: URLError \(error.code.rawValue) \(error.localizedDescription, privacy: .public)")
            throw GeminiMathError.network(code: error.code.rawValue, message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GeminiMathError.decoding(reason: "the response wasn't HTTP", raw: String(decoding: data, as: UTF8.self))
        }
        Self.logger.info("Gemini answered HTTP \(http.statusCode) in \(String(describing: ContinuousClock.now - started), privacy: .public), \(data.count) bytes")
        guard http.statusCode == 200 else { throw Self.httpError(status: http.statusCode, body: data) }
        let reading = OllamaMathReader.filledIn(OllamaMathReader.reclassified(try Self.decodeReading(from: data), hint: hint))
        Self.logger.info("Gemini math read finished in \(String(describing: ContinuousClock.now - started), privacy: .public): readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public)")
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

    func makeRequest(image: Data, hint: MathHint) -> URLRequest {
        let body = Self.requestBody(image: image, hint: hint, model: model).serialized()
        var request = URLRequest(url: endpoint.appending(path: "\(model):generateContent"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: Self.keyHeader)
        request.httpBody = body
        Self.logger.debug("Built Gemini request: \(body.count) body bytes, timeout \(timeout, privacy: .public) s")
        return request
    }

    static func requestBody(image: Data, hint: MathHint, model: String) -> JSONValue {
        .object([
            ("systemInstruction", .object([("parts", .array([.object([("text", .string(ClaudeMathPrompt.system))])]))])),
            ("contents", .array([
                .object([
                    ("role", .string("user")),
                    ("parts", .array([
                        .object([("inlineData", .object([("mimeType", .string("image/png")), ("data", .string(image.base64EncodedString()))]))]),
                        .object([("text", .string(ClaudeMathPrompt.request(for: hint)))]),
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
