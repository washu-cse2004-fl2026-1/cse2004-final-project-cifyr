import Foundation
import Testing
@testable import Etch

private func reading(
    _ kind: MathReading.Kind,
    readable: Bool = true,
    variable: String? = nil,
    expression: String? = nil,
    equation: (String, String)? = nil,
    lower: String? = nil,
    upper: String? = nil,
    operation: MathReading.MatrixOperation? = nil,
    matrices: [[[String]]]? = nil,
    display: [String]? = nil,
    values: [String] = [],
    answerExpression: String? = nil,
    answerMatrix: [[String]]? = nil,
    hasAnswer: Bool = true
) -> MathReading {
    MathReading(
        readable: readable, kind: kind, latex: "test", variable: variable, expression: expression,
        equation: equation.map { MathReading.Equation(left: $0.0, right: $0.1) }, lower: lower, upper: upper,
        matrixOperation: operation, matrices: matrices,
        answer: hasAnswer
            ? MathReading.Answer(
                displayLines: display ?? defaultDisplay(kind, variable: variable, values: values,
                                                        expression: answerExpression, matrix: answerMatrix),
                values: values, expression: answerExpression, matrix: answerMatrix)
            : nil
    )
}

// What the prompt asks Claude to display for these data fields, so each test only spells out a display to break it.
private func defaultDisplay(_ kind: MathReading.Kind, variable: String?, values: [String], expression: String?,
                            matrix: [[String]]?) -> [String] {
    switch kind {
    case .solve:
        values.isEmpty ? ["no real solution"] : values.map { "\(variable ?? "x") = \($0)" }
    case .derivative, .simplify: [expression ?? ""]
    case .indefiniteIntegral: [(expression ?? "") + " + C"]
    case .matrix: matrix?.map { "[" + $0.joined(separator: " ") + "]" } ?? values
    default: values.isEmpty ? ["undefined"] : values
    }
}

private func isVerified(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .verified = verdict { return true }
    return false
}

private func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

private func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

private func reason(_ verdict: MathVerifier.Verdict) -> String {
    switch verdict {
    case .verified: ""
    case .rejected(let reason), .unverifiable(let reason): reason
    }
}

struct MathVerifierGateTests {
    @Test func unreadableIsRejected() {
        let verdict = MathVerifier.verify(reading(.arithmetic, readable: false, expression: "1+1", values: ["2"]))
        #expect(isRejected(verdict))
    }

    @Test func missingAnswerIsRejected() {
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1+1", hasAnswer: false))))
    }

    @Test func emptyOrBlankDisplayLinesAreRejected() {
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1+1", display: [], values: ["2"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1+1", display: ["  ", ""], values: ["2"]))))
    }

    @Test func verifiedVerdictCarriesTrimmedDisplayLines() {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: "1+1", display: [" 2 ", ""], values: ["2"]))
        #expect(verdict == .verified(display: ["2"]))
    }

    @Test func unparseableFieldsAreRejected() {
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "(1+2", values: ["3"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1+2", values: ["x = 3"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: nil, values: ["3"]))))
        #expect(isRejected(MathVerifier.verify(reading(.derivative, expression: "foo(x)", answerExpression: "1"))))
        #expect(isRejected(MathVerifier.verify(reading(.solve, equation: nil, values: ["1"]))))
    }

    @Test func otherIsUnverifiableAndALimitNeedsItsPoint() {
        #expect(isRejected(MathVerifier.verify(reading(.limit, expression: "sin(x)/x", values: ["1"]))), "no point to approach")
        #expect(isUnverifiable(MathVerifier.verify(reading(.other, expression: "1", values: ["1"]))))
    }

    @Test func verdictsAreReproducible() {
        let problem = reading(.simplify, expression: "(x+y)^2", answerExpression: "x^2 + 2*x*y + y^2")
        #expect(MathVerifier.verify(problem) == MathVerifier.verify(problem))
        #expect(isVerified(MathVerifier.verify(problem)))
    }
}

