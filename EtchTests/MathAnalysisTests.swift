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
        #expect(system.count / 4 + examples.count / 3 <= 1500)
        #expect(system.count < ClaudeMathPrompt.system.count / 2)
        for rule in ["never the answer", "ONE matrix", "capital sigma", "exponent", "No dx means x", "int(f, x, a, b)",
                     "however small", "keep every one", "differential_equation", "x*y", "mid-height"] {
            #expect(system.contains(rule), "missing rule: \(rule)")
        }
        for key in MathReading.CodingKeys.allKeyNames {
            #expect(examples.contains("\"\(key)\""), "examples should show the key \(key)")
        }
        #expect(!system.contains("\\\n"), "line continuations must not leak into the prompt")
    }

    @Test func everyExampleDecodesAndVerifies() throws {
        let lines = OllamaMathPrompt.examples.components(separatedBy: "\n").filter { $0.hasPrefix("{") }
        #expect(lines.count == 6)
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
