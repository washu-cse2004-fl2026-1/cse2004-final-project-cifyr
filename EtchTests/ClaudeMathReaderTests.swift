import Foundation
import Testing
import UIKit
@testable import Etch

// Answers every request a session built by `stubbedSession()` makes, in order, and records what was sent.
final class MathStubProtocol: URLProtocol, @unchecked Sendable {
    enum Reply {
        case http(status: Int, headers: [String: String], body: Data)
        case failure(URLError)
    }

    struct Captured {
        let request: URLRequest
        let body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var captured: [Captured] = []

    static func reset(_ newReplies: [Reply]) {
        lock.withLock {
            replies = newReplies
            captured = []
        }
    }

    static var requests: [Captured] { lock.withLock { captured } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession moves httpBody into a stream before a protocol sees the request.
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
            Self.captured.append(Captured(request: request, body: body))
            return Self.replies.isEmpty ? nil : Self.replies.removeFirst()
        }
        switch reply {
        case .http(let status, let headers, let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case nil:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
        }
    }

    override func stopLoading() {}
}

final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    var sleeps: [Duration] { lock.withLock { recorded } }
    func record(_ duration: Duration) { lock.withLock { recorded.append(duration) } }
}

@Suite(.serialized)
struct ClaudeMathReaderTests {
    static let key = "sk-ant-test-key"

    static let png: Data = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    static let derivativeReading = """
    {"readable":true,"kind":"derivative","latex":"\\\\frac{d}{dx}(3x^2+2x)","variable":"x","expression":"3x^2+2x",\
    "equation":null,"lower":null,"upper":null,"matrix_operation":null,"matrices":null,\
    "answer":{"display_lines":["6x + 2"],"values":[],"expression":"6x+2","matrix":null}}
    """