struct MathVerifierArithmeticTests {
    @Test(arguments: [
        ("12*(3+4)", "84"), ("2^10", "1024"), ("1/3", "1/3"), ("1/3", "0.3333"), ("1/3", "0.333"),
        ("sqrt(2)", "1.41421356"), ("0.1+0.2-0.3", "0"), ("10/3*3", "10"), ("123456*654321", "80779853376"),
        ("-2^2", "-4"), ("5!", "120"), ("1e-20 * 3", "3e-20"), ("6.63e-34 * 3e8 / 5e-7", "3.978e-19"), ("sin(pi)", "0"),
    ])
    func correctValuesVerify(expression: String, value: String) {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: expression, values: [value]))
        #expect(isVerified(verdict), "\(expression) = \(value): \(reason(verdict))")
    }

    @Test(arguments: [
        ("12*(3+4)", "83"), ("1/3", "0.3334"), ("1/3", "0.33"), ("2^10", "1023.9"),
        ("123456*654321", "80779853377"), ("(-2)^2", "-4"), ("sqrt(2)", "1.4142135"),
        // Values under 1e-12 all used to agree with each other and with 0.
        ("6.63e-34 * 3e8 / 5e-7", "4.2e-19"), ("6.63e-34 * 3e8 / 5e-7", "0"), ("1e-13", "0"),
    ])
    func subtlyWrongValuesAreRejected(expression: String, value: String) {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: expression, values: [value]))
        #expect(isRejected(verdict), "\(expression) = \(value): \(verdict)")
    }

    @Test func evaluateKindChecksTheSameWay() {
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "sin(pi/6)", values: ["1/2"]))))
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "sin(pi/6)", values: ["sqrt(3)/2"]))))
    }

    @Test func divisionByZeroIsRejected() {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: "1/(2-2)", values: ["0"]))
        #expect(isRejected(verdict), "\(verdict)")
    }

    @Test func overflowIsUnverifiableNotWrong() {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: "1e300 * 1e300", values: ["10^600"]))
        #expect(isUnverifiable(verdict), "\(verdict)")
    }

    @Test func cancellationBeyondDoublePrecisionIsUnverifiable() {
        let verdict = MathVerifier.verify(reading(.arithmetic, expression: "1e20 + 1 - 1e20", values: ["1"]))
        #expect(isUnverifiable(verdict), "\(verdict)")
        let wrong = MathVerifier.verify(reading(.arithmetic, expression: "1e20 + 1 - 1e20", values: ["0"]))
        #expect(!isVerified(wrong), "rounding can't confirm a value it can't see: \(wrong)")
    }

    // Integer arithmetic is decided exactly, so every digit of a product past Double's 2^53 is checked.
    @Test func hugeIntegerProductsAreExact() {
        let verdict = MathVerifier.verify(
            reading(.arithmetic, expression: "123456789*987654321", values: ["121932631112635269"]))
        #expect(isVerified(verdict), "\(verdict)")
        let offByOne = MathVerifier.verify(
            reading(.arithmetic, expression: "123456789*987654321", values: ["121932631112635268"]))
        #expect(isRejected(offByOne), "\(offByOne)")
    }

    @Test func hugeButRepresentableValuesVerify() {
        #expect(isVerified(MathVerifier.verify(reading(.arithmetic, expression: "2^1000 / 2^990", values: ["1024"]))))
        #expect(isVerified(MathVerifier.verify(reading(.arithmetic, expression: "1e300 * 10", values: ["1e301"]))))
    }

    @Test func expressionsWithVariablesAreUnverifiable() {
        #expect(isUnverifiable(MathVerifier.verify(reading(.evaluate, expression: "x + 1", values: ["3"]))))
    }

    @Test func moreThanOneValueIsRejected() {
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "2+2", values: ["4", "5"]))))
    }
}

extension MathVerifierArithmeticTests {
    // Found in review: the "%" was dropped before the number was checked, so 0.25 shown as "0.25%" verified.
    @Test func aPercentMustBeWorkedOutAsOne() {
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "3/12", display: ["0.25%"], values: ["0.25"]))))
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "3/12*100", display: ["25%"], values: ["25"]))))
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "(150 - 120)/120 * 100", display: ["25%"], values: ["25"]))))
    }
}

struct MathVerifierSolveTests {
    private func solve(_ left: String, _ right: String = "0", _ values: [String], variable: String? = "x")
        -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.solve, variable: variable, equation: (left, right), values: values))
    }

    @Test func quadraticWithBothRootsVerifies() {
        #expect(isVerified(solve("x^2-5x+6", "0", ["2", "3"])))
        #expect(isVerified(solve("x^2", "5x-6", ["3", "2"])))
    }

    @Test func quadraticMissingARootIsRejected() {
        let verdict = solve("x^2-5x+6", "0", ["2"])
        #expect(isRejected(verdict))
        #expect(reason(verdict).contains("missed"), "\(verdict)")
    }

    @Test func extraOrWrongRootsAreRejected() {
        #expect(isRejected(solve("x^2-5x+6", "0", ["2", "3", "4"])))
        #expect(isRejected(solve("x^2-5x+6", "0", ["2", "-3"])))
    }

    @Test func doubleRootsVerify() {
        #expect(isVerified(solve("(x-1)^2", "0", ["1"])))
        #expect(isVerified(solve("x^2-2x+1", "0", ["1"])))
        #expect(isVerified(solve("4x^2-12x+9", "0", ["3/2"])))
        #expect(isVerified(solve("(x-1/3)^2", "0", ["1/3"])))
        #expect(isVerified(solve("x^4-2x^2+1", "0", ["1", "-1"])))
        #expect(isVerified(solve("x^3-3x+2", "0", ["1", "-2"])))
    }

    @Test func missingADoubleRootIsRejected() {
        let verdict = solve("x^3-3x+2", "0", ["-2"])
        #expect(isRejected(verdict), "the touching root at 1 has no sign change: \(verdict)")
    }

    @Test func aValueNearADoubleRootIsRejected() {
        #expect(!isVerified(solve("(x-1)^2", "0", ["1.0001"])))
    }

    @Test func noRealSolutionsVerifiesOnlyWhenTrue() {
        #expect(isVerified(solve("x^2+1", "0", [])))
        #expect(isRejected(solve("x^2-1", "0", [])))
    }

    @Test func irrationalRootsInExactOrDecimalForm() {
        #expect(isVerified(solve("x^2", "2", ["sqrt(2)", "-sqrt(2)"])))
        #expect(isVerified(solve("x^2", "2", ["1.4142", "-1.4142"])))
        #expect(isRejected(solve("x^2", "2", ["1.41", "-1.41"])))
        #expect(isVerified(solve("x^2-x-1", "0", ["(1+sqrt(5))/2", "(1-sqrt(5))/2"])))
    }

    @Test func cubicNeedsAllThreeRoots() {
        #expect(isVerified(solve("x^3-6x^2+11x-6", "0", ["1", "2", "3"])))
        #expect(isRejected(solve("x^3-6x^2+11x-6", "0", ["1", "3"])))
    }

    @Test func linearEquations() {
        #expect(isVerified(solve("3x+4", "10", ["2"])))
        #expect(isRejected(solve("3x+4", "10", ["2.0001"])))
    }

    @Test func nonPolynomialEquations() {
        #expect(isVerified(solve("e^x", "2", ["ln(2)"])))
        #expect(isVerified(solve("cos(x)", "x", ["0.739085"])))
        #expect(isVerified(solve("1/x", "2", ["1/2"])), "the pole at 0 isn't a root")
        #expect(isVerified(solve("sqrt(x)", "x-2", ["4"])))
        #expect(isRejected(solve("sqrt(x)", "x-2", ["4", "1"])), "1 is extraneous")
    }

    @Test func periodicEquationMissingSolutionsIsRejected() {
        let verdict = solve("sin(x)", "0", ["0"])
        #expect(isRejected(verdict))
        #expect(reason(verdict).contains("missed"))
    }

    // Found in review: the scan stopped at ±100 and only saw sign changes, so these verified with a root missing.
    @Test func farAndTouchingRootsAreFound() {
        #expect(isRejected(solve("abs(x-150)", "100", ["50"])))
        #expect(isVerified(solve("abs(x-150)", "100", ["50", "250"])))
        #expect(isRejected(solve("ln(x)^2", "25", ["e^(-5)"])))
        #expect(isVerified(solve("ln(x)^2", "25", ["e^(-5)", "e^5"])))
        #expect(isRejected(solve("sin(x)", "1", ["pi/2"])))
        #expect(isVerified(solve("(x-3)^2 * e^x", "0", ["3"])), "a touching root that is the only one")
    }

    @Test func noSolutionForANonPolynomialCantBeConfirmed() {
        #expect(isUnverifiable(solve("e^x", "-1", [])))
    }

    @Test func parametersAreSampled() {
        #expect(isVerified(solve("x^2", "a", ["sqrt(a)", "-sqrt(a)"])))
        #expect(isRejected(solve("x^2", "a", ["sqrt(a)"])))
        #expect(isVerified(solve("a*x+b", "0", ["-b/a"])))
        #expect(isRejected(solve("a*x+b", "0", ["b/a"])))
    }

    @Test func identityIsUnverifiable() {
        #expect(isUnverifiable(solve("x+0.1+0.2", "x+0.3", ["1"])) || isRejected(solve("x+0.1+0.2", "x+0.3", ["1"])))
        #expect(isUnverifiable(solve("x+1", "1+x", [])))
    }

    @Test func solutionContainingTheVariableIsRejected() {
        #expect(isRejected(solve("x^2", "x", ["x"])))
    }

    @Test func variableIsInferredWhenThereIsOnlyOne() {
        let inferred = MathVerifier.verify(reading(.solve, variable: nil, equation: ("t^2", "9"),
                                                   display: ["t = 3", "t = -3"], values: ["3", "-3"]))
        #expect(isVerified(inferred), "\(reason(inferred))")
        #expect(isVerified(solve("θ^2", "4", ["2", "-2"], variable: "θ")))
    }

    @Test func complexSolutionsAreNotVerified() {
        #expect(!isVerified(solve("x^2+1", "0", ["i", "-i"])))
    }
}

