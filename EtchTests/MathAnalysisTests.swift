import Foundation
import Testing
@testable import Etch

private func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

private func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

struct MathLimitTests {
    private func limit(_ expression: String, at point: String, display: [String], values: [String]) -> MathReading {
        MathReading(readable: true, kind: .limit, latex: "", variable: "x", expression: expression, equation: nil, lower: point,
                    upper: nil, matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: display, values: values, expression: nil, matrix: nil))
    }

    @Test(arguments: [
        ("sin(x)/x", "0", "1"), ("(3x^2 + 1)/x^2", "inf", "3"), ("(1 - cos(x))/x^2", "0", "1/2"), ("(1 + 1/x)^x", "inf", "e"),
        ("(x^2 - 4)/(x - 2)", "2", "4"), ("sqrt(x)", "0", "0"), ("x*sin(1/x)", "0", "0"), ("(e^x - 1)/x", "0", "1"),
        ("atan(x)", "-inf", "-pi/2"),
    ])
    func limitsThatExistVerify(expression: String, point: String, value: String) {
        let verdict = MathVerifier.verify(limit(expression, at: point, display: [value], values: [value]))
        #expect(verdict == .verified(display: [value]), "lim \(expression) at \(point) = \(value): \(verdict)")
    }

    @Test(arguments: [
        ("sin(x)/x", "0", "0"), ("(3x^2 + 1)/x^2", "inf", "1/3"), ("(1 - cos(x))/x^2", "0", "1"), ("(x^2 - 4)/(x - 2)", "2", "2"),
    ])
    func wrongLimitsAreRejected(expression: String, point: String, value: String) {
        #expect(isRejected(MathVerifier.verify(limit(expression, at: point, display: [value], values: [value]))))
    }

    @Test func displayMustMatchToo() {
        #expect(isRejected(MathVerifier.verify(limit("sin(x)/x", at: "0", display: ["0"], values: ["1"]))))
        #expect(MathVerifier.verify(limit("(1 + 1/x)^x", at: "inf", display: ["e ≈ 2.718"], values: ["e"]))
            == .verified(display: ["e ≈ 2.718"]))
    }

    @Test func nonexistenceIsOnlyClaimedWhenTheSidesDisagree() {
        #expect(MathVerifier.verify(limit("abs(x)/x", at: "0", display: ["does not exist"], values: []))
            == .verified(display: ["does not exist"]))
        #expect(isRejected(MathVerifier.verify(limit("sin(x)/x", at: "0", display: ["does not exist"], values: []))))
        #expect(isUnverifiable(MathVerifier.verify(limit("sin(1/x)", at: "0", display: ["does not exist"], values: []))),
                "oscillation never settles, so neither claim is checked")
        #expect(isUnverifiable(MathVerifier.verify(limit("sin(1/x)", at: "0", display: ["0"], values: ["0"]))))
        #expect(isUnverifiable(MathVerifier.verify(limit("abs(x)/x", at: "0", display: ["1"], values: ["1"]))))
    }

    // Found in review: sampled only at powers of ten, periodic functions looked settled (cos(2 pi x) is 1 at every 10^k).
    @Test(arguments: [("cos(2*pi*x)", "inf", "1"), ("(-1)^x", "inf", "1"), ("cos(pi/x)", "0", "1"), ("sin(pi*x)", "inf", "0")])
    func periodicSamplesDontFakeALimit(expression: String, point: String, value: String) {
        let verdict = MathVerifier.verify(limit(expression, at: point, display: [value], values: [value]))
        #expect(isUnverifiable(verdict), "lim \(expression) at \(point): \(verdict)")
    }

    @Test func slowOrInfiniteLimitsAreUnverifiable() {
        #expect(isUnverifiable(MathVerifier.verify(limit("1/ln(x)", at: "0", display: ["0"], values: ["0"]))), "converges too slowly")
        #expect(isUnverifiable(MathVerifier.verify(limit("1/x^2", at: "0", display: ["inf"], values: ["inf"]))))
        #expect(isUnverifiable(MathVerifier.verify(limit("ln(x)", at: "inf", display: ["inf"], values: ["inf"]))))
    }
}

