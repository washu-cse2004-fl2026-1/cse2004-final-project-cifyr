import Foundation
import OSLog
@testable import Etch

// One live Claude read from a PNG on disk, for checking the prompt against real handwriting. From the command line,
// through the skipped-by-default test in ClaudeMathReaderTests (the simulator can read Mac paths):
//   TEST_RUNNER_ANTHROPIC_API_KEY=sk-ant-... TEST_RUNNER_ETCH_MATH_PNG=/abs/path.png TEST_RUNNER_ETCH_MATH_HINT=solve:x \
//     xcodebuild test ... -only-testing:EtchTests/ClaudeMathLiveTests
enum ClaudeMathDebug {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-claude-debug")

    // Returns and prints the reading as JSON, or the error. A nil key falls back to the Keychain.
    @discardableResult
    static func liveRead(png: URL, hint: MathHint, apiKey: String? = nil) async -> String {
        let report: String
        do {
            let image = try Data(contentsOf: png)
            let reader = ClaudeMathReader(keyProvider: { try apiKey ?? MathKeyStore().load() })
            logger.info("Live math read of \(png.path, privacy: .public) with hint \(String(describing: hint), privacy: .public)")
            let started = ContinuousClock.now
            let reading = try await reader.read(image: image, hint: hint)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let json = String(decoding: try encoder.encode(reading), as: UTF8.self)
            report = "Read \(png.lastPathComponent) in \(ContinuousClock.now - started):\n\(json)"
        } catch {
            report = "Live math read of \(png.path) failed: \(error.localizedDescription)\n\(String(reflecting: error))"
        }
        print(report)
        return report
    }

    // Reads ANTHROPIC_API_KEY, ETCH_MATH_PNG and ETCH_MATH_HINT ("equals", "solve", or "solve:x"). Nil when no PNG is set.
    static func liveReadFromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) async -> String? {
        guard let path = environment["ETCH_MATH_PNG"], !path.isEmpty else { return nil }
        return await liveRead(png: URL(fileURLWithPath: path), hint: hint(from: environment["ETCH_MATH_HINT"]), apiKey: environment["ANTHROPIC_API_KEY"])
    }

    static func hint(from text: String?) -> MathHint {
        guard let text, text.hasPrefix("solve") else { return .equals }
        let variable = text.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init)
        return .solveFor(variable: variable?.isEmpty == false ? variable : nil)
    }
}