struct MathVerifierCalculusTests {
    private func derivative(_ expression: String, _ answer: String, variable: String? = "x") -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.derivative, variable: variable, expression: expression, answerExpression: answer))
    }

    private func antiderivative(_ expression: String, _ answer: String) -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.indefiniteIntegral, variable: "x", expression: expression, answerExpression: answer))
    }

    private func integral(_ expression: String, _ lower: String, _ upper: String, _ value: String)
        -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: expression, lower: lower,
                                    upper: upper, values: [value]))
    }

    @Test(arguments: [
        ("sin(x^2)", "2x cos(x^2)"), ("x^3", "3x^2"), ("ln(x)", "1/x"), ("tan(x)", "sec(x)^2"), ("1/x", "-1/x^2"),
        ("x^x", "x^x (ln(x) + 1)"), ("e^(50x)", "50e^(50x)"), ("asin(x)", "1/sqrt(1-x^2)"), ("abs(x)", "x/abs(x)"),
        ("a x^2", "2a x"), ("sqrt(x)", "1/(2sqrt(x))"), ("5", "0"),
    ])
    func correctDerivativesVerify(expression: String, answer: String) {
        let verdict = derivative(expression, answer)
        #expect(isVerified(verdict), "d/dx \(expression) = \(answer): \(reason(verdict))")
    }

    @Test(arguments: [
        ("sin(x^2)", "cos(x^2)"), ("x^3", "3x^3"), ("ln(x)", "1/x^2"), ("tan(x)", "sec(x)"), ("e^(50x)", "e^(50x)"),
        ("x^2 e^x", "2x e^x"), ("cos(3x)", "-sin(3x)"), ("ln(x)", "1.001/x"),
    ])
    func subtlyWrongDerivativesAreRejected(expression: String, answer: String) {
        let verdict = derivative(expression, answer)
        #expect(isRejected(verdict), "d/dx \(expression) = \(answer): \(verdict)")
    }

    // Found in review: a peak narrower than the first panels sat between every node, so the integral came out 0, the
    // device wrote 0 over the reader's sqrt(pi), and 0 verified.
    @Test(arguments: [("e^(-(x-30)^2)", "-inf", "inf"), ("e^(-(x-300)^2)", "0", "10000"), ("e^(-(x-50)^2)", "0", "inf")])
    func aNarrowPeakIsntMissed(expression: String, lower: String, upper: String) {
        #expect(isVerified(integral(expression, lower, upper, "sqrt(pi)")), "\(expression) on [\(lower), \(upper)]")
        #expect(!isVerified(integral(expression, lower, upper, "0")))
        let device = reading(.definiteIntegral, variable: "x", expression: expression, lower: lower, upper: upper,
                             values: ["0"]).recomputingOnDevice()
        #expect(device.answer?.values.first.flatMap { Double($0) }.map { abs($0 - Double.pi.squareRoot()) < 1e-5 } == true,
                "the device works it out as \(device.answer?.values ?? [])")
    }

    // Found in review: (-8)^(1/3) evaluates to NaN, which the device wrote as a verified "undefined" over the reader's -2.
    @Test(arguments: [("(-8)^(1/3)", "-2"), ("(-27)^(2/3)", "9")])
    func aRootOfANegativeIsntProvedUndefined(expression: String, value: String) {
        let read = reading(.evaluate, expression: expression, values: [value])
        #expect(read.recomputingOnDevice().answer?.values == [value])
        #expect(!isVerified(MathVerifier.verify(reading(.evaluate, expression: expression, values: []))))
        #expect(isUnverifiable(MathVerifier.verify(read.recomputingOnDevice())))
    }

    @Test func derivativeDefinedNowhereIsUnverifiable() {
        #expect(isUnverifiable(derivative("sqrt(-1-x^2)", "0")))
    }

    @Test func derivativeInGreekVariable() {
        #expect(isVerified(derivative("sin(theta)^2", "2sin(theta)cos(theta)", variable: "θ")))
    }

    @Test(arguments: [
        ("x e^x", "(x-1)e^x"), ("x^2", "x^3/3"), ("x^2", "x^3/3 + C"), ("1/x", "ln(abs(x))"), ("1/x", "ln(x)"),
        ("cos(x)", "sin(x)"), ("1/(1+x^2)", "atan(x)"), ("sec(x)^2", "tan(x)"),
    ])
    func correctAntiderivativesVerify(expression: String, answer: String) {
        let verdict = antiderivative(expression, answer)
        #expect(isVerified(verdict), "∫ \(expression) = \(answer): \(reason(verdict))")
    }

    @Test(arguments: [
        ("x e^x", "2(x-1)e^x"), ("x^2", "x^3/2"), ("cos(x)", "-sin(x)"), ("x cos(x)", "x sin(x)"),
    ])
    func subtlyWrongAntiderivativesAreRejected(expression: String, answer: String) {
        let verdict = antiderivative(expression, answer)
        #expect(isRejected(verdict), "∫ \(expression) = \(answer): \(verdict)")
    }

    @Test(arguments: [
        ("sin(x)", "0", "pi", "2"), ("sin(x)", "pi", "0", "-2"), ("x^2", "0", "1", "1/3"), ("ln(x)", "0", "1", "-1"),
        ("e^(-x)", "0", "inf", "1"), ("e^(-x^2)", "-infinity", "infinity", "sqrt(pi)"), ("1/x^2", "1", "∞", "1"),
        ("e^(-x^2)", "0", "1", "0.7468"), ("1/sqrt(x)", "0", "1", "2"), ("x", "2", "2", "0"),
        ("1/(1+x^2)", "-1", "1", "pi/2"), ("e^x", "0", "10", "e^10 - 1"),
    ])
    func correctDefiniteIntegralsVerify(expression: String, lower: String, upper: String, value: String) {
        let verdict = integral(expression, lower, upper, value)
        #expect(isVerified(verdict), "∫[\(lower), \(upper)] \(expression) = \(value): \(reason(verdict))")
    }

    @Test(arguments: [
        ("sin(x)", "0", "pi", "4"), ("sin(x)", "pi", "0", "2"), ("x^2", "0", "1", "1/2"),
        ("e^(-x^2)", "0", "1", "0.7469"), ("e^(-x)", "0", "inf", "2"),
    ])
    func subtlyWrongDefiniteIntegralsAreRejected(expression: String, lower: String, upper: String, value: String) {
        let verdict = integral(expression, lower, upper, value)
        #expect(isRejected(verdict), "∫[\(lower), \(upper)] \(expression) = \(value): \(verdict)")
    }

    @Test func divergentOrUndefinedIntegralsAreRejected() {
        #expect(isRejected(integral("1/x", "0", "1", "1")), "diverges at 0")
        #expect(isRejected(integral("1/x", "-1", "1", "0")), "not finite at 0")
        #expect(isRejected(integral("1/x", "1", "inf", "10")), "diverges at infinity")
        #expect(isRejected(integral("ln(x)", "-1", "1", "-2")), "undefined for x < 0")
    }

    @Test func integralWithParametersIsUnverifiable() {
        #expect(isUnverifiable(integral("a x", "0", "1", "a/2")))
    }
}

