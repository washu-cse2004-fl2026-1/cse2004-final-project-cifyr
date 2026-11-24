import Foundation
import OSLog

// What the writer asked for when they wrote the "=" that sent the picture.
enum MathHint: Equatable, Sendable {
    // The problem stands left of the "=".
    case equals
    // The writer wrote "x =" under an equation that's above it in the picture. The letter is nil when the device
    // couldn't tell which one it is (MathRegion only knows it's a lone letter); Claude then reads it.
    case solveFor(variable: String?)
    // The writer circled the math and asked for it worked out: there's no "=" written for the answer.
    case circled
    // The writer circled a question written in words.
    case question
    // The writer asked what the word or phrase in the picture means.
    case define
    // A second read after the device's own recognizer saw digits the first reading lacked: its text goes with the
    // request so the model looks for what it missed (a "/2" under a fraction bar it read as plain division).
    indirect case recheck(MathHint, recognized: String)

    // The request itself, without a recheck's recognizer text.
    var base: MathHint {
        if case .recheck(let hint, _) = self { return hint.base }
        return self
    }
}

enum ClaudeMathError: Error, Equatable, LocalizedError {
    struct Server: Equatable, Sendable {
        let status: Int
        // The API's error type ("invalid_request_error"), when the body had one.
        let type: String?
        let message: String
        let requestID: String?
    }

    case missingKey
    case invalidImage(String)
    case invalidRequest(Server)
    case badKey(Server)
    case billing(Server)
    case forbidden(Server)
    case notFound(Server)
    case tooLarge(Server)
    case rateLimited(Server, retryAfter: TimeInterval?)
    case overloaded(Server)
    case server(Server)
    case unexpectedStatus(Server)
    case network(code: Int, message: String)
    // Claude, or a safety classifier, declined; `category` comes from stop_details and may be nil.
    case refused(category: String?, explanation: String?, model: String?)
    case truncated(outputTokens: Int?)
    case unexpectedStopReason(String)
    // `raw` is the text that failed to decode: the whole HTTP body, or the model's JSON text.
    case decoding(reason: String, raw: String)

    var isRetryable: Bool {
        switch self {
        case .rateLimited, .overloaded, .server: true
        default: false
        }
    }

    var errorDescription: String? {
        func detail(_ server: Server) -> String {
            "HTTP \(server.status) \(server.type ?? "unknown_error"): \(server.message)"
                + (server.requestID.map { " (request \($0))" } ?? "")
        }
        switch self {
        case .missingKey: return "No Anthropic API key is saved."
        case .invalidImage(let reason): return "The math picture can't be sent: \(reason)"
        case .invalidRequest(let server): return "Claude rejected the request. \(detail(server))"
        case .badKey(let server): return "The Anthropic API key was rejected. \(detail(server))"
        case .billing(let server): return "The Anthropic account has a billing problem. \(detail(server))"
        case .forbidden(let server): return "The API key isn't allowed to do this. \(detail(server))"
        case .notFound(let server): return "Claude couldn't find the model or endpoint. \(detail(server))"
        case .tooLarge(let server): return "The math picture is too large to send. \(detail(server))"
        case .rateLimited(let server, let retryAfter):
            return "Claude is rate limiting this key" + (retryAfter.map { "; retry in \(Int($0.rounded(.up))) s" } ?? "")
                + ". \(detail(server))"
        case .overloaded(let server): return "Claude is overloaded. \(detail(server))"
        case .server(let server): return "Claude had a server error. \(detail(server))"
        case .unexpectedStatus(let server): return "Claude answered with an unexpected status. \(detail(server))"
        case .network(let code, let message): return "Couldn't reach Claude (URLError \(code)): \(message)"
        case .refused(let category, let explanation, let model):
            return "Claude declined to read this (\(category ?? "no category")"
                + (model.map { ", \($0)" } ?? "") + ")" + (explanation.map { ": \($0)" } ?? "")
        case .truncated(let outputTokens):
            return "Claude ran out of output tokens" + (outputTokens.map { " after \($0)" } ?? "") + "."
        case .unexpectedStopReason(let reason): return "Claude stopped for an unexpected reason: \(reason)"
        case .decoding(let reason, let raw): return "Couldn't decode Claude's reply: \(reason). Raw: \(raw.prefix(2000))"
        }
    }
}

