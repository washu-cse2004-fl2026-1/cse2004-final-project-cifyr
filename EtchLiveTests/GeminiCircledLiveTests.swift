import PencilKit
import Testing
@testable import Etch

// Circled math through the whole path with the real Gemini (the race included): handwriting synthesized on the page,
// circled, solved. TEST_RUNNER_ETCH_GEMINI_KEY as for the writer's attempts.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ETCH_GEMINI_KEY"] != nil))
struct GeminiCircledLiveTests {
    @Test(arguments: [
        ("3x+2=8", ["x = 2"]),
        ("2x=10", ["x = 5"]),
        ("x+7=12", ["x = 5"]),
        ("5x-3=12", ["x = 3"]),
        ("3+4", ["7"]),
        ("12x7", ["84"]),
    ])
    func circledMath(text: String, expected: [String]) async throws {
        let key = try #require(ProcessInfo.processInfo.environment["ETCH_GEMINI_KEY"])
        let reader = GeminiMathReader(key: key)
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 24))
        let records = strokes.map(InkGestureSession.record(for:))
        let region = MathRegion.Region(request: .circled, strokes: records, problem: records)
        let started = ContinuousClock.now
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { try await reader.read(image: $0, hint: $1) },
                                            secondLook: false, transcribe: nil)
        let took = ContinuousClock.now - started
        guard case .answer(let lines, let reading) = result else {
            Issue.record("\(text): no answer (\(result)) in \(took)")
            return
        }
        print("ETCH-CIRCLED \(text) read \(reading.plainProblem ?? reading.latex) -> \(lines.joined(separator: "; ")) in \(took)")
        #expect(MathGrading.grade(lines, against: expected), "\(text): \(lines)")
    }
}
