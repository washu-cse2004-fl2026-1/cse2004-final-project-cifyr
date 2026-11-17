import Foundation
import Testing
@testable import Etch

private func matrixReading(_ operation: MathReading.MatrixOperation, _ matrices: [[[String]]], latex: String = "",
                           display: [String], values: [String] = [], matrix: [[String]]? = nil) -> MathReading {
    MathReading(readable: true, kind: .matrix, latex: latex, variable: nil, expression: nil, equation: nil, lower: nil,
                upper: nil, matrixOperation: operation, matrices: matrices,
                answer: .init(displayLines: display, values: values, expression: nil, matrix: matrix))
}

private func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

private func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

struct MathVectorOperationTests {
    @Test func dotProducts() {
        let rows = [[["1", "2", "3"]], [["4", "5", "6"]]]
        #expect(MathVerifier.verify(matrixReading(.dot, rows, display: ["32"], matrix: [["32"]])) == .verified(display: ["32"]))
        #expect(MathVerifier.verify(matrixReading(.dot, rows, display: ["32"], values: ["32"])) == .verified(display: ["32"]))
        let slipped = matrixReading(.dot, rows, display: ["31"], matrix: [["31"]])
        #expect(isRejected(MathVerifier.verify(slipped)))
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["32"]))
        let column = matrixReading(.dot, [[["1"], ["2"]], [["3", "4"]]], display: ["11"], matrix: [["11"]])
        #expect(MathVerifier.verify(column) == .verified(display: ["11"]), "a column and a row are both vectors")
        #expect(isRejected(MathVerifier.verify(matrixReading(.dot, [[["1", "2"]], [["1", "2", "3"]]], display: ["5"], matrix: [["5"]]))))
    }

    @Test func crossProducts() {
        let rows = [[["1", "0", "0"]], [["0", "1", "0"]]]
        #expect(MathVerifier.verify(matrixReading(.cross, rows, display: ["(0, 0, 1)"], matrix: [["0", "0", "1"]]))
            == .verified(display: ["(0, 0, 1)"]))
        #expect(isRejected(MathVerifier.verify(matrixReading(.cross, rows, display: ["(0, 1, 0)"], matrix: [["0", "0", "1"]]))),
                "display wrong")
        let slipped = matrixReading(.cross, [[["1", "2", "3"]], [["4", "5", "6"]]], display: ["(3, 6, 3)"], matrix: [["3", "6", "3"]])
        #expect(isRejected(MathVerifier.verify(slipped)))
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["(-3, 6, -3)"]))
    }

    @Test func scalarMultiplesPowersAndTraces() {
        let a = [["1", "2"], ["3", "4"]]
        #expect(MathVerifier.verify(matrixReading(.scale, [[["3"]], a], display: ["[3 6]", "[9 12]"], matrix: [["3", "6"], ["9", "12"]]))
            == .verified(display: ["[3 6]", "[9 12]"]))
        let shear = [["1", "1"], ["0", "1"]]
        #expect(MathVerifier.verify(matrixReading(.power, [shear, [["3"]]], display: ["[1 3]", "[0 1]"], matrix: [["1", "3"], ["0", "1"]]))
            == .verified(display: ["[1 3]", "[0 1]"]))
        let cubed = matrixReading(.power, [shear, [["3"]]], display: ["[1 2]", "[0 1]"], matrix: [["1", "2"], ["0", "1"]])
        #expect(MathVerifier.verify(cubed.recomputingOnDevice()) == .verified(display: ["[1 3]", "[0 1]"]))
        #expect(MathVerifier.verify(matrixReading(.power, [shear, [["-1"]]], display: ["[1 -1]", "[0 1]"], matrix: [["1", "-1"], ["0", "1"]]))
            == .verified(display: ["[1 -1]", "[0 1]"]))
        #expect(MathVerifier.verify(matrixReading(.power, [a, [["0"]]], display: ["[1 0]", "[0 1]"], matrix: [["1", "0"], ["0", "1"]]))
            == .verified(display: ["[1 0]", "[0 1]"]))
        #expect(MathVerifier.verify(matrixReading(.trace, [a], display: ["5"], matrix: [["5"]])) == .verified(display: ["5"]))
        #expect(isRejected(MathVerifier.verify(matrixReading(.trace, [a], display: ["4"], matrix: [["4"]]))))
    }

    @Test func ranksAreExact() {
        #expect(MathVerifier.verify(matrixReading(.rank, [[["1", "2"], ["2", "4"]]], display: ["1"], matrix: [["1"]])) == .verified(display: ["1"]))
        #expect(isRejected(MathVerifier.verify(matrixReading(.rank, [[["1", "2"], ["3", "4"]]], display: ["1"], matrix: [["1"]]))))
        let slipped = matrixReading(.rank, [[["1", "2", "3"], ["2", "4", "6"], ["1", "0", "1"]]], display: ["3"], matrix: [["3"]])
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["2"]))
        #expect(isUnverifiable(MathVerifier.verify(matrixReading(.rank, [[["sqrt(2)", "1"], ["2", "sqrt(2)"]]], display: ["1"], matrix: [["1"]]))))
    }

    @Test func eigenvalues() {
        let symmetric = [["2", "1"], ["1", "2"]]
        #expect(MathVerifier.verify(matrixReading(.eigenvalues, [symmetric], display: ["1, 3"], values: ["1", "3"]))
            == .verified(display: ["1, 3"]))
        #expect(MathVerifier.verify(matrixReading(.eigenvalues, [symmetric], display: ["λ = 1", "λ = 3"], values: ["1", "3"]))
            == .verified(display: ["λ = 1", "λ = 3"]))
        #expect(isRejected(MathVerifier.verify(matrixReading(.eigenvalues, [symmetric], display: ["3"], values: ["3"]))), "one missing")
        #expect(isRejected(MathVerifier.verify(matrixReading(.eigenvalues, [symmetric], display: ["1, 4"], values: ["1", "4"]))))
        #expect(isRejected(MathVerifier.verify(matrixReading(.eigenvalues, [symmetric], display: ["1, 4"], values: ["1", "3"]))),
                "display wrong")
        let slipped = matrixReading(.eigenvalues, [symmetric], display: ["2"], values: ["2"])
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["1, 3"]))
        #expect(isUnverifiable(MathVerifier.verify(matrixReading(.eigenvalues, [[["0", "-1"], ["1", "0"]]], display: ["0"], values: ["0"]))),
                "rotation: complex eigenvalues")
        let identity = [["1", "0", "0"], ["0", "1", "0"], ["0", "0", "1"]]
        #expect(MathVerifier.verify(matrixReading(.eigenvalues, [identity], display: ["1"], values: ["1"])) == .verified(display: ["1"]),
                "a triple eigenvalue counts three times")
        let golden = matrixReading(.eigenvalues, [[["1", "1"], ["1", "0"]]], display: ["(1 - sqrt(5))/2, (1 + sqrt(5))/2"],
                                   values: ["(1 - sqrt(5))/2", "(1 + sqrt(5))/2"])
        #expect(MathVerifier.verify(golden) == .verified(display: ["(1 - sqrt(5))/2, (1 + sqrt(5))/2"]))
        let wrongGolden = matrixReading(.eigenvalues, [[["1", "1"], ["1", "0"]]], display: ["1"], values: ["1"])
        #expect(MathVerifier.verify(wrongGolden.recomputingOnDevice()) == .verified(display: ["-0.618034, 1.61803"]))
    }

    @Test func rowsMustMatchTheLatex() {
        let latex = #"\begin{bmatrix}1&2&3\\4&5&6\end{bmatrix}^T"#
        #expect(MathVerifier.latexMatrixRows(latex) == [2])
        #expect(MathVerifier.latexMatrixRows(#"\begin{bmatrix}1&2\\3&4\\\end{bmatrix}\begin{pmatrix}5\\6\end{pmatrix}"#) == [2, 2])
        let flattened = matrixReading(.transpose, [[["1", "2", "3"]]], latex: latex, display: ["[1]", "[2]", "[3]"],
                                      matrix: [["1"], ["2"], ["3"]])
        #expect(isRejected(MathVerifier.verify(flattened)), "a 2x3 read as one row")
        let whole = matrixReading(.transpose, [[["1", "2", "3"], ["4", "5", "6"]]], latex: latex,
                                  display: ["[1 4]", "[2 5]", "[3 6]"], matrix: [["1", "4"], ["2", "5"], ["3", "6"]])
        #expect(MathVerifier.verify(whole) == .verified(display: ["[1 4]", "[2 5]", "[3 6]"]))
    }

    @Test func tuples() {
        #expect(MathVerifier.tupleComponents("(2x, 2y)") == ["2x", "2y"])
        #expect(MathVerifier.tupleComponents("(int(t, t, 0, 1), sin(x))") == ["int(t, t, 0, 1)", "sin(x)"])
        #expect(MathVerifier.tupleComponents("(x + 1)") == nil)
        #expect(MathVerifier.tupleComponents("(x)(y)") == nil)
        #expect(MathVerifier.tupleComponents("2, 3") == nil)
    }
}