// Sends a picture of handwritten math to Claude and decodes what it read. Raw HTTP because there's no Anthropic Swift
// SDK. MathVerifier checks the answer on the device before the writer sees it.
struct ClaudeMathReader: Sendable {
    typealias KeyProvider = @Sendable () throws -> String?
    typealias Sleeper = @Sendable (Duration) async throws -> Void

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let model = "claude-opus-5-5"
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let effort = "high"
    static let maxTokens = 16_000

    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-claude")

    let session: URLSession
    let keyProvider: KeyProvider
    let endpoint: URL
    let timeout: TimeInterval
    let maxRetries: Int
    // A longer retry-after than this fails at once instead of leaving the writer waiting at the "=".
    let longestRetryWait: TimeInterval
    let sleep: Sleeper
    // What the iPad has learned about the writer (LearnerProfile.note), sent with each read for the worked steps.
    let learner: String?

    init(
        learner: String? = nil,
        session: URLSession = .shared,
        keyProvider: @escaping KeyProvider = { try MathKeyStore().load() },
        endpoint: URL = ClaudeMathReader.endpoint,
        // High effort thinks before it answers, in one reply: 60 s cut long ones off as a "connection" failure.
        timeout: TimeInterval = 100,
        maxRetries: Int = 2,
        longestRetryWait: TimeInterval = 30,
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.keyProvider = keyProvider
        self.endpoint = endpoint
        self.timeout = timeout
        self.maxRetries = maxRetries
        self.longestRetryWait = longestRetryWait
        self.sleep = sleep
        self.learner = learner
    }

    func read(image: Data, hint: MathHint) async throws -> MathReading {
        let started = ContinuousClock.now
        Self.logger.info("Math read starting: hint \(String(describing: hint), privacy: .public), \(image.count) PNG bytes")
        try Self.validatePNG(image)
        guard let key = try keyProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            Self.logger.error("Math read stopped: no Anthropic API key saved")
            throw ClaudeMathError.missingKey
        }
        let request = try makeRequest(image: image, hint: hint, key: key)

