import PencilKit
import Testing
@testable import Etch

// From the live run (2026-11-20): ∫ 2x cos(x^2) dx came back right but marked "?", because the iPad's recognizer read
// the raised 2 as a 3 in its line. Read alone, the raised marks settle it.
@MainActor
struct RaisedMarksTests {
    private func records(_ text: String) -> (strokes: [PKStroke], records: [InkGestureStrokeRecord]) {
        let strokes = MathAnswerWriter.strokes(lines: [text], origin: CGPoint(x: 100, y: 200), xHeight: 18, ink: PKInk(.pen, color: .black), width: 3)
        return (strokes, strokes.map(InkGestureSession.record(for:)))
    }

    @Test func exponentsAreFoundAndSignsArent() {
        #expect(MathSolver.raisedMarks(records("x^3 + 4x^2").records).count == 2)
        #expect(MathSolver.raisedMarks(records("(x^2 + 1)^3").records).count == 2)
        #expect(MathSolver.raisedMarks(records("e^10 + 3").records).count == 1, "both digits of one exponent are one group")
        #expect(MathSolver.raisedMarks(records("3x + 7").records).isEmpty, "a plus's bar isn't raised")
        #expect(MathSolver.raisedMarks(records("2x cos(x^2) dx").records).count == 1)
    }

    private func integral() -> MathReading {
        MathReading(readable: true, kind: .indefiniteIntegral, latex: "\\int 2x \\cos(x^2) dx", variable: "x", expression: "2*x*cos(x^2)",
                    equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                    answer: MathReading.Answer(displayLines: ["sin(x^2) + C"], values: [], expression: "sin(x^2)", matrix: nil))
    }

    private func solve(raisedReadsAs alone: String) async -> [String]? {
        let (strokes, records) = records("2x cos(x^2) dx")
        let raised = Set(MathSolver.raisedMarks(records).flatMap { $0.map(\.id) })
        let region = MathRegion.Region(request: .circled, strokes: records, problem: records)
        let reading = integral()
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: false,
                                            transcribe: { part in Set(part.map(\.id)) == raised ? alone : "2xcos(x3)dx" })
        guard case .answer(let lines, _) = result else { return nil }
        return lines
    }

    @Test func aRaisedDigitTheLineMisreadIsSettledByReadingItAlone() async {
        #expect(await solve(raisedReadsAs: "2") == ["sin(x^2) + C"], "no ?: read alone, the exponent is the reading's 2")
    }

    @Test func aRaisedDigitThatStillDisagreesKeepsTheMark() async {
        #expect(await solve(raisedReadsAs: "3")?.last?.hasSuffix(MathSolver.unsureMark) == true, "the page may really say x^3")
        #expect(await solve(raisedReadsAs: "")?.last?.hasSuffix(MathSolver.unsureMark) == true, "an unreadable mark settles nothing")
    }
}

// From the live run (2026-11-20): while writing steps for ∫ x e^x dx, Gemini put the antiderivative in the integrand
// field too, and the iPad refused a right answer.
struct CopiedIntegrandTests {
    private func reading(latex: String, expression: String, answer: String, kind: MathReading.Kind = .indefiniteIntegral) -> MathReading {
        MathReading(readable: true, kind: kind, latex: latex, variable: "x", expression: expression, equation: nil, lower: nil, upper: nil,
                    matrixOperation: nil, matrices: nil,
                    answer: MathReading.Answer(displayLines: [answer + " + C"], values: [], expression: answer, matrix: nil))
    }

    @Test func theIntegrandComesFromTheTranscription() {
        let copied = reading(latex: "\\int x e^{x} \\, dx", expression: "x*e^x - e^x", answer: "x*e^x - e^x")
        let repaired = copied.repairingCopiedIntegrand()
        #expect(repaired.expression == "x e^(x)")
        guard case .verified = MathVerifier.verify(repaired) else {
            Issue.record("the right antiderivative of the written integrand should check: \(MathVerifier.verify(repaired))")
            return
        }
    }

    @Test func aWrongAnswerIsStillRefused() {
        let copied = reading(latex: "\\int x e^{x} dx", expression: "x*e^x + e^x", answer: "x*e^x + e^x")
        guard case .verified = MathVerifier.verify(copied.repairingCopiedIntegrand()) else { return }
        Issue.record("x e^x + e^x is not the antiderivative of x e^x")
    }

    @Test func onlyACopyIsRepaired() {
        let fine = reading(latex: "\\int x e^{x} dx", expression: "x*e^x", answer: "x*e^x - e^x")
        #expect(fine.repairingCopiedIntegrand().expression == "x*e^x")
        let derivative = reading(latex: "\\frac{d}{dx} x^2", expression: "x^2", answer: "x^2", kind: .derivative)
        #expect(derivative.repairingCopiedIntegrand().expression == "x^2")
        let unreadable = reading(latex: "\\int ? dx", expression: "x", answer: "x")
        #expect(unreadable.repairingCopiedIntegrand().expression == "x", "no integrand to take")
    }
}

