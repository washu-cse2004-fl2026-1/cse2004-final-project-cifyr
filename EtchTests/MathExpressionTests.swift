import Foundation
import Testing
@testable import Etch

struct MathExpressionTests {
    private func value(_ text: String, _ bindings: [String: Double] = [:]) throws -> Double {
        try MathExpression(text).evaluate(bindings)
    }

    private func error(_ text: String, _ bindings: [String: Double] = [:]) -> MathExpressionError? {
        do {
            _ = try MathExpression(text).evaluate(bindings)
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [
        ("1+2*3", 7.0), ("(1+2)*3", 9), ("2^3^2", 512), ("-x^2", -9), ("(-x)^2", 9), ("-2^2", -4), ("2^-1", 0.5),
        ("2*-3", -6), ("2--3", 5), ("10-4-3", 3), ("12/3/2", 2), ("2x", 6), ("3(x+1)", 12), ("x(x+1)", 12),
        ("(x+1)(x-1)", 8), ("2x^2", 18), ("2 x y", 30), ("1/2x", 1.5), ("6/2(1+2)", 9), ("[x+1]*2", 8),
        ("{x}[x]", 9), ("2(x)(x)", 18), ("x^2x", 27), ("+x", 3),
    ])
    func precedenceAndImplicitMultiplication(text: String, expected: Double) throws {
        #expect(try value(text, ["x": 3, "y": 5]) == expected, "\(text)")
    }

    @Test(arguments: [
        ("-x^2", "(-(x ^ 2))"), ("2^3^2", "(2 ^ (3 ^ 2))"), ("2x(x+1)", "((2 * x) * (x + 1))"),
        ("1/2x", "((1 / 2) * x)"), ("2sin(x)", "(2 * sin(x))"), ("sin^2(x)", "(sin(x) ^ 2)"), ("3!^2", "((3!) ^ 2)"),
        ("a-b-c", "((a - b) - c)"), ("-2x", "((-2) * x)"), ("x^-2", "(x ^ (-2))"),
        ("2|x|", "(2 * abs(x))"), ("x|x|/2", "((x * abs(x)) / 2)"), ("|x||y|", "(abs(x) * abs(y))"),
        ("|x-|y||", "abs((x - abs(y)))"), ("|(2|x|)|", "abs((2 * abs(x)))"), ("2ln|x|", "(2 * ln(abs(x)))"),
    ])
    func treeShowsPrecedence(text: String, tree: String) throws {
        #expect(try MathExpression(text).description == tree, "\(text)")
    }

    @Test(arguments: [
        ("1.5e3", 1500.0), ("2e-3", 0.002), ("2E+2", 200), (".5", 0.5), ("3.", 3), ("0.125", 0.125),
        ("2e", 2 * M_E), ("e^2", M_E * M_E), ("2e^x", 2 * Foundation.exp(3.0)), ("2pi", 2 * Double.pi), ("pi", Double.pi),
        ("π", Double.pi), ("2π", 2 * Double.pi), ("3!", 6), ("5!", 120), ("0!", 1), ("|x-5|", 2), ("2·3", 6),
        ("6÷3", 2), ("x²", 9), ("x³", 27), ("2**3", 8), ("5−2", 3), ("2×3", 6),
    ])
    func numbersConstantsAndSymbols(text: String, expected: Double) throws {
        #expect(abs(try value(text, ["x": 3]) - expected) <= 1e-12 * max(1, abs(expected)), "\(text)")
    }

    @Test(arguments: [
        ("sin(pi/6)", 0.5), ("cos(pi/3)", 0.5), ("tan(pi/4)", 1), ("sec(0)", 1), ("csc(pi/2)", 1), ("cot(pi/4)", 1),
        ("asin(1)", Double.pi / 2), ("acos(0)", Double.pi / 2), ("atan(1)", Double.pi / 4),
        ("arcsin(1)", Double.pi / 2), ("arccos(1)", 0), ("arctan(0)", 0), ("sinh(0)", 0), ("cosh(0)", 1),
        ("tanh(0)", 0), ("exp(1)", M_E), ("ln(e^2)", 2), ("log(1000)", 3), ("log10(0.01)", -2), ("log2(8)", 3),
        ("sqrt(16)", 4), ("cbrt(-27)", -3), ("abs(-4)", 4), ("sin^2(x)+cos^2(x)", 1), ("sin[pi/2]", 1),
        ("2sin(x)cos(x)", Foundation.sin(6.0)), ("sqrt(x^2+4^2)", 5),
    ])
    func functions(text: String, expected: Double) throws {
        #expect(abs(try value(text, ["x": 3]) - expected) <= 1e-12, "\(text)")
    }

    @Test func variablesIncludeGreekAndMultiLetterNames() throws {
        let expression = try MathExpression("2x + y*theta + pi + rate + θ + x_1")
        #expect(expression.variables == ["x", "y", "theta", "rate", "x_1"])
        let expected: Double = 2 + 6 + Double.pi + 4 + 3 + 5
        let bindings: [String: Double] = ["x": 1, "y": 2, "theta": 3, "rate": 4, "x_1": 5]
        #expect(try expression.evaluate(bindings) == expected)
        #expect(try MathExpression("alpha(1+x)").evaluate(["alpha": 2, "x": 3]) == 8, "a Greek name before ( multiplies")
    }

    @Test func parsesOnceAndEvaluatesWithManyBindings() throws {
        let expression = try MathExpression("x^2 - 5x + 6")
        #expect(try expression.evaluate(["x": 2]) == 0)
        #expect(try expression.evaluate(["x": 3]) == 0)
        #expect(try expression.evaluate(["x": 0]) == 6)
    }

    @Test(arguments: [
        ("foo(x)", MathExpressionError.unknownFunction("foo", at: 0)),
        ("2 + blah(3)", .unknownFunction("blah", at: 4)),
        ("(x+1", .mismatchedParenthesis("\"(\" is never closed", at: 0)),
        ("x+1)", .mismatchedParenthesis("\")\" has no opening partner", at: 3)),
        ("(x+1]", .mismatchedParenthesis("\"(\" at 0 closed by \"]\"", at: 4)),
        ("sin(x", .mismatchedParenthesis("\"(\" is never closed", at: 3)),
        ("|x", .mismatchedParenthesis("\"|\" is never closed", at: 0)),
        ("|x|y|", .unexpectedEnd),
        ("", .empty), ("   ", .empty),
        ("sin x", .functionNeedsParentheses("sin", at: 0)),
        ("sqrt", .functionNeedsParentheses("sqrt", at: 0)),
        ("2 3", .ambiguous("a number directly after another factor", at: 2)),
        ("x2", .ambiguous("a number directly after another factor", at: 1)),
        ("sin^-1(x)", .ambiguous("sin^ with a signed power could mean an inverse", at: 0)),
        ("1.2.3", .invalidNumber("1.2.3", at: 0)),
        (".", .invalidNumber(".", at: 0)),
        ("1e999", .invalidNumber("1e999", at: 0)),
        ("2 $ 3", .unexpectedCharacter("$", at: 2)),
        ("x = 2", .unexpectedCharacter("=", at: 2)),
        ("2+", .unexpectedEnd),
        ("*2", .unexpectedToken("*", at: 0)),
        ("2+*3", .unexpectedToken("*", at: 2)),
        ("y + 1", .unboundVariable("y")),
    ])
    func clearErrors(text: String, expected: MathExpressionError) {
        #expect(error(text, ["x": 1]) == expected, "\(text)")
    }

    @Test func errorsDescribeThemselves() {
        #expect(MathExpressionError.unknownFunction("foo", at: 0).description.contains("unknown function \"foo\""))
        #expect(MathExpressionError.unboundVariable("y").description.contains("\"y\""))
        #expect(MathExpressionError.mismatchedParenthesis("\"(\" is never closed", at: 0).description
            .contains("mismatched parenthesis"))
    }