        var attempt = 0
        while true {
            do {
                let reading = try await send(request, attempt: attempt)
                Self.logger.info("Math read finished in \(String(describing: ContinuousClock.now - started), privacy: .public) after \(attempt + 1) attempt(s): readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public)")
                return reading
            } catch let error as ClaudeMathError where error.isRetryable && attempt < maxRetries {
                let wait = retryDelay(for: error, attempt: attempt)
                guard wait <= longestRetryWait else {
                    Self.logger.error("Not retrying: Claude asked for a \(wait, privacy: .public) s wait, longer than \(longestRetryWait, privacy: .public) s")
                    throw error
                }
                attempt += 1
                Self.logger.notice("Retrying math read (attempt \(attempt + 1) of \(maxRetries + 1)) in \(wait, privacy: .public) s after: \(error.localizedDescription, privacy: .public)")
                try await sleep(.milliseconds(Int((wait * 1000).rounded())))
            } catch {
                Self.logger.error("Math read failed after \(attempt + 1) attempt(s): \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }
    }

    // MARK: Request

    func makeRequest(image: Data, hint: MathHint, key: String) throws -> URLRequest {
        let body = Self.requestBody(image: image, hint: hint, learner: learner).serialized()
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        request.httpBody = body
        Self.logger.debug("Built math request: \(body.count) body bytes, timeout \(timeout, privacy: .public) s")
        return request
    }

    // Thinking is left out on purpose: Opus 5.5 always thinks (adaptive), and an explicit budget or "disabled" is a 400.
    static func requestBody(image: Data, hint: MathHint, learner: String? = nil) -> JSONValue {
        .object([
            ("model", .string(model)),
            ("max_tokens", .int(maxTokens)),
            ("system", .array([
                .object([
                    ("type", .string("text")),
                    ("text", .string(ClaudeMathPrompt.system)),
                    // The prompt is about 1,400 tokens (5,900 characters), past Opus 5.5's 512-token cache minimum, and identical on every
                    // read, so back-to-back reads pay a tenth of the input price for it.
                    ("cache_control", .object([("type", .string("ephemeral"))])),
                ]),
            ])),
            ("messages", .array([
                .object([
                    ("role", .string("user")),
                    ("content", .array([
                        .object([
                            ("type", .string("image")),
                            ("source", .object([
                                ("type", .string("base64")),
                                ("media_type", .string("image/png")),
                                ("data", .string(image.base64EncodedString())),
                            ])),
                        ]),
                        .object([
                            ("type", .string("text")),
                            ("text", .string(ClaudeMathPrompt.request(for: hint, learner: learner))),
                        ]),
                    ])),
                ]),
            ])),
            ("output_config", .object([
                ("effort", .string(effort)),
                ("format", .object([
                    ("type", .string("json_schema")),
                    ("schema", ClaudeMathSchema.reading),
                ])),
            ])),
            ("fallbacks", .string("default")),
        ])
    }

    static func validatePNG(_ image: Data) throws {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard image.count > signature.count else {
            throw ClaudeMathError.invalidImage("\(image.count) bytes is too small to be a PNG")
        }
        guard Array(image.prefix(signature.count)) == signature else {
            throw ClaudeMathError.invalidImage("the data doesn't start with a PNG signature")
        }
    }

    // MARK: Response

    private func send(_ request: URLRequest, attempt: Int) async throws -> MathReading {
        let sent = ContinuousClock.now
        Self.logger.info("POST \(request.url?.absoluteString ?? "?", privacy: .public) attempt \(attempt + 1), model \(Self.model, privacy: .public), effort \(Self.effort, privacy: .public)")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            Self.logger.error("Network failure talking to Claude: URLError \(error.code.rawValue) \(error.localizedDescription, privacy: .public)")
            throw ClaudeMathError.network(code: error.code.rawValue, message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ClaudeMathError.decoding(reason: "the response wasn't HTTP", raw: String(decoding: data, as: UTF8.self))
        }
        let requestID = http.value(forHTTPHeaderField: "request-id")
        Self.logger.info("Claude answered HTTP \(http.statusCode) in \(String(describing: ContinuousClock.now - sent), privacy: .public), \(data.count) bytes, request \(requestID ?? "none", privacy: .public)")
        guard http.statusCode == 200 else {
            throw Self.httpError(status: http.statusCode, body: data, requestID: requestID, retryAfter: http.value(forHTTPHeaderField: "retry-after"))
        }
        return try Self.decodeReading(from: data, requestID: requestID)
    }

    static func httpError(status: Int, body: Data, requestID: String?, retryAfter: String?) -> ClaudeMathError {
        struct Envelope: Decodable {
            struct Detail: Decodable { let type: String?; let message: String? }
            let error: Detail?
            let request_id: String?
        }
        let envelope = try? JSONDecoder().decode(Envelope.self, from: body)
        let raw = String(decoding: body, as: UTF8.self)
        let server = ClaudeMathError.Server(
            status: status,
            type: envelope?.error?.type,
            message: envelope?.error?.message ?? (raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: status) : raw),
            requestID: requestID ?? envelope?.request_id
        )
        logger.error("Claude HTTP \(status) \(server.type ?? "unknown", privacy: .public): \(server.message, privacy: .public) (request \(server.requestID ?? "none", privacy: .public), retry-after \(retryAfter ?? "none", privacy: .public))")
        switch status {
        case 400: return .invalidRequest(server)
        case 401: return .badKey(server)
        case 402: return .billing(server)
        case 403: return .forbidden(server)
        case 404: return .notFound(server)
        case 413: return .tooLarge(server)
        case 429: return .rateLimited(server, retryAfter: retryAfter.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) })
        case 529: return .overloaded(server)
        case 500...: return .server(server)
        default: return .unexpectedStatus(server)
        }
    }

    private struct MessagesResponse: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        struct StopDetails: Decodable {
            let category: String?
            let explanation: String?
        }
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?
        }
        let id: String?
        let model: String?
        let stop_reason: String?
        let stop_details: StopDetails?
        let content: [Block]
        let usage: Usage?
    }

    static func decodeReading(from data: Data, requestID: String? = nil) throws -> MathReading {
        let raw = String(decoding: data, as: UTF8.self)
        let message: MessagesResponse
        do {
            message = try JSONDecoder().decode(MessagesResponse.self, from: data)
        } catch {
            logger.error("Couldn't decode the Messages response envelope: \(describe(error), privacy: .public)")
            throw ClaudeMathError.decoding(reason: "Messages envelope: \(describe(error))", raw: raw)
        }
        let usage = message.usage
        let blockTypes = message.content.map(\.type).joined(separator: ",")
        logger.info("Message \(message.id ?? "?", privacy: .public) from \(message.model ?? "?", privacy: .public): stop \(message.stop_reason ?? "nil", privacy: .public), blocks [\(blockTypes, privacy: .public)], tokens in \(usage?.input_tokens ?? -1) out \(usage?.output_tokens ?? -1) cache write \(usage?.cache_creation_input_tokens ?? -1) read \(usage?.cache_read_input_tokens ?? -1)")
        if message.content.contains(where: { $0.type == "fallback" }) || (message.model.map { $0 != model } ?? false) {
            logger.notice("A fallback model served this read: \(message.model ?? "?", privacy: .public)")
        }

        switch message.stop_reason {
        case "end_turn":
            break
        case "refusal":
            logger.error("Claude refused the math read: category \(message.stop_details?.category ?? "nil", privacy: .public), \(message.stop_details?.explanation ?? "no explanation", privacy: .public)")
            throw ClaudeMathError.refused(category: message.stop_details?.category, explanation: message.stop_details?.explanation, model: message.model)
        case "max_tokens":
            logger.error("Claude hit max_tokens (\(maxTokens)) before finishing the JSON")
            throw ClaudeMathError.truncated(outputTokens: usage?.output_tokens)
        default:
            throw ClaudeMathError.unexpectedStopReason(message.stop_reason ?? "nil")
        }

        // Thinking and fallback blocks can precede the answer; structured output puts the JSON in the first text block.
        guard let text = message.content.first(where: { $0.type == "text" })?.text else {
            logger.error("Claude's reply had no text block: [\(blockTypes, privacy: .public)]")
            throw ClaudeMathError.decoding(reason: "no text block in content [\(blockTypes)]", raw: raw)
        }
        logger.debug("Claude's reading JSON: \(text)")
        do {
            let reading = try JSONDecoder().decode(MathReading.self, from: normalizedEnumCasing(Data(text.utf8)))
            logger.info("Decoded reading: readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public), \(reading.answer?.displayLines.count ?? 0) display line(s)")
            return reading
        } catch {
            logger.error("Claude's JSON didn't decode into MathReading: \(describe(error), privacy: .public)")
            throw ClaudeMathError.decoding(reason: describe(error), raw: text)
        }
    }

    // Structured outputs don't guarantee the capitalization of enum values, and MathReading's enums decode exactly.
    private static func normalizedEnumCasing(_ json: Data) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else { return json }
        for key in ["kind", "matrix_operation"] {
            if let value = object[key] as? String { object[key] = value.lowercased() }
        }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? json
    }

    private static func describe(_ error: Error) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case DecodingError.keyNotFound(let key, let context): return "missing key \(key.stringValue) at '\(path(context))'"
        case DecodingError.typeMismatch(let type, let context): return "expected \(type) at '\(path(context))': \(context.debugDescription)"
        case DecodingError.valueNotFound(let type, let context): return "null \(type) at '\(path(context))'"
        case DecodingError.dataCorrupted(let context): return "corrupt data at '\(path(context))': \(context.debugDescription)"
        default: return "\(type(of: error)): \(error.localizedDescription)"
        }
    }

    private func retryDelay(for error: ClaudeMathError, attempt: Int) -> TimeInterval {
        if case .rateLimited(_, let retryAfter?) = error { return max(0, retryAfter) }
        return pow(2, Double(attempt))
    }
}