struct MathGradientTests {
    private func gradient(_ expression: String, variables: [String]? = ["x", "y"], display: [String], values: [String]) -> MathReading {
        MathReading(readable: true, kind: .gradient, latex: "", variable: nil, variables: variables, expression: expression,
                    equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: display, values: values, expression: nil, matrix: nil))
    }

    @Test func gradientsAreCheckedComponentByComponent() {
        #expect(MathVerifier.verify(gradient("x^2 + y^2", display: ["(2x, 2y)"], values: ["2x", "2y"]))
            == .verified(display: ["(2x, 2y)"]))
        #expect(MathVerifier.verify(gradient("x^2*y", variables: ["y", "x"], display: ["(x^2, 2x*y)"], values: ["x^2", "2x*y"]))
            == .verified(display: ["(x^2, 2x*y)"]), "components follow the listed order")
        #expect(MathVerifier.verify(gradient("x^2 + y^2", variables: nil, display: ["(2x, 2y)"], values: ["2x", "2y"]))
            == .verified(display: ["(2x, 2y)"]))
        #expect(isRejected(MathVerifier.verify(gradient("x^2 + y^2", display: ["(2x, y)"], values: ["2x", "y"]))))
        #expect(isRejected(MathVerifier.verify(gradient("x^2 + y^2", display: ["(2x, 3y)"], values: ["2x", "2y"]))), "display wrong")
        #expect(isRejected(MathVerifier.verify(gradient("x^2 + y^2", display: ["(2x, 2y)"], values: ["2x"]))))
        #expect(isRejected(MathVerifier.verify(gradient("x^2 + y^2", display: ["2x, 2y"], values: ["2x", "2y"]))), "not a tuple")
    }
}

