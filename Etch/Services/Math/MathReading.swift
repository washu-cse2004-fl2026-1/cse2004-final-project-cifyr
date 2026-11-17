import Foundation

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