struct MathDifferentialEquationTests {
    private func ode(_ left: String, _ right: String, conditions: [(String, String)]? = nil, solution: String,
                     display: [String]) -> MathReading {
        MathReading(readable: true, kind: .differentialEquation, latex: "", variable: "x", expression: nil,
                    equation: .init(left: left, right: right),
                    equations: conditions?.map { .init(left: $0.0, right: $0.1) }, lower: nil, upper: nil,
                    matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: display, values: [], expression: solution, matrix: nil))
    }

    @Test func derivativeNotationBecomesVariables() {
        #expect(MathVerifier.derivativeNames("dy/dx") == "y_1")
        #expect(MathVerifier.derivativeNames("d^2y/dx^2 + y") == "y_2 + y")
        #expect(MathVerifier.derivativeNames("y'' + y' + y") == "y_2 + y_1 + y")
        #expect(MathVerifier.derivativeNames("y′ - 2y") == "y_1 - 2y")
    }

    @Test func generalSolutionsVerify() {
        #expect(MathVerifier.verify(ode("dy/dx", "2y", solution: "C*e^(2x)", display: ["y = C*e^(2x)"])) == .verified(display: ["y = C*e^(2x)"]))
        #expect(MathVerifier.verify(ode("y''+y", "0", solution: "A*cos(x) + B*sin(x)", display: ["y = A cos(x) + B sin(x)"]))
            == .verified(display: ["y = A cos(x) + B sin(x)"]))
        #expect(MathVerifier.verify(ode("y'' - 3y' + 2y", "0", solution: "C_1*e^x + C_2*e^(2x)", display: ["y = C_1 e^x + C_2 e^(2x)"]))
            == .verified(display: ["y = C_1 e^x + C_2 e^(2x)"]))
        #expect(MathVerifier.verify(ode("y'", "x", solution: "x^2/2 + C", display: ["y = x^2/2 + C"])) == .verified(display: ["y = x^2/2 + C"]))
    }

    // Found in review: one condition on a second-order equation verified a particular solution, so 5sin(x) passed too.
    @Test func fewerConditionsThanTheOrderLeaveAConstant() {
        let one = [("y(0)", "0")]
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", conditions: one, solution: "sin(x)", display: ["y = sin(x)"]))))
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", conditions: one, solution: "5*sin(x)", display: ["y = 5 sin(x)"]))))
        #expect(MathVerifier.verify(ode("y''+y", "0", conditions: one, solution: "C*sin(x)", display: ["y = C sin(x)"]))
            == .verified(display: ["y = C sin(x)"]))
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", conditions: one, solution: "C*cos(x)", display: ["y = C cos(x)"]))),
                "y(0) is C, not 0")
        let both = [("y(0)", "0"), ("y'(0)", "2")]
        #expect(MathVerifier.verify(ode("y''+y", "0", conditions: both, solution: "2*sin(x)", display: ["y = 2 sin(x)"]))
            == .verified(display: ["y = 2 sin(x)"]))
    }

    @Test func wrongOrIncompleteGeneralSolutionsAreRejected() {
        #expect(isRejected(MathVerifier.verify(ode("dy/dx", "2y", solution: "C*e^(3x)", display: ["y = C*e^(3x)"]))))
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", solution: "A*cos(x)", display: ["y = A cos(x)"]))), "one constant short")
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", solution: "A*cos(x) + B*cos(x)", display: ["y = (A + B)cos(x)"]))),
                "two constants that move together")
        #expect(isRejected(MathVerifier.verify(ode("dy/dx", "2y", solution: "C*e^(2x)", display: ["y = C*e^(3x)"]))), "display wrong")
    }

    @Test func particularSolutionsNeedTheirConditions() {
        #expect(isUnverifiable(MathVerifier.verify(ode("dy/dx", "2y", solution: "e^(2x)", display: ["y = e^(2x)"]))),
                "right, but not the general solution and no conditions")
        #expect(MathVerifier.verify(ode("dy/dx", "2y", conditions: [("y(0)", "3")], solution: "3e^(2x)", display: ["y = 3e^(2x)"]))
            == .verified(display: ["y = 3e^(2x)"]))
        #expect(isRejected(MathVerifier.verify(ode("dy/dx", "2y", conditions: [("y(0)", "3")], solution: "2e^(2x)", display: ["y = 2e^(2x)"]))))
        #expect(isRejected(MathVerifier.verify(ode("dy/dx", "2y", conditions: [("y(0)", "3")], solution: "C*e^(2x)", display: ["y = C*e^(2x)"]))))
        #expect(MathVerifier.verify(ode("y''+y", "0", conditions: [("y(0)", "0"), ("y'(0)", "2")], solution: "2sin(x)", display: ["y = 2sin(x)"]))
            == .verified(display: ["y = 2sin(x)"]))
        #expect(isRejected(MathVerifier.verify(ode("y''+y", "0", conditions: [("y(0)", "0"), ("y'(0)", "2")], solution: "sin(x)", display: ["y = sin(x)"]))))
    }

    @Test func notAnODE() {
        #expect(isRejected(MathVerifier.verify(ode("y", "2x", solution: "2x", display: ["y = 2x"]))))
        #expect(isUnverifiable(MathVerifier.verify(ode("y'''", "y", solution: "C*e^x", display: ["y = C e^x"]))))
    }
}

