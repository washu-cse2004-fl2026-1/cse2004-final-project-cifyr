import Foundation
import PencilKit
import Testing
@testable import Etch

// The Gemini reader sends the same prompt and schema as the others and turns Google's replies and refusals into
// readings or statuses the writer can act on. The live checks are in EtchLiveTests.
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
        #expect((error).writerStatus == "Math: Gemini key rejected")

        let quota = Data(#"{"error":{"code":429,"message":"You exceeded your current quota.","status":"RESOURCE_EXHAUSTED"}}"#.utf8)
        #expect((GeminiMathReader.httpError(status: 429, body: quota)).writerStatus == "Gemini's free limit is reached; try again in a minute")
        let daily = Data(#"{"error":{"code":429,"message":"Quota exceeded for quota metric 'GenerateRequestsPerDayPerProjectPerModel-FreeTier'","status":"RESOURCE_EXHAUSTED"}}"#.utf8)
        #expect((GeminiMathReader.httpError(status: 429, body: daily)).writerStatus == "Gemini's free limit is used up for today")
        #expect((GeminiMathError.network(code: URLError.timedOut.rawValue, message: "timed out")).writerStatus == "Gemini didn't answer in time; try again")
        #expect((ClaudeMathError.network(code: URLError.timedOut.rawValue, message: "timed out")).writerStatus == "Claude didn't answer in time; try again",
                "a slow answer isn't a missing connection")
        #expect((GeminiMathError.network(code: URLError.notConnectedToInternet.rawValue, message: "offline")).writerStatus == "Math needs a connection")

        let other = GeminiMathReader.httpError(status: 400, body: Data(#"{"error":{"code":400,"message":"Invalid JSON payload","status":"INVALID_ARGUMENT"}}"#.utf8))
        #expect(other == .http(status: 400, code: "INVALID_ARGUMENT", message: "Invalid JSON payload"))
    }

    @Test func geminiReadsAheadOfTheTapButClaudeWaits() {
        #expect(MathEngine.gemini.readsAhead && MathEngine.ollama.readsAhead && !MathEngine.claude.readsAhead)
    }
}

// A key copied into the container from the Mac becomes the Gemini key, and the file doesn't linger.
struct DroppedGeminiKeyTests {
    @Test func aDroppedKeyMovesIntoTheKeychainAndSwitchesMathToGemini() throws {
        let folder = TestScratch.directory("etch-key")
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

// Two free models race and the first good answer wins; busy ones hand over to the next. Google stand-in per model.
final class FakeGeminiModels: URLProtocol {
    nonisolated(unsafe) static var replies: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var asked: [String] = []
    nonisolated(unsafe) static var delays: [String: Double] = [:]
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "generativelanguage.googleapis.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let model = request.url!.lastPathComponent.replacingOccurrences(of: ":generateContent", with: "")
        let (reply, delay): ((Int, String), Double) = Self.lock.withLock {
            Self.asked.append(model)
            return (Self.replies[model] ?? (503, #"{"error":{"code":503,"message":"high demand","status":"UNAVAILABLE"}}"#), Self.delays[model] ?? 0)
        }
        if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in self?.finish(reply) }
            return
        }
        finish(reply)
    }

    private func finish(_ reply: (Int, String)) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct GeminiRaceTests {
    private static let good: (Int, String) = (200, #"{"candidates":[{"content":{"parts":[{"text":"{\"readable\":true,\"kind\":\"arithmetic\",\"latex\":\"3+4\",\"expression\":\"3+4\",\"answer\":{\"display_lines\":[\"7\"],\"values\":[\"7\"]}}"}]},"finishReason":"STOP"}]}"#)

    private func reader() -> GeminiMathReader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGeminiModels.self]
        return GeminiMathReader(model: "gemini-3.5-flash-lite", key: "k", session: URLSession(configuration: configuration))
    }

    @Test func whenTheChosenModelIsBusyTheOtherAnswers() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.replies = ["gemini-3.1-flash-lite": Self.good]
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .circled)
        #expect(reading.answer?.displayLines == ["7"])
        #expect(Set(FakeGeminiModels.asked.prefix(2)) == ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite"], "both asked at once")
    }

    @Test func whenBothRacersAreBusyTheRestAreTried() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.replies = ["gemini-3-flash-preview": Self.good]
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        #expect(reading.answer?.displayLines == ["7"])
        #expect(FakeGeminiModels.asked.count == 3)
    }

    @Test func aRejectedKeyStopsAtOnce() async throws {
        FakeGeminiModels.asked = []
        let badKey: (Int, String) = (400, #"{"error":{"code":400,"message":"API key not valid","status":"INVALID_ARGUMENT","details":[{"reason":"API_KEY_INVALID"}]}}"#)
        FakeGeminiModels.replies = ["gemini-3.5-flash-lite": badKey, "gemini-3.1-flash-lite": badKey]
        await #expect(throws: GeminiMathError.badKey(status: 400, message: "API key not valid")) {
            try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        }
        #expect(FakeGeminiModels.asked.count <= 2, "no other model is tried with a bad key")
    }

    @Test func aSlowAnswerBringsInTheNextModel() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.delays = ["gemini-3.5-flash-lite": 20, "gemini-3.1-flash-lite": 20]
        defer { FakeGeminiModels.delays = [:] }
        FakeGeminiModels.replies = ["gemini-3.5-flash-lite": Self.good, "gemini-3.1-flash-lite": Self.good, "gemini-3-flash-preview": Self.good]
        let started = ContinuousClock.now
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        #expect(reading.answer?.displayLines == ["7"])
        #expect(ContinuousClock.now - started < .seconds(6), "answered by the hedge, not after the slow pair")
        #expect(FakeGeminiModels.asked.contains("gemini-3-flash-preview"))
    }

    private static let unreadable: (Int, String) = (200, #"{"candidates":[{"content":{"parts":[{"text":"{\"readable\":false,\"kind\":\"arithmetic\",\"latex\":\"(3+2\"}"}]},"finishReason":"STOP"}]}"#)

    @Test func aModelThatCantReadItLosesToOneThatCan() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.delays = ["gemini-3.1-flash-lite": 0.3]
        defer { FakeGeminiModels.delays = [:] }
        FakeGeminiModels.replies = ["gemini-3.5-flash-lite": Self.unreadable, "gemini-3.1-flash-lite": Self.good]
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        #expect(reading.readable && reading.answer?.displayLines == ["7"], "the quick \"(3+2\" didn't win")
    }

    @Test func twoThatCantReadItSettleItAtOnce() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.replies = ["gemini-3.5-flash-lite": Self.unreadable, "gemini-3.1-flash-lite": Self.unreadable]
        let started = ContinuousClock.now
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        #expect(!reading.readable)
        #expect(ContinuousClock.now - started < .seconds(2), "no waiting on the hedges for prose")
    }

    @Test func whenEveryModelIsBusyItSaysSoWithoutWaitingForTheHedges() async {
        FakeGeminiModels.asked = []
        FakeGeminiModels.replies = [:]
        let started = ContinuousClock.now
        await #expect(throws: GeminiMathError.self) { try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals) }
        #expect(FakeGeminiModels.asked.count == 3)
        #expect(ContinuousClock.now - started < .seconds(2), "four quick refusals end the read at once, not at the 6 s hedge")
    }

    @Test func oneModelsMinuteLimitDoesntHideThatTheRestWereBusy() async {
        FakeGeminiModels.asked = []
        let limited: (Int, String) = (429, #"{"error":{"code":429,"message":"You exceeded your current quota.","status":"RESOURCE_EXHAUSTED"}}"#)
        FakeGeminiModels.replies = ["gemini-3-flash-preview": limited]
        await #expect(throws: GeminiMathError.http(status: 503, code: "UNAVAILABLE", message: "high demand")) {
            try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        }
    }

    @Test func anUnreadableReplyWithEveryOtherModelFailingEndsAtOnce() async throws {
        FakeGeminiModels.asked = []
        FakeGeminiModels.replies = ["gemini-3.5-flash-lite": Self.unreadable]
        let started = ContinuousClock.now
        let reading = try await reader().read(image: OllamaMathReader.blankPicture, hint: .equals)
        #expect(!reading.readable)
        #expect(ContinuousClock.now - started < .seconds(2))
    }
}
