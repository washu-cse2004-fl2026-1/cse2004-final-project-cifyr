import Foundation
import OSLog

// What Claude reads from a handwritten problem, and the answer it proposes. Nothing here is shown to the writer until
// MathVerifier has checked the answer on the device; expressions use MathExpression's calculator syntax.
struct MathReading: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case arithmetic
        case evaluate
        // Physics and chemistry with units: "(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2", answered "21.6 N".
        case quantity
        case solve
        case derivative
        // Every partial derivative of `expression`, one per entry of `variables`, as a vector.
        case gradient
        case indefiniteIntegral = "indefinite_integral"
        case definiteIntegral = "definite_integral"
        case simplify
        case matrix
        case system
        // An ODE in `equation` (y, y', y'', dy/dx), initial conditions in `equations` ("y(0)" = "1"), and the solution
        // y in `answer.expression`, with its arbitrary constants as capital letters when there are no conditions.
        case differentialEquation = "differential_equation"
        case limit
        case other
        // A question in words ("half-life of carbon-14?"), answered in display_lines; nothing for the device to check.
        case question
    }

    // Vectors are 1xn (or nx1) matrices. scale takes the number as a 1x1 matrix first; power takes the whole-number
    // exponent as a 1x1 matrix second. determinant, trace, rank and dot give a 1x1 result; eigenvalues go in values.
    enum MatrixOperation: String, Codable, Sendable, CaseIterable {
        case multiply, add, subtract, determinant, inverse, transpose
        case scale, power, trace, rank, eigenvalues, dot, cross
    }

    struct Equation: Codable, Equatable, Sendable {
        let left: String
        let right: String
    }

    // One line of worked steps: the math as it's written under the problem, and the rule that gets there ("power
    // rule"), empty when the line needs no reason.
    struct Step: Codable, Equatable, Sendable {
        let math: String
        let why: String
    }

    struct Answer: Codable, Equatable, Sendable {
        // The steps from the problem to the answer, for a writer still learning what they take; nil or empty when the
        // problem is routine for them.
        var work: [Step]? = nil
        // How to write the answer in the notebook, one entry per line ("x = 2", "x = -3"; "[19 22]", "[43 50]").
        let displayLines: [String]
        // Solve: every solution; arithmetic, evaluate and definite integrals: the single value. Calculator syntax.
        let values: [String]
        // Derivative, indefinite integral (without + C) and simplify results. Calculator syntax.
        let expression: String?
        // Matrix results; a determinant is a 1x1 matrix.
        let matrix: [[String]]?

        enum CodingKeys: String, CodingKey {
            case work, displayLines = "display_lines", values, expression, matrix
        }

        init(displayLines: [String], values: [String], expression: String?, matrix: [[String]]?, work: [Step]? = nil) {
            self.work = work
            self.displayLines = displayLines
            self.values = values
            self.expression = expression
            self.matrix = matrix
        }

        // The local model's compact replies leave out keys it has nothing for.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            work = try container.decodeIfPresent([Step].self, forKey: .work)
            displayLines = try container.decode([String].self, forKey: .displayLines)
            values = try container.decodeIfPresent([String].self, forKey: .values) ?? []
            expression = try container.decodeIfPresent(String.self, forKey: .expression)
            matrix = try container.decodeIfPresent([[String]].self, forKey: .matrix)
        }
    }

    // False when the image isn't a math problem Claude could read with confidence.
    var readable: Bool
    var kind: Kind
    // The problem as read, for the log and the proposal label.
    var latex: String
    // The variable solved for or differentiated/integrated with respect to ("x").
    var variable: String?
    // System: the unknowns, in the order values and display lines follow ("x", "y"). Optional in the JSON so older
    // replies and readers that leave it out still decode.
    var variables: [String]? = nil
    // Arithmetic, evaluate, derivative, integrals, simplify, limit: the expression in calculator syntax.
    var expression: String?
    var equation: Equation?
    // System: every equation, each as written.
    var equations: [Equation]? = nil
    var lower: String?
    var upper: String?
    var matrixOperation: MatrixOperation?
    // Operands in order, each a matrix of calculator-syntax entries.
    var matrices: [[[String]]]?
    var answer: Answer?
    // The named techniques the solution uses ("chain rule", "u-substitution"), lowercase; how the iPad learns what the
    // writer has met. Optional so older replies decode.
    var skills: [String]? = nil

    enum CodingKeys: String, CodingKey {
        case readable, kind, latex, variable, variables, expression, equation, equations, lower, upper
        case matrixOperation = "matrix_operation", matrices, answer, skills
    }
}

extension MathReading {
    // A plain sum the device worked out itself, `latex` as its recognizer read it.
    static func arithmetic(latex: String, sum: InkMath.Solution) -> MathReading {
        MathReading(readable: true, kind: .arithmetic, latex: latex, variable: nil, expression: sum.expression, equation: nil,
                    lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                    answer: Answer(displayLines: [sum.answer], values: [sum.answer], expression: nil, matrix: nil))
    }

    // The problem as the reader understood it, in the calculator syntax the writer reads easily: "∫ 14a da",
    // "∫(0→1) x^2 dx", "d/dx sin(2x)", "2x + 3 = 7". Nil when the reading doesn't say enough.
    var plainProblem: String? {
        let v = variable ?? "x"
        switch kind {
        case .arithmetic, .evaluate, .simplify, .quantity: return expression
        case .derivative: return expression.map { "d/d\(v) \($0)" }
        case .gradient: return expression.map { "grad \($0)" }
        case .indefiniteIntegral: return expression.map { "∫ \($0) d\(v)" }
        case .definiteIntegral:
            guard let expression, let lower, let upper else { return nil }
            return "∫(\(lower)→\(upper)) \(expression) d\(v)"
        case .solve: return equation.map { "\($0.left) = \($0.right)" }
        case .differentialEquation: return equation.map { "\($0.left) = \($0.right)" }
        case .system:
            guard let equations, !equations.isEmpty else { return nil }
            return equations.map { "\($0.left) = \($0.right)" }.joined(separator: ", ")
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
            case .scale: return "scalar multiple"
            case .power: return "matrix power"
            case .trace: return "trace"
            case .rank: return "rank"
            case .eigenvalues: return "eigenvalues"
            case .dot: return "dot product"
            case .cross: return "cross product"
            case nil: return nil
            }
        case .other, .question: return nil
        }
    }
}

enum MathReadingLog {
    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-reading")
}
