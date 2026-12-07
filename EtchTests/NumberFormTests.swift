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
        ("2000000/3 to decimal", "666666.7"),
        ("0.75 to fraction", "3/4"),
        ("0.75 as a fraction", "3/4"),
        ("3/8 to percent", "37.5%"),
        ("1/4 to %", "25%"),
        ("2/4 + 1/4 to decimal", "0.75"),
        ("2 1/2 to decimal", "2.5"),
        ("1200000 to scientific notation", "1.2×10^6"),
        ("0.00045 in sci notation", "4.5×10^-4"),
        ("6.02e23 to decimal", "602000000000000000000000"),
        ("6.02×10^23 to decimal", "602000000000000000000000"),
        ("75% to fraction", "3/4"),
        ("12.5% as a decimal", "0.125"),
        ("7/4 to mixed number", "1 3/4"),
        ("-7/4 to mixed number", "-1 3/4"),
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

    @Test(arguments: ["3+2", "decimal", "to decimal", "50%", "3+4=7=", "hello to fraction", "3.9x2.7/1.4=1000/140=", "x^2=0.25=", "2x+1=7.5"])
    func leavesEverythingElse(text: String) {
        #expect(answer(text) == nil, "\(text)")
    }

    // From the live college run: Gemini's LaTeX for a request, read as the words written; the recognizer's commas.
    @Test func theReadersLatexReadsAsTheRequestWritten() {
        #expect(MathSolver.plain("1053/140 \\text{ to decimal} =") == "1053/140 to decimal")
        #expect(MathSolver.plain("\\frac{1053}{140} \\text{ to decimal}") == "(1053)/(140) to decimal")
        #expect(MathSolver.plain("72^{\\circ}F \\text{ to } ^{\\circ}C") == "72°F to °C")
        #expect(MathSolver.decimalCommas("2,5E-3 x 4E2") == "2.5E-3 x 4E2")
        #expect(MathSolver.decimalCommas("1,000 + 1") == "1,000 + 1")
        #expect(MathSolver.localAnswer(for: "60 mph to m/s", request: .equals)?.lines == ["26.82 m/s"])
        #expect(MathSolver.localAnswer(for: "0.375 to fraction", request: .circled)?.lines == ["= 3/8"])
        #expect(MathSolver.localAnswer(for: "0.375 to fraction", request: .solveFor) == nil)
        #expect(NumberForm.preferringDecimal(["3/8"], problem: "0.375 \\text{ to fraction}") == ["3/8"], "a fraction was asked for")
    }

    // "37.5%" and "30°" were written with a gap where the sign goes: the hand had no such letters.
    @Test func percentAndDegreeSignsAreWritten() {
        for (with, without) in [("37.5%", "37.5"), ("30°", "30")] {
            let signed = MathAnswerWriter.strokes(lines: [with], origin: .zero, xHeight: 20, ink: PKInk(.pen, color: .black), width: 3)
            let plain = MathAnswerWriter.strokes(lines: [without], origin: .zero, xHeight: 20, ink: PKInk(.pen, color: .black), width: 3)
            #expect(signed.count > plain.count, "\(with)")
        }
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

// What the calculator syntax can't say, worked out on the iPad so these answers are checked, not just the reader's.
struct MathListFunctionsTests {
    @Test(arguments: [
        ("17 mod 5", 2.0), ("-7 mod 3", 2), ("gcd(12, 18)", 6), ("gcd(12, 18, 30)", 6), ("lcm(4, 6)", 12),
        ("mean(2, 4, 9)", 5), ("average(1, 2)", 1.5), ("median(3, 1, 2)", 2), ("median(4, 1, 3, 2)", 2.5),
        ("min(3, -1, 2)", -1), ("max(3, -1, 2)", 3), ("floor(3.7)", 3), ("ceil(3.2)", 4), ("round(3.14159, 2)", 3.14),
        ("10C3", 120), ("5P2", 20), ("C(8, 2)", 28), ("nCr(52, 5)", 2598960), ("P(5, 2)", 20), ("gcd(12, 18) =", 6),
        ("round(1.005, 2)", 1.01), ("round(2.675, 2)", 2.68), ("round(-1.005, 2)", -1.01), ("round(1234.5, 0)", 1235),
    ])
    func worksOut(text: String, expected: Double) {
        #expect(MathListFunctions.value(of: text) == expected, "\(text)")
    }

    @Test(arguments: ["sin(30)", "mean()", "gcd(1.5, 3)", "17 mod 0", "3 + 4", "C(3, 5)", "foo(2, 3)"])
    func leavesTheRest(text: String) {
        #expect(MathListFunctions.value(of: text) == nil, "\(text)")
    }

    @Test func theSolverChecksAnOtherReadingItCanWorkOut() {
        #expect(MathSolver.plain("\\gcd(12, 18)") == "gcd(12, 18)")
        #expect(MathSolver.plain("17 \\bmod 5") == "17 mod 5")
        #expect(MathSolver.plain("\\binom{10}{3}") == "C(10, 3)")
        #expect(MathSolver.plain("\\operatorname{mean}(2, 4, 9)") == "mean(2, 4, 9)")
        #expect(MathSolver.plain("\\lfloor 3.7 \\rfloor") == "floor(3.7)")
    }
}