// MARK: Schema

enum ClaudeMathSchema {
    // Every property is required and nullable ones use a union with null, because each optional property and union
    // multiplies the grammar the API compiles (limits: 24 optional, 16 unions; this uses 0 and 13). Properties are
    // listed in the order Claude writes them, so it reads the problem before it answers, and works it before the result.
    static var reading: JSONValue { reading(compact: false) }

    // For the writer's own Ollama, which generates every key it's made to write at about 20 tokens a second: only the
    // reading's core is required, so an arithmetic reply skips a dozen nulls (about 100 tokens down to 40).
    static var compactReading: JSONValue { reading(compact: true) }

    private static func reading(compact: Bool) -> JSONValue {
        object([
            ("readable", .object([("type", .string("boolean"))])),
            ("kind", .object([
                ("type", .string("string")),
                ("enum", .array(MathReading.Kind.allCases.map { .string($0.rawValue) })),
            ])),
            ("latex", string),
            ("variable", nullableString),
            ("variables", nullable(array(string))),
            ("expression", nullableString),
            ("equation", nullable(object([("left", string), ("right", string)]))),
            ("equations", nullable(array(object([("left", string), ("right", string)])))),
            ("lower", nullableString),
            ("upper", nullableString),
            ("matrix_operation", nullable(.object([
                ("type", .string("string")),
                ("enum", .array(MathReading.MatrixOperation.allCases.map { .string($0.rawValue) })),
            ]))),
            ("matrices", nullable(array(array(array(string))))),
            ("answer", nullable(object([
                ("work", nullable(array(object([("math", string), ("why", string)])))),
                ("display_lines", array(string)),
                ("values", array(string)),
                ("expression", nullableString),
                ("matrix", nullable(array(array(string)))),
            ], required: compact ? ["display_lines"] : nil))),
            ("skills", array(string)),
        ], required: compact ? ["readable", "kind", "latex"] : nil)
    }