struct OllamaCompactPromptTests {
    // About 4 characters a token for prose and 3 for JSON; the whole text part stays near 1500 tokens.
    @Test func theLocalPromptIsCompactAndKeepsTheRulesThatMattered() {
        let system = OllamaMathPrompt.system, examples = OllamaMathPrompt.examples
        print("ETCH-PROMPT ollama system \(system.count) chars, examples \(examples.count) chars")
        #expect(system.count / 4 + examples.count / 3 <= 1800)
        #expect(system.count < ClaudeMathPrompt.system.count / 2)
        for rule in ["never the answer", "ONE matrix", "capital sigma", "exponent", "No dx means x", "int(f, x, a, b)",
                     "however small", "keep every one", "differential_equation", "x*y", "mid-height"] {
            #expect(system.contains(rule), "missing rule: \(rule)")
        }
        // The compact schema lets the model skip keys, so a key needs only to be shown once, in an example or a rule.
        for key in MathReading.CodingKeys.allKeyNames {
            #expect(examples.contains("\"\(key)\"") || system.contains(key), "the prompt should name the key \(key)")
        }
        #expect(!examples.contains(":null"), "the examples model the compact replies")
        #expect(!system.contains("\\\n"), "line continuations must not leak into the prompt")
    }

    @Test func everyExampleDecodesAndVerifies() throws {
        let lines = OllamaMathPrompt.examples.components(separatedBy: "\n").filter { $0.hasPrefix("{") }
        #expect(lines.count == 8)
        for line in lines {
            let reading = try JSONDecoder().decode(MathReading.self, from: Data(line.utf8))
            #expect(MathVerifier.verify(reading) == .verified(display: reading.answer?.displayLines ?? []), "\(line)")
        }
    }
}

extension MathReading.CodingKeys {
    static var allKeyNames: [String] {
        ["readable", "kind", "latex", "variable", "variables", "expression", "equation", "equations", "lower", "upper",
         "matrix_operation", "matrices", "answer"]
    }
}

// Live misreads from qwen3-vl, each repaired before verification.
struct OllamaReadingRepairTests {
    private func reading(_ kind: MathReading.Kind, latex: String = "", variable: String? = nil, expression: String? = nil,
                         equation: (String, String)? = nil, display: [String] = [], values: [String] = [],
                         answerExpression: String? = nil) -> MathReading {
        MathReading(readable: true, kind: kind, latex: latex, variable: variable, expression: expression,
                    equation: equation.map { .init(left: $0.0, right: $0.1) }, lower: nil, upper: nil, matrixOperation: nil,
                    matrices: nil, answer: .init(displayLines: display, values: values, expression: answerExpression, matrix: nil))
    }

