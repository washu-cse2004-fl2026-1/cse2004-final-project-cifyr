import Foundation
import Testing
@testable import Etch

private func value(_ text: String, _ bindings: [String: Double] = [:]) throws -> Double {
    try MathExpression(text).evaluate(bindings)
}

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool {
    abs(a - b) <= tolerance * max(1, abs(b))
}

struct MathCalculusExpressionTests {
    @Test func integralsInsideExpressions() throws {
        #expect(close(try value("int(x^3, x, 0, 3)"), 81.0 / 4))
        let quotient = try MathExpression("int(x^3, x, 0, 3)/x")
        #expect(quotient.variables == ["x"], "the integral binds its own x; the outer x stays free")
        #expect(close(try quotient.evaluate(["x": 2]), 81.0 / 8))
        #expect(close(try value("int(x, x, 0, 1) + x", ["x": 5]), 5.5))
        #expect(close(try value("int(e^(-x), x, 0, inf)"), 1))
    }

    @Test func doubleAndTripleIntegrals() throws {
        #expect(close(try value("int(int(x*y, y, 0, 2), x, 0, 1)"), 1))
        #expect(close(try value("int(int(1, y, 0, x), x, 0, 1)"), 0.5), "inner bounds may use the outer variable")
        #expect(close(try value("int(int(int(x*y*z, z, 0, 1), y, 0, 1), x, 0, 1)"), 0.125))
        #expect(close(try value("int(int(x^2 + y^2, y, 0, 1), x, 0, 1)"), 2.0 / 3))
    }

    @Test func derivativesAtAPointAndPartials() throws {
        #expect(close(try value("diff(x^3, x)", ["x": 2]), 12, 1e-8))
        #expect(close(try value("diff(x^2*y, x)", ["x": 3, "y": 2]), 12, 1e-8))
        #expect(close(try value("diff(x^2*y, y)", ["x": 3, "y": 2]), 9, 1e-8))
        #expect(try MathExpression("diff(x^2*y, x)").variables == ["x", "y"])
        let kink = try MathExpression("diff(abs(x), x)").evaluateDetailed(["x": 0])
        #expect(kink.value.isNaN && kink.inconclusive, "no derivative at a kink")
    }

    @Test func finiteSumsAndProducts() throws {
        #expect(try value("sum(n, n, 1, 10)") == 55)
        #expect(try value("sum(n^2, n, 1, 3)") == 14)
        #expect(try value("prod(n, n, 1, 5)") == 120)
        #expect(try value("sum(n, n, 5, 1)") == 0, "an empty sum")
        #expect(try value("sum(k*x, k, 1, 3)", ["x": 2]) == 12)
    }

    @Test func infiniteSeries() throws {
        #expect(close(try value("sum(1/2^n, n, 0, inf)"), 2))
        #expect(close(try value("sum(1/n^2, n, 1, inf)"), Double.pi * Double.pi / 6))
        #expect(close(try value("sum(1/n!, n, 0, inf)"), M_E))
        #expect(close(try value("sum(1/n^3, n, 1, inf)"), 1.2020569031595942))
        let harmonic = try MathExpression("sum(1/n, n, 1, inf)").evaluateDetailed()
        #expect(harmonic.value.isNaN && harmonic.inconclusive, "the harmonic series diverges")
        let alternating = try MathExpression("sum((-1)^n/n, n, 1, inf)").evaluateDetailed()
        #expect(alternating.value.isNaN && alternating.inconclusive, "no integral for (-1)^n, so nothing is claimed")
        #expect(try MathExpression("prod(n, n, 1, inf)").evaluateDetailed().inconclusive)
    }

    @Test(arguments: [
        "int(x, x, 0)", "int(x, 2, 0, 1)", "diff(x)", "int(x, sin, 0, 1)", "sum(n, n, 1, 2, 3)", "1, 2",
    ])
    func badCalculusArguments(text: String) {
        #expect(throws: MathExpressionError.self) { _ = try MathExpression(text) }
    }

    @Test func runawayWorkIsCapped() {
        let started = ContinuousClock.now
        let result = try? MathExpression("int(int(int(int(abs(x - y + z - w), w, 0, 1), z, 0, 1), y, 0, 1), x, 0, 1)").evaluateDetailed()
        #expect(ContinuousClock.now - started < .seconds(30))
        #expect(result == nil || result!.value.isFinite || result!.inconclusive)
    }

    @Test(arguments: [
        ("81/(4*x)", "81/(4x)"), ("x^2+1", "x^2 + 1"), ("2*sin(x)", "2sin(x)"), ("-(x^2)", "-x^2"), ("(-x)^2", "(-x)^2"),
        ("e^(2*x)", "e^(2x)"), ("x^(1/2)", "x^(1/2)"), ("a-(b-c)", "a - (b - c)"), ("a/(b/c)", "a/(b/c)"), ("x*y", "x*y"),
        ("(x+1)*(x-1)", "(x + 1)*(x - 1)"), ("2*(x+1)", "2(x + 1)"), ("3!^2", "3!^2"), ("int(x^3,x,0,3)/x", "int(x^3, x, 0, 3)/x"),
    ])
    func writesCalculatorSyntaxBack(text: String, expected: String) throws {
        let expression = try MathExpression(text)
        #expect(expression.calculatorText == expected)
        let reread = try MathExpression(expression.calculatorText)
        let bindings: [String: Double] = ["x": 1.7, "y": 0.6, "a": 2.3, "b": 1.1, "c": 0.4]
        #expect(close(try reread.evaluate(bindings), try expression.evaluate(bindings)))
    }

