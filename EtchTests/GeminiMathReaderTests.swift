import Foundation
import PencilKit
import Testing
@testable import Etch

// The Gemini reader sends the same prompt and schema as the others and turns Google's replies and refusals into
// readings or statuses the writer can act on. The live check runs only with ETCH_GEMINI_KEY set.
struct GeminiMathReaderTests {
    private static let png = OllamaMathReader.blankPicture

    private func json(_ value: JSONValue) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: value.serialized()) as? [String: Any])
    }

    @Test func theRequestCarriesThePictureThePromptAndTheSchema() throws {
        let body = try json(GeminiMathReader.requestBody(image: Self.png, hint: .equals, model: GeminiMathReader.defaultModel))
        let system = try #require(((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(system == ClaudeMathPrompt.system)
        let parts = try #require(((body["contents"] as? [[String: Any]])?.first?["parts"]) as? [[String: Any]])
        let inline = try #require(parts.first?["inlineData"] as? [String: Any])
        #expect(inline["mimeType"] as? String == "image/png")
        #expect(inline["data"] as? String == Self.png.base64EncodedString())
        #expect(parts.last?["text"] as? String == ClaudeMathPrompt.request(for: .equals))
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["responseMimeType"] as? String == "application/json")
        #expect((config["responseJsonSchema"] as? [String: Any])?["properties"] != nil)
        #expect((config["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String == "minimal")
    }

    @Test func eachModelGetsTheLeastThinkingItAllows() throws {
        #expect(try json(GeminiMathReader.thinking(for: "gemini-3.8-flash"))["thinkingLevel"] as? String == "low")
        #expect(try json(GeminiMathReader.thinking(for: "gemini-2.5-flash-lite"))["thinkingBudget"] as? Int == 0)
        #expect(try json(GeminiMathReader.thinking(for: "gemini-3.5-flash-lite"))["thinkingLevel"] as? String == "minimal")
    }

    @Test func theKeyGoesInAHeaderNotTheAddress() {
        let request = GeminiMathReader(model: "gemini-3.6-flash", key: "test-key").makeRequest(image: Self.png, hint: .equals)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.6-flash:generateContent")
        #expect(request.value(forHTTPHeaderField: GeminiMathReader.keyHeader) == "test-key")
        #expect(!(request.url?.absoluteString.contains("test-key") ?? true))
    }

    @Test func aReplyDecodesIntoAReadingSkippingThoughts() throws {
        let reading = #"{"readable":true,"kind":"arithmetic","latex":"12+7","expression":"12+7","answer":{"display_lines":["19"],"values":["19"]}}"#
        let reply: [String: Any] = [
            "candidates": [["content": ["parts": [["text": "thinking about it", "thought": true], ["text": reading]]], "finishReason": "STOP"]],
            "usageMetadata": ["promptTokenCount": 1500, "candidatesTokenCount": 40],
            "modelVersion": "gemini-3.6-flash",
        ]
        let decoded = try GeminiMathReader.decodeReading(from: JSONSerialization.data(withJSONObject: reply))
        #expect(decoded.kind == .arithmetic)
        #expect(decoded.answer?.displayLines == ["19"])
    }

    @Test func aCutOffOrBlockedReplyIsAnErrorNotAReading() throws {
        let cut: [String: Any] = ["candidates": [["content": ["parts": [["text": "{\"readable\":tr"]]], "finishReason": "MAX_TOKENS"]]]
        #expect(throws: GeminiMathError.truncated) { try GeminiMathReader.decodeReading(from: JSONSerialization.data(withJSONObject: cut)) }
        let blocked: [String: Any] = ["promptFeedback": ["blockReason": "SAFETY"]]
        #expect(throws: GeminiMathError.blocked(reason: "SAFETY")) { try GeminiMathReader.decodeReading(from: JSONSerialization.data(withJSONObject: blocked)) }
    }

    @Test func googlesErrorsBecomeStatusesTheWriterCanActOn() {
        let badKey = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"API_KEY_INVALID"}]}}"#.utf8)
        let error = GeminiMathReader.httpError(status: 400, body: badKey)
        #expect(error == .badKey(status: 400, message: "API key not valid. Please pass a valid API key."))
        #expect(MathSolver.status(for: error) == "Math: Gemini key rejected")

        let quota = Data(#"{"error":{"code":429,"message":"You exceeded your current quota.","status":"RESOURCE_EXHAUSTED"}}"#.utf8)
        #expect(MathSolver.status(for: GeminiMathReader.httpError(status: 429, body: quota)) == "Gemini's free limit is used up; try later")

        let other = GeminiMathReader.httpError(status: 400, body: Data(#"{"error":{"code":400,"message":"Invalid JSON payload","status":"INVALID_ARGUMENT"}}"#.utf8))
        #expect(other == .http(status: 400, code: "INVALID_ARGUMENT", message: "Invalid JSON payload"))
    }

    @Test func geminiReadsAheadOfTheTapButClaudeWaits() {
        #expect(MathEngine.gemini.readsAhead && MathEngine.ollama.readsAhead && !MathEngine.claude.readsAhead)
    }

    // The writer's 22 real "=" attempts through the whole path, graded like the Ollama run. Pass the key as
    // TEST_RUNNER_ETCH_GEMINI_KEY; it's never printed.
    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_GEMINI_KEY"] != nil), .timeLimit(.minutes(30)))
    func writerAttemptsThroughGemini() async throws {
        let environment = ProcessInfo.processInfo.environment
        let model = environment["ETCH_GEMINI_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? GeminiMathReader.defaultModel
        let endpoint = environment["ETCH_GEMINI_URL"].flatMap(URL.init(string:)) ?? GeminiMathReader.baseURL
        let reader = GeminiMathReader(model: model, key: try #require(environment["ETCH_GEMINI_KEY"]), endpoint: endpoint)
        let bundle = Bundle(for: GeminiFixtureMarker.self)
        let list = try #require(bundle.url(forResource: "ipad-attempts", withExtension: "json"))
        let attempts = try JSONDecoder().decode([WriterAttemptsLiveTests.Attempt].self, from: Data(contentsOf: list)).filter { $0.expected != nil }
        var right = 0, wrong: [String] = [], other: [String] = []
        for attempt in attempts {
            let file = try #require(bundle.url(forResource: "ipad-\(attempt.name)", withExtension: "drawing"))
            let strokes = try PKDrawing(data: Data(contentsOf: file)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
            let records = strokes.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            guard let region = MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) },
                                                 equalsStrokes: equals, in: Array(records.dropLast(2))) else { other.append(attempt.name); continue }
            let ids = Set(region.strokes.map(\.id))
            let started = ContinuousClock.now
            let result = await MathSolver.solve(strokes: strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) }, region: region,
                                                reader: { try await reader.read(image: $0, hint: $1) }, secondLook: false,
                                                transcribe: MathLiveSuiteTests.transcriber(environment))
            let took = ContinuousClock.now - started
            switch result {
            case .answer(let lines, let reading):
                let offered = lines.map { $0.replacingOccurrences(of: " " + MathSolver.unsureMark, with: "") }
                if MathLiveSuiteTests.grade(offered, against: attempt.expected ?? []) {
                    right += 1
                    print("ETCH-GEMINI RIGHT \(attempt.name) \(attempt.problem ?? "") -> \(lines.joined(separator: "; ")) in \(took)")
                } else {
                    if !(lines.last?.hasSuffix(MathSolver.unsureMark) ?? false) { wrong.append(attempt.name) }
                    print("ETCH-GEMINI WRONG \(attempt.name) \(attempt.problem ?? "") read \(reading.plainProblem ?? reading.latex) -> \(lines.joined(separator: "; ")) in \(took)")
                }
            case .noAnswer(let status, _):
                other.append(attempt.name)
                print("ETCH-GEMINI MISS  \(attempt.name) \(attempt.problem ?? "") -> \(status ?? "quiet") in \(took)")
            }
        }
        print("ETCH-GEMINI \(model): \(right) right, \(wrong.count) unmarked wrong \(wrong), \(other.count) missed \(other)")
        #expect(wrong.isEmpty)
    }
}

