import Foundation
import Testing
@testable import Etch

private func reading(
    _ kind: MathReading.Kind,
    variable: String? = "x",
    variables: [String]? = nil,
    expression: String? = nil,
    equation: (String, String)? = nil,
    equations: [(String, String)]? = nil,
    lower: String? = nil,
    upper: String? = nil,
    operation: MathReading.MatrixOperation? = nil,
    matrices: [[[String]]]? = nil,
    display: [String] = [],
    values: [String] = [],
    matrix: [[String]]? = nil
) -> MathReading {
    MathReading(
        readable: true, kind: kind, latex: "test", variable: variable, variables: variables, expression: expression,
        equation: equation.map { .init(left: $0.0, right: $0.1) },
        equations: equations?.map { .init(left: $0.0, right: $0.1) }, lower: lower, upper: upper,
        matrixOperation: operation, matrices: matrices,
        answer: .init(displayLines: display, values: values, expression: nil, matrix: matrix)
    )
}

private func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

private func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

struct MathFormatTests {
    @Test(arguments: [
        (1.0 / 3, "1/3"), (-3.5, "-7/2"), (4.925940001, "4.92594"), (196.0, "196"), (0.0, "0"), (-12.0, "-12"),
        (2.0.squareRoot(), "1.41421"), (1234567.89123, "1234567.9"), (0.000123456789, "0.000123457"), (0.5 + 1e-15, "1/2"),
        (Double.pi, "3.14159"), (999.0 / 1000, "999/1000"),
    ])
    func formatsNumbersForTheHand(value: Double, expected: String) {
        #expect(MathFormat.number(value) == expected, "\(value)")
    }

    @Test func formatsExactRationals() throws {
        #expect(MathFormat.rational(try #require(Rational(2, 6))) == "1/3")
        #expect(MathFormat.rational(try #require(Rational(7, -2))) == "-7/2")
        #expect(MathFormat.rational(Rational(196)) == "196")
        #expect(MathFormat.rational(try #require(Rational(1, 1001))) == "0.000999001", "denominators over 1000 become decimals")
        #expect(MathFormat.number(.infinity) == nil)
    }

    // Within 1e-12 relative of a large value there is nearly always some p/q with q up to 1000: sqrt(1e13) was
    // written 1135257680/359 and 1e7 sqrt(2) 4171930009/295, both verified as exact.
    @Test func largeIrrationalValuesAreNotFractions() throws {
        #expect(MathFormat.number(1e13.squareRoot()) == "3162277.7")
        #expect(MathFormat.number(1e7 * 2.0.squareRoot()) == "14142135.6")
        #expect(MathFormat.number(1_000_000.5) == "2000001/2")
        #expect(MathReading.simplifiedPolynomial(try MathExpression("sqrt(1e13)x + 1")) == nil)
        #expect(MathReading.simplifiedPolynomial(try MathExpression("(x + 1/3)^2")) == "x^2 + (2/3)x + 1/9")
    }

    @Test func formattedDecimalsReadAsApproximations() {
        #expect(DecimalLiteral(MathFormat.decimal(4.925940001))?.isApproximation == true)
        #expect(DecimalLiteral(MathFormat.decimal(1234567.89123))?.isApproximation == true)
    }
}

struct RationalTests {
    @Test func arithmeticStaysExactAndRefusesOverflow() throws {
        let third = try #require(Rational(1, 3)), sixth = try #require(Rational(1, 6))
        #expect(third.adding(sixth) == Rational(1, 2))
        #expect(third.subtracting(sixth) == sixth)
        #expect(third.multiplying(Rational(3)) == .one)
        #expect(third.dividing(.zero) == nil)
        #expect(Rational(2).power(-3) == Rational(1, 8))
        #expect(Rational(Int.max).adding(.one) == nil)
        #expect(Rational(Int.max / 2).multiplying(Rational(3)) == nil)
    }