    // "(x + 2)^2 =" was read as the equation (x + 2)^2 = 0 and answered x = -2.
    @Test func anInventedEqualsZeroIsDropped() {
        let read = reading(.solve, equation: ("(x+2)^2", "0"), display: ["x = -2"], values: ["-2"])
        let fixed = OllamaMathReader.reclassified(read, hint: .equals)
        #expect(fixed.kind == .simplify)
        #expect(fixed.expression == "(x+2)^2")
        #expect(MathVerifier.verify(fixed.recomputingOnDevice()) == .verified(display: ["x^2 + 4x + 4"]), "never x = -2")
    }

    @Test func aLabelBeforeTheValueIsDropped() {
        let fixed = OllamaMathReader.reclassified(reading(.quantity, expression: "pH = -log10(0.001)", display: ["3"], values: ["3"]), hint: .equals)
        #expect(fixed.expression == "-log10(0.001)")
        #expect(MathVerifier.verify(fixed) == .verified(display: ["3"]))
    }

    @Test func aLimitWrittenOnlyInLatex() {
        #expect(OllamaMathReader.limitParts(#"\lim_{x \to \infty} \frac{3x^2 + 1}{x^2}"#)?.point == "inf")
        let read = reading(.limit, latex: #"\lim_{x \to \infty} \frac{3x^2 + 1}{x^2}"#, display: ["3"], values: ["3"])
        let fixed = OllamaMathReader.reclassified(read, hint: .equals)
        #expect(fixed.lower == "inf" && fixed.variable == "x")
        #expect(MathVerifier.verify(fixed) == .verified(display: ["3"]))
    }

    @Test func aQuantityWrittenOnlyInLatex() {
        let latex = #"(1\,\text{atm})(22.4\,\text{L}) / ((0.0821\,\text{L}\,\text{atm}/(\text{mol}\,\text{K}))(273\,\text{K}))"#
        let fixed = OllamaMathReader.reclassified(reading(.quantity, latex: latex, display: ["1.00 mol"], values: ["1.00 mol"]), hint: .equals)
        #expect(fixed.expression != nil)
        #expect(MathVerifier.verify(fixed) == .verified(display: ["1.00 mol"]))
    }

    @Test func aMatrixOperationWrittenAsText() {
        let fixed = OllamaMathReader.reclassified(reading(.evaluate, expression: "eigenvalues [[2 1],[1 2]]", display: ["1, 3"], values: ["1", "3"]), hint: .equals)
        #expect(fixed.kind == .matrix && fixed.matrixOperation == .eigenvalues)
        #expect(fixed.matrices == [[["2", "1"], ["1", "2"]]])
        #expect(MathVerifier.verify(fixed) == .verified(display: ["1, 3"]))
        #expect(OllamaMathReader.writtenMatrixOperation("det([[1, 2], [3, 4]])")?.rows == [["1", "2"], ["3", "4"]])
        #expect(OllamaMathReader.writtenMatrixOperation("x + 1") == nil)
    }

    @Test func letterProductsInTheAnswerSplit() {
        let read = reading(.derivative, variable: "x", expression: "x^2*y", display: ["2xy"], answerExpression: "2xy")
        let fixed = OllamaMathReader.reclassified(read, hint: .equals)
        #expect(fixed.answer?.expression == "2x*y")
        #expect(MathVerifier.verify(fixed) == .verified(display: ["2x*y"]))
        let named = reading(.simplify, expression: "rate*t + rate", display: ["rate(t + 1)"], answerExpression: "rate(t + 1)")
        #expect(OllamaMathReader.reclassified(named, hint: .equals).answer == named.answer, "a name the problem uses stays whole")
        let function = reading(.derivative, variable: "x", expression: "sin(x)*y", display: ["cos(x)y"], answerExpression: "cos(x)*y")
        #expect(OllamaMathReader.reclassified(function, hint: .equals).answer?.expression == "cos(x)*y")
    }

    @Test func gradientComponentsComeFromTheDisplay() {
        let read = MathReading(readable: true, kind: .gradient, latex: "", variable: nil, variables: ["x", "y"], expression: "x^2 + y^2",
                               equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                               answer: .init(displayLines: ["(2x, 2y)"], values: [], expression: nil, matrix: nil))
        #expect(MathVerifier.verify(OllamaMathReader.filledIn(read)) == .verified(display: ["(2x, 2y)"]))
    }

    @Test func latexFractionCallsAndText() {
        #expect(MathLatex.calculatorSyntax("frac(x^2 - 1, x - 1)") == "(x^2 - 1)/(x - 1)")
        #expect(MathLatex.calculatorSyntax(#"\frac{1}{2}"#) == "(1)/(2)")
        #expect(MathLatex.calculatorSyntax(#"12\,\text{V}"#).replacingOccurrences(of: " ", with: "") == "12V")
    }

    @Test func numberedConstantsAndANamedDependentVariable() {
        let read = MathReading(readable: true, kind: .differentialEquation, latex: "", variable: "y", expression: nil,
                               equation: .init(left: "y''+y", right: "0"), lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                               answer: .init(displayLines: ["y = C1 cos(x) + C2 sin(x)"], values: [], expression: "C1*cos(x) + C2*sin(x)", matrix: nil))
        #expect(MathVerifier.verify(read) == .verified(display: ["y = C1 cos(x) + C2 sin(x)"]))
        let growth = MathReading(readable: true, kind: .differentialEquation, latex: "", variable: "y", expression: nil,
                                 equation: .init(left: "dy/dx", right: "2y"), lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                 answer: .init(displayLines: ["y = C e^(2x)"], values: [], expression: "C*e^(2x)", matrix: nil))
        #expect(MathVerifier.verify(growth) == .verified(display: ["y = C e^(2x)"]))
    }
}

struct MathDeviceSimplifyTests {
    private func simplify(_ expression: String, _ answer: String?) -> MathReading {
        MathReading(readable: true, kind: .simplify, latex: "", variable: nil, expression: expression, equation: nil, lower: nil,
                    upper: nil, matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: answer.map { [$0] } ?? [], values: [], expression: answer, matrix: nil))
    }

