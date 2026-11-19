import PencilKit
import Testing
@testable import Etch

// From the iPad (2026-11-19): "3.9 x 2.7 / 1.4 =" came back 1053/140, and neither "1053/140 to decimal" circled nor a
// second "=" after the answer gave the decimal.
struct NumberFormTests {
    private func answer(_ text: String) -> String? {
        NumberForm.requested(in: text).flatMap { NumberForm.write($0.value, as: $0.form) }
    }

    @Test(arguments: [
        ("1053/140 to decimal", "7.52143"),
        ("1053/140todecimal", "7.52143"),
        ("3/8 as a decimal =", "0.375"),
        ("1/3 in decimals", "0.333333"),
        ("0.75 to fraction", "3/4"),
        ("0.75 as a fraction", "3/4"),
        ("3/8 to percent", "37.5%"),
        ("1/4 to %", "25%"),
        ("2/4 + 1/4 to decimal", "0.75"),
    ])
    func asksForAnotherForm(text: String, expected: String) {
        #expect(answer(text) == expected, "\(text)")
    }

    @Test(arguments: [
        ("3.9x2.7/1.4=1053/140=", "7.52143"),
        ("3/4 = 0.75 =", "3/4"),
        ("1/8=0.125", "1/8"),
    ])
    func anAnswerAskedForAgainComesBackInTheOtherForm(text: String, expected: String) {
        #expect(answer(text) == expected, "\(text)")
    }

    @Test(arguments: ["3+2", "decimal", "to decimal", "50%", "3+4=7=", "hello to fraction", "3.9x2.7/1.4=1000/140="])
    func leavesEverythingElse(text: String) {
        #expect(answer(text) == nil, "\(text)")
    }

    @Test func decimalsInTheProblemWantADecimalBack() {
        #expect(NumberForm.preferringDecimal(["1053/140"], problem: "\\frac{3.9 \\times 2.7}{1.4}") == ["7.52143"])
        #expect(NumberForm.preferringDecimal(["1053/140 ≈ 7.521"], problem: "3.9 \\times 2.7 / 1.4") == ["7.52143"])
        #expect(NumberForm.preferringDecimal(["3/4"], problem: "\\frac{3}{4}") == ["3/4"], "whole numbers keep the fraction")
        #expect(NumberForm.preferringDecimal(["7"], problem: "3.5 \\times 2") == ["7"])
        #expect(NumberForm.preferringDecimal(["x = 1/2"], problem: "0.5x = 0.25") == ["x = 1/2"], "only a bare number")
    }

    @MainActor
    @Test func theSolverWritesTheDecimalForAProblemWithDecimals() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3.9x2.7/1.4=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let records = strokes.map(InkGestureSession.record(for:))
        let equals = Array(records.suffix(2))
        let region = try #require(MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) }, equalsStrokes: equals, in: Array(records.dropLast(2))))
        let reading = MathReading(readable: true, kind: .arithmetic, latex: "\\frac{3.9 \\times 2.7}{1.4}", variable: nil, expression: "3.9*2.7/1.4",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: MathReading.Answer(displayLines: ["1053/140"], values: ["1053/140"], expression: nil, matrix: nil))
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: false,
                                            transcribe: { _ in "3.9x2.7/1.4" })
        guard case .answer(let lines, _) = result else { Issue.record("no answer"); return }
        #expect(lines == ["7.52143"])
    }

    @MainActor
    @Test func theSolverRewritesAnAnswerAskedForAgainWithoutTheReader() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3/8=0.375=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let records = strokes.map(InkGestureSession.record(for:))
        let equals = Array(records.suffix(2))
        let region = try #require(MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) }, equalsStrokes: equals, in: Array(records.dropLast(2))))
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }, secondLook: false, transcribe: { _ in "3/8=0.375" })
        guard case .answer(let lines, _) = result else { Issue.record("no answer"); return }
        #expect(lines == ["3/8"])
    }
}