struct MathVerifierSimplifyTests {
    private func simplify(_ expression: String, _ answer: String) -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.simplify, expression: expression, answerExpression: answer))
    }

    @Test(arguments: [
        ("(x^2-1)/(x-1)", "x+1"), ("sin(x)^2+cos(x)^2", "1"), ("(a+b)^2", "a^2+2*a*b+b^2"), ("2+2", "4"),
        ("ln(x^2)", "2ln(x)"), ("e^(ln(x))", "x"), ("(x^3-8)/(x-2)", "x^2+2x+4"), ("1e10 x + 1e10 x", "2e10 x"),
    ])
    func equivalentFormsVerify(expression: String, answer: String) {
        let verdict = simplify(expression, answer)
        #expect(isVerified(verdict), "\(expression) -> \(answer): \(reason(verdict))")
    }

    @Test(arguments: [
        ("(x^2-1)/(x-1)", "x-1"), ("sqrt(x^2)", "x"), ("(a+b)^2", "a^2+b^2"), ("sin(2x)", "2sin(x)"),
        ("(x^3-8)/(x-2)", "x^2+2x+3.999"),
    ])
    func differentFormsAreRejected(expression: String, answer: String) {
        let verdict = simplify(expression, answer)
        #expect(isRejected(verdict), "\(expression) -> \(answer): \(verdict)")
    }

    @Test func nowhereDefinedIsUnverifiable() {
        #expect(isUnverifiable(simplify("ln(-1-x^2)", "0")))
    }
}

