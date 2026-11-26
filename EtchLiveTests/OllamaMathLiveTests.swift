import PencilKit
import Testing
@testable import Etch

// Real reads through the writer's tunnel, skipped unless ETCH_OLLAMA_URL is set (pass TEST_RUNNER_ETCH_OLLAMA_URL,
// TEST_RUNNER_ETCH_OLLAMA_TOKEN and optionally TEST_RUNNER_ETCH_OLLAMA_MODEL to xcodebuild). Problems are written in
// the synthesized hand, read by the model, then checked by MathVerifier, as on the iPad.
@MainActor
struct OllamaMathLiveTests {
    @Test(.enabled(if: LiveEnv.hasOllama), .timeLimit(.minutes(10)))
    func liveReadsThroughTheTunnel() async throws {
        let reader = try LiveEnv.ollamaReader()
        let model = reader.server.model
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
        let strokes = try Fixture.strokes("ipad-integral-limits")
        let region = try #require(EqualsFixture.region(of: strokes))
        let picture = try #require(MathRegion.picture(of: EqualsFixture.strokes(of: region, in: strokes)))
        try picture.write(to: FileManager.default.temporaryDirectory.appending(path: "etch-live-integral.png"))
        let reading = try await reader.read(image: picture, hint: .equals)
        let conflict = MathRegion.conflict(between: reading, and: region)
        let verdict = conflict.map { MathVerifier.Verdict.rejected(reason: $0) } ?? MathVerifier.verify(reading.recomputingOnDevice())
        print("ETCH-LIVE-JSON \(String(decoding: try JSONEncoder().encode(reading), as: UTF8.self))")
        print("ETCH-LIVE \(model) real ∫(0→1) 14^2: read \(reading.plainProblem ?? "?") -> \(verdict)")

        // Written zoomed in with red ink: the small 2s came out as blobs read as 0 and a until the picture thinned them.
        for (name, expected) in [("ipad-raised-two", "x^2"), ("ipad-two-under-a-bar", "x/2")] {
            let written = try Fixture.strokes(name)
            let area = try #require(EqualsFixture.region(of: written))
            let png = try #require(MathRegion.picture(of: EqualsFixture.strokes(of: area, in: written)))
            let read = try await reader.read(image: png, hint: .equals)
            print("ETCH-LIVE \(model) real \(name): \(read.latex)")
            #expect(read.expression?.replacingOccurrences(of: " ", with: "") == expected, "\(name) read as \(read.latex)")
        }
    }
}