    static func messageBody(text: String?, stopReason: String = "end_turn", stopDetails: String = "null", model: String = "claude-opus-5-5") -> Data {
        var content = [#"{"type":"thinking","thinking":"","signature":"sig"}"#]
        if let text {
            let escaped = String(decoding: try! JSONSerialization.data(withJSONObject: [text], options: .fragmentsAllowed), as: UTF8.self)
            content.append(#"{"type":"text","text":\#(escaped.dropFirst().dropLast())}"#)
        }
        return Data("""
        {"id":"msg_test","type":"message","role":"assistant","model":"\(model)","content":[\(content.joined(separator: ","))],\
        "stop_reason":"\(stopReason)","stop_details":\(stopDetails),\
        "usage":{"input_tokens":2400,"output_tokens":310,"cache_creation_input_tokens":0,"cache_read_input_tokens":1900}}
        """.utf8)
    }

    static func ok(_ text: String = derivativeReading) -> MathStubProtocol.Reply {
        .http(status: 200, headers: ["content-type": "application/json", "request-id": "req_ok"], body: messageBody(text: text))
    }

    static func apiError(_ status: Int, type: String, message: String, headers: [String: String] = [:]) -> MathStubProtocol.Reply {
        let body = #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"},"request_id":"req_\#(status)"}"#
        return .http(status: status, headers: headers.merging(["content-type": "application/json"]) { $1 }, body: Data(body.utf8))
    }

    static func reader(_ replies: [MathStubProtocol.Reply], sleeps: SleepRecorder = SleepRecorder(), key: String? = key) -> ClaudeMathReader {
        MathStubProtocol.reset(replies)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MathStubProtocol.self]
        return ClaudeMathReader(
            session: URLSession(configuration: configuration),
            keyProvider: { key },
            sleep: { sleeps.record($0) }
        )
    }

    static func capturedJSON(_ index: Int = 0) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: MathStubProtocol.requests[index].body) as? [String: Any])
    }

    // MARK: Request

    @Test func sendsTheContractedHeadersAndBody() async throws {
        _ = try await Self.reader([Self.ok()]).read(image: Self.png, hint: .equals)

        let captured = try #require(MathStubProtocol.requests.first)
        #expect(captured.request.url == URL(string: "https://api.anthropic.com/v1/messages"))
        #expect(captured.request.httpMethod == "POST")
        #expect(captured.request.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(captured.request.value(forHTTPHeaderField: "x-api-key") == Self.key)
        #expect(captured.request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(captured.request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(captured.request.timeoutInterval == 60)

        let body = try Self.capturedJSON()
        let raw = String(decoding: captured.body, as: UTF8.self)
        #expect(body["model"] as? String == "claude-opus-5-5")
        #expect(body["max_tokens"] as? Int == 16_000)
        #expect(body["fallbacks"] as? String == "default")
        #expect(body["thinking"] == nil, "Opus 5.5 always thinks; an explicit config risks a 400")
        #expect(!raw.contains("budget_tokens"))
        #expect(!raw.contains("\"disabled\""))
        #expect(body["temperature"] == nil && body["top_p"] == nil && body["top_k"] == nil, "sampling params 400 on 2026-10-21")
        #expect(body["stream"] == nil)

        let outputConfig = try #require(body["output_config"] as? [String: Any])
        #expect(outputConfig["effort"] as? String == "high")
        let format = try #require(outputConfig["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["schema"] as? [String: Any] != nil)

        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.count == 1)
        #expect(system[0]["text"] as? String == ClaudeMathPrompt.system)
        #expect((system[0]["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral")

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1, "no assistant prefill")
        #expect(messages[0]["role"] as? String == "user")
        let content = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"], "the image goes before the text")
        let source = try #require(content[0]["source"] as? [String: Any])
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/png")
        let data = try #require(source["data"] as? String)
        #expect(!data.contains("\n") && !data.contains("\r"))
        #expect(Data(base64Encoded: data) == Self.png)
        #expect(content[1]["text"] as? String == ClaudeMathPrompt.request(for: .equals))
    }

    @Test func keepsSchemaPropertiesInReadingOrder() throws {
        let raw = String(decoding: ClaudeMathSchema.reading.serialized(), as: UTF8.self)
        let order = ["\"readable\"", "\"kind\"", "\"latex\"", "\"equation\"", "\"matrices\"", "\"answer\""]
        let positions = order.compactMap { raw.range(of: $0)?.lowerBound }
        #expect(positions.count == order.count)
        #expect(positions == positions.sorted(), "Claude generates properties in schema order; it should read before it answers")
    }

    @Test func schemaStaysInsideTheStructuredOutputSubset() throws {
        let schema = try #require(JSONSerialization.jsonObject(with: ClaudeMathSchema.reading.serialized()) as? [String: Any])
        var unions = 0
        var optional = 0
        func walk(_ node: Any, path: String) {
            if let array = node as? [Any] { array.enumerated().forEach { walk($1, path: "\(path)[\($0)]") }; return }
            guard let dict = node as? [String: Any] else { return }
            if dict["anyOf"] != nil || dict["type"] is [Any] { unions += 1 }
            if dict["type"] as? String == "object" {
                #expect(dict["additionalProperties"] as? Bool == false, "\(path) needs additionalProperties false")
                let properties = (dict["properties"] as? [String: Any]) ?? [:]
                let required = Set((dict["required"] as? [String]) ?? [])
                optional += properties.keys.filter { !required.contains($0) }.count
            }
            for unsupported in ["minimum", "maximum", "minLength", "maxLength", "maxItems", "multipleOf"] {
                #expect(dict[unsupported] == nil, "\(path) uses unsupported \(unsupported)")
            }
            dict.forEach { walk($1, path: "\(path).\($0)") }
        }
        walk(schema, path: "$")
        #expect(optional == 0)
        #expect(unions <= 16, "the API caps union-typed parameters at 16")
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["readable", "kind", "latex", "variable", "variables", "expression", "equation", "equations", "lower", "upper", "matrix_operation", "matrices", "answer"])
        let kinds = try #require((properties["kind"] as? [String: Any])?["enum"] as? [String])
        #expect(Set(kinds) == Set(MathReading.Kind.allCases.map(\.rawValue)))
    }

    @Test func solveHintNamesTheVariable() async throws {
        _ = try await Self.reader([Self.ok()]).read(image: Self.png, hint: .solveFor(variable: "t"))
        let content = try #require((try Self.capturedJSON()["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        let text = try #require(content[1]["text"] as? String)
        #expect(text.contains("\"t =\""))
        #expect(text.contains("every real solution"))
        #expect(ClaudeMathPrompt.request(for: .solveFor(variable: nil)).contains("single letter"))
    }

    @Test func systemPromptIsStableAndLongEnoughToCache() {
        #expect(ClaudeMathPrompt.system == ClaudeMathPrompt.system)
        // Opus 5.5 caches prefixes of 512 tokens or more; English runs about 4 characters a token.
        #expect(ClaudeMathPrompt.system.count / 4 > 1024)
        #expect(!ClaudeMathPrompt.system.contains("\\\n"), "line continuations must not leak into the prompt")
    }

    // MARK: Response

    @Test func decodesASampleResponseIntoMathReading() async throws {
        let reading = try await Self.reader([Self.ok()]).read(image: Self.png, hint: .equals)
        #expect(reading == MathReading(
            readable: true, kind: .derivative, latex: "\\frac{d}{dx}(3x^2+2x)", variable: "x", expression: "3x^2+2x",
            equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
            answer: .init(displayLines: ["6x + 2"], values: [], expression: "6x+2", matrix: nil)
        ))
    }

    @Test func decodesMatrixAndSolveReadings() throws {
        let matrix = """
        {"readable":true,"kind":"matrix","latex":"AB","variable":null,"expression":null,"equation":null,"lower":null,\
        "upper":null,"matrix_operation":"Multiply","matrices":[[["1","2"],["3","4"]],[["5","6"],["7","8"]]],\
        "answer":{"display_lines":["[19 22]","[43 50]"],"values":[],"expression":null,"matrix":[["19","22"],["43","50"]]}}
        """
        let reading = try ClaudeMathReader.decodeReading(from: Self.messageBody(text: matrix))
        #expect(reading.matrixOperation == .multiply, "enum casing isn't guaranteed by structured outputs")
        #expect(reading.answer?.matrix == [["19", "22"], ["43", "50"]])

        let solve = """
        {"readable":true,"kind":"solve","latex":"x^2+x-6=0","variable":"x","expression":null,\
        "equation":{"left":"x^2+x-6","right":"0"},"lower":null,"upper":null,"matrix_operation":null,"matrices":null,\
        "answer":{"display_lines":["x = -3","x = 2"],"values":["-3","2"],"expression":null,"matrix":null}}
        """
        let solved = try ClaudeMathReader.decodeReading(from: Self.messageBody(text: solve))
        #expect(solved.equation == .init(left: "x^2+x-6", right: "0"))
        #expect(solved.answer?.values == ["-3", "2"])
    }

    @Test func refusalSurfacesTheCategory() async throws {
        let body = Self.messageBody(text: nil, stopReason: "refusal", stopDetails: #"{"type":"refusal","category":"cyber","explanation":"declined"}"#, model: "claude-opus-4-8")
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([.http(status: 200, headers: [:], body: body)]).read(image: Self.png, hint: .equals)
        }
        #expect(error == .refused(category: "cyber", explanation: "declined", model: "claude-opus-4-8"))
        #expect(MathStubProtocol.requests.count == 1, "a refusal is not retried by the client; the server already fell back")
    }

    @Test func maxTokensIsATruncationError() async throws {
        let body = Self.messageBody(text: "{\"readable\":tr", stopReason: "max_tokens")
        await #expect(throws: ClaudeMathError.truncated(outputTokens: 310)) {
            try await Self.reader([.http(status: 200, headers: [:], body: body)]).read(image: Self.png, hint: .equals)
        }
    }

    @Test func malformedJSONKeepsTheRawText() async throws {
        let garbage = #"{"readable": true, "kind": "derivative", oops"#
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([Self.ok(garbage)]).read(image: Self.png, hint: .equals)
        }
        guard case .decoding(let reason, let raw) = error else {
            Issue.record("expected a decoding error, got \(String(describing: error))")
            return
        }
        #expect(raw == garbage)
        #expect(!reason.isEmpty)
    }

    @Test func schemaMismatchNamesTheMissingKey() throws {
        // Synthesized Decodable treats a missing Optional as nil, so only required keys can go missing.
        let missing = #"{"readable":true,"kind":"arithmetic","expression":"1+1"}"#
        #expect {
            try ClaudeMathReader.decodeReading(from: Self.messageBody(text: missing))
        } throws: { error in
            guard case ClaudeMathError.decoding(let reason, let raw) = error else { return false }
            return raw == missing && reason.contains("missing key latex")
        }
    }

    @Test func malformedEnvelopeKeepsTheBody() throws {
        let body = Data("<html>bad gateway</html>".utf8)
        #expect(throws: ClaudeMathError.self) { try ClaudeMathReader.decodeReading(from: body) }
        do {
            _ = try ClaudeMathReader.decodeReading(from: body)
        } catch ClaudeMathError.decoding(_, let raw) {
            #expect(raw == "<html>bad gateway</html>")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    // MARK: Errors and retries

    @Test func unauthorizedIsABadKeyWithTheServerMessage() async throws {
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([Self.apiError(401, type: "authentication_error", message: "invalid x-api-key")]).read(image: Self.png, hint: .equals)
        }
        #expect(error == .badKey(.init(status: 401, type: "authentication_error", message: "invalid x-api-key", requestID: "req_401")))
        #expect(MathStubProtocol.requests.count == 1)
    }

    @Test(arguments: [
        (400, "invalid_request_error"), (402, "billing_error"), (403, "permission_error"), (404, "not_found_error"),
        (413, "request_too_large"), (418, "teapot_error"),
    ])
    func mapsNonRetryableStatuses(status: Int, type: String) async throws {
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([Self.apiError(status, type: type, message: "m\(status)")]).read(image: Self.png, hint: .equals)
        }
        let server = ClaudeMathError.Server(status: status, type: type, message: "m\(status)", requestID: "req_\(status)")
        let expected: ClaudeMathError = switch status {
        case 400: .invalidRequest(server)
        case 402: .billing(server)
        case 403: .forbidden(server)
        case 404: .notFound(server)
        case 413: .tooLarge(server)
        default: .unexpectedStatus(server)
        }
        #expect(error == expected)
        #expect(MathStubProtocol.requests.count == 1, "\(status) is not retried")
    }

    @Test func rateLimitWaitsForRetryAfterThenSucceeds() async throws {
        let sleeps = SleepRecorder()
        let reader = Self.reader([
            Self.apiError(429, type: "rate_limit_error", message: "slow down", headers: ["retry-after": "3"]),
            Self.ok(),
        ], sleeps: sleeps)
        let reading = try await reader.read(image: Self.png, hint: .equals)
        #expect(reading.kind == .derivative)
        #expect(MathStubProtocol.requests.count == 2)
        #expect(sleeps.sleeps == [.seconds(3)])
    }

    @Test func overloadRetriesTwiceWithBackoffThenFails() async throws {
        let sleeps = SleepRecorder()
        let overloaded = Self.apiError(529, type: "overloaded_error", message: "Overloaded")
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([overloaded, overloaded, overloaded, Self.ok()], sleeps: sleeps).read(image: Self.png, hint: .equals)
        }
        #expect(error == .overloaded(.init(status: 529, type: "overloaded_error", message: "Overloaded", requestID: "req_529")))
        #expect(MathStubProtocol.requests.count == 3)
        #expect(sleeps.sleeps == [.seconds(1), .seconds(2)])
    }

    @Test func serverErrorThenSuccessIsRetried() async throws {
        let sleeps = SleepRecorder()
        let reader = Self.reader([Self.apiError(500, type: "api_error", message: "boom"), Self.ok()], sleeps: sleeps)
        _ = try await reader.read(image: Self.png, hint: .equals)
        #expect(MathStubProtocol.requests.count == 2)
        #expect(sleeps.sleeps == [.seconds(1)])
    }

    @Test func longRetryAfterFailsWithoutWaiting() async throws {
        let sleeps = SleepRecorder()
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([
                Self.apiError(429, type: "rate_limit_error", message: "later", headers: ["retry-after": "120"]), Self.ok(),
            ], sleeps: sleeps).read(image: Self.png, hint: .equals)
        }
        guard case .rateLimited(_, let retryAfter) = error else {
            Issue.record("expected rateLimited, got \(String(describing: error))")
            return
        }
        #expect(retryAfter == 120)
        #expect(sleeps.sleeps.isEmpty)
        #expect(MathStubProtocol.requests.count == 1)
    }

    @Test func networkFailureIsTyped() async throws {
        let error = await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([.failure(URLError(.notConnectedToInternet))]).read(image: Self.png, hint: .equals)
        }
        guard case .network(let code, _) = error else {
            Issue.record("expected network, got \(String(describing: error))")
            return
        }
        #expect(code == URLError.Code.notConnectedToInternet.rawValue)
    }

    @Test func missingKeyStopsBeforeTheNetwork() async throws {
        await #expect(throws: ClaudeMathError.missingKey) {
            try await Self.reader([Self.ok()], key: nil).read(image: Self.png, hint: .equals)
        }
        await #expect(throws: ClaudeMathError.missingKey) {
            try await Self.reader([Self.ok()], key: "  \n").read(image: Self.png, hint: .equals)
        }
        #expect(MathStubProtocol.requests.isEmpty)
    }

    @Test func rejectsDataThatIsNotAPNG() async throws {
        await #expect(throws: ClaudeMathError.self) {
            try await Self.reader([Self.ok()]).read(image: Data("not a png at all".utf8), hint: .equals)
        }
        #expect(MathStubProtocol.requests.isEmpty)
    }

    @Test func errorDescriptionsNeverContainTheKey() {
        let errors: [ClaudeMathError] = [
            .badKey(.init(status: 401, type: "authentication_error", message: "invalid x-api-key", requestID: "r")),
            .missingKey, .network(code: -1009, message: "offline"),
        ]
        for error in errors {
            #expect(!(error.errorDescription ?? "").contains(Self.key))
        }
    }

    @Test func debugHintParsing() {
        #expect(ClaudeMathDebug.hint(from: nil) == .equals)
        #expect(ClaudeMathDebug.hint(from: "solve") == .solveFor(variable: nil))
        #expect(ClaudeMathDebug.hint(from: "solve:y") == .solveFor(variable: "y"))
    }
}