    @Test(arguments: [
        ("(x+2)^2", "x^2 + 4x + 4"), ("(x^2 - 1)/(x - 1)", "x + 1"), ("(x^3 - 8)/(x - 2)", "x^2 + 2x + 4"),
        ("(2x - 1)^2/4", "x^2 - x + 1/4"), ("(t - 1)(t + 1)", "t^2 - 1"), ("x - x", "0"),
    ])
    func polynomialsAreSimplifiedOnTheDevice(expression: String, expected: String) throws {
        #expect(MathOnDeviceText.simplified(expression) == expected)
        #expect(MathVerifier.verify(simplify(expression, nil).recomputingOnDevice()) == .verified(display: [expected]))
    }

    @Test func whatTheDeviceCantSimplifyStaysWithTheReader() {
        #expect(MathOnDeviceText.simplified("(x^2 + 1)/(x - 1)") == nil, "doesn't divide")
        #expect(MathOnDeviceText.simplified("x*y + x") == nil, "two variables")
        #expect(MathOnDeviceText.simplified("sin(x)^2") == nil)
        #expect(MathOnDeviceText.simplified("x^2/3 + sqrt(2)x") == nil, "an irrational coefficient")
    }

    @Test func unitsInTheLatexMakeAQuantity() {
        let read = MathReading(readable: true, kind: .arithmetic, latex: #"(8.99e9\,\text{N m^2/C^2})(2e-6\,\text{C})(3e-6\,\text{C})/(0.05\,\text{m})^2 ="#,
                               variable: nil, expression: "(8.99e9 * 2e-6 * 3e-6) / (0.05)^2", equation: nil, lower: nil, upper: nil,
                               matrixOperation: nil, matrices: nil,
                               answer: .init(displayLines: ["21.6"], values: ["21.6"], expression: nil, matrix: nil))
        let fixed = OllamaMathReader.reclassified(read, hint: .equals)
        #expect(fixed.kind == .quantity)
        #expect(MathVerifier.verify(fixed.recomputingOnDevice()) == .verified(display: ["21.6 N"]))
        let plain = MathReading(readable: true, kind: .arithmetic, latex: "7 + 8", variable: nil, expression: "7 + 8", equation: nil,
                                lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                answer: .init(displayLines: ["15"], values: ["15"], expression: nil, matrix: nil))
        #expect(OllamaMathReader.reclassified(plain, hint: .equals).kind == .arithmetic)
    }
}