struct MathVerifierMatrixTests {
    private func matrix(_ operation: MathReading.MatrixOperation, _ operands: [[[String]]], _ answer: [[String]]?,
                        values: [String] = []) -> MathVerifier.Verdict {
        MathVerifier.verify(reading(.matrix, operation: operation, matrices: operands, values: values,
                                    answerMatrix: answer))
    }

    private let a = [["1", "2"], ["3", "4"]]
    private let b = [["5", "6"], ["7", "8"]]

    @Test func productVerifies() {
        #expect(isVerified(matrix(.multiply, [a, b], [["19", "22"], ["43", "50"]])))
    }

    @Test func productWithOneWrongEntryIsRejected() {
        let verdict = matrix(.multiply, [a, b], [["19", "22"], ["43", "51"]])
        #expect(isRejected(verdict))
        #expect(reason(verdict).contains("(2, 2)"), "\(verdict)")
    }

    @Test func productDimensionsAreChecked() {
        #expect(isRejected(matrix(.multiply, [[["1", "2", "3"]], a], [["7", "10"]])), "1x3 by 2x2")
        #expect(isRejected(matrix(.multiply, [a, b], [["19", "22"]])), "answer has the wrong shape")
        #expect(isVerified(matrix(.multiply, [[["1", "2", "3"]], [["1"], ["1"], ["1"]]], [["6"]])))
        #expect(isVerified(matrix(.multiply, [a, b, a], [["85", "126"], ["193", "286"]])), "chained")
    }

    @Test func addAndSubtract() {
        #expect(isVerified(matrix(.add, [a, b], [["6", "8"], ["10", "12"]])))
        #expect(isRejected(matrix(.add, [a, b], [["6", "8"], ["10", "13"]])))
        #expect(isVerified(matrix(.subtract, [b, a], [["4", "4"], ["4", "4"]])))
        #expect(isRejected(matrix(.subtract, [b, a], [["-4", "-4"], ["-4", "-4"]])), "operand order matters")
        #expect(isRejected(matrix(.add, [a, [["1", "2"]]], [["2", "4"], ["3", "4"]])), "shape mismatch")
    }

    @Test func determinant() {
        #expect(isVerified(matrix(.determinant, [a], [["-2"]])))
        #expect(isRejected(matrix(.determinant, [a], [["2"]])), "sign error")
        #expect(isVerified(matrix(.determinant, [a], nil, values: ["-2"])), "a determinant may come as a value")
        let three = [["2", "-3", "1"], ["2", "0", "-1"], ["1", "4", "5"]]
        #expect(isVerified(matrix(.determinant, [three], [["49"]])))
        #expect(isRejected(matrix(.determinant, [three], [["-49"]])))
        #expect(isVerified(matrix(.determinant, [[["1", "2"], ["2", "4"]]], [["0"]])), "singular")
        #expect(isRejected(matrix(.determinant, [[["1", "2", "3"]]], [["0"]])), "not square")
    }

    @Test func inverse() {
        let m = [["4", "7"], ["2", "6"]]
        #expect(isVerified(matrix(.inverse, [m], [["0.6", "-0.7"], ["-0.2", "0.4"]])))
        #expect(isVerified(matrix(.inverse, [m], [["3/5", "-7/10"], ["-1/5", "2/5"]])))
        #expect(isRejected(matrix(.inverse, [m], [["0.6", "-0.7"], ["0.2", "0.4"]])))
        #expect(isRejected(matrix(.inverse, [[["1", "2"], ["2", "4"]]], [["1", "0"], ["0", "1"]])), "singular")
        #expect(isVerified(matrix(.inverse, [a], [["-2", "1"], ["1.5", "-0.5"]])))
    }

    @Test func transpose() {
        #expect(isVerified(matrix(.transpose, [[["1", "2", "3"], ["4", "5", "6"]]], [["1", "4"], ["2", "5"], ["3", "6"]])))
        #expect(isRejected(matrix(.transpose, [[["1", "2", "3"], ["4", "5", "6"]]], [["1", "2", "3"], ["4", "5", "6"]])))
    }

    @Test func entriesAreExpressions() {
        #expect(isVerified(matrix(.multiply, [[["sqrt(2)", "0"], ["0", "1"]], [["sqrt(2)", "0"], ["0", "pi"]]],
                                  [["2", "0"], ["0", "pi"]])))
    }

    @Test func malformedMatricesAreRejected() {
        #expect(isRejected(matrix(.multiply, [[["1", "2"], ["3"]], b], [["1"]])), "ragged")
        #expect(isRejected(matrix(.multiply, [a], [["1"]])), "one operand")
        #expect(isRejected(matrix(.determinant, [a, b], [["1"]])), "two operands")
        #expect(isRejected(matrix(.multiply, [a, b], nil)), "no answer matrix")
        #expect(isRejected(matrix(.determinant, [[["1", "("]]], [["1"]])), "entry doesn't parse")
        #expect(isRejected(MathVerifier.verify(reading(.matrix, matrices: [a], answerMatrix: [["1"]]))), "no operation")
    }
}

