import Foundation
import Testing
@testable import Etch

// The live suites' readers, configured from the test runner's environment (pass each as TEST_RUNNER_<name> to
// xcodebuild): ETCH_OLLAMA_URL, _MODEL and _TOKEN for the writer's tunnel; ETCH_GEMINI_KEY, _MODEL and _URL for Gemini.
enum LiveEnv {
    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    // ETCH_LIVE_READER=gemini reads through Gemini; anything else through Ollama.
    static var usesGemini: Bool { environment["ETCH_LIVE_READER"] == "gemini" }

    static var hasOllama: Bool { environment["ETCH_OLLAMA_URL"] != nil }

    // The reader ETCH_LIVE_READER picks has what it needs.
    static var hasReader: Bool { usesGemini ? environment["ETCH_GEMINI_KEY"] != nil : hasOllama }

    static func ollamaReader() throws -> OllamaMathReader {
        let raw = environment["ETCH_OLLAMA_URL"] ?? ""
        let url = try #require(MathEngine.normalizedURL(raw) ?? URL(string: raw), "ETCH_OLLAMA_URL '\(raw)' is not a URL")
        let model = environment["ETCH_OLLAMA_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? OllamaMathReader.defaultModel
        return OllamaMathReader(server: .init(baseURL: url, model: model, token: environment["ETCH_OLLAMA_TOKEN"]))
    }

    static func geminiReader(learner: String? = nil) throws -> GeminiMathReader {
        let key = try #require(environment["ETCH_GEMINI_KEY"], "ETCH_GEMINI_KEY is not set")
        let model = environment["ETCH_GEMINI_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? GeminiMathReader.defaultModel
        let endpoint = environment["ETCH_GEMINI_URL"].flatMap(URL.init(string:)) ?? GeminiMathReader.baseURL
        return GeminiMathReader(model: model, key: key, endpoint: endpoint, learner: learner)
    }

    // The reader ETCH_LIVE_READER picks, with the model it names.
    static func reader(learner: String? = nil) throws -> (model: String, read: MathSolver.Reader) {
        if usesGemini {
            let reader = try geminiReader(learner: learner)
            return (reader.model, { try await reader.read(image: $0, hint: $1) })
        }
        let reader = try ollamaReader()
        return (reader.server.model, { try await reader.read(image: $0, hint: $1) })
    }
}