enum MathOnDeviceText {
    static func simplified(_ text: String) -> String? {
        (try? MathExpression(text)).flatMap(MathReading.simplifiedPolynomial)
    }
}

// The live catalog's remaining misreads, repaired from the reader's own LaTeX.
struct OllamaLatexRepairTests {
    private func reading(_ kind: MathReading.Kind, latex: String, expression: String? = nil, variable: String? = nil,
                         lower: String? = nil, upper: String? = nil, equation: MathReading.Equation? = nil,
                         equations: [MathReading.Equation]? = nil, variables: [String]? = nil,
                         operation: MathReading.MatrixOperation? = nil, matrices: [[[String]]]? = nil,
                         display: [String] = [], values: [String] = [], answerExpression: String? = nil,
                         matrix: [[String]]? = nil) -> MathReading {
        MathReading(readable: true, kind: kind, latex: latex, variable: variable, variables: variables, expression: expression,
                    equation: equation, equations: equations, lower: lower, upper: upper, matrixOperation: operation,
                    matrices: matrices, answer: .init(displayLines: display, values: values, expression: answerExpression, matrix: matrix))
    }

    @Test func pHOfAConcentration() throws {
        #expect(abs(try MathExpression("pH(0.001)").evaluate() - 3) < 1e-12)
        #expect(abs(try MathQuantity.evaluate("pH(0.001 M)").value - 3) < 1e-12)
        #expect(abs(try MathQuantity.evaluate("14 - pOH(0.01 M)").value - 12) < 1e-12)
        #expect(throws: QuantityError.self) { _ = try MathQuantity.evaluate("pH(2 m)") }
        let read = reading(.quantity, latex: "pH of 0.001 M HCl", expression: "pH(0.001 M)", display: ["3"], values: ["3"])
        #expect(MathVerifier.verify(read) == .verified(display: ["3"]))
        #expect(MathVerifier.verify(reading(.quantity, latex: "", expression: "pH(2.5e-3 M)", display: ["2"], values: ["2"]).recomputingOnDevice())
            == .verified(display: ["2.60"]))
    }

    @Test func powersAndMultiplesWrittenOutsideTheBrackets() {
        let power = reading(.matrix, latex: #"\begin{bmatrix}1&1\\0&1\end{bmatrix}^3"#, operation: .power,
                            matrices: [[["1", "1"], ["0", "1"]]], display: ["[1 3]", "[0 1]"], matrix: [["1", "3"], ["0", "1"]])
        let fixedPower = OllamaMathReader.reclassified(power, hint: .equals)
        #expect(fixedPower.matrices?.count == 2)
        #expect(MathVerifier.verify(fixedPower) == .verified(display: ["[1 3]", "[0 1]"]))
        let scale = reading(.matrix, latex: #"3\begin{bmatrix}1&2\\3&4\end{bmatrix}"#, operation: .multiply,
                            matrices: [[["1", "2"], ["3", "4"]]], display: ["[3 6]", "[9 12]"], matrix: [["3", "6"], ["9", "12"]])
        let fixedScale = OllamaMathReader.reclassified(scale, hint: .equals)
        #expect(fixedScale.matrixOperation == .scale)
        #expect(MathVerifier.verify(fixedScale) == .verified(display: ["[3 6]", "[9 12]"]))
        let alone = reading(.matrix, latex: #"\begin{bmatrix}1&1\\0&1\end{bmatrix}"#, operation: .power,
                            matrices: [[["1", "1"], ["0", "1"]]], display: ["[1 3]", "[0 1]"], matrix: [["1", "3"], ["0", "1"]])
        guard case .rejected = MathVerifier.verify(OllamaMathReader.reclassified(alone, hint: .equals)) else {
            Issue.record("a power with no exponent anywhere stays refused")
            return
        }
    }

    @Test func doubleAndTripleIntegralsFromLatex() {
        #expect(OllamaMathReader.nestedIntegral(#"\int_0^1\int_0^2 xy\,dy\,dx"#) == "int(int(x*y, y, 0, 2), x, 0, 1)")
        // Found in review: a bare ";" was matched instead of "\;", so medium spaces left a stray backslash.
        #expect(OllamaMathReader.nestedIntegral(#"\int_0^1\int_0^2 xy\;dy\;dx"#) == "int(int(x*y, y, 0, 2), x, 0, 1)")
        #expect(OllamaMathReader.nestedIntegral(#"\int_{0}^{2}\int_{0}^{1} x^2 y \, dx \, dy ="#) == "int(int(x^2 y, x, 0, 1), y, 0, 2)")
        #expect(OllamaMathReader.nestedIntegral(#"\int_0^1\int_0^1\int_0^1 xyz\,dz\,dy\,dx"#)
            == "int(int(int(x*y*z, z, 0, 1), y, 0, 1), x, 0, 1)")
        #expect(OllamaMathReader.nestedIntegral(#"\int_0^1 x\,dx"#) == nil, "one integral is not nested")
        #expect(OllamaMathReader.nestedIntegral(#"\int_0^1\int_0^2 xy\,dx"#) == nil, "a differential is missing")
        let collapsed = reading(.definiteIntegral, latex: #"\int_0^1\int_0^2 xy\,dy\,dx"#, expression: "x*y", variable: "y",
                                lower: "0", upper: "2", display: ["x"], values: ["x"])
        let fixed = OllamaMathReader.reclassified(collapsed, hint: .equals)
        #expect(fixed.kind == .evaluate)
        #expect(MathVerifier.verify(fixed.recomputingOnDevice()) == .verified(display: ["1"]))
    }

    @Test func initialConditionsBesideTheEquation() {
        #expect(OllamaMathReader.initialConditions("y' = 2y, y(0) = 3") == [.init(left: "y(0)", right: "3")])
        #expect(OllamaMathReader.initialConditions(#"y'' + y = 0, \; y(0) = 0, \; y'(0) = 2"#)
            == [.init(left: "y(0)", right: "0"), .init(left: "y'(0)", right: "2")])
        let dropped = reading(.differentialEquation, latex: "y' = 2y, y(0) = 3", variable: "x", equation: .init(left: "y'", right: "2y"),
                              display: ["y = 3e^(2x)"], answerExpression: "3e^(2x)")
        #expect(MathVerifier.verify(OllamaMathReader.reclassified(dropped, hint: .solveFor(variable: nil))) == .verified(display: ["y = 3e^(2x)"]))
        let asSystem = reading(.system, latex: "", equations: [.init(left: "y'", right: "2y"), .init(left: "y(0)", right: "3")],
                               variables: ["y"], display: ["y = 3e^(2x)"], answerExpression: "3e^(2x)")
        let refiled = OllamaMathReader.reclassified(asSystem, hint: .solveFor(variable: nil))
        #expect(refiled.kind == .differentialEquation)
        #expect(MathVerifier.verify(refiled) == .verified(display: ["y = 3e^(2x)"]))
    }
}