    // A matrix power read with the exponent -9223372036854775808 reached abs(Int.min), which traps: the app crashed.
    @Test func theSmallestIntIsRefusedNotTrapped() throws {
        #expect(try MathExpression("-9223372036854775808").exactValue() == nil)
        #expect(Rational(2).power(.min) == nil)
        #expect(ExactMatrix.result(.power, [[[.one]], [[Rational(.min)]]]) == nil)
        let read = reading(.matrix, variable: nil, operation: .power, matrices: [[["1"]], [["-9223372036854775808"]]],
                           display: ["[1]"], matrix: [["1"]])
        #expect(read.deviceAnswer() == nil)
    }

    @Test func literalsBecomeTheFractionsTheyWereWrittenAs() throws {
        #expect(Rational.decimal(0.1) == Rational(1, 10))
        #expect(Rational.decimal(0.333333) == Rational(333_333, 1_000_000))
        #expect(Rational.decimal(-2.5) == Rational(-5, 2))
        #expect(Rational.decimal(2.5e-3) == Rational(1, 400))
        #expect(Rational.decimal(.pi) == nil)
        #expect(Rational.approximating(.pi, maximumDenominator: 1000, tolerance: 1e-12) == nil)
        #expect(Rational.approximating(0.75 + 1e-14, maximumDenominator: 1000, tolerance: 1e-12) == Rational(3, 4))
        #expect(try MathExpression("121932631112635269").exactValue() == Rational(121_932_631_112_635_269))
    }

    @Test func exactValuesOfExpressions() throws {
        #expect(try MathExpression("3/4 + 2^-1").exactValue() == Rational(5, 4))
        #expect(try MathExpression("0.1*3").exactValue() == Rational(3, 10))
        #expect(try MathExpression("sqrt(4) + abs(-3) + 3!").exactValue() == Rational(11))
        #expect(try MathExpression("123456789*987654321").exactValue() == Rational(121_932_631_112_635_269))
        #expect(try MathExpression("sqrt(2)").exactValue() == nil)
        #expect(try MathExpression("pi").exactValue() == nil)
        #expect(try MathExpression("1/0").exactValue() == nil)
        #expect(try MathExpression("x + 1").exactValue() == nil)
    }

    @Test func linearForms() throws {
        let form = try #require(try MathExpression("2x + y/2 - 3(x - 1)").linearForm(in: ["x", "y"]))
        #expect(form.coefficients["x"] == Rational(-1))
        #expect(form.coefficients["y"] == Rational(1, 2))
        #expect(form.constant == Rational(3))
        #expect(try MathExpression("x*y").linearForm(in: ["x", "y"]) == nil)
        #expect(try MathExpression("x^2").linearForm(in: ["x"]) == nil)
        #expect(try MathExpression("x + a").linearForm(in: ["x"]) == nil)
        #expect(try MathExpression("sin(x)").linearForm(in: ["x"]) == nil)
    }
}

struct MathOnDeviceTests {
    // The iPad read ∫_0^9 2x^2 dx perfectly and answered 162; the device works out 486.
    @Test func theIPadIntegralIsRecomputed() {
        let read = reading(.definiteIntegral, expression: "2x^2", lower: "0", upper: "9", display: ["162"], values: ["162"])
        guard case .rejected = MathVerifier.verify(read) else {
            Issue.record("162 should fail as read")
            return
        }
        let fixed = read.recomputingOnDevice()
        #expect(fixed.answer?.values == ["486"])
        #expect(MathVerifier.verify(fixed) == .verified(display: ["486"]))
    }

