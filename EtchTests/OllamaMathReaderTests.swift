import Testing
import PencilKit
import UIKit
@testable import Etch

// Its own stub, not MathStubProtocol: that one's replies are shared state, and the Claude suite runs alongside this one.
final class OllamaStubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status = 200
        var headers: [String: String] = ["content-type": "application/json"]
        var body = Data()
        var failure: URLError?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var captured: [(request: URLRequest, body: Data)] = []

    static func reset(_ newReplies: [Reply]) {
        lock.withLock {
            replies = newReplies
            captured = []
        }
    }

    static var requests: [(request: URLRequest, body: Data)] { lock.withLock { captured } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let reply: Reply? = Self.lock.withLock {
            Self.captured.append((request, body))
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        guard let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct OllamaMathReaderTests {
    static let png: Data = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    static let reading = """
    {"readable":true,"kind":"derivative","latex":"x^2","variable":"x","expression":"x^2","equation":null,"lower":null,\
    "upper":null,"matrix_operation":null,"matrices":null,\
    "answer":{"display_lines":["2x"],"values":[],"expression":"2*x","matrix":null}}
    """

    static func chat(_ content: String, doneReason: String = "stop") -> Data {
        let escaped = String(decoding: try! JSONSerialization.data(withJSONObject: [content]), as: UTF8.self).dropFirst().dropLast()
        return Data("""
        {"model":"qwen3-vl:8b","created_at":"2026-11-16T00:00:00Z","message":{"role":"assistant","content":\(escaped)},\
        "done":true,"done_reason":"\(doneReason)","total_duration":4200000000,"load_duration":900000000,\
        "prompt_eval_count":1800,"eval_count":120}
        """.utf8)
    }

    private func reader(token: String? = "secret-token") -> OllamaMathReader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaStubProtocol.self]
        return OllamaMathReader(
            server: .init(baseURL: URL(string: "https://math.example.ngrok.app")!, model: "qwen3-vl:8b", token: token),
            session: URLSession(configuration: configuration)
        )
    }

    @Test func sendsThePictureSchemaAndTokenToApiChat() async throws {
        OllamaStubProtocol.reset([.init(body: Self.chat(Self.reading))])
        let reading = try await reader().read(image: Self.png, hint: .solveFor(variable: "x"))
        #expect(reading.kind == .derivative)
        #expect(reading.answer?.displayLines == ["2x"])

        let sent = try #require(OllamaStubProtocol.requests.first)
        #expect(sent.request.url?.absoluteString == "https://math.example.ngrok.app/api/chat")
        #expect(sent.request.value(forHTTPHeaderField: "x-etch-token") == "secret-token")
        #expect(sent.request.value(forHTTPHeaderField: "ngrok-skip-browser-warning") == "1")
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(body["model"] as? String == "qwen3-vl:8b")
        #expect(body["stream"] as? Bool == false)
        let format = try #require(body["format"] as? [String: Any])
        #expect((format["properties"] as? [String: Any])?["answer"] != nil, "the reading schema constrains the output")
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "system")
        #expect(messages.last?["images"] as? [String] == [Self.png.base64EncodedString()])
        #expect((messages.last?["content"] as? String)?.contains("x =") == true)
        #expect((messages.first?["content"] as? String)?.contains("\"display_lines\"") == true, "the schema is in the prompt too")
        let request = try #require(messages.last?["content"] as? String)
        #expect(request.count < 600, "only the per-request words follow the picture, so the cached prompt covers the examples")
    }

    @Test func theLocalModelMayLeaveOutKeysItHasNothingFor() throws {
        let schema = try #require(try JSONSerialization.jsonObject(with: ClaudeMathSchema.compactReading.serialized()) as? [String: Any])
        #expect(schema["required"] as? [String] == ["readable", "kind", "latex"])
        let full = try #require(try JSONSerialization.jsonObject(with: ClaudeMathSchema.reading.serialized()) as? [String: Any])
        #expect((full["required"] as? [String])?.count == 14, "Claude's schema still requires every key")
        let reply = #"{"readable":true,"kind":"arithmetic","latex":"3+3","expression":"3+3","answer":{"display_lines":["6"]}}"#
        let reading = try JSONDecoder().decode(MathReading.self, from: Data(reply.utf8))
        #expect(reading.answer?.values == [] && reading.variable == nil && reading.matrices == nil)
        #expect(MathVerifier.verify(reading.recomputingOnDevice()) == .verified(display: ["6"]))
    }

    @Test func warmingAsksForOneTokenWithTheSameFixedPrompt() async throws {
        OllamaStubProtocol.reset([.init(body: Self.chat("{"))])
        try await reader().warm()
        let sent = try #require(OllamaStubProtocol.requests.first)
        #expect(sent.request.value(forHTTPHeaderField: "x-etch-token") == "secret-token")
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect((body["options"] as? [String: Any])?["num_predict"] as? Int == 1)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.first?["content"] as? String == OllamaMathPrompt.system + OllamaMathReader.schemaInstruction,
                "the prefix a real read starts with, so the prompt cache holds it")
    }

    @Test func aWarmUpTurnedAwayThrows() async {
        OllamaStubProtocol.reset([.init(status: 403, headers: ["content-type": "text/plain"], body: Data("Forbidden".utf8))])
        await #expect(throws: OllamaMathError.self) { try await reader().warm() }
    }

    @Test func noTokenSendsNoTokenHeader() async throws {
        OllamaStubProtocol.reset([.init(body: Self.chat(Self.reading))])
        _ = try await reader(token: nil).read(image: Self.png, hint: .equals)
        #expect(OllamaStubProtocol.requests.first?.request.value(forHTTPHeaderField: "x-etch-token") == nil)
    }

    @Test func aRefusedTokenIsUnauthorized() async {
        OllamaStubProtocol.reset([.init(status: 403, headers: ["content-type": "text/plain"], body: Data("Forbidden".utf8))])
        await #expect(throws: OllamaMathError.unauthorized(status: 403, message: "Forbidden")) {
            try await reader().read(image: Self.png, hint: .equals)
        }
    }

    @Test func aMissingModelSaysWhichOne() async {
        OllamaStubProtocol.reset([.init(status: 404, body: Data(#"{"error":"model 'qwen3-vl:8b' not found"}"#.utf8))])
        await #expect(throws: OllamaMathError.modelMissing(model: "qwen3-vl:8b", message: "model 'qwen3-vl:8b' not found")) {
            try await reader().read(image: Self.png, hint: .equals)
        }
    }

    @Test func aTunnelWithNoAgentIsOffline() async {
        OllamaStubProtocol.reset([.init(status: 404, headers: ["ngrok-error-code": "ERR_NGROK_3200"], body: Data("endpoint offline".utf8))])
        await #expect(throws: OllamaMathError.offline("endpoint offline")) {
            try await reader().read(image: Self.png, hint: .equals)
        }
    }

    @Test func anUnreachableHostIsOffline() async {
        OllamaStubProtocol.reset([.init(failure: URLError(.cannotConnectToHost)), .init(failure: URLError(.cannotConnectToHost))])
        await #expect {
            try await reader().read(image: Self.png, hint: .equals)
        } throws: { error in
            if case OllamaMathError.offline = error { return true }
            return false
        }
        #expect(OllamaStubProtocol.requests.count == 2, "tried once more before giving up")
    }

    // Seen on the iPad as "can't reach the Mac": ngrok reconnecting, or a dropped connection a second try gets past.
    @Test func aDroppedConnectionOrReconnectingTunnelIsTriedOnceMore() async throws {
        OllamaStubProtocol.reset([.init(failure: URLError(.networkConnectionLost)), .init(body: Self.chat(Self.reading))])
        _ = try await reader().read(image: Self.png, hint: .equals)
        OllamaStubProtocol.reset([.init(status: 502, body: Data("reconnecting".utf8)), .init(body: Self.chat(Self.reading))])
        _ = try await reader().read(image: Self.png, hint: .equals)
        #expect(OllamaStubProtocol.requests.count == 2)
    }

    @Test func theUnreachableHintNamesTheRoute() {
        let defaults = UserDefaults(suiteName: "etch-reach-\(UUID().uuidString)")!
        defaults.set("cadens-macbook-pro.tail104c7c.ts.net", forKey: MathEngine.ollamaURLKey)
        #expect(MathEngine.unreachableHint(defaults).contains("Tailscale on here"))
        defaults.set("https://958b.ngrok-free.app", forKey: MathEngine.ollamaURLKey)
        #expect(MathEngine.unreachableHint(defaults).contains("block ngrok"))
    }

    @Test func aReplyWrappedInACodeFenceStillDecodes() async throws {
        OllamaStubProtocol.reset([.init(body: Self.chat("Here it is:\n```json\n\(Self.reading)\n```"))])
        let reading = try await reader().read(image: Self.png, hint: .equals)
        #expect(reading.answer?.expression == "2*x")
    }

    @Test func aDerivativeWrittenOnlyAsADisplayLineGetsItsResult() {
        let reading = MathReading(readable: true, kind: .derivative, latex: "", variable: "x", expression: "x^3", equation: nil,
                                  lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["3x^2"], values: [], expression: nil, matrix: nil))
        #expect(MathReading.filledIn(reading).answer?.expression == "3x^2")
        #expect(MathVerifier.verify(MathReading.filledIn(reading)) == .verified(display: ["3x^2"]))
    }

    @Test func anAntiderivativeLosesItsConstantWhenFilledIn() {
        let reading = MathReading(readable: true, kind: .indefiniteIntegral, latex: "", variable: "x", expression: "2x", equation: nil,
                                  lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["x^2 + C"], values: [], expression: nil, matrix: nil))
        #expect(MathReading.filledIn(reading).answer?.expression == "x^2")
    }

    @Test func aWrongDisplayOnlyDerivativeIsStillRejected() {
        let reading = MathReading(readable: true, kind: .derivative, latex: "", variable: "x", expression: "x^3", equation: nil,
                                  lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["3x"], values: [], expression: nil, matrix: nil))
        guard case .rejected = MathVerifier.verify(MathReading.filledIn(reading)) else {
            Issue.record("a wrong derivative filled in from its display line was not rejected")
            return
        }
    }

    @Test func aMatrixWithoutDisplayLinesIsWrittenFromItsEntries() {
        let reading = MathReading(readable: true, kind: .matrix, latex: "", variable: nil, expression: nil, equation: nil,
                                  lower: nil, upper: nil, matrixOperation: .multiply,
                                  matrices: [[["1", "2"], ["3", "4"]], [["5", "6"], ["7", "8"]]],
                                  answer: .init(displayLines: [], values: [], expression: nil, matrix: [["19", "22"], ["43", "50"]]))
        #expect(MathVerifier.verify(MathReading.filledIn(reading)) == .verified(display: ["[19 22]", "[43 50]"]))
    }

    @Test func aMatrixProductWithASlipIsRedoneOnTheDevice() {
        let reading = MathReading(readable: true, kind: .matrix, latex: "", variable: nil, expression: nil, equation: nil,
                                  lower: nil, upper: nil, matrixOperation: .multiply,
                                  matrices: [[["2", "0"], ["1", "3"]], [["1", "4"], ["2", "5"]]],
                                  answer: .init(displayLines: ["[2 8]", "[7 23]"], values: [], expression: nil, matrix: [["2", "8"], ["7", "23"]]))
        guard case .rejected = MathVerifier.verify(reading) else {
            Issue.record("the slip should fail as read")
            return
        }
        #expect(MathVerifier.verify(reading.recomputingOnDevice()) == .verified(display: ["[2 8]", "[7 19]"]))
    }

    @Test func matrixSumsTransposesAndDeterminantsAreRedoneOnTheDevice() {
        func reading(_ operation: MathReading.MatrixOperation, _ matrices: [[[String]]]) -> MathReading {
            MathReading(readable: true, kind: .matrix, latex: "", variable: nil, expression: nil, equation: nil, lower: nil,
                        upper: nil, matrixOperation: operation, matrices: matrices, answer: nil)
        }
        #expect(reading(.subtract, [[["5", "1"]], [["2", "3"]]]).recomputingOnDevice().answer?.matrix == [["3", "-2"]])
        #expect(reading(.transpose, [[["1", "2", "3"]]]).recomputingOnDevice().answer?.displayLines == ["[1]", "[2]", "[3]"])
        #expect(reading(.determinant, [[["1", "2"], ["3", "4"]]]).recomputingOnDevice().answer?.matrix == [["-2"]])
        #expect(reading(.multiply, [[["1", "x"]], [["2"], ["3"]]]).recomputingOnDevice().answer == nil, "symbolic entries stay with the reader")
    }

    @Test(arguments: [
        ("\\frac{3}{4} + \\frac{1}{6}", "(3)/(4) + (1)/(6)"),
        ("\\frac{1}{x}", "(1)/(x)"),
        ("\\frac{\\frac{1}{2}}{x+1}", "((1)/(2))/(x+1)"),
        ("\\sqrt{x^2+1} \\cdot 2", "sqrt(x^2+1) * 2"),
        ("x^{2} \\sin(x)", "x^(2) sin(x)"),
        ("e^{-x^2/2}", "e^(-x^2/2)"),
        ("3x + 1", "3x + 1"),
    ])
    func latexBecomesCalculatorSyntax(latex: String, expected: String) {
        #expect(MathLatex.calculatorSyntax(latex) == expected)
    }

    @Test func aStackedFractionSumReadInLatexIsAnswered() {
        let reading = MathReading(readable: true, kind: .arithmetic, latex: "", variable: nil,
                                  expression: "\\frac{3}{4} + \\frac{1}{6}", equation: nil, lower: nil, upper: nil,
                                  matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["11/12"], values: ["\\frac{11}{12}"], expression: nil, matrix: nil))
        #expect(MathVerifier.verify(reading.normalizingLatex()) == .verified(display: ["11/12"]))
    }

    private static func loose(_ kind: MathReading.Kind, latex: String, expression: String?, equation: MathReading.Equation? = nil,
                              display: [String], values: [String] = [], answerExpression: String? = nil) -> MathReading {
        MathReading(readable: true, kind: kind, latex: latex, variable: "x", expression: expression, equation: equation,
                    lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: display, values: values, expression: answerExpression, matrix: nil))
    }

    @Test func aSumWithItsProblemOnlyInLatexIsStillChecked() {
        let reading = MathReading.reclassified(Self.loose(.arithmetic, latex: "\\frac{144}{12}", expression: nil, display: ["12"], values: ["12"]), hint: .equals)
        #expect(reading.expression == "(144)/(12)")
        #expect(MathVerifier.verify(reading.recomputingOnDevice()) == .verified(display: ["12"]))
    }

    @Test func anExpressionBeforeTheEqualsIsNeverAnEquation() {
        let read = Self.loose(.solve, latex: "\\frac{x^2-1}{x-1} =", expression: nil, equation: .init(left: "(x^2 - 1)/(x - 1)", right: ""), display: ["x + 1"])
        let reading = MathReading.filledIn(MathReading.reclassified(read, hint: .equals))
        #expect(reading.kind == .simplify)
        #expect(MathVerifier.verify(reading) == .verified(display: ["x + 1"]))
    }

    @Test func anEvaluationWithLettersIsASimplification() {
        let read = Self.loose(.evaluate, latex: "(x+2)^2", expression: "(x + 2)^2", display: ["x^2 + 4x + 4"])
        let reading = MathReading.filledIn(MathReading.reclassified(read, hint: .equals))
        #expect(reading.kind == .simplify)
        #expect(MathVerifier.verify(reading) == .verified(display: ["x^2 + 4x + 4"]))
        let wrong = MathReading.filledIn(MathReading.reclassified(Self.loose(.evaluate, latex: "", expression: "(x + 2)^2", display: ["x^2 + 4"]), hint: .equals))
        guard case .rejected = MathVerifier.verify(wrong) else {
            Issue.record("a wrong expansion was not rejected")
            return
        }
    }

    @Test func bareFunctionArgumentsGetParentheses() {
        #expect(MathLatex.calculatorSyntax("(sin theta)^2 + (cos theta)^2") == "(sin(theta))^2 + (cos(theta))^2")
        #expect(MathLatex.calculatorSyntax("sin(x) + ln x") == "sin(x) + ln(x)")
        // Found in review: the power was left outside, so sin x^2 read as sin(x)^2 and a right answer was refused.
        #expect(MathLatex.calculatorSyntax("sin x^2") == "sin(x^2)")
        #expect(MathLatex.calculatorSyntax("ln x^2 + 1") == "ln(x^2) + 1")
        #expect(MathLatex.calculatorSyntax("cos x^(2) + 1") == "cos(x^(2)) + 1")
    }

    @Test func aCutOffReplyIsTruncated() async {
        OllamaStubProtocol.reset([.init(body: Self.chat(#"{"readable":true,"#, doneReason: "length"))])
        await #expect(throws: OllamaMathError.truncated) {
            try await reader().read(image: Self.png, hint: .equals)
        }
    }

    @Test func jsonThatIsntAReadingIsADecodingError() async {
        OllamaStubProtocol.reset([.init(body: Self.chat(#"{"answer":"2x"}"#))])
        await #expect {
            try await reader().read(image: Self.png, hint: .equals)
        } throws: { error in
            if case OllamaMathError.decoding = error { return true }
            return false
        }
    }

    @Test(arguments: [
        ("https://abc.ngrok-free.app", "https://abc.ngrok-free.app"),
        ("abc.ngrok-free.app/", "https://abc.ngrok-free.app"),
        (" https://abc.ngrok-free.app/api/ ", "https://abc.ngrok-free.app"),
        ("cadens-macbook-pro.tail104c7c.ts.net", "http://cadens-macbook-pro.tail104c7c.ts.net"),
        ("http://cadens-macbook-pro.tail104c7c.ts.net/", "http://cadens-macbook-pro.tail104c7c.ts.net"),
    ])
    func pastedAddressesAreNormalized(text: String, expected: String) {
        #expect(MathEngine.normalizedURL(text)?.absoluteString == expected)
    }

    @Test func plainHttpIsRefused() {
        #expect(MathEngine.normalizedURL("http://192.168.1.4:11434") == nil)
        #expect(MathEngine.normalizedURL("http://evil.example/x.ts.net") == nil, "only the host decides")
        #expect(MathEngine.normalizedURL("http://ts.net.example.com") == nil)
    }

    @Test func theServerNeedsAnAddressAndDefaultsTheModel() throws {
        let defaults = try #require(UserDefaults(suiteName: "OllamaMathReaderTests-\(UUID().uuidString)"))
        #expect(MathEngine.ollamaServer(defaults, token: nil) == nil)
        #expect(MathEngine.current(defaults) == .claude)
        defaults.set("abc.ngrok-free.app", forKey: MathEngine.ollamaURLKey)
        let server = try #require(MathEngine.ollamaServer(defaults, token: "t"))
        #expect(server.model == OllamaMathReader.defaultModel)
        #expect(server.token == "t")
    }

    @Test func aFirstLaunchUsesOllamaOnTheMacThroughFunnel() throws {
        let defaults = try #require(UserDefaults(suiteName: "OllamaMathReaderTests-\(UUID().uuidString)"))
        MathEngine.adoptDefaults(defaults)
        #expect(MathEngine.current(defaults) == .ollama)
        let server = try #require(MathEngine.ollamaServer(defaults, token: "t"))
        #expect(server.baseURL.absoluteString == MathEngine.defaultOllamaURL)
        #expect(server.baseURL.scheme == "https", "Funnel answers off the tailnet only over https")
    }

    @Test func anNgrokAddressMovesToFunnelButAChosenEngineStays() throws {
        let defaults = try #require(UserDefaults(suiteName: "OllamaMathReaderTests-\(UUID().uuidString)"))
        defaults.set(MathEngine.claude.rawValue, forKey: MathEngine.storageKey)
        defaults.set("https://958b.ngrok-free.app", forKey: MathEngine.ollamaURLKey)
        MathEngine.adoptDefaults(defaults)
        #expect(MathEngine.current(defaults) == .claude)
        #expect(defaults.string(forKey: MathEngine.ollamaURLKey) == MathEngine.defaultOllamaURL)
    }

    @Test func theDefaultsAreAdoptedOnceSoLaterChoicesStick() throws {
        let defaults = try #require(UserDefaults(suiteName: "OllamaMathReaderTests-\(UUID().uuidString)"))
        defaults.set("https://ollama.example.com", forKey: MathEngine.ollamaURLKey)
        MathEngine.adoptDefaults(defaults)
        #expect(defaults.string(forKey: MathEngine.ollamaURLKey) == "https://ollama.example.com", "an address of the writer's own stays")
        defaults.set(MathEngine.claude.rawValue, forKey: MathEngine.storageKey)
        defaults.set("https://abc.ngrok-free.app", forKey: MathEngine.ollamaURLKey)
        MathEngine.adoptDefaults(defaults)
        #expect(MathEngine.current(defaults) == .claude)
        #expect(defaults.string(forKey: MathEngine.ollamaURLKey) == "https://abc.ngrok-free.app")
    }

    @Test func theWritersOwnEqualsSignLeavesAProblemToWorkOut() {
        func read(_ kind: MathReading.Kind, latex: String, left: String) -> MathReading {
            MathReading(readable: true, kind: kind, latex: latex, variable: nil, expression: nil,
                        equation: MathReading.Equation(left: left, right: "="), lower: nil, upper: nil,
                        matrixOperation: nil, matrices: nil, answer: nil)
        }
        let root = MathReading.reclassified(read(.solve, latex: "\\sqrt{10} =", left: "sqrt(10)"), hint: .equals)
        #expect(root.kind == .simplify && root.expression == "sqrt(10)")
        let constant = MathReading.reclassified(read(.differentialEquation, latex: "\\frac{d}{dx}7 =", left: "d/dx 7"), hint: .equals)
        #expect(constant.kind == .derivative && constant.expression == "7" && constant.variable == "x")
        let worked = constant.recomputingOnDevice()
        #expect(worked.answer?.displayLines == ["0"])
        guard case .verified = MathVerifier.verify(worked) else { Issue.record("d/dx 7 = 0 didn't verify"); return }
        let otherLetter = MathReading.reclassified(read(.differentialEquation, latex: "\\frac{d}{dx} u =", left: "d/dx u"), hint: .equals)
        #expect(otherLetter.kind == .differentialEquation, "d/dx u more likely misread an x than asks for 0")
    }


    // Seen in the live catalog: each was read right and then refused.
    @Test func catalogReadingsThatWereRightAreNowWorkedOut() {
        func worked(_ reading: MathReading) -> MathReading {
            MathReading.filledIn(MathReading.reclassified(reading, hint: .equals)).recomputingOnDevice()
        }
        let pH = worked(Self.loose(.quantity, latex: "pH\\ of\\ 0.001\\ M\\ HCl =", expression: "pH of 0.001 M HCl", display: ["3"], values: ["3"]))
        #expect(pH.expression == "pH(0.001)")
        #expect(MathVerifier.verify(pH) == .verified(display: ["3"]))
        let moles = worked(Self.loose(.quantity, latex: "36\\,g\\,of\\,H_2O\\,in\\,mol", expression: "36 g of H2O in mol", display: ["2 mol"], values: ["2 mol"]))
        guard case .verified = MathVerifier.verify(moles) else { Issue.record("36 g of water in mol: \(MathVerifier.verify(moles))"); return }
        let gradient = worked(Self.loose(.gradient, latex: "\\nabla(x^2 + y^2)", expression: "x^2 + y^2", display: ["2x, 2y"]))
        #expect(gradient.answer?.displayLines == ["(2x, 2y)"])
        let growth = MathReading.reclassified(Self.loose(.differentialEquation, latex: "\\frac{dy}{dx} = 2y", expression: nil, display: ["y = Ce^{2x}"]), hint: .equals)
        #expect(growth.equation != nil, "the equation is in the LaTeX")
        #expect(MathReading.matrixExponent("[[1, 1], [0, 1]]^3") == "3")
        #expect(MathReading.matrixExponent("[[4, 0], [0, 9]]^{1/2}") == nil)
        #expect(MathReading.matrixExponent("[[4, 0], [0, 9]]^2.5") == nil)
        let triple = MathReading.reclassified(Self.loose(.definiteIntegral, latex: "\\int_0^1\\int_0^1\\int_0^1 xyz\\,dz\\,dy\\,dx",
                                                              expression: "int(int(int(x*y*z, z, 0, 1), y, 0, 1), x, 0, 1)", display: ["1/8"]), hint: .equals)
        #expect(triple.kind == .evaluate)
        #expect(MathVerifier.verify(triple.recomputingOnDevice()) == .verified(display: ["1/8"]))
    }

}

// Real reads through the writer's tunnel, skipped unless ETCH_OLLAMA_URL is set (pass TEST_RUNNER_ETCH_OLLAMA_URL,
// TEST_RUNNER_ETCH_OLLAMA_TOKEN and optionally TEST_RUNNER_ETCH_OLLAMA_MODEL to xcodebuild). Problems are written in
// the synthesized hand, read by the model, then checked by MathVerifier, as on the iPad.
@MainActor
struct OllamaMathLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_OLLAMA_URL"] != nil), .timeLimit(.minutes(10)))
    func liveReadsThroughTheTunnel() async throws {
        let environment = ProcessInfo.processInfo.environment
        let url = try #require(MathEngine.normalizedURL(environment["ETCH_OLLAMA_URL"] ?? "") ?? URL(string: environment["ETCH_OLLAMA_URL"] ?? ""))
        let model = environment["ETCH_OLLAMA_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? OllamaMathReader.defaultModel
        let reader = OllamaMathReader(server: .init(baseURL: url, model: model, token: environment["ETCH_OLLAMA_TOKEN"]))
        let problems: [(lines: [String], hint: MathHint)] = [
            (["∫ x^2 dx ="], .equals),
            (["∫ 2x dx ="], .equals),
            (["∫ cos(x) dx ="], .equals),
            (["d/dx x^3 ="], .equals),
            (["d/dx sin(2x) ="], .equals),
            (["x^2 - 5x + 6 = 0"], .solveFor(variable: nil)),
            (["2x + 3 = 7", "x ="], .solveFor(variable: nil)),
            (["[2 0] [1 4]", "[1 3] [2 5] ="], .equals),
            (["∫ e^x dx ="], .equals),
            (["d/dx x^2 sin(x) ="], .equals),
            (["3x - 4 = 2x + 5", "x ="], .solveFor(variable: nil)),
            (["x^2 = 9"], .solveFor(variable: nil)),
        ]
        var verified = 0
        for problem in problems {
            let strokes = MathAnswerWriter.strokes(lines: problem.lines, origin: CGPoint(x: 40, y: 80), xHeight: 18,
                                                   ink: PKInk(.pen, color: .black), width: 3)
            let picture = try #require(MathRegion.picture(of: strokes))
            let started = ContinuousClock.now
            let reading = try await reader.read(image: picture, hint: problem.hint)
            let verdict = MathVerifier.verify(reading.recomputingOnDevice())
            if case .verified = verdict { verified += 1 }
            print("ETCH-LIVE-JSON \(String(decoding: try JSONEncoder().encode(reading), as: UTF8.self))")
            print("ETCH-LIVE \(model) \(problem.lines.joined(separator: " / ")) in \(ContinuousClock.now - started): kind \(reading.kind.rawValue), latex \(reading.latex), display \(reading.answer?.displayLines ?? []), verdict \(verdict)")
        }
        print("ETCH-LIVE \(model) verified \(verified) of \(problems.count)")

        // The writer's own integral from 0 to 1 of 14^2, cut out by MathRegion as on the iPad.
        let fixture = try #require(Bundle(for: OllamaFixtureMarker.self).url(forResource: "ipad-integral-limits", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: fixture)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        let records = strokes.map(InkGestureSession.record(for:))
        let equals = Array(records.suffix(2))
        let region = try #require(MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) },
                                                    equalsStrokes: equals, in: Array(records.dropLast(2))))
        let ids = Set(region.strokes.map { $0.id })
        let picture = try #require(MathRegion.picture(of: strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) }))
        try picture.write(to: FileManager.default.temporaryDirectory.appending(path: "etch-live-integral.png"))
        let reading = try await reader.read(image: picture, hint: .equals)
        let conflict = MathRegion.conflict(between: reading, and: region)
        let verdict = conflict.map { MathVerifier.Verdict.rejected(reason: $0) } ?? MathVerifier.verify(reading.recomputingOnDevice())
        print("ETCH-LIVE-JSON \(String(decoding: try JSONEncoder().encode(reading), as: UTF8.self))")
        print("ETCH-LIVE \(model) real ∫(0→1) 14^2: read \(reading.plainProblem ?? "?") -> \(verdict)")

        // Written zoomed in with red ink: the small 2s came out as blobs read as 0 and a until the picture thinned them.
        for (name, expected) in [("ipad-raised-two", "x^2"), ("ipad-two-under-a-bar", "x/2")] {
            let url = try #require(Bundle(for: OllamaFixtureMarker.self).url(forResource: name, withExtension: "drawing"))
            let written = try PKDrawing(data: Data(contentsOf: url)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
            let marks = written.map(InkGestureSession.record(for:))
            let sign = Array(marks.suffix(2))
            let area = try #require(MathRegion.region(leftOf: sign.reduce(CGRect.null) { $0.union($1.bounds) },
                                                      equalsStrokes: sign, in: Array(marks.dropLast(2))))
            let kept = Set(area.strokes.map { $0.id })
            let png = try #require(MathRegion.picture(of: written.filter { kept.contains(InkGestureSession.record(for: $0).id) }))
            let read = try await reader.read(image: png, hint: .equals)
            print("ETCH-LIVE \(model) real \(name): \(read.latex)")
            #expect(read.expression?.replacingOccurrences(of: " ", with: "") == expected, "\(name) read as \(read.latex)")
        }
    }
}

@MainActor
struct MathWarmupTests {
    @Test func warmsOncePerIntervalAndLooksUpTheReaderOnlyWhenDue() async {
        let warmup = MathWarmup()
        let (calls, counter) = AsyncStream<Void>.makeStream()
        var lookups = 0
        let warm: () -> (@Sendable () async throws -> Void)? = {
            lookups += 1
            return { counter.yield() }
        }
        #expect(warmup.warmIfIdle(now: 100, warm))
        var iterator = calls.makeAsyncIterator()
        _ = await iterator.next()
        while warmup.isWarming { await Task.yield() }
        #expect(!warmup.warmIfIdle(now: 100 + MathWarmup.interval - 1, warm))
        #expect(lookups == 1, "strokes in between don't touch settings or the Keychain")
        #expect(warmup.warmIfIdle(now: 100 + MathWarmup.interval, warm))
        _ = await iterator.next()
        #expect(lookups == 2)
    }

    @Test func noReaderSetUpWaitsTheIntervalBeforeLookingAgain() {
        let warmup = MathWarmup()
        var lookups = 0
        #expect(!warmup.warmIfIdle(now: 0) { lookups += 1; return nil })
        #expect(!warmup.warmIfIdle(now: 60) { lookups += 1; return nil })
        #expect(lookups == 1)
    }
}

// The "=" asked the Keychain for a new reader every time; it's kept until a setting or a saved key changes.
@MainActor
struct MathReaderCacheTests {
    @Test func aReaderIsBuiltOnceUntilASettingChanges() throws {
        let defaults = try #require(UserDefaults(suiteName: "MathReaderCacheTests-\(UUID().uuidString)"))
        defaults.set(MathEngine.ollama.rawValue, forKey: MathEngine.storageKey)
        defaults.set("https://mac.example.ts.net", forKey: MathEngine.ollamaURLKey)
        let readers = MathReaders(defaults: defaults)
        #expect(readers.reader(explains: false) != nil)
        _ = readers.reader(explains: false)
        #expect(readers.builds == 1, "the second = reuses the reader")

        defaults.set("other-model", forKey: MathEngine.ollamaModelKey)
        _ = readers.reader(explains: false)
        #expect(readers.builds == 2, "a changed setting builds a new one")

        NotificationCenter.default.post(name: MathKeyStore.didChange, object: nil, userInfo: ["service": MathEngine.tokenStore.service])
        _ = readers.reader(explains: false)
        #expect(readers.builds == 3, "so does a saved or deleted key")
    }
}

private final class OllamaFixtureMarker {}