    @Test func refusesExcessiveNestingAndLength() throws {
        #expect(error(String(repeating: "1+", count: 600) + "1") == .tooLong(1201))
        let nested = String(repeating: "(", count: 300) + "1" + String(repeating: ")", count: 300)
        #expect(error(nested) == .tooDeep)
        #expect(error(String(repeating: "-", count: 300) + "1") == .tooDeep)
        #expect(error(String(repeating: "2^", count: 300) + "1") == .tooDeep)
        #expect(error("1" + String(repeating: "+1", count: 200)) == .tooDeep, "a flat chain is a deep tree")
        #expect(try value("1" + String(repeating: "+1", count: 100)) == 101)
        #expect(try value(String(repeating: "(", count: 20) + "1" + String(repeating: ")", count: 20)) == 1)
    }

    @Test func domainErrorsAreNaNAndOverflowIsFlagged() throws {
        #expect(try value("log(-1)").isNaN)
        #expect(try value("sqrt(-4)").isNaN)
        #expect(try value("asin(2)").isNaN)
        #expect(try value("2.5!").isNaN)
        #expect(try value("(-3)!").isNaN)
        #expect(try value("171!") == .infinity)

        let division = try MathExpression("1/0").evaluateDetailed()
        #expect(division.value == .infinity)
        #expect(!division.overflowed, "dividing by zero is undefined, not overflow")
        let overflow = try MathExpression("1e300 * 1e300").evaluateDetailed()
        #expect(overflow.value == .infinity)
        #expect(overflow.overflowed)
        #expect(try MathExpression("exp(1000)").evaluateDetailed().overflowed)
        #expect(try MathExpression("0^-1").evaluateDetailed().overflowed == false)
    }