private final class GeminiFixtureMarker {}

// A key copied into the container from the Mac becomes the Gemini key, and the file doesn't linger.
struct DroppedGeminiKeyTests {
    @Test func aDroppedKeyMovesIntoTheKeychainAndSwitchesMathToGemini() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("etch-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("gemini-key")
        try "  test-gemini-key\n".write(to: file, atomically: true, encoding: .utf8)
        let store = MathKeyStore(service: "com.cadenwarren.etch.dropped-key-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let defaults = try #require(UserDefaults(suiteName: "DroppedGeminiKeyTests-\(UUID().uuidString)"))

        #expect(MathEngine.adoptDroppedGeminiKey(at: file, store: store, defaults: defaults))
        #expect(try store.load() == "test-gemini-key")
        #expect(!FileManager.default.fileExists(atPath: file.path), "the plain-text copy is removed")
        #expect(MathEngine.current(defaults) == .gemini)
        #expect(!MathEngine.adoptDroppedGeminiKey(at: file, store: store, defaults: defaults), "nothing to take the second time")
    }
}

// Warming asks for the model's details over the same host the reads use, with the key in the header.
final class GeminiWarmProtocol: URLProtocol {
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"name":"models/gemini-3.5-flash-lite"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct GeminiWarmTests {
    @Test func warmingFetchesTheModelNotAGeneration() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiWarmProtocol.self]
        GeminiWarmProtocol.seen = []
        try await GeminiMathReader(model: "gemini-3.5-flash-lite", key: "warm-key", session: URLSession(configuration: configuration)).warm()
        let request = try #require(GeminiWarmProtocol.seen.first)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: GeminiMathReader.keyHeader) == "warm-key")
        #expect(await MathWarmup.gemini.interval < MathWarmup.interval, "Gemini's connection is kept warm more often than Ollama's model")
    }
}
