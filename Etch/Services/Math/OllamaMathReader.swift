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
        do {
            try ClaudeMathReader.validatePNG(image)
        } catch let ClaudeMathError.invalidImage(reason) {
            throw OllamaMathError.invalidImage(reason)
        }
        let request = makeRequest(image: image, hint: hint)
        var data = Data()
        var response: URLResponse = URLResponse()
        do {
            // One retry for a connection that dropped or a tunnel reconnecting (ngrok drops its session now and then,
            // and Wi-Fi hands over): seen on the iPad as "can't reach the Mac" when a second try would have worked.
            for attempt in 1...2 {
                do {
                    (data, response) = try await session.data(for: request)
                    if attempt == 1, let http = response as? HTTPURLResponse, [502, 503, 504].contains(http.statusCode) {
                        Self.logger.notice("Ollama route answered HTTP \(http.statusCode); trying once more")
                        try await Task.sleep(for: Self.retryPause)
                        continue
                    }
                    break
                } catch let error as URLError where attempt == 1 && Self.transient.contains(error.code) {
                    Self.logger.notice("Connection to Ollama dropped (URLError \(error.code.rawValue)); trying once more")
                    try await Task.sleep(for: Self.retryPause)
                }
            }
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
    // layout, so the examples leave out what the compact schema lets them skip. `format` holds the schema itself. They sit in the system message,
    // before the picture, so Ollama's prompt cache keeps them between reads; after the picture they were re-read
    // every time, about 850 tokens or 4 s on a Mac running on battery.
    static var schemaInstruction: String { OllamaMathPrompt.examples }

    // A result the model wrote only as a display line is taken from that line. Safe: MathVerifier checks the result
    // against the problem, and the display against the result.
    static func filledIn(_ reading: MathReading) -> MathReading {
        if reading.kind == .gradient, let answer = reading.answer {
            // "2x, 2y" is the tuple (2x, 2y) without its brackets.
            var lines = answer.displayLines
            if lines.count == 1, !lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("("), lines[0].contains(",") {
                lines = ["(" + lines[0].trimmingCharacters(in: .whitespaces) + ")"]
            }
            let components = answer.values.isEmpty ? MathVerifier.tupleComponents(lines.joined(separator: " ")) : nil
            if lines != answer.displayLines || components != nil {
                logger.info("Filled the gradient's display \(lines) and components \(components ?? answer.values)")
                return reading.replacingAnswer(
                    MathReading.Answer(displayLines: lines, values: components ?? answer.values, expression: answer.expression, matrix: answer.matrix)
                )
            }
        }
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
        var variable = reading.variable
        var lower = reading.lower
        var matrixOperation = reading.matrixOperation
        var matrices = reading.matrices
        // The writer's own "=" read into the problem ("\sqrt{10} =" with "=" as its right side) leaves nothing after it.
        let right = reading.equation.map { $0.right.trimmingCharacters(in: CharacterSet.whitespaces.union(["="])) }
        // "(x + 2)^2 =" read as the equation (x + 2)^2 = 0: the writer asked for the left side, not its roots.
        if hint.base == .equals, kind == .solve, reading.equations == nil, right.map({ ["", "0"].contains($0) }) ?? true {
            expression = reading.equation?.left ?? expression
            kind = .simplify
        }
        // "d/dx 7 =" read as a differential equation with nothing on its right: a derivative to take. Only when the
        // function is in that variable or constant, since "d/dx u" more likely misread the x.
        if hint.base == .equals, kind == .differentialEquation, reading.equations == nil, right == "",
           let left = reading.equation?.left,
           let match = MathLatex.calculatorSyntax(left).wholeMatch(of: /\s*d\s*\/\s*d([a-z])\s*(.+)/),
           let function = try? MathExpression(String(match.output.2)),
           function.variables.isSubset(of: [String(match.output.1)]) {
            kind = .derivative
            expression = String(match.output.2).trimmingCharacters(in: .whitespaces)
            variable = String(match.output.1)
        }
        // "pH of 0.001 M HCl", "molar mass of NaCl": chemistry asked in words, written as the device's own calls.
        if [.quantity, .arithmetic, .evaluate, .simplify, .other].contains(kind),
           let phrased = MathQuantity.phrase(reading.latex) ?? expression.flatMap(MathQuantity.phrase) {
            kind = .quantity
            expression = phrased
        }
        // "pH = -log(0.001)", "F = (2 N)(3)": the name is a label, the value is the right side.
        if [.arithmetic, .evaluate, .simplify, .quantity].contains(kind), let text = expression,
           let match = text.wholeMatch(of: /\s*[A-Za-z][A-Za-z_0-9]*\s*=\s*([^=]+)/) {
            expression = String(match.output.1)
        }
        if kind == .limit, expression == nil || lower == nil, let parts = limitParts(reading.latex) {
            variable = variable ?? parts.variable
            lower = lower ?? parts.point
            expression = expression ?? parts.function
        }
        if expression == nil, [.arithmetic, .evaluate, .simplify, .quantity].contains(kind) {
            var fromLatex = MathLatex.calculatorSyntax(reading.latex).trimmingCharacters(in: .whitespaces)
            while fromLatex.hasSuffix("=") { fromLatex = String(fromLatex.dropLast()).trimmingCharacters(in: .whitespaces) }
            let parses = kind == .quantity ? (try? MathQuantity.prepare(fromLatex)).flatMap { try? MathExpression($0) } != nil
                : (try? MathExpression(fromLatex)) != nil
            if !fromLatex.isEmpty, !fromLatex.contains("="), parses { expression = fromLatex }
        }
        // "(8.99e9 N m^2/C^2)(2e-6 C)..." read as bare arithmetic: the LaTeX kept the units, so it's a quantity.
        if [.arithmetic, .evaluate].contains(kind) {
            var withUnits = MathLatex.calculatorSyntax(reading.latex).trimmingCharacters(in: .whitespaces)
            while withUnits.hasSuffix("=") { withUnits = String(withUnits.dropLast()).trimmingCharacters(in: .whitespaces) }
            if !withUnits.contains("="), let measured = try? MathQuantity.evaluate(withUnits), !measured.dimension.isNone {
                kind = .quantity
                expression = withUnits
            }
        }
        // "eigenvalues [[2 1],[1 2]]" in the expression: a matrix operation written as text.
        if [.arithmetic, .evaluate, .simplify, .other].contains(kind), let text = expression,
           let written = writtenMatrixOperation(text) {
            kind = .matrix
            matrixOperation = written.operation
            matrices = [written.rows]
            expression = nil
        }
        // ∫∫ read as one integral (the outer variable left over in the integrand): rebuilt from the LaTeX.
        // Also when the reader wrote nested int( calls but left the bounds a single integral needs empty.
        if [.definiteIntegral, .evaluate].contains(kind), !(expression ?? "").contains("int(") || (kind == .definiteIntegral && lower == nil),
           let nested = nestedIntegral(reading.latex) {
            kind = .evaluate
            expression = nested
            variable = nil
            lower = nil
        }
        // A power or a multiple written outside the brackets, read as a matrix alone.
        if kind == .matrix, let only = matrices, only.count == 1 {
            if [.power, .multiply, nil].contains(matrixOperation), let exponent = matrixExponent(reading.latex) {
                matrixOperation = .power
                matrices = only + [[[exponent]]]
            } else if [.scale, .multiply, nil].contains(matrixOperation), let factor = matrixScalar(reading.latex) {
                matrixOperation = .scale
                matrices = [[[factor]]] + only
            }
        }
        if [.arithmetic, .evaluate].contains(kind), let expression, let parsed = try? MathExpression(expression), !parsed.variables.isEmpty {
            kind = .simplify
        }
        // "y' = 2y, y(0) = 3": a condition beside the equation, read as a second equation or left out.
        var equation = reading.equation
        var equations = reading.equations
        if kind == .system, let all = equations,
           let ode = all.first(where: { MathVerifier.derivativeNames($0.left + $0.right) != $0.left + $0.right }) {
            let conditions = all.filter { $0 != ode }.flatMap { initialConditions("\($0.left) = \($0.right)") }
            if conditions.count == all.count - 1 {
                kind = .differentialEquation
                equation = ode
                equations = conditions.isEmpty ? nil : conditions
            }
        }
        // "dy/dx = 2y" with the equation left out: the LaTeX has it.
        if kind == .differentialEquation, equation == nil {
            let sides = MathLatex.calculatorSyntax(reading.latex).components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            if sides.count == 2, !sides[0].isEmpty, !sides[1].isEmpty { equation = MathReading.Equation(left: sides[0], right: sides[1]) }
        }
        if kind == .differentialEquation, equations?.isEmpty ?? true {
            let found = initialConditions(reading.latex)
            if !found.isEmpty { equations = found }
        }
        let changed = kind != reading.kind || expression != reading.expression || lower != reading.lower
            || variable != reading.variable || matrixOperation != reading.matrixOperation || matrices != reading.matrices
            || equation != reading.equation || equations != reading.equations
        let adjusted = changed ? MathReading(
            readable: reading.readable, kind: kind, latex: reading.latex, variable: variable,
            // A system's unknowns aren't an ODE's dependent variable.
            variables: kind == .differentialEquation && reading.kind == .system ? nil : reading.variables,
            expression: expression, equation: kind == .simplify ? nil : equation, equations: equations,
            lower: lower, upper: reading.upper, matrixOperation: matrixOperation, matrices: matrices,
            answer: reading.answer, skills: reading.skills
        ) : reading
        if changed {
            logger.info("Reclassified a \(reading.kind.rawValue, privacy: .public) reading as \(kind.rawValue, privacy: .public) with expression \(expression ?? "nil")")
        }
        return splittingLetterProducts(adjusted)
    }

    // "\begin{bmatrix}1&1\\0&1\end{bmatrix}^3": the power written outside the brackets.
    static func matrixExponent(_ latex: String) -> String? {
        // A whole-number power only: "^{1/2}" or "^{2.5}" is not "^1" or "^2".
        latex.firstMatch(of: /(?:\\end\{[a-z]*matrix\}|\]\s*\])\s*\^\s*(?:\{\s*(-?\d+)\s*\}|(-?\d)(?![\d.\/]))/)
            .map { String($0.output.1 ?? $0.output.2 ?? "") }
    }

    // "3\begin{bmatrix}...": the number written before the brackets.
    static func matrixScalar(_ latex: String) -> String? {
        latex.firstMatch(of: /^\s*(-?\d+(?:\.\d+)?)\s*(?:\\cdot|\\times)?\s*\\(?:left)?\(?\s*\\?begin\{/).map { String($0.output.1) }
    }

    // "\int_0^1\int_0^2 xy\,dy\,dx" as "int(int(x*y, y, 0, 2), x, 0, 1)": the ∫ nearest the integrand goes with the
    // first differential. Nil unless there are two or more ∫ and one differential for each.
    static func nestedIntegral(_ latex: String) -> String? {
        var rest = latex.trimmingCharacters(in: .whitespaces)
        while rest.hasSuffix("=") { rest = String(rest.dropLast()).trimmingCharacters(in: .whitespaces) }
        var bounds: [(String, String)] = []
        let piece = #"(\{[^{}]*\}|[^\s\^_\\{}])"#
        let integral = try! NSRegularExpression(pattern: #"^\s*\\int_"# + piece + #"\^"# + piece + #"\s*"#)
        while let match = integral.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let low = Range(match.range(at: 1), in: rest), let high = Range(match.range(at: 2), in: rest),
              let whole = Range(match.range, in: rest) {
            let unbrace = { (text: Substring) in MathLatex.calculatorSyntax(String(text).trimmingCharacters(in: CharacterSet(charactersIn: "{}"))) }
            bounds.append((unbrace(rest[low]), unbrace(rest[high])))
            rest = String(rest[whole.upperBound...])
        }
        guard bounds.count >= 2 else { return nil }
        var differentials: [String] = []
        // LaTeX's thin, medium and negative spaces before each differential (\, \; \!), not a bare ";".
        let trailing = try! NSRegularExpression(pattern: #"(?:\\[,;:!]|\s)*d([a-z])\s*$"#)
        while differentials.count < bounds.count,
              let match = trailing.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let name = Range(match.range(at: 1), in: rest), let whole = Range(match.range, in: rest) {
            differentials.insert(String(rest[name]), at: 0)
            rest = String(rest[..<whole.lowerBound])
        }
        guard differentials.count == bounds.count, Set(differentials).count == differentials.count else { return nil }
        var body = MathLatex.calculatorSyntax(rest).trimmingCharacters(in: .whitespaces)
        // "xyz" in the integrand is a product of the variables of integration.
        let letters = Set(differentials.compactMap(\.first))
        body = body.replacing(/[a-z]{2,}(?![a-z(])/) { match in
            let word = String(match.output)
            return word.allSatisfy({ letters.contains($0) }) ? word.map(String.init).joined(separator: "*") : word
        }
        guard (try? MathExpression(body)) != nil else { return nil }
        // Written outermost first; the first differential is innermost.
        for (index, (low, high)) in bounds.enumerated().reversed() {
            body = "int(\(body), \(differentials[bounds.count - 1 - index]), \(low), \(high))"
        }
        return (try? MathExpression(body)) != nil ? body : nil
    }

    // "y(0) = 3", "y'(0) = 1" written beside an equation.
    static func initialConditions(_ text: String) -> [MathReading.Equation] {
        text.replacingOccurrences(of: "′", with: "'").matches(of: /y('{0,2})\(\s*([^()]+?)\s*\)\s*=\s*([^,;=\\]+?)\s*(?=$|,|;|\\\\|\\,|\s+y)/)
            .map { MathReading.Equation(left: "y\($0.output.1)(\($0.output.2))", right: MathLatex.calculatorSyntax(String($0.output.3))) }
    }

    // "lim_{x \to \infty} \frac{3x^2 + 1}{x^2}" as (x, inf, (3x^2 + 1)/(x^2)).
    static func limitParts(_ latex: String) -> (variable: String, point: String, function: String)? {
        guard let match = latex.firstMatch(of: /\\?lim_\{?\s*([A-Za-z])\s*(?:\\to|\\rightarrow|→|->)\s*([^}]+?)\s*\}?\s+(.+)$/)
        else { return nil }
        var function = MathLatex.calculatorSyntax(String(match.output.3)).trimmingCharacters(in: .whitespaces)
        while function.hasSuffix("=") { function = String(function.dropLast()).trimmingCharacters(in: .whitespaces) }
        let point = MathLatex.calculatorSyntax(String(match.output.2)).replacingOccurrences(of: "∞", with: "inf")
        guard (try? MathExpression(function)) != nil, (try? MathExpression(point)) != nil else { return nil }
        return (String(match.output.1), point, function)
    }

    // "det [[1 2],[3 4]]", "eigenvalues([[2, 1], [1, 2]])": the operation and the rows.
    static func writtenMatrixOperation(_ text: String) -> (operation: MathReading.MatrixOperation, rows: [[String]])? {
        guard let match = text.wholeMatch(of: /\s*(eigenvalues|det|determinant|trace|tr|rank|transpose|inverse)\s*\(?\s*\[\s*\[(.+)\]\s*\]\s*\)?\s*/)
        else { return nil }
        let operation: MathReading.MatrixOperation = switch String(match.output.1) {
        case "eigenvalues": .eigenvalues
        case "det", "determinant": .determinant
        case "trace", "tr": .trace
        case "rank": .rank
        case "transpose": .transpose
        default: .inverse
        }
        let rows = String(match.output.2).split(separator: /\]\s*,?\s*\[/).map { row in
            row.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        }
        guard let width = rows.first?.count, width > 0, rows.allSatisfy({ $0.count == width }) else { return nil }
        return (operation, rows)
    }

    // "2xy" for 2*x*y when x and y are the problem's own single-letter variables and "xy" isn't one: small models write
    // products the way they're handwritten, which calculator syntax reads as one name.
    static func splittingLetterProducts(_ reading: MathReading) -> MathReading {
        let problem = [reading.expression, reading.equation?.left, reading.equation?.right].compactMap { $0 }
            + (reading.equations ?? []).flatMap { [$0.left, $0.right] }
        let names = problem.compactMap { try? MathExpression($0) }.reduce(Set<String>()) { $0.union($1.variables) }
        let letters = Set(names.filter { $0.count == 1 }.compactMap(\.first))
        guard letters.count >= 2, let answer = reading.answer else { return reading }
        func split(_ text: String) -> String {
            text.replacing(/[A-Za-z]{2,}(?![A-Za-z_(])/) { match in
                let word = String(match.output)
                guard !names.contains(word), word.allSatisfy({ letters.contains($0) }),
                      MathExpression.Function.named(word) == nil, MathExpression.constantNames[word] == nil,
                      MathExpression.Calculus(rawValue: word) == nil else { return word }
                return word.map(String.init).joined(separator: "*")
            }
        }
        let fixed = MathReading.Answer(displayLines: answer.displayLines.map(split), values: answer.values.map(split),
                                       expression: answer.expression.map(split), matrix: answer.matrix, work: answer.work)
        guard fixed != answer else { return reading }
        logger.info("Split letter products in the answer: \(answer.expression ?? answer.values.joined(separator: ", ")) -> \(fixed.expression ?? fixed.values.joined(separator: ", "))")
        return reading.replacingAnswer(fixed)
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
