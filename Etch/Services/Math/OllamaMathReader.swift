import Foundation
import OSLog

enum OllamaMathError: Error, Equatable, LocalizedError {
    case notConfigured
    case invalidImage(String)
    // The tunnel's token check turned the request away.
    case unauthorized(status: Int, message: String)
    case modelMissing(model: String, message: String)
    // Nothing answered at the address: the Mac is asleep, Ollama quit, or the tunnel is down.
    case offline(String)
    case http(status: Int, message: String)
    case network(code: Int, message: String)
    case truncated
    case decoding(reason: String, raw: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "No Ollama server is set up."
        case .invalidImage(let reason): "The math picture can't be sent: \(reason)"
        case .unauthorized(let status, let message): "The Ollama tunnel refused the token (HTTP \(status)): \(message)"
        case .modelMissing(let model, let message): "Ollama doesn't have the model \(model): \(message)"
        case .offline(let message): "The Ollama server isn't reachable: \(message)"
        case .http(let status, let message): "Ollama answered HTTP \(status): \(message)"
        case .network(let code, let message): "Couldn't reach Ollama (URLError \(code)): \(message)"
        case .truncated: "Ollama stopped before finishing the JSON."
        case .decoding(let reason, let raw): "Couldn't decode Ollama's reply: \(reason). Raw: \(raw.prefix(2000))"
        }
    }
}

// Reads handwritten math with a vision model on the writer's own Ollama, reached through a tunnel that checks a token
// header. Same prompt and schema as ClaudeMathReader, so MathVerifier treats both the same.
struct OllamaMathReader: Sendable {
    struct Server: Equatable, Sendable {
        let baseURL: URL
        let model: String
        let token: String?
    }

    static let tokenHeader = "x-etch-token"
    static let defaultModel = "qwen3-vl:8b-instruct"
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-ollama")

    let server: Server
    let session: URLSession
    // A cold model loads into memory before it reads, which can take most of a minute on the first request.
    let timeout: TimeInterval

    init(server: Server, session: URLSession = .shared, timeout: TimeInterval = 180) {
        self.server = server
        self.session = session
        self.timeout = timeout
    }

    func read(image: Data, hint: MathHint) async throws -> MathReading {
        let started = ContinuousClock.now
        Self.logger.info("Ollama math read starting: \(server.model, privacy: .public) at \(server.baseURL.host() ?? "?", privacy: .public), hint \(String(describing: hint), privacy: .public), \(image.count) PNG bytes")
        do {
            try ClaudeMathReader.validatePNG(image)
        } catch let ClaudeMathError.invalidImage(reason) {
            throw OllamaMathError.invalidImage(reason)
        }
        let request = makeRequest(image: image, hint: hint)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            Self.logger.error("Network failure talking to Ollama: URLError \(error.code.rawValue) \(error.localizedDescription, privacy: .public)")
            switch error.code {
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
                throw OllamaMathError.offline(error.localizedDescription)
            default:
                throw OllamaMathError.network(code: error.code.rawValue, message: error.localizedDescription)
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw OllamaMathError.decoding(reason: "the response wasn't HTTP", raw: String(decoding: data, as: UTF8.self))
        }
        Self.logger.info("Ollama answered HTTP \(http.statusCode) in \(String(describing: ContinuousClock.now - started), privacy: .public), \(data.count) bytes")
        guard http.statusCode == 200 else {
            throw Self.httpError(status: http.statusCode, body: data, ngrokError: http.value(forHTTPHeaderField: "ngrok-error-code"), model: server.model)
        }
        let reading = Self.filledIn(Self.reclassified(try Self.decodeReading(from: data), hint: hint))
        Self.logger.info("Ollama math read finished in \(String(describing: ContinuousClock.now - started), privacy: .public): readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public)")
        return reading
    }