    @Test func closedIntegralsFoldToTheirValues() throws {
        #expect(try MathExpression("int(x^3, x, 0, 3)/x").foldingCalculus()?.calculatorText == "(81/4)/x")
        #expect(try MathExpression("sum(n, n, 1, 10)*y").foldingCalculus()?.calculatorText == "55y")
        #expect(try MathExpression("int(sin(x), x, 0, 1)*y").foldingCalculus() == nil, "1 - cos(1) isn't a small fraction")
        #expect(try MathExpression("diff(x^2, x)").foldingCalculus() == nil, "x is free in diff")
    }
}

struct MathCalculusVerifierTests {
    private func reading(_ kind: MathReading.Kind, variable: String? = nil, expression: String, display: [String],
                         values: [String] = [], answerExpression: String? = nil) -> MathReading {
        MathReading(readable: true, kind: kind, latex: "", variable: variable, expression: expression, equation: nil,
                    lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: display, values: values, expression: answerExpression, matrix: nil))
    }

    // The iPad: "(∫ from 0 to 3 of x^3 dx) / x =" got nothing.
    @Test func theIPadIntegralOverX() {
        let read = reading(.simplify, expression: "int(x^3, x, 0, 3)/x", display: ["81/(4x)"], answerExpression: "81/(4x)")
        #expect(MathVerifier.verify(read) == .verified(display: ["81/(4x)"]))
        let slipped = reading(.simplify, expression: "int(x^3, x, 0, 3)/x", display: ["27/x"], answerExpression: "27/x")
        guard case .rejected = MathVerifier.verify(slipped) else {
            Issue.record("27/x should fail")
            return
        }
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["(81/4)/x"]))
    }

    @Test func doubleIntegralsAndSeriesAreRecomputed() {
        let double = reading(.evaluate, expression: "int(int(x*y, y, 0, 2), x, 0, 1)", display: ["2"], values: ["2"])
        #expect(MathVerifier.verify(double.recomputingOnDevice()) == .verified(display: ["1"]))
        let basel = reading(.evaluate, expression: "sum(1/n^2, n, 1, inf)", display: ["pi^2/6 ≈ 1.645"], values: ["pi^2/6"])
        #expect(MathVerifier.verify(basel) == .verified(display: ["pi^2/6 ≈ 1.645"]))
        #expect(basel.recomputingOnDevice() == basel, "the reader's exact form is kept")
        let wrongBasel = reading(.evaluate, expression: "sum(1/n^2, n, 1, inf)", display: ["1.6"], values: ["1.6"])
        #expect(MathVerifier.verify(wrongBasel.recomputingOnDevice()) == .verified(display: ["1.64493"]))
        let geometric = reading(.evaluate, expression: "sum(1/2^n, n, 0, inf)", display: ["1"], values: ["1"])
        #expect(MathVerifier.verify(geometric.recomputingOnDevice()) == .verified(display: ["2"]))
        let finite = reading(.evaluate, expression: "sum(n, n, 1, 10)", display: ["50"], values: ["50"])
        #expect(MathVerifier.verify(finite.recomputingOnDevice()) == .verified(display: ["55"]))
    }

    @Test func divergentSeriesAreNeverAnswered() {
        let harmonic = reading(.evaluate, expression: "sum(1/n, n, 1, inf)", display: ["undefined"])
        guard case .unverifiable = MathVerifier.verify(harmonic) else {
            Issue.record("divergence of the harmonic series isn't established numerically")
            return
        }
        #expect(harmonic.recomputingOnDevice() == harmonic)
        let claimed = reading(.evaluate, expression: "sum(1/n, n, 1, inf)", display: ["10"], values: ["10"])
        guard case .unverifiable = MathVerifier.verify(claimed) else {
            Issue.record("a value for a series that didn't settle must not verify")
            return
        }
    }

    @Test func partialDerivatives() {
        let inX = MathReading(readable: true, kind: .derivative, latex: "", variable: "x", expression: "x^2*y", equation: nil,
                              lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                              answer: .init(displayLines: ["2x*y"], values: [], expression: "2x*y", matrix: nil))
        #expect(MathVerifier.verify(inX) == .verified(display: ["2x*y"]))
        let inY = MathReading(readable: true, kind: .derivative, latex: "", variable: "y", expression: "x^2*y + y^3",
                              equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                              answer: .init(displayLines: ["x^2 + 3y^2"], values: [], expression: "x^2 + 3y^2", matrix: nil))
        #expect(MathVerifier.verify(inY) == .verified(display: ["x^2 + 3y^2"]))
        let wrong = MathReading(readable: true, kind: .derivative, latex: "", variable: "x", expression: "x^2*y", equation: nil,
                                lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                answer: .init(displayLines: ["2x"], values: [], expression: "2x", matrix: nil))
        guard case .rejected = MathVerifier.verify(wrong) else {
            Issue.record("2x drops the y")
            return
        }
    }

    @Test func derivativeValueAtAPoint() {
        let read = reading(.evaluate, expression: "diff(x^3, x) + 0*x", display: ["12"], values: ["12"])
        guard case .unverifiable = MathVerifier.verify(read) else {
            Issue.record("a free x has no value")
            return
        }
        let atTwo = reading(.evaluate, expression: "int(diff(t^3, t), t, 0, 2)", display: ["8"], values: ["8"])
        #expect(MathVerifier.verify(atTwo) == .verified(display: ["8"]))
    }
}
