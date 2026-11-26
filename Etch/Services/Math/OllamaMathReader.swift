import Foundation
import OSLog
import UIKit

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
// header. A shorter prompt (OllamaMathPrompt) and the compact schema, since every token costs time on the Mac; the
// reading comes back in the same form as Claude's, and MathVerifier checks it the same way.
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
    // Sent with each read: the answer alone, or the steps too (ClaudeMathPrompt's notes).
    let learner: String?
    let session: URLSession
    // A cold model loads into memory before it reads, which can take most of a minute on the first request.
    let timeout: TimeInterval

    init(server: Server, session: URLSession = .shared, timeout: TimeInterval = 180, learner: String? = nil) {
        self.learner = learner
        self.server = server
        self.session = session
        self.timeout = timeout
    }

    func read(image: Data, hint: MathHint) async throws -> MathReading {
        let started = ContinuousClock.now
        Self.logger.info("Ollama math read starting: \(server.model, privacy: .public) at \(server.baseURL.host() ?? "?", privacy: .public), hint \(String(describing: hint), privacy: .public), \(image.count) PNG bytes")
        try MathPicture.validate(image, as: OllamaMathError.self)
        let request = makeRequest(image: image, hint: hint)
        // One retry for a connection that dropped or a tunnel reconnecting (ngrok drops its session now and then, and
        // Wi-Fi hands over): seen on the iPad as "can't reach the Mac" when a second try would have worked.
        let retry = MathHTTP.Retry(codes: Self.transient, statuses: [502, 503, 504], pause: Self.retryPause) { why in
            Self.logger.notice("Ollama: \(why, privacy: .public); trying once more")
        }
        let (data, http) = try await MathHTTP.send(request, session: session, as: OllamaMathError.self, retrying: retry)
        Self.logger.info("Ollama answered HTTP \(http.statusCode) in \(String(describing: ContinuousClock.now - started), privacy: .public), \(data.count) bytes")
        guard http.statusCode == 200 else {
            throw Self.httpError(status: http.statusCode, body: data, ngrokError: http.value(forHTTPHeaderField: "ngrok-error-code"), model: server.model)
        }
        let reading = try Self.decodeReading(from: data).repaired(for: hint)
        Self.logger.info("Ollama math read finished in \(String(describing: ContinuousClock.now - started), privacy: .public): readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public)")
        return reading
    }

    // Loads the model and the fixed prompt on the writer's Mac ahead of the first "=": a cold read pays about 4 s of
    // loading, 3 s of first-use GPU setup and the whole prompt (10 s on battery), a warm one only the picture.
    func warm() async throws {
        let started = ContinuousClock.now
        let body = Self.requestBody(image: Self.blankPicture, hint: .equals, model: server.model, predictLimit: 1).serialized()
        var request = makeRequest(image: Self.blankPicture, hint: .equals)
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            throw Self.httpError(status: status, body: data, ngrokError: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ngrok-error-code"), model: server.model)
        }
        Self.logger.info("Warmed \(server.model, privacy: .public) at \(server.baseURL.host() ?? "?", privacy: .public) in \(String(describing: ContinuousClock.now - started), privacy: .public)")
    }

    static let blankPicture: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
    }()

    static let retryPause: Duration = .seconds(1)
    static let transient: Set<URLError.Code> = [.networkConnectionLost, .cannotConnectToHost, .secureConnectionFailed, .notConnectedToInternet]

    func makeRequest(image: Data, hint: MathHint) -> URLRequest {
        let body = Self.requestBody(image: image, hint: hint, model: server.model, learner: learner).serialized()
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

    static func requestBody(image: Data, hint: MathHint, model: String, predictLimit: Int? = nil, learner: String? = nil) -> JSONValue {
        var options: [(String, JSONValue)] = [("temperature", .int(0)), ("num_ctx", .int(8192))]
        if let predictLimit { options.append(("num_predict", .int(predictLimit))) }
        return
        .object([
            ("model", .string(model)),
            ("stream", .bool(false)),
            ("messages", .array([
                .object([("role", .string("system")), ("content", .string(OllamaMathPrompt.system + schemaInstruction))]),
                .object([
                    ("role", .string("user")),
                    ("content", .string(ClaudeMathPrompt.request(for: hint, learner: learner))),
                    ("images", .array([.string(image.base64EncodedString())])),
                ]),
            ])),
            ("format", ClaudeMathSchema.compactReading),
            // Thinking models (qwen3-vl's default) spend a minute reasoning first; the verifier checks the answer instead.
            ("think", .bool(false)),
            ("options", .object(options)),
            // Kept in memory between problems written a few minutes apart, so only the first read pays the load.
            ("keep_alive", .string("30m")),
        ])
    }

    // Worked examples: small local models put the answer where the problem belongs unless shown, and they copy the key
    // layout, so the examples leave out what the compact schema lets them skip. `format` holds the schema itself. They
    // sit in the system message, before the picture, so Ollama's prompt cache keeps them between reads; after the
    // picture they were re-read every time, about 850 tokens or 4 s on a Mac running on battery.
    static var schemaInstruction: String { OllamaMathPrompt.examples }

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
            let reading = try JSONDecoder().decode(MathReading.self, from: Data(jsonObject(in: chat.message.content).utf8)).normalizingLatex()
            logger.info("Decoded reading: readable \(reading.readable), kind \(reading.kind.rawValue, privacy: .public), \(reading.answer?.displayLines.count ?? 0) display line(s)")
            return reading
        } catch {
            logger.error("Ollama's JSON didn't decode into MathReading: \(String(describing: error), privacy: .public)")
            throw OllamaMathError.decoding(reason: String(describing: error), raw: chat.message.content)
        }
    }
}