    func makeRequest(image: Data, hint: MathHint) -> URLRequest {
        let body = Self.requestBody(image: image, hint: hint, model: server.model).serialized()
        var request = URLRequest(url: server.baseURL.appending(path: "api/chat"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token = server.token, !token.isEmpty { request.setValue(token, forHTTPHeaderField: Self.tokenHeader) }
        // ngrok's free endpoints put a browser warning page in front of requests that don't send this.
        request.setValue("1", forHTTPHeaderField: "ngrok-skip-browser-warning")
        request.httpBody = body
        Self.logger.debug("Built Ollama request: \(body.count) body bytes, timeout \(timeout, privacy: .public) s")
        return request
    }

    static func requestBody(image: Data, hint: MathHint, model: String) -> JSONValue {
        .object([
            ("model", .string(model)),
            ("stream", .bool(false)),
            ("messages", .array([
                .object([("role", .string("system")), ("content", .string(ClaudeMathPrompt.system))]),
                .object([
                    ("role", .string("user")),
                    ("content", .string(ClaudeMathPrompt.request(for: hint) + schemaInstruction)),
                    ("images", .array([.string(image.base64EncodedString())])),
                ]),
            ])),
            ("format", ClaudeMathSchema.reading),
            // Thinking models (qwen3-vl's default) spend a minute reasoning first; the verifier checks the answer instead.
            ("think", .bool(false)),
            ("options", .object([("temperature", .int(0)), ("num_ctx", .int(8192))])),
            // Kept in memory between problems written a few minutes apart, so only the first read pays the load.
            ("keep_alive", .string("30m")),
        ])
    }

    // Cloud models served through Ollama may ignore `format`, so the schema is spelled out in the request as well. Small
    // local models put the answer where the problem belongs unless shown, so worked examples follow.
    static var schemaInstruction: String {
        "\n\nReply with only a JSON object, no prose and no code fence, matching this JSON schema exactly:\n"
            + String(decoding: ClaudeMathSchema.reading.serialized(), as: UTF8.self)
            + """


            Field rules:
            - "expression" is always the problem as written: the integrand inside an integral, the function being \
            differentiated. Never put the answer there.
            - For derivative, indefinite_integral and simplify, "answer.expression" is required and holds the result.
            - Include every key; use null where a field doesn't apply.
            - Small marks written just above and below an integral sign are its limits: that is a definite_integral, \
            even when they are tiny or touch the sign.
            - A small raised character right after a number or letter is an exponent (14^2, x^3), never a variable.
            - When no differential (dx, dt) is written, the variable is x. Use another variable only when it is written \
            in a differential or in the expression itself.
            - An integral, sum or derivative that is part of a larger expression, a double integral, or a Σ is written \
            int(f, x, a, b), sum(f, n, a, b) (b may be inf) or diff(f, x): (∫ from 0 to 3 of x^3 dx)/x is kind simplify \
            with expression "int(x^3, x, 0, 3)/x"; Σ from n=1 to 10 of n is kind evaluate with "sum(n, n, 1, 10)".

            Examples:
            ∫ 2x dx = gives
            {"readable":true,"kind":"indefinite_integral","latex":"\\int 2x\\,dx","variable":"x","variables":null,"expression":"2x",\
            "equation":null,"equations":null,"lower":null,"upper":null,"matrix_operation":null,"matrices":null,\
            "answer":{"display_lines":["x^2 + C"],"values":[],"expression":"x^2","matrix":null}}
            d/dx sin(2x) = gives
            {"readable":true,"kind":"derivative","latex":"\\frac{d}{dx}\\sin(2x)","variable":"x","variables":null,"expression":"sin(2x)",\
            "equation":null,"equations":null,"lower":null,"upper":null,"matrix_operation":null,"matrices":null,\
            "answer":{"display_lines":["2cos(2x)"],"values":[],"expression":"2cos(2x)","matrix":null}}
            ∫ from 0 to 1 of x^2 dx = gives
            {"readable":true,"kind":"definite_integral","latex":"\\int_0^1 x^2\\,dx","variable":"x","variables":null,"expression":"x^2",\
            "equation":null,"equations":null,"lower":"0","upper":"1","matrix_operation":null,"matrices":null,\
            "answer":{"display_lines":["1/3"],"values":["1/3"],"expression":null,"matrix":null}}
            Two 2x2 matrices side by side, rows [1 2] over [3 4] and [5 6] over [7 8], then = gives
            {"readable":true,"kind":"matrix","latex":"\\begin{bmatrix}1&2\\\\3&4\\end{bmatrix}\\begin{bmatrix}5&6\\\\7&8\\end{bmatrix}",\
            "variable":null,"variables":null,"expression":null,"equation":null,"equations":null,"lower":null,"upper":null,\
            "matrix_operation":"multiply",\
            "matrices":[[["1","2"],["3","4"]],[["5","6"],["7","8"]]],\
            "answer":{"display_lines":["[19 22]","[43 50]"],"values":[],"expression":null,"matrix":[["19","22"],["43","50"]]}}
            2x + y = 7 written above x - y = 2, then x = gives (two or more equations together are one system; keep \
            every equation)
            {"readable":true,"kind":"system","latex":"2x+y=7, x-y=2","variable":null,"variables":["x","y"],\
            "expression":null,"equation":null,"equations":[{"left":"2x+y","right":"7"},{"left":"x-y","right":"2"}],\
            "lower":null,"upper":null,"matrix_operation":null,"matrices":null,\
            "answer":{"display_lines":["x = 3","y = 1"],"values":["3","1"],"expression":null,"matrix":null}}
            """
    }

    // A result the model wrote only as a display line is taken from that line. Safe: MathVerifier checks the result
    // against the problem, and the display against the result.
    static func filledIn(_ reading: MathReading) -> MathReading {
        if reading.kind == .matrix, let answer = reading.answer, answer.displayLines.isEmpty, let matrix = answer.matrix, !matrix.isEmpty {
            let rows = matrix.map { "[" + $0.joined(separator: " ") + "]" }
            logger.info("Filled the matrix display lines from answer.matrix: \(rows.joined(separator: " "))")
            return reading.replacingAnswer(
                MathReading.Answer(displayLines: rows, values: answer.values, expression: answer.expression, matrix: matrix)
            )
        }
        // An expression that doesn't parse ("x = 1") is no better than none, when the display line does.
        guard [.derivative, .indefiniteIntegral, .simplify].contains(reading.kind), let answer = reading.answer,
              answer.expression.map({ $0.isEmpty || (try? MathExpression($0)) == nil }) ?? true,
              !answer.displayLines.isEmpty else { return reading }
        var result = answer.displayLines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        if reading.kind == .indefiniteIntegral, let range = result.range(of: #"\s*\+\s*C$"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        guard (try? MathExpression(result)) != nil else { return reading }
        logger.info("Filled answer.expression from the display line: \(result)")
        return reading.replacingAnswer(
            MathReading.Answer(displayLines: answer.displayLines, values: answer.values, expression: result, matrix: answer.matrix)
        )
    }

    // Small models file a problem under the wrong kind or leave its problem field empty. What the page shows decides:
    // an expression before "=" is a value or a simplification, never an equation, and one with letters is not a number.
    static func reclassified(_ reading: MathReading, hint: MathHint) -> MathReading {
        var kind = reading.kind
        var expression = reading.expression.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        if hint == .equals, kind == .solve, reading.equations == nil,
           reading.equation.map({ $0.right.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true {
            expression = reading.equation?.left ?? expression
            kind = .simplify
        }
        if expression == nil, [.arithmetic, .evaluate, .simplify].contains(kind) {
            var fromLatex = MathLatex.calculatorSyntax(reading.latex).trimmingCharacters(in: .whitespaces)
            while fromLatex.hasSuffix("=") { fromLatex = String(fromLatex.dropLast()).trimmingCharacters(in: .whitespaces) }
            if !fromLatex.isEmpty, !fromLatex.contains("="), (try? MathExpression(fromLatex)) != nil { expression = fromLatex }
        }
        if [.arithmetic, .evaluate].contains(kind), let expression, let parsed = try? MathExpression(expression), !parsed.variables.isEmpty {
            kind = .simplify
        }
        guard kind != reading.kind || expression != reading.expression else { return reading }
        logger.info("Reclassified a \(reading.kind.rawValue, privacy: .public) reading as \(kind.rawValue, privacy: .public) with expression \(expression ?? "nil")")
        return MathReading(
            readable: reading.readable, kind: kind, latex: reading.latex, variable: reading.variable, variables: reading.variables,
            expression: expression, equation: kind == .simplify ? nil : reading.equation, equations: reading.equations,
            lower: reading.lower, upper: reading.upper, matrixOperation: reading.matrixOperation, matrices: reading.matrices,
            answer: reading.answer
        )
    }

    // The outermost {...} of a reply, for models that wrap the JSON in a code fence or a sentence.
    static func jsonObject(in text: String) -> String {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else { return text }
        return String(text[open...close])
    }

    static func httpError(status: Int, body: Data, ngrokError: String?, model: String) -> OllamaMathError {
        struct Envelope: Decodable { let error: String? }
        let raw = String(decoding: body, as: UTF8.self)
        let message = (try? JSONDecoder().decode(Envelope.self, from: body))?.error
            ?? (raw.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: status) : String(raw.prefix(500)))
        logger.error("Ollama HTTP \(status), ngrok error \(ngrokError ?? "none", privacy: .public): \(message, privacy: .public)")
        // ERR_NGROK_3200: the tunnel's address exists but no agent is connected to serve it.
        if ngrokError == "ERR_NGROK_3200" || status == 502 || status == 503 || status == 504 { return .offline(message) }
        switch status {
        case 401, 403: return .unauthorized(status: status, message: message)
        case 404 where message.localizedCaseInsensitiveContains("model"): return .modelMissing(model: model, message: message)
        default: return .http(status: status, message: message)
        }
    }

    private struct ChatResponse: Decodable {
        struct Message: Decodable {
            let content: String
            let thinking: String?
        }
        let model: String?
        let message: Message
        let done_reason: String?
        let total_duration: Int?
        let load_duration: Int?
        let prompt_eval_count: Int?
        let eval_count: Int?
    }

    static func decodeReading(from data: Data) throws -> MathReading {
        let raw = String(decoding: data, as: UTF8.self)
        let chat: ChatResponse
        do {
            chat = try JSONDecoder().decode(ChatResponse.self, from: data)
        } catch {
            logger.error("Couldn't decode Ollama's chat envelope: \(String(describing: error), privacy: .public)")
            throw OllamaMathError.decoding(reason: "chat envelope: \(error)", raw: raw)
        }
        let ms = { (nanoseconds: Int?) in nanoseconds.map { "\($0 / 1_000_000) ms" } ?? "?" }
        logger.info("Ollama \(chat.model ?? "?", privacy: .public): done \(chat.done_reason ?? "nil", privacy: .public), total \(ms(chat.total_duration), privacy: .public), load \(ms(chat.load_duration), privacy: .public), tokens in \(chat.prompt_eval_count ?? -1) out \(chat.eval_count ?? -1)")
        if chat.done_reason == "length" { throw OllamaMathError.truncated }
        logger.info("Ollama wrote \(chat.message.content.count) characters of JSON and \(chat.message.thinking?.count ?? 0) of thinking")
        logger.debug("Ollama's reading JSON: \(chat.message.content)")
        do {
            let reading = filledIn(try JSONDecoder().decode(MathReading.self, from: Data(jsonObject(in: chat.message.content).utf8)).normalizingLatex())
            logger.info("Decoded reading: readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public), \(reading.answer?.displayLines.count ?? 0) display line(s)")
            return reading
        } catch {
            logger.error("Ollama's JSON didn't decode into MathReading: \(String(describing: error), privacy: .public)")
            throw OllamaMathError.decoding(reason: String(describing: error), raw: chat.message.content)
        }
    }
}

// Which reader the "=" uses for math the device can't do, and where the writer's Ollama is. The tunnel token is a
// secret and lives in the Keychain; the address and model are plain settings.
enum MathEngine: String, CaseIterable, Identifiable, Sendable {
    case claude, ollama

    var id: String { rawValue }
    var title: String { self == .claude ? "Claude" : "Ollama" }

    static let storageKey = "mathEngine"
    static let ollamaURLKey = "mathOllamaURL"
    static let ollamaModelKey = "mathOllamaModel"
    static let tokenStore = MathKeyStore(service: "com.cadenwarren.etch.ollama", account: "tunnel-token")

    static func current(_ defaults: UserDefaults = .standard) -> MathEngine {
        defaults.string(forKey: storageKey).flatMap(MathEngine.init(rawValue:)) ?? .claude
    }

    // Nil until an https address is saved; the address may be pasted with or without a trailing slash or /api.
    static func ollamaServer(_ defaults: UserDefaults = .standard, token: String?) -> OllamaMathReader.Server? {
        guard let text = defaults.string(forKey: ollamaURLKey), let url = normalizedURL(text) else { return nil }
        let model = defaults.string(forKey: ollamaModelKey)?.trimmingCharacters(in: .whitespaces)
        return OllamaMathReader.Server(baseURL: url, model: model?.isEmpty == false ? model! : OllamaMathReader.defaultModel, token: token)
    }

    static func normalizedURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/api") { trimmed.removeLast(4) }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        // https only: App Transport Security blocks plain http, and the tunnel serves https anyway.
        guard let url = URL(string: trimmed), url.scheme == "https", url.host() != nil else { return nil }
        return url
    }
}
