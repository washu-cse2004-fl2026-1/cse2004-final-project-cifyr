import Foundation
import OSLog

// What Claude reads from a handwritten problem, and the answer it proposes. Nothing here is shown to the writer until
// MathVerifier has checked the answer on the device; expressions use MathExpression's calculator syntax.
struct MathReading: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case arithmetic
        case evaluate
        case solve
        case derivative
        case indefiniteIntegral = "indefinite_integral"
        case definiteIntegral = "definite_integral"
        case simplify
        case matrix
        case limit
        case other
    }

    enum MatrixOperation: String, Codable, Sendable, CaseIterable {
        case multiply, add, subtract, determinant, inverse, transpose
    }

    struct Equation: Codable, Equatable, Sendable {
        let left: String
        let right: String
    }

    struct Answer: Codable, Equatable, Sendable {
        // How to write the answer in the notebook, one entry per line ("x = 2", "x = -3"; "[19 22]", "[43 50]").
        let displayLines: [String]
        // Solve: every solution; arithmetic, evaluate and definite integrals: the single value. Calculator syntax.
        let values: [String]
        // Derivative, indefinite integral (without + C) and simplify results. Calculator syntax.
        let expression: String?
        // Matrix results; a determinant is a 1x1 matrix.
        let matrix: [[String]]?

        enum CodingKeys: String, CodingKey {
            case displayLines = "display_lines", values, expression, matrix
        }
    }

    // False when the image isn't a math problem Claude could read with confidence.
    let readable: Bool
    let kind: Kind
    // The problem as read, for the log and the proposal label.
    let latex: String
    // The variable solved for or differentiated/integrated with respect to ("x").
    let variable: String?
    // Arithmetic, evaluate, derivative, integrals, simplify, limit: the expression in calculator syntax.
    let expression: String?
    let equation: Equation?
    let lower: String?
    let upper: String?
    let matrixOperation: MatrixOperation?
    // Operands in order, each a matrix of calculator-syntax entries.
    let matrices: [[[String]]]?
    let answer: Answer?

    enum CodingKeys: String, CodingKey {
        case readable, kind, latex, variable, expression, equation, lower, upper
        case matrixOperation = "matrix_operation", matrices, answer
    }
}

extension MathReading {
    // The problem as the reader understood it, in the calculator syntax the writer reads easily: "∫ 14a da",
    // "∫(0→1) x^2 dx", "d/dx sin(2x)", "2x + 3 = 7". Nil when the reading doesn't say enough.
    var plainProblem: String? {
        let v = variable ?? "x"
        switch kind {
        case .arithmetic, .evaluate, .simplify: return expression
        case .derivative: return expression.map { "d/d\(v) \($0)" }
        case .indefiniteIntegral: return expression.map { "∫ \($0) d\(v)" }
        case .definiteIntegral:
            guard let expression, let lower, let upper else { return nil }
            return "∫(\(lower)→\(upper)) \(expression) d\(v)"
        case .solve: return equation.map { "\($0.left) = \($0.right)" }
        case .limit:
            guard let expression, let lower else { return nil }
            return "lim \(v)→\(lower) \(expression)"
        case .matrix:
            switch matrixOperation {
            case .multiply: return "matrix product"
            case .add: return "matrix sum"
            case .subtract: return "matrix difference"
            case .determinant: return "determinant"
            case .inverse: return "inverse"
            case .transpose: return "transpose"
            case nil: return nil
            }
        case .other: return nil
        }
    }

    // Integer matrix arithmetic is redone on the device from the operands as read, so a reader that reads the entries
    // right but slips in the arithmetic still gets its answer offered. MathVerifier then checks it like any other.
    func recomputingIntegerMatrix() -> MathReading {
        guard kind == .matrix, let operation = matrixOperation, let operands = matrices, !operands.isEmpty else { return self }
        var numbers: [[[Int]]] = []
        for operand in operands {
            var rows: [[Int]] = []
            for row in operand {
                let entries = row.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard entries.count == row.count, !entries.isEmpty else { return self }
                rows.append(entries)
            }
            guard !rows.isEmpty, rows.allSatisfy({ $0.count == rows[0].count }) else { return self }
            numbers.append(rows)
        }
        guard let result = Self.integerResult(operation, numbers) else { return self }
        let matrix = result.map { $0.map(String.init) }
        let display = matrix.map { "[" + $0.joined(separator: " ") + "]" }
        if answer?.matrix != matrix {
            MathReadingLog.logger.info("Recomputed the \(operation.rawValue, privacy: .public) on the device: \(display.joined(separator: " ")) (reader had \(answer?.matrix?.description ?? "none"))")
        }
        return MathReading(
            readable: readable, kind: kind, latex: latex, variable: variable, expression: expression, equation: equation,
            lower: lower, upper: upper, matrixOperation: matrixOperation, matrices: matrices,
            answer: Answer(displayLines: display, values: [], expression: nil, matrix: matrix)
        )
    }

    private static func integerResult(_ operation: MatrixOperation, _ operands: [[[Int]]]) -> [[Int]]? {
        switch operation {
        case .transpose:
            guard operands.count == 1, let only = operands.first else { return nil }
            return (0..<only[0].count).map { column in only.map { $0[column] } }
        case .multiply:
            guard operands.count >= 2 else { return nil }
            var product = operands[0]
            for next in operands.dropFirst() {
                guard product[0].count == next.count else { return nil }
                var rows: [[Int]] = []
                for row in product {
                    var out: [Int] = []
                    for column in 0..<next[0].count {
                        var sum = 0
                        for k in 0..<row.count {
                            let (term, overflowA) = row[k].multipliedReportingOverflow(by: next[k][column])
                            let (total, overflowB) = sum.addingReportingOverflow(term)
                            guard !overflowA, !overflowB else { return nil }
                            sum = total
                        }
                        out.append(sum)
                    }
                    rows.append(out)
                }
                product = rows
            }
            return product
        case .add, .subtract:
            guard operands.count >= 2 else { return nil }
            var total = operands[0]
            for next in operands.dropFirst() {
                guard next.count == total.count, next[0].count == total[0].count else { return nil }
                for r in total.indices {
                    for c in total[r].indices {
                        let (value, overflow) = operation == .add
                            ? total[r][c].addingReportingOverflow(next[r][c])
                            : total[r][c].subtractingReportingOverflow(next[r][c])
                        guard !overflow else { return nil }
                        total[r][c] = value
                    }
                }
            }
            return total
        case .determinant, .inverse:
            return nil
        }
    }
}

enum MathReadingLog {
    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-reading")
}