// A short system prompt for local models: each request pays for every prompt token on the writer's Mac, so this keeps
// only what changed live results (reading rules, field roles, calculator syntax, display formats). Claude keeps the
// full ClaudeMathPrompt.system, whose bytes stay fixed for its prompt cache.
enum OllamaMathPrompt {
    static let system = """
    Read the one handwritten math problem in the picture from an iPad notebook and reply with JSON only. The writer \
    wrote "=" (or "x =") after it. Copy the problem exactly; the iPad redoes the arithmetic and checks every answer, so \
    a misread is worse than nothing: set readable to false when a symbol could be read two ways.

    kind: arithmetic; evaluate (a number from functions, int, sum, prod); solve (one equation); system (stacked \
    equations: keep every one); derivative (d/dx, and ∂/∂y with other letters constant); gradient (∇f); \
    indefinite_integral; definite_integral (∫ with marks above and below it, however small); simplify; limit; matrix; \
    differential_equation (has y', y'' or dy/dx; conditions like y(0) = 3 written beside it go in equations); \
    quantity (any problem with units or physical constants: keep every unit right after its number in expression, \
    values and display, "(2e-6 C)*(3e-6 C)/(0.05 m)^2", answer "21.6 N"; μ is u, Ω is ohm; constants k_e q_e N_A R c \
    g_n; molar_mass(H2SO4); pH(0.001 M) for the pH of a concentration); other.

    Fields: leave out keys you have nothing for. expression is the problem as written, never the answer: the integrand, \
    the function differentiated, the limit's function (lower is its point, inf for ∞). equation {left, right} for solve \
    and differential_equation; equations for system. variables for system and gradient. matrices: each operand as rows; \
    rows stacked in one pair of brackets are ONE matrix; a vector (1, 2, 3) is one row. matrix_operation: multiply, \
    add, subtract, determinant, inverse, transpose, trace, rank, eigenvalues, dot, cross, scale, power. A number \
    outside the brackets is its own operand: 3A is scale with [["3"]] first; A^3 is power with [["3"]] second.

    Calculator syntax in every field but latex: 2x, 3(x+1), 2sin(x), but x*y and x*sin(x); functions always with \
    parentheses; (sin(x))^2; e^(2x); pi, e, inf; ln|x|. A fraction bar groups everything above it and everything below \
    it: (3x^2 + 1)/(x^2). A mid-height dot between numbers is multiplication (write *); a decimal point sits on the \
    baseline; if unsure, readable is false. A small raised character is an exponent. No dx means x. A tall S is an \
    integral; a capital sigma Σ is a sum. Inside a larger expression, or nested, write int(f, x, a, b), \
    sum(f, n, a, b), prod(f, n, a, b), diff(f, x). ∫∫ f dy dx is int(int(f, y, c, d), x, a, b): the ∫ nearest f \
    goes with the first differential. Σ alone is kind evaluate.

    answer: values (every real solution; one per variable for system and gradient; else the single value), expression \
    (derivative, indefinite_integral without + C, simplify, the y of a differential_equation), matrix (matrix results; \
    1x1 for determinant, trace, rank, dot), display_lines (what is written: "x = 2" per solution, "[19 22]" per row, \
    "(2x, 2y)" for a vector, "x^3/3 + C", "y = C*e^(2x)", "undefined", "no real solution").
    """