    private static let string: JSONValue = .object([("type", .string("string"))])
    private static let nullableString: JSONValue = .object([("type", .array([.string("string"), .string("null")]))])

    private static func array(_ items: JSONValue) -> JSONValue {
        .object([("type", .string("array")), ("items", items)])
    }

    private static func nullable(_ schema: JSONValue) -> JSONValue {
        .object([("anyOf", .array([schema, .object([("type", .string("null"))])]))])
    }

    // Every property is required unless `required` names fewer.
    private static func object(_ properties: [(String, JSONValue)], required: [String]? = nil) -> JSONValue {
        .object([
            ("type", .string("object")),
            ("properties", .object(properties)),
            ("required", .array((required ?? properties.map(\.0)).map { .string($0) })),
            ("additionalProperties", .bool(false)),
        ])
    }
}

// JSON with keys kept in the order written. JSONSerialization and JSONEncoder don't promise an order, and the order of
// a schema's properties is the order Claude generates them in.
indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    static func == (lhs: JSONValue, rhs: JSONValue) -> Bool { lhs.serialized() == rhs.serialized() }

    func serialized() -> Data {
        var out = ""
        write(to: &out)
        return Data(out.utf8)
    }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .int(let value): out += String(value)
        case .string(let value): Self.writeString(value, to: &out)
        case .array(let values):
            out += "["
            for (index, value) in values.enumerated() {
                if index > 0 { out += "," }
                value.write(to: &out)
            }
            out += "]"
        case .object(let members):
            out += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { out += "," }
                Self.writeString(member.0, to: &out)
                out += ":"
                member.1.write(to: &out)
            }
            out += "}"
        }
    }

    private static func writeString(_ value: String, to out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}