    @Test func integralsWithDecimalAnswersAndInfiniteBounds() {
        let gauss = reading(.definiteIntegral, expression: "e^(-x^2)", lower: "0", upper: "1", display: ["0.5"], values: ["0.5"])
        #expect(MathVerifier.verify(gauss.recomputingOnDevice()) == .verified(display: ["0.746824"]))
        let tail = reading(.definiteIntegral, expression: "e^(-x)", lower: "0", upper: "inf", display: ["2"], values: ["2"])
        #expect(MathVerifier.verify(tail.recomputingOnDevice()) == .verified(display: ["1"]))
        let third = reading(.definiteIntegral, expression: "x^2", lower: "0", upper: "1", display: ["1/2"], values: ["1/2"])
        #expect(MathVerifier.verify(third.recomputingOnDevice()) == .verified(display: ["1/3"]))
    }

    @Test func aDivergentIntegralIsRecomputedAsNotExisting() {
        let read = reading(.definiteIntegral, expression: "1/x", lower: "0", upper: "1", display: ["1"], values: ["1"])
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["does not exist"]))
    }

    @Test func aVerifiedExactAnswerIsKept() {
        let read = reading(.evaluate, expression: "sqrt(8)", display: ["2sqrt(2)"], values: ["2sqrt(2)"])
        #expect(read.recomputingOnDevice() == read, "the device would only have 2.82843")
        let pi = reading(.definiteIntegral, expression: "sin(x)", lower: "0", upper: "pi", display: ["2"], values: ["2"])
        #expect(pi.recomputingOnDevice() == pi)
    }

    // The solver takes the verdict from recomputedAndVerified rather than verifying the recomputed reading again.
    @Test func theVerdictComesWithTheRecomputedReading() {
        let readings = [
            reading(.evaluate, expression: "sqrt(8)", display: ["2sqrt(2)"], values: ["2sqrt(2)"]),
            reading(.definiteIntegral, expression: "sin(x)", lower: "0", upper: "pi", display: ["2"], values: ["2"]),
            reading(.arithmetic, expression: "1/3 + 1/6", display: ["2/3"], values: ["2/3"]),
            reading(.arithmetic, expression: "1/3 + 1/6", display: ["1/2"], values: ["1/2"]),
            reading(.evaluate, expression: "sqrt(2)", display: ["1.5"], values: ["1.5"]),
            reading(.indefiniteIntegral, expression: "2x", display: ["x^2 + C"], values: []),
        ]
        for read in readings {
            let (recomputed, verdict) = read.recomputedAndVerified()
            #expect(recomputed == read.recomputingOnDevice())
            #expect(verdict == MathVerifier.verify(read.recomputingOnDevice()), "\(read.expression ?? "")")
        }
    }

    @Test func arithmeticIsRecomputedExactly() {
        let product = reading(.arithmetic, expression: "123456789*987654321", display: ["121932631112635268"],
                              values: ["121932631112635268"])
        #expect(MathVerifier.verify(product.recomputingOnDevice()) == .verified(display: ["121932631112635269"]))
        let sum = reading(.arithmetic, expression: "1/3 + 1/6", display: ["2/3"], values: ["2/3"])
        #expect(MathVerifier.verify(sum.recomputingOnDevice()) == .verified(display: ["1/2"]))
        let sine = reading(.evaluate, expression: "sin(pi/6)", display: ["0.6"], values: ["0.6"])
        #expect(MathVerifier.verify(sine.recomputingOnDevice()) == .verified(display: ["1/2"]))
        let root = reading(.evaluate, expression: "sqrt(2)", display: ["1.5"], values: ["1.5"])
        #expect(MathVerifier.verify(root.recomputingOnDevice()) == .verified(display: ["1.41421"]))
        let undefined = reading(.arithmetic, expression: "1/(2-2)", display: ["0"], values: ["0"])
        #expect(MathVerifier.verify(undefined.recomputingOnDevice()) == .verified(display: ["undefined"]))
    }

    // 6.63e-34 * 3e8 / 5e-7 is 3.978e-19, which sat within 1e-12 of 0 and was written "0", verified. 3^50 was written
    // "717897987691852578422784.0", its last eight digits invented, and as that couldn't be checked the reader's
    // wrong 123 was written in its place. Both are written in scientific notation, to the six figures a Double holds.
    @Test func valuesPastDoublesDigitsAreNeitherZeroNorInvented() {
        let photon = reading(.arithmetic, expression: "6.63e-34 * 3e8 / 5e-7", display: ["5"], values: ["5"])
        #expect(MathVerifier.verify(photon.recomputingOnDevice()) == .verified(display: ["3.978×10^-19"]))
        let sine = reading(.evaluate, expression: "sin(pi)", display: ["1"], values: ["1"])
        #expect(MathVerifier.verify(sine.recomputingOnDevice()) == .verified(display: ["0"]), "rounding noise is still zero")
        let tiny = reading(.arithmetic, expression: "2^-100", display: ["1"], values: ["1"])
        #expect(MathVerifier.verify(tiny.recomputingOnDevice()) == .verified(display: ["7.88861×10^-31"]))
        let power = reading(.arithmetic, expression: "3^50", display: ["123"], values: ["123"])
        #expect(MathVerifier.verify(power.recomputingOnDevice()) == .verified(display: ["7.17898×10^23"]))
        #expect(MathFormat.number(1e300) == "1×10^300")
        let avogadro = reading(.arithmetic, expression: "6.02e23 * 2", display: ["1.204e24"], values: ["1.204e24"])
        #expect(MathVerifier.verify(avogadro.recomputingOnDevice()) == .verified(display: ["1.204e24"]), "the reader's checked rounding stays")
        #expect(NumberForm.handwritten(["1.204e24", "x = 3.2E-19", "2e+5", "e^2"]) == ["1.204×10^24", "x = 3.2×10^-19", "2×10^5", "e^2"])
    }

    // From the live run: a potential written "359.6 N*m/C" and a wave's speed "340 m*Hz" are written in volts and m/s.
    @Test func unitsTheArithmeticLeftBehindAreNamed() {
        let potential = reading(.quantity, expression: "(8.99e9 N*m^2/C^2)*(4e-9 C)/(0.1 m)", display: ["359.6 N*m/C"], values: ["359.6 N*m/C"])
        #expect(potential.recomputingOnDevice().answer?.displayLines == ["360 V"], "volts, to the figures the data has")
        let wave = reading(.quantity, expression: "(500 Hz)*(0.68 m)", display: ["340 m*Hz"], values: ["340 m*Hz"])
        #expect(wave.recomputingOnDevice().answer?.displayLines == ["340 m/s"])
        let torque = reading(.quantity, expression: "(5 N)*(2 m)", display: ["10 N*m"], values: ["10 N*m"])
        #expect(torque.recomputingOnDevice().answer?.displayLines == ["10 N*m"], "a plain product stays")
    }

    // The reader's own rounding in scientific notation is checked to its figures, either way it's written.
    @Test func scientificNotationAnswersAreCheckedToTheirFigures() {
        for shown in ["1.204e24", "1.204×10^24", "1.204*10^24", "1.204 × 10^(24)"] {
            let read = reading(.arithmetic, expression: "6.02e23 * 2", display: [shown], values: ["1.204e24"])
            #expect(MathVerifier.verify(read) == .verified(display: [shown]), "\(shown)")
        }
        let off = reading(.arithmetic, expression: "6.02e23 * 2", display: ["1.24×10^24"], values: ["1.24e24"])
        #expect(isRejected(MathVerifier.verify(off)))
        #expect(abs((DecimalLiteral("6.674×10^-11")?.halfUnit ?? 0) - 5e-15) < 1e-24)
        #expect(DecimalLiteral("3e8")?.isApproximation == false, "one figure claims to be exact")
    }

    @Test func aQuadraticWithAWrongRootIsFixed() {
        let read = reading(.solve, equation: ("x^2-5x+6", "0"), display: ["x = 2", "x = 4"], values: ["2", "4"])
        let fixed = read.recomputingOnDevice()
        #expect(fixed.answer?.values == ["2", "3"])
        #expect(MathVerifier.verify(fixed) == .verified(display: ["x = 2", "x = 3"]))
    }

    @Test func polynomialRootsInEveryForm() {
        let irrational = reading(.solve, equation: ("x^2", "2"), display: ["x = 1.4"], values: ["1.4"])
        #expect(MathVerifier.verify(irrational.recomputingOnDevice()) == .verified(display: ["x = -1.41421", "x = 1.41421"]))
        let touching = reading(.solve, equation: ("x^4 - 4x^2 + 4", "0"), display: ["x = 2"], values: ["2"])
        #expect(MathVerifier.verify(touching.recomputingOnDevice()) == .verified(display: ["x = -1.41421", "x = 1.41421"]),
                "decimal double roots never change sign")
        let fractions = reading(.solve, variable: "t", equation: ("6t^2 + t", "1"), display: ["t = 1"], values: ["1"])
        #expect(MathVerifier.verify(fractions.recomputingOnDevice()) == .verified(display: ["t = -1/2", "t = 1/3"]))
        let none = reading(.solve, equation: ("x^2 + 1", "0"), display: ["x = 1"], values: ["1"])
        #expect(MathVerifier.verify(none.recomputingOnDevice()) == .verified(display: ["no real solution"]))
    }

    // Trimmed against the largest coefficient, x^2 = 1e40 lost its x^2 and "no real solution" was verified, and
    // (x + 1e8)^2 = 1e16 lost its root at -2e8.
    @Test func coefficientsOfVeryDifferentSizesKeepTheirRoots() {
        let shifted = reading(.solve, equation: ("(x + 1e8)^2", "1e16"), display: ["x = 0"], values: ["0"])
        #expect(MathVerifier.verify(shifted.recomputingOnDevice()) == .verified(display: ["x = -200000000", "x = 0"]))
        let charge = reading(.solve, equation: ("1.6e-19 x", "3.2e-7"), display: ["no real solution"], values: [])
        #expect(MathVerifier.verify(charge.recomputingOnDevice()) == .verified(display: ["x = 2000000000000"]))
        let huge = reading(.solve, equation: ("x^2", "1e40"), display: ["x = -1e20", "x = 1e20"], values: ["-1e20", "1e20"])
        #expect(MathVerifier.verify(huge) == .verified(display: ["x = -1e20", "x = 1e20"]))
        let none = reading(.solve, equation: ("x^2", "1e40"), display: ["no real solution"], values: [])
        #expect(isRejected(MathVerifier.verify(none)))
        let cubic = reading(.solve, equation: ("x^3 - 1e13 x", "0"), display: ["x = 0"], values: ["0"])
        #expect(isRejected(MathVerifier.verify(cubic)), "two roots at about ±3162278 are missing")
        let dust = reading(.solve, equation: ("(x+0.1)^2 - (x^2 + 0.2x)", "0.01"), display: ["x = 0"], values: ["0"])
        #expect(isUnverifiable(MathVerifier.verify(dust)), "rounding dust is still not a coefficient")
    }

    @Test func nonPolynomialAndParametricSolvesStayWithTheReader() {
        let exponential = reading(.solve, equation: ("e^x", "2"), display: ["x = 1"], values: ["1"])
        #expect(exponential.recomputingOnDevice() == exponential)
        let parametric = reading(.solve, equation: ("x^2", "a"), display: ["x = 1"], values: ["1"])
        #expect(parametric.recomputingOnDevice() == parametric)
    }

    @Test func determinantsAreExact() {
        let three = [["2", "-3", "1"], ["2", "0", "-1"], ["1", "4", "5"]]
        let read = reading(.matrix, variable: nil, operation: .determinant, matrices: [three], display: ["-49"], matrix: [["-49"]])
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["49"]))
        let singular = reading(.matrix, variable: nil, operation: .determinant, matrices: [[["1", "2"], ["2", "4"]]],
                               display: ["1"], matrix: [["1"]])
        #expect(MathVerifier.verify(singular.recomputingOnDevice()) == .verified(display: ["0"]))
    }

    @Test func inversesAreExactRationals() {
        let read = reading(.matrix, variable: nil, operation: .inverse, matrices: [[["4", "7"], ["2", "6"]]],
                           display: ["[1 0]", "[0 1]"], matrix: [["1", "0"], ["0", "1"]])
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["[3/5 -7/10]", "[-1/5 2/5]"]))
        let singular = reading(.matrix, variable: nil, operation: .inverse, matrices: [[["1", "2"], ["2", "4"]]],
                               display: ["[1 0]", "[0 1]"], matrix: [["1", "0"], ["0", "1"]])
        #expect(singular.recomputingOnDevice() == singular, "no inverse to offer")
    }

    @Test func fractionalMatrixEntries() {
        let read = reading(.matrix, variable: nil, operation: .multiply, matrices: [[["1/2", "1"]], [["2"], ["0.5"]]],
                           display: ["[2]"], matrix: [["2"]])
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["[3/2]"]))
    }

    @Test func kindsTheDeviceCantDoAreUntouched() {
        let derivative = MathReading(readable: true, kind: .derivative, latex: "", variable: "x", expression: "x^2",
                                     equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                     answer: .init(displayLines: ["3x"], values: [], expression: "3x", matrix: nil))
        #expect(derivative.recomputingOnDevice() == derivative)
        let unreadable = MathReading(readable: false, kind: .arithmetic, latex: "?", variable: nil, expression: "1+1",
                                     equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        #expect(unreadable.recomputingOnDevice() == unreadable)
    }
}