    @Test func magnitudeTracksTheLargestIntermediateValue() throws {
        let evaluation = try MathExpression("1e20 + 1 - 1e20").evaluateDetailed()
        #expect(evaluation.value == 0)
        #expect(evaluation.magnitude >= 1e20)
    }

    @Test func polynomialCoefficients() throws {
        #expect(try MathExpression("(x+1)^2").polynomialCoefficients(in: "x") == [1, 2, 1])
        #expect(try MathExpression("x^2 - 5x + 6").polynomialCoefficients(in: "x") == [6, -5, 1])
        #expect(try MathExpression("x/2 + a x").polynomialCoefficients(in: "x", bindings: ["a": 3]) == [0, 3.5])
        #expect(try MathExpression("-(x-1)(x+2)").polynomialCoefficients(in: "x") == [2, -1, -1])
        #expect(try MathExpression("sqrt(2) x").polynomialCoefficients(in: "x") == [0, 2.0.squareRoot()])
        #expect(try MathExpression("7").polynomialCoefficients(in: "x") == [7])
        #expect(try MathExpression("sin(x)").polynomialCoefficients(in: "x") == nil)
        #expect(try MathExpression("1/x").polynomialCoefficients(in: "x") == nil)
        #expect(try MathExpression("x^0.5").polynomialCoefficients(in: "x") == nil)
        #expect(try MathExpression("x^1000").polynomialCoefficients(in: "x") == nil, "over the degree cap")
        #expect(try MathExpression("x + a").polynomialCoefficients(in: "x") == nil, "a is unbound")
    }

    // Random garbage from the characters the grammar cares about must fail cleanly, never crash or hang.
    @Test func survivesGarbage() {
        let alphabet = Array("0123456789.eE+-*/^!()[]{}|xyzsinlogpqrt ,=$πθ²√")
        var generator = SplitMix64(seed: 42)
        var parsed = 0
        for _ in 0..<5000 {
            let length = Int(generator.next() % 24)
            let text = String((0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] })
            if let expression = try? MathExpression(text) {
                parsed += 1
                _ = try? expression.evaluate(["x": 1.5, "y": -2, "z": 0])
                _ = expression.polynomialCoefficients(in: "x", bindings: ["y": -2, "z": 0])
            }
        }
        #expect(parsed > 0, "some garbage is valid calculator syntax")
    }
}