@Suite(.serialized)
struct MathKeyStoreTests {
    // A separate service, so running the tests never touches a real saved key.
    let store = MathKeyStore(service: "com.cadenwarren.etch.anthropic.tests")

    @Test func savesLoadsReplacesAndDeletes() throws {
        try store.delete()
        #expect(try store.hasKey() == false)
        #expect(try store.load() == nil)

        try store.save("  sk-ant-first\n")
        #expect(try store.hasKey())
        #expect(try store.load() == "sk-ant-first")

        try store.save("sk-ant-second")
        #expect(try store.load() == "sk-ant-second")

        try store.delete()
        #expect(try store.hasKey() == false)
        #expect(try store.load() == nil)
        try store.delete()
    }

    @Test func rejectsAnEmptyKey() throws {
        #expect(throws: MathKeyStoreError.emptyKey) { try store.save("   ") }
    }

    @Test func keychainErrorsCarryTheStatus() {
        let error = MathKeyStoreError.keychain(operation: "add", status: errSecDuplicateItem)
        #expect(error.errorDescription?.contains("\(errSecDuplicateItem)") == true)
    }

    @Test func defaultServiceMatchesTheApp() {
        #expect(MathKeyStore().service == "com.cadenwarren.etch.anthropic")
    }
}

// Skipped unless TEST_RUNNER_ETCH_MATH_PNG is set; see ClaudeMathDebug for the command.
struct ClaudeMathLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_MATH_PNG"] != nil))
    func liveReadFromEnvironment() async throws {
        let report = try #require(await ClaudeMathDebug.liveReadFromEnvironment())
        #expect(!report.contains("failed"), "\(report)")
    }
}