struct MathSystemTests {
    private func system(_ equations: [(String, String)], variables: [String]? = ["x", "y"], display: [String],
                        values: [String]) -> MathReading {
        reading(.system, variable: nil, variables: variables, equations: equations, display: display, values: values)
    }

    @Test func twoByTwoUnique() {
        let equations = [("2x + y", "7"), ("x - y", "2")]
        #expect(MathVerifier.verify(system(equations, display: ["x = 3", "y = 1"], values: ["3", "1"]))
            == .verified(display: ["x = 3", "y = 1"]))
        let slipped = system(equations, display: ["x = 3", "y = 2"], values: ["3", "2"])
        #expect(isRejected(MathVerifier.verify(slipped)))
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["x = 3", "y = 1"]))
    }

    @Test func threeByThreeUnique() {
        let equations = [("x + y + z", "6"), ("2x - y + z", "3"), ("x + 2y - z", "2")]
        let read = system(equations, variables: ["x", "y", "z"], display: ["x = 1", "y = 1", "z = 4"], values: ["1", "1", "4"])
        #expect(isRejected(MathVerifier.verify(read)))
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["x = 1", "y = 2", "z = 3"]))
    }

    @Test func rationalSolutions() {
        let read = system([("x + y", "1"), ("x - y", "2")], display: ["x = 1", "y = 0"], values: ["1", "0"])
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["x = 3/2", "y = -1/2"]))
        let decimal = system([("x + y", "1"), ("x - y", "2")], display: ["x = 1.5", "y = -0.5"], values: ["1.5", "-0.5"])
        #expect(MathVerifier.verify(decimal) == .verified(display: ["x = 1.5", "y = -0.5"]))
    }

    @Test func inconsistentSystemHasNoSolution() {
        let read = system([("x + y", "1"), ("x + y", "2")], display: ["x = 1", "y = 0"], values: ["1", "0"])
        #expect(isRejected(MathVerifier.verify(read)))
        #expect(MathVerifier.verify(read.recomputingOnDevice()) == .verified(display: ["no solution"]))
        #expect(isRejected(MathVerifier.verify(system([("x + y", "1"), ("x + y", "2")], display: ["x = 0"], values: []))))
    }

    @Test func dependentSystemIsUnverifiable() {
        let read = system([("x + y", "1"), ("2x + 2y", "2")], display: ["x = 1", "y = 0"], values: ["1", "0"])
        #expect(read.recomputingOnDevice() == read)
        #expect(isUnverifiable(MathVerifier.verify(read)))
        let infinite = system([("x + y", "1"), ("2x + 2y", "2")], display: ["infinitely many solutions"], values: [])
        #expect(isUnverifiable(MathVerifier.verify(infinite)))
    }

    @Test func nonlinearSystemsAreCheckedBySubstitutionOnly() {
        let equations = [("x^2 + y^2", "25"), ("x + y", "7")]
        let right = system(equations, display: ["x = 3", "y = 4"], values: ["3", "4"])
        #expect(right.recomputingOnDevice() == right)
        #expect(isUnverifiable(MathVerifier.verify(right)), "(4, 3) is also a solution")
        #expect(isRejected(MathVerifier.verify(system(equations, display: ["x = 3", "y = 5"], values: ["3", "5"]))))
    }

    @Test func systemDisplayMustMatch() {
        let equations = [("2x + y", "7"), ("x - y", "2")]
        #expect(MathVerifier.verify(system(equations, display: ["y = 1", "x = 3"], values: ["3", "1"]))
            == .verified(display: ["y = 1", "x = 3"]), "lines name their unknowns")
        #expect(isRejected(MathVerifier.verify(system(equations, display: ["x = 3", "y = 2"], values: ["3", "1"]))),
                "values right, display wrong")
        #expect(isRejected(MathVerifier.verify(system(equations, display: ["x = 3"], values: ["3", "1"]))))
        #expect(isRejected(MathVerifier.verify(system(equations, display: ["x = 3", "x = 3"], values: ["3", "1"]))))
        #expect(isRejected(MathVerifier.verify(system(equations, display: ["x = 3, y = 1"], values: ["3", "1"]))))
    }

    @Test func variablesDefaultToAlphabeticalAndOtherNamesAreRefused() {
        let inferred = system([("2x + y", "7"), ("x - y", "2")], variables: nil, display: ["x = 3", "y = 1"], values: ["3", "1"])
        #expect(MathVerifier.verify(inferred) == .verified(display: ["x = 3", "y = 1"]))
        let parametric = system([("x + y", "a"), ("x - y", "2")], display: ["x = 1", "y = 1"], values: ["1", "1"])
        #expect(isUnverifiable(MathVerifier.verify(parametric)))
        #expect(isRejected(MathVerifier.verify(reading(.system, variables: ["x"], display: ["x = 1"], values: ["1"]))),
                "no equations")
    }

    @Test func systemsDecodeFromJSON() throws {
        let json = #"""
        {"readable":true,"kind":"system","latex":"","variable":null,"variables":["x","y"],"expression":null,"equation":null,
        "equations":[{"left":"2x+y","right":"7"},{"left":"x-y","right":"2"}],"lower":null,"upper":null,
        "matrix_operation":null,"matrices":null,"answer":{"display_lines":["x = 3","y = 1"],"values":["3","1"],
        "expression":null,"matrix":null}}
        """#
        let read = try JSONDecoder().decode(MathReading.self, from: Data(json.utf8))
        #expect(read.kind == .system)
        #expect(read.variables == ["x", "y"])
        #expect(read.equations?.count == 2)
        #expect(MathVerifier.verify(read) == .verified(display: ["x = 3", "y = 1"]))
        #expect(read.plainProblem == "2x+y = 7, x-y = 2")
        let older = #"{"readable":true,"kind":"arithmetic","latex":"","variable":null,"expression":"1+1","equation":null,"lower":null,"upper":null,"matrix_operation":null,"matrices":null,"answer":null}"#
        let decoded = try JSONDecoder().decode(MathReading.self, from: Data(older.utf8))
        #expect(decoded.equations == nil && decoded.variables == nil, "replies without the new keys still decode")
    }
}