struct DecimalLiteralTests {
    @Test func readsPrecision() {
        #expect(DecimalLiteral("0.3333")?.decimals == 4)
        #expect(DecimalLiteral("0.3333")?.significantDigits == 4)
        #expect(DecimalLiteral("-12.50")?.decimals == 2)
        #expect(DecimalLiteral("0.000")?.significantDigits == 0)
        #expect(DecimalLiteral("42")?.halfUnit == 0.5)
        #expect(DecimalLiteral("0.739")?.isApproximation == true)
        #expect(DecimalLiteral("0.000")?.isApproximation == false)
        #expect(DecimalLiteral("2.5")?.isApproximation == false)
        #expect(DecimalLiteral("12.35")?.isApproximation == true)
        #expect(DecimalLiteral("1234")?.isApproximation == false, "an integer is exact")
        #expect(DecimalLiteral("1e5")?.exponent == 5 && DecimalLiteral("1e5")?.isApproximation == false, "one figure claims to be exact")
        #expect(DecimalLiteral("6.022×10^23")?.isApproximation == true)
        #expect(DecimalLiteral("1.6 x 10^(-19)")?.exponent == -19)
        #expect(DecimalLiteral("sqrt(2)") == nil)
        #expect(DecimalLiteral("3.") == nil)
    }

    @Test func agreementRespectsWrittenPrecision() {
        #expect(MathVerifier.agreement(claimText: "0.333", claimed: 0.333, computed: 1.0 / 3, uncertainty: 0) == .agrees)
        #expect(MathVerifier.agreement(claimText: "0.33", claimed: 0.33, computed: 1.0 / 3, uncertainty: 0) == .disagrees)
        #expect(MathVerifier.agreement(claimText: "7", claimed: 7, computed: 7 + 1e-12, uncertainty: 0) == .agrees)
        #expect(MathVerifier.agreement(claimText: "7", claimed: 7, computed: 7, uncertainty: 1) == .undecidable)
        #expect(MathVerifier.agreement(claimText: "7", claimed: 7, computed: 9, uncertainty: 1) == .disagrees)
        #expect(MathVerifier.agreement(claimText: "0", claimed: 0, computed: 0, uncertainty: 2e-12) == .agrees)
        #expect(MathVerifier.agreement(claimText: "0.25", claimed: 0.25, computed: 0.25, uncertainty: 1e-3) == .undecidable)
        #expect(MathVerifier.agreement(claimText: "1/3", claimed: 1.0 / 3, computed: 0, uncertainty: 1e4) == .undecidable)
    }
}

struct PolynomialAndQuadratureTests {
    @Test func realRootsIncludeTouchingRoots() {
        let roots = Polynomial(coefficients: [2, -3, 0, 1]).realRoots()
        #expect(roots.count == 2)
        #expect(abs(roots[0].value + 2) < 1e-12 && !roots[0].touching)
        #expect(abs(roots[1].value - 1) < 1e-12 && roots[1].touching)
        #expect(Polynomial(coefficients: [1, 0, 1]).realRoots().isEmpty)
        #expect(Polynomial(coefficients: [-6, 11, -6, 1]).realRoots().map { ($0.value * 1e9).rounded() / 1e9 } == [1, 2, 3])
    }

    @Test func quadratureHandlesReversedAndInfiniteBounds() {
        guard case .converged(let forward, _) = Quadrature.integrate(from: 0, to: .pi, { sin($0) }),
              case .converged(let backward, _) = Quadrature.integrate(from: .pi, to: 0, { sin($0) }),
              case .converged(let tail, _) = Quadrature.integrate(from: 0, to: .infinity, { exp(-$0) }) else {
            Issue.record("quadrature didn't converge")
            return
        }
        #expect(abs(forward - 2) < 1e-12)
        #expect(abs(backward + 2) < 1e-12)
        #expect(abs(tail - 1) < 1e-12)
        if case .converged = Quadrature.integrate(from: 0, to: 1, { 1 / $0 }) {
            Issue.record("1/x on [0, 1] diverges")
        }
    }
}