struct MathMisreadGuardTests {
    private func integral(_ expression: String, variable: String?, value: String) -> MathReading {
        MathReading(readable: true, kind: .definiteIntegral, latex: "", variable: variable, expression: expression, equation: nil,
                    lower: "1", upper: "10", matrixOperation: nil, matrices: nil,
                    answer: .init(displayLines: [value], values: [value], expression: nil, matrix: nil))
    }

    // Σ_{n=1}^{10} n read as ∫(1→10) n d? and answered 99/2.
    @Test func aSumReadAsAnIntegralIsRejected() {
        #expect(isRejected(MathVerifier.verify(integral("n", variable: nil, value: "99/2"))))
        #expect(isRejected(MathVerifier.verify(integral("n", variable: "x", value: "99/2"))))
        #expect(isRejected(MathVerifier.verify(integral("n", variable: nil, value: "99/2").recomputingOnDevice())))
        #expect(MathVerifier.verify(integral("x", variable: nil, value: "99/2")) == .verified(display: ["99/2"]), "x needs no dx")
        #expect(MathVerifier.verify(integral("5", variable: "x", value: "45")) == .verified(display: ["45"]), "a constant integrand")
        #expect(MathVerifier.verify(integral("t", variable: "t", value: "99/2")) == .verified(display: ["99/2"]))
    }

    @Test func absoluteValueBarsAfterAFunction() throws {
        #expect(abs(try MathExpression("ln|x|").evaluate(["x": -2]) - log(2.0)) < 1e-15)
        #expect(abs(try MathExpression("2ln|x - 1| + 1").evaluate(["x": -1]) - (2 * log(2.0) + 1)) < 1e-15)
        let antiderivative = MathReading(readable: true, kind: .indefiniteIntegral, latex: "", variable: "x", expression: "1/x",
                                         equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                         answer: .init(displayLines: ["ln|x| + C"], values: [], expression: "ln|x|", matrix: nil))
        #expect(MathVerifier.verify(antiderivative) == .verified(display: ["ln|x| + C"]))
    }

    @Test func latexCleanupHandlesBareArgumentsAndBars() {
        #expect(MathLatex.calculatorSyntax(#"\sin \theta"#) == "sin(theta)")
        #expect(MathLatex.calculatorSyntax(#"(\sin \theta)^2 + (\cos \theta)^2"#) == "(sin(theta))^2 + (cos(theta))^2")
        #expect(MathLatex.calculatorSyntax(#"\ln\left|x\right|"#) == "ln|x|")
        #expect(MathLatex.calculatorSyntax(#"\ln \lvert x \rvert"#).replacingOccurrences(of: " ", with: "") == "ln|x|")
    }

    @Test func anUnparseableAnswerExpressionIsTakenFromTheDisplay() {
        let reading = MathReading(readable: true, kind: .simplify, latex: "", variable: nil, expression: "(x^2-1)/(x-1)",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["x + 1"], values: [], expression: "x = 1", matrix: nil))
        let filled = OllamaMathReader.filledIn(reading)
        #expect(filled.answer?.expression == "x + 1")
        #expect(MathVerifier.verify(filled) == .verified(display: ["x + 1"]))
        let bothBad = MathReading(readable: true, kind: .simplify, latex: "", variable: nil, expression: "x",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: .init(displayLines: ["x = 1"], values: [], expression: "x = 1", matrix: nil))
        #expect(OllamaMathReader.filledIn(bothBad) == bothBad)
    }
}