    static let examples = """


    Examples:
    ∫ with 0 below and 9 above, 2x^2 dx = gives
    {"readable":true,"kind":"definite_integral","latex":"\\\\int_0^9 2x^2\\\\,dx","variable":"x","expression":"2x^2","lower":"0","upper":"9","answer":{"display_lines":["486"],"values":["486"]}}
    (8.99e9 N m^2/C^2)(2e-6 C)(3e-6 C)/(0.05 m)^2 = gives
    {"readable":true,"kind":"quantity","latex":"(8.99e9\\\\,N m^2/C^2)(2e-6\\\\,C)(3e-6\\\\,C)/(0.05\\\\,m)^2",\
    "expression":"(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2","answer":{"display_lines":["21.6 N"],"values":["21.6 N"]}}
    (∫ from 0 to 3 of x^3 dx) / x = gives
    {"readable":true,"kind":"simplify","latex":"\\\\frac{\\\\int_0^3 x^3\\\\,dx}{x}","variable":"x","expression":"int(x^3, x, 0, 3)/x","answer":{"display_lines":["81/(4x)"],"values":[],"expression":"81/(4x)"}}
    Two ∫ signs, 0 to 1 then 0 to 2, before xy dy dx = gives
    {"readable":true,"kind":"evaluate","latex":"\\\\int_0^1\\\\int_0^2 xy\\\\,dy\\\\,dx","expression":"int(int(x*y, y, 0, 2), x, 0, 1)","answer":{"display_lines":["1"],"values":["1"]}}
    Σ with n=6 below and 9 above, then 35 + 2n, then = gives
    {"readable":true,"kind":"evaluate","latex":"\\\\sum_{n=6}^{9} (35+2n)","expression":"sum(35 + 2n, n, 6, 9)","answer":{"display_lines":["200"],"values":["200"]}}
    ∫ 3x^2 dx = gives
    {"readable":true,"kind":"indefinite_integral","latex":"\\\\int 3x^2\\\\,dx","variable":"x","expression":"3x^2","answer":{"display_lines":["x^3 + C"],"values":[],"expression":"x^3"}}
    [2 0] over [1 3] in brackets, then [1 4] over [2 5] in brackets, then = gives
    {"readable":true,"kind":"matrix","latex":"\\\\begin{bmatrix}2&0\\\\\\\\1&3\\\\end{bmatrix}\\\\begin{bmatrix}1&4\\\\\\\\2&5\\\\end{bmatrix}","matrix_operation":"multiply","matrices":[[["2","0"],["1","3"]],[["1","4"],["2","5"]]],"answer":{"display_lines":["[2 8]","[7 19]"],"values":[],"matrix":[["2","8"],["7","19"]]}}
    2x + y = 7 above x - y = 2, then x = gives
    {"readable":true,"kind":"system","latex":"2x+y=7, x-y=2","variables":["x","y"],"equations":[{"left":"2x+y","right":"7"},{"left":"x-y","right":"2"}],"answer":{"display_lines":["x = 3","y = 1"],"values":["3","1"]}}
    """
}