struct MathVerifierDisplayTests {
    @Test func arithmeticDisplayMustMatchTheValue() {
        #expect(isVerified(MathVerifier.verify(reading(.arithmetic, expression: "12*(3+4)", display: ["84"], values: ["84"]))))
        let wrong = MathVerifier.verify(reading(.arithmetic, expression: "12*(3+4)", display: ["85"], values: ["84"]))
        #expect(isRejected(wrong), "\(wrong)")
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "2+2", display: ["4", "5"], values: ["4"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "2+2", display: ["undefined"], values: ["4"]))))
    }

    @Test func exactAndApproximateParts() {
        let ok = MathVerifier.verify(reading(.evaluate, expression: "ln(3)/2", display: ["ln(3)/2 ≈ 0.5493"], values: ["ln(3)/2"]))
        #expect(isVerified(ok), "\(reason(ok))")
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "sqrt(2)", display: ["sqrt(2) ≈ 1.414"],
                                                       values: ["sqrt(2)"]))))
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "50pi", display: ["50pi ≈ 157.1"],
                                                       values: ["50pi"]))), "4 significant figures, 1 place")
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "ln(3)/2", display: ["ln(3)/2 ≈ 0.5494"],
                                                       values: ["ln(3)/2"]))), "decimal rounded wrong")
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "ln(3)/2", display: ["ln(3)/3 ≈ 0.5493"],
                                                       values: ["ln(3)/2"]))), "exact part wrong")
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "ln(3)/2", display: ["ln(3)/2 ≈ 0.5"],
                                                       values: ["ln(3)/2"]))), "too few figures after ≈")
        #expect(isRejected(MathVerifier.verify(reading(.evaluate, expression: "ln(3)/2", display: ["ln(3)/2 ≈ x"],
                                                       values: ["ln(3)/2"]))))
    }

    @Test func undefinedOnlyWhenTheExpressionIsUndefined() {
        #expect(isVerified(MathVerifier.verify(reading(.arithmetic, expression: "1/(2-2)", display: ["undefined"]))))
        #expect(isVerified(MathVerifier.verify(reading(.evaluate, expression: "ln(0)", display: ["undefined"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1/(2-1)", display: ["undefined"]))))
        #expect(isRejected(MathVerifier.verify(reading(.arithmetic, expression: "1/(2-2)", display: ["0"]))),
                "no value but a number displayed")
        #expect(isUnverifiable(MathVerifier.verify(reading(.arithmetic, expression: "1e300*1e300", display: ["undefined"]))),
                "overflow isn't undefined")
    }

    @Test func solveDisplayMustBeTheSetOfSolutions() {
        func solve(_ values: [String], _ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.solve, variable: "x", equation: ("x^2-5x+6", "0"), display: display, values: values))
        }
        #expect(isVerified(solve(["2", "3"], ["x = 2", "x = 3"])))
        #expect(isVerified(solve(["2", "3"], ["x = 3", "x = 2"])), "order doesn't matter")
        #expect(isRejected(solve(["2", "3"], ["x = 2, x = 4"])), "one line for two solutions")
        #expect(isRejected(solve(["2", "3"], ["x = 2", "x = 4"])))
        #expect(isRejected(solve(["2", "3"], ["x = 2", "x = 2"])), "a repeated line hides a solution")
        #expect(isRejected(solve(["2", "3"], ["x = 2"])))
        #expect(isRejected(solve(["2", "3"], ["y = 2", "y = 3"])), "wrong variable")
        #expect(isRejected(solve(["2", "3"], ["2", "3"])), "no relation")
        #expect(isRejected(solve(["2", "3"], ["no real solution"])))
    }

    @Test func solveDisplayWithApproximations() {
        func solve(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.solve, variable: "x", equation: ("x^2", "2"), display: display,
                                        values: ["-sqrt(2)", "sqrt(2)"]))
        }
        #expect(isVerified(solve(["x = -sqrt(2) ≈ -1.414", "x = sqrt(2) ≈ 1.414"])))
        #expect(isVerified(solve(["x ≈ -1.414", "x ≈ 1.414"])))
        #expect(isRejected(solve(["x = -sqrt(2) ≈ -1.414", "x = sqrt(2) ≈ 1.415"])))
        #expect(isRejected(solve(["x = -sqrt(3) ≈ -1.414", "x = sqrt(2) ≈ 1.414"])))
    }

    @Test func noRealSolutionDisplay() {
        func solve(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.solve, variable: "x", equation: ("x^2+1", "0"), display: display, values: []))
        }
        #expect(isVerified(solve(["no real solution"])))
        #expect(isRejected(solve(["x = 0"])))
        #expect(isRejected(solve(["undefined"])))
        #expect(isUnverifiable(MathVerifier.verify(reading(.solve, variable: "x", equation: ("x+1", "1+x"),
                                                           display: ["all real x"], values: []))))
    }

    @Test func solveDisplayWithParameters() {
        func solve(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.solve, variable: "x", equation: ("a*x+b", "0"), display: display, values: ["-b/a"]))
        }
        #expect(isVerified(solve(["x = -b/a"])))
        #expect(isRejected(solve(["x = b/a"])))
        #expect(isRejected(solve(["x = -c/a"])), "a variable the answer doesn't have")
    }

    @Test func derivativeDisplayMustEqualTheAnswerExpression() {
        func derivative(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.derivative, variable: "x", expression: "sin(x^2)", display: display,
                                        answerExpression: "2x*cos(x^2)"))
        }
        #expect(isVerified(derivative(["2x cos(x^2)"])))
        #expect(isVerified(derivative(["2x*cos(x^2)"])))
        #expect(isRejected(derivative(["cos(x^2)"])), "expression right, display wrong")
        #expect(isRejected(derivative(["2x cos(x)"])))
        #expect(isRejected(derivative(["undefined"])))
        #expect(isRejected(derivative(["2x cos(x^2) ≈ 1"])))
    }

    @Test func continuationLinesJoin() {
        func derivative(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.derivative, variable: "x", expression: "x^4 + x^3 + x^2 + x", display: display,
                                        answerExpression: "4x^3 + 3x^2 + 2x + 1"))
        }
        #expect(isVerified(derivative(["4x^3 + 3x^2", "+ 2x + 1"])))
        #expect(isRejected(derivative(["4x^3 + 3x^2", "+ 2x - 1"])))
        #expect(isRejected(derivative(["4x^3 + 3x^2", "2x + 1"])), "a continuation must start with a sign")
    }

    @Test func antiderivativeDisplayMayEndInPlusC() {
        func integral(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.indefiniteIntegral, variable: "x", expression: "x^2", display: display,
                                        answerExpression: "x^3/3"))
        }
        #expect(isVerified(integral(["x^3/3 + C"])))
        #expect(isVerified(integral(["x^3/3"])))
        #expect(isRejected(integral(["x^3/2 + C"])))
        #expect(isRejected(integral(["x^3/3 + D"])), "only C is stripped")
    }

    @Test func simplifyDisplay() {
        func simplify(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.simplify, expression: "(x^2-1)/(x-1)", display: display, answerExpression: "x+1"))
        }
        #expect(isVerified(simplify(["x + 1"])))
        #expect(isRejected(simplify(["x - 1"])))
        #expect(isRejected(simplify(["xy + 1"])), "an unknown variable")
    }

    @Test func definiteIntegralDisplay() {
        func integral(_ display: [String], _ values: [String] = ["2"]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: "sin(x)", lower: "0", upper: "pi",
                                        display: display, values: values))
        }
        #expect(isVerified(integral(["2"])))
        #expect(isRejected(integral(["4"])), "value right, display wrong")
        #expect(isRejected(integral(["does not exist"])))
        let gauss = MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: "e^(-x^2)", lower: "0",
                                                upper: "1", display: ["0.7468"], values: ["0.746824"]))
        #expect(isVerified(gauss), "\(reason(gauss))")
    }

    @Test func undefinedIntegralsOnlyWhenDivergenceIsEstablished() {
        func integral(_ expression: String, _ lower: String, _ upper: String, _ display: String) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: expression, lower: lower,
                                        upper: upper, display: [display], values: []))
        }
        #expect(isVerified(integral("1/x", "0", "1", "does not exist")))
        #expect(isVerified(integral("1/x^2", "-1", "1", "does not exist")))
        #expect(isVerified(integral("1/x", "-1", "1", "undefined")))
        #expect(isVerified(integral("ln(x)", "-1", "1", "undefined")), "undefined for x < 0")
        #expect(isRejected(integral("sin(x)", "0", "pi", "undefined")), "converges to 2")
        #expect(isRejected(integral("1/sqrt(abs(x))", "-1", "1", "does not exist")), "converges to 4")
        #expect(isRejected(integral("sin(x)/x", "-1", "1", "undefined")), "removable point at 0")
    }

    @Test func integrableInteriorPointsNowVerify() {
        let split = MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: "1/sqrt(abs(x))",
                                                lower: "-1", upper: "1", values: ["4"]))
        #expect(isVerified(split), "\(reason(split))")
        #expect(isVerified(MathVerifier.verify(reading(.definiteIntegral, variable: "x", expression: "sin(x)/x",
                                                       lower: "-1", upper: "1", values: ["1.892"]))))
    }

    @Test func matrixDisplayMustMatchEntrywise() {
        let a = [["1", "2"], ["3", "4"]], b = [["5", "6"], ["7", "8"]]
        func product(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.matrix, operation: .multiply, matrices: [a, b], display: display,
                                        answerMatrix: [["19", "22"], ["43", "50"]]))
        }
        #expect(isVerified(product(["[19 22]", "[43 50]"])))
        #expect(isRejected(product(["[19 22]", "[43 51]"])), "entry wrong only in the display")
        #expect(isRejected(product(["[19 22]"])), "a missing row")
        #expect(isRejected(product(["[19 22 0]", "[43 50 0]"])), "an extra column")
        #expect(isRejected(product(["19 22", "43 50"])), "no brackets")
        #expect(isRejected(product(["[19 22]", "[43 50]", "[0 0]"])))
    }

    @Test func determinantDisplay() {
        let a = [["1", "2"], ["3", "4"]]
        func det(_ display: [String]) -> MathVerifier.Verdict {
            MathVerifier.verify(reading(.matrix, operation: .determinant, matrices: [a], display: display, answerMatrix: [["-2"]]))
        }
        #expect(isVerified(det(["-2"])))
        #expect(isVerified(det(["[-2]"])))
        #expect(isRejected(det(["2"])), "sign error only in the display")
    }

    @Test func aWholeNumberAnswerIsRoundedToItsLastPlace() {
        func quantity(_ expression: String, _ answer: String) -> MathReading {
            MathReading(readable: true, kind: .quantity, latex: expression, variable: nil, expression: expression, equation: nil,
                        lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                        answer: .init(displayLines: [answer], values: [answer], expression: nil, matrix: nil))
        }
        #expect(MathVerifier.verify(quantity("(8.99e9 N m^2/C^2)(4e-9 C)/(0.1 m)", "360 V")) == .verified(display: ["360 V"]))
        guard case .rejected = MathVerifier.verify(quantity("(8.99e9 N m^2/C^2)(4e-9 C)/(0.1 m)", "362 V")) else {
            Issue.record("362 V is not 359.6 V rounded"); return
        }
        guard case .rejected = MathVerifier.verify(quantity("(3.4 V)", "3 V")) else { Issue.record("a one-digit whole number stays exact"); return }
        guard case .rejected = MathVerifier.verify(quantity("(201 N)/2", "100 N")) else { Issue.record("exact numbers aren't rounded"); return }
    }

}

// Gemini wrote "diff(y, x) = 2*y" for dy/dx = 2y on 2026-11-20; the device read no derivative in it.
struct DifferentialEquationSyntaxTests {
    @Test func theCalculatorsDerivativeIsYPrime() {
        #expect(MathVerifier.derivativeNames("diff(y, x) - 2*y") == "y_1 - 2*y")
        #expect(MathVerifier.derivativeNames("diff(diff(y, x), x) + y") == "y_2 + y")
        #expect(MathVerifier.derivativeNames("diff(y, x, 2) + y") == "y_2 + y")
        #expect(MathVerifier.derivativeNames("diff(y) = y") == "y_1 = y")
        #expect(MathVerifier.derivativeNames("diff(sin(x), x)") == "diff(sin(x), x)", "only y's derivative")
    }

    @Test func anODEWrittenWithDiffIsChecked() {
        let reading = MathReading(readable: true, kind: .differentialEquation, latex: "dy/dx = 2y", variable: "x", expression: nil,
                                  equation: MathReading.Equation(left: "diff(y, x)", right: "2*y"), lower: nil, upper: nil,
                                  matrixOperation: nil, matrices: nil,
                                  answer: MathReading.Answer(displayLines: ["y = C*e^(2x)"], values: [], expression: "C*e^(2*x)", matrix: nil))
        guard case .verified = MathVerifier.verify(reading) else {
            Issue.record("not verified: \(MathVerifier.verify(reading))")
            return
        }
    }
}

