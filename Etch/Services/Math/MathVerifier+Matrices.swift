import Foundation
import OSLog

extension MathVerifier {
    struct Matrix {
        var rows: [[Double]]
        var rowCount: Int { rows.count }
        var columnCount: Int { rows.first?.count ?? 0 }
        var shape: String { "\(rowCount)x\(columnCount)" }
    }

    static func checkMatrix(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let operation = reading.matrixOperation else { throw Stop.rejected("the matrix reading has no operation") }
        guard let operandTexts = reading.matrices, !operandTexts.isEmpty else {
            throw Stop.rejected("the matrix reading has no matrices")
        }
        let operands = try operandTexts.enumerated().map { try matrix($1, "matrices[\($0)]") }
        let arity = operands.count
        switch operation {
        case .multiply, .add, .subtract:
            guard arity >= 2 else { throw Stop.rejected("\(operation.rawValue) needs at least two matrices, got \(arity)") }
        case .scale, .power, .dot, .cross:
            guard arity == 2 else { throw Stop.rejected("\(operation.rawValue) takes two operands, got \(arity)") }
        case .determinant, .inverse, .transpose, .trace, .rank, .eigenvalues:
            guard arity == 1 else { throw Stop.rejected("\(operation.rawValue) takes one matrix, got \(arity)") }
        }
        logger.debug("Matrix \(operation.rawValue, privacy: .public) of \(operands.map(\.shape))")
        try checkRowsAgainstLatex(reading.latex, operands)
        if operation == .eigenvalues {
            try checkEigenvalues(operandTexts[0], answer, display)
            return
        }

        let expected: Matrix, uncertainty: Matrix
        if operation == .rank {
            // Rank is a count of exact pivots; rounding could invent or hide one.
            guard let exact = ExactMatrix.operands(operandTexts), let rank = ExactMatrix.rank(exact[0]) else {
                throw Stop.unverifiable("rank needs entries the device can hold exactly")
            }
            (expected, uncertainty) = (Matrix(rows: [[Double(rank)]]), Matrix(rows: [[0]]))
        } else {
            (expected, uncertainty) = try compute(operation, operands)
        }
        var claimTexts = answer.matrix
        if claimTexts == nil, [.determinant, .trace, .rank, .dot].contains(operation), answer.values.count == 1 {
            claimTexts = [[answer.values[0]]]
        }
        if claimTexts == nil, operation == .cross, answer.values.count == 3 { claimTexts = [answer.values] }
        guard let claimTexts else { throw Stop.rejected("the answer has no matrix") }
        let claimed = try matrix(claimTexts, "answer.matrix")
        guard claimed.rowCount == expected.rowCount, claimed.columnCount == expected.columnCount else {
            throw Stop.rejected("the answer is \(claimed.shape) but the result is \(expected.shape)")
        }
        for i in 0..<expected.rowCount {
            for j in 0..<expected.columnCount {
                let text = claimTexts[i][j].trimmingCharacters(in: .whitespacesAndNewlines)
                try require(agreement(claimText: text, claimed: claimed.rows[i][j], computed: expected.rows[i][j],
                                      uncertainty: uncertainty.rows[i][j]), what: "entry (\(i + 1), \(j + 1))")
            }
        }
        try checkMatrixDisplay(display, operation: operation, expected: expected, uncertainty: uncertainty)
    }

    // The result, and a bound on each entry's rounding error.
    private static func compute(_ operation: MathReading.MatrixOperation, _ operands: [Matrix]) throws
        -> (Matrix, Matrix) {
        let first = operands[0]
        switch operation {
        case .transpose:
            let rows = (0..<first.columnCount).map { j in first.rows.map { $0[j] } }
            return (Matrix(rows: rows), Matrix(rows: rows.map { $0.map { _ in 0 } }))
        case .scale:
            let isNumber = { (m: Matrix) in m.rowCount == 1 && m.columnCount == 1 }
            guard isNumber(operands[0]) || isNumber(operands[1]) else {
                throw Stop.rejected("scale needs a number (a 1x1 operand) and a matrix")
            }
            let (factor, matrix) = isNumber(operands[0]) ? (operands[0].rows[0][0], operands[1]) : (operands[1].rows[0][0], operands[0])
            let rows = matrix.rows.map { $0.map { factor * $0 } }
            return (Matrix(rows: rows), Matrix(rows: rows.map { $0.map { 1e-15 * abs($0) } }))
        case .power:
            let exponent = operands[1].rows.first?.first ?? .nan
            guard operands[1].rowCount == 1, operands[1].columnCount == 1, exponent == exponent.rounded(), abs(exponent) <= 64 else {
                throw Stop.rejected("a matrix power needs a whole-number exponent up to 64")
            }
            guard first.rowCount == first.columnCount else { throw Stop.rejected("a \(first.shape) matrix has no powers") }
            var base = first
            if exponent < 0 {
                guard let inverted = inverse(first) else { throw Stop.rejected("the matrix is singular, so it has no negative powers") }
                base = inverted
            }
            let n = first.rowCount
            var result = Matrix(rows: (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } })
            var bound = result
            let absolute = Matrix(rows: base.rows.map { $0.map(abs) })
            for _ in 0..<Int(abs(exponent)) {
                result = product(result, base)
                bound = product(bound, absolute)
            }
            let steps = Double(n) * abs(exponent) * (exponent < 0 ? 1e6 : 1)
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-15 * steps * $0 } }))
        case .trace:
            guard first.rowCount == first.columnCount else { throw Stop.rejected("a \(first.shape) matrix has no trace") }
            let diagonal = (0..<first.rowCount).map { first.rows[$0][$0] }
            return (Matrix(rows: [[diagonal.reduce(0, +)]]), Matrix(rows: [[1e-15 * Double(diagonal.count) * diagonal.map(abs).reduce(0, +)]]))
        case .dot:
            guard let u = ExactMatrix.vector(operands[0].rows), let v = ExactMatrix.vector(operands[1].rows), u.count == v.count else {
                throw Stop.rejected("a dot product needs two vectors of the same length")
            }
            let terms = zip(u, v).map(*)
            return (Matrix(rows: [[terms.reduce(0, +)]]), Matrix(rows: [[1e-15 * Double(u.count) * terms.map(abs).reduce(0, +)]]))
        case .cross:
            guard let u = ExactMatrix.vector(operands[0].rows), let v = ExactMatrix.vector(operands[1].rows), u.count == 3, v.count == 3 else {
                throw Stop.rejected("a cross product needs two vectors of length 3")
            }
            let pairs = [(1, 2), (2, 0), (0, 1)]
            let row = pairs.map { u[$0.0] * v[$0.1] - u[$0.1] * v[$0.0] }
            let bound = pairs.map { 1e-15 * (abs(u[$0.0] * v[$0.1]) + abs(u[$0.1] * v[$0.0])) }
            return (Matrix(rows: [row]), Matrix(rows: [bound]))
        case .rank, .eigenvalues:
            throw Stop.unverifiable("\(operation.rawValue) isn't an entrywise result")
        case .add, .subtract:
            var result = first
            var bound = Matrix(rows: first.rows.map { $0.map(abs) })
            for operand in operands.dropFirst() {
                guard operand.rowCount == result.rowCount, operand.columnCount == result.columnCount else {
                    throw Stop.rejected("can't \(operation.rawValue) a \(result.shape) and a \(operand.shape) matrix")
                }
                for i in 0..<result.rowCount {
                    for j in 0..<result.columnCount {
                        let entry = operand.rows[i][j]
                        result.rows[i][j] += operation == .add ? entry : -entry
                        bound.rows[i][j] += abs(entry)
                    }
                }
            }
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-14 * $0 } }))
        case .multiply:
            var result = first
            var bound = Matrix(rows: first.rows.map { $0.map(abs) })
            for operand in operands.dropFirst() {
                guard result.columnCount == operand.rowCount else {
                    throw Stop.rejected("can't multiply a \(result.shape) by a \(operand.shape) matrix")
                }
                let absolute = Matrix(rows: operand.rows.map { $0.map(abs) })
                result = product(result, operand)
                bound = product(bound, absolute)
            }
            let inner = Double(operands.map(\.rowCount).max() ?? 1)
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-14 * inner * $0 } }))
        case .determinant:
            guard first.rowCount == first.columnCount else {
                throw Stop.rejected("a \(first.shape) matrix has no determinant")
            }
            let determinant = determinant(first)
            // Hadamard's bound on |det| scales the rounding error of elimination.
            let hadamard = first.rows.reduce(1.0) { $0 * sqrt($1.reduce(0) { $0 + $1 * $1 }) }
            let error = 1e-13 * Double(first.rowCount) * hadamard
            return (Matrix(rows: [[determinant]]), Matrix(rows: [[error]]))
        case .inverse:
            guard first.rowCount == first.columnCount else {
                throw Stop.rejected("a \(first.shape) matrix has no inverse")
            }
            guard let inverse = inverse(first) else { throw Stop.rejected("the matrix is singular, so it has no inverse") }
            let norm = infinityNorm(first) * infinityNorm(inverse)
            logger.debug("Inverse condition number estimate \(norm)")
            guard norm < 1e10 else { throw Stop.unverifiable("the matrix is too ill-conditioned to check its inverse") }
            let largest = inverse.rows.flatMap { $0 }.map(abs).max() ?? 0
            let error = 1e-14 * Double(first.rowCount) * norm * largest
            return (inverse, Matrix(rows: inverse.rows.map { $0.map { _ in error } }))
        }
    }

    private static func product(_ a: Matrix, _ b: Matrix) -> Matrix {
        Matrix(rows: (0..<a.rowCount).map { i in
            (0..<b.columnCount).map { j in (0..<a.columnCount).reduce(0.0) { $0 + a.rows[i][$1] * b.rows[$1][j] } }
        })
    }

    private static func determinant(_ matrix: Matrix) -> Double {
        var rows = matrix.rows
        let n = rows.count
        var determinant = 1.0
        for column in 0..<n {
            let pivot = (column..<n).max { abs(rows[$0][column]) < abs(rows[$1][column]) } ?? column
            guard rows[pivot][column] != 0 else { return 0 }
            if pivot != column {
                rows.swapAt(pivot, column)
                determinant = -determinant
            }
            determinant *= rows[column][column]
            for row in (column + 1)..<n {
                let factor = rows[row][column] / rows[column][column]
                for k in column..<n { rows[row][k] -= factor * rows[column][k] }
            }
        }
        return determinant
    }

    private static func inverse(_ matrix: Matrix) -> Matrix? {
        let n = matrix.rowCount
        var rows = matrix.rows.enumerated().map { i, row in row + (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        let scale = infinityNorm(matrix)
        for column in 0..<n {
            let pivot = (column..<n).max { abs(rows[$0][column]) < abs(rows[$1][column]) } ?? column
            guard abs(rows[pivot][column]) > 1e-12 * scale else { return nil }
            rows.swapAt(pivot, column)
            let divisor = rows[column][column]
            rows[column] = rows[column].map { $0 / divisor }
            for row in 0..<n where row != column {
                let factor = rows[row][column]
                guard factor != 0 else { continue }
                for k in 0..<(2 * n) { rows[row][k] -= factor * rows[column][k] }
            }
        }
        return Matrix(rows: rows.map { Array($0[n...]) })
    }

    private static func infinityNorm(_ matrix: Matrix) -> Double {
        matrix.rows.map { $0.reduce(0) { $0 + abs($1) } }.max() ?? 0
    }

    private static func matrix(_ texts: [[String]], _ field: String) throws -> Matrix {
        guard let width = texts.first?.count, width > 0, texts.allSatisfy({ $0.count == width }) else {
            throw Stop.rejected("\(field) isn't a rectangular, non-empty matrix")
        }
        let rows = try texts.enumerated().map { i, row in
            try row.enumerated().map { j, text in
                let entry = "\(field)[\(i)][\(j)]"
                let value = try constant(try parse(text, entry), entry).value
                guard value.isFinite else { throw Stop.rejected("\(entry) = \(text) isn't a finite number") }
                return value
            }
        }
        return Matrix(rows: rows)
    }

    // Every real eigenvalue, each once; complex eigenvalues (fewer real roots than the size, counted with
    // multiplicity) are unverifiable since the answer format can't hold them.
    private static func checkEigenvalues(_ texts: [[String]], _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let exact = ExactMatrix.operands([texts]), exact[0].count == exact[0][0].count else {
            throw Stop.unverifiable("eigenvalues need a square matrix the device can hold exactly")
        }
        guard let roots = ExactMatrix.realEigenvalues(exact[0]) else {
            throw Stop.unverifiable("the matrix has complex eigenvalues, or they couldn't be found exactly")
        }
        logger.debug("Eigenvalues found on the device: \(roots)")
        func matches(_ text: String, _ root: Double) -> Bool {
            guard let shown = try? MathExpression(text), let value = try? shown.evaluate(), value.isFinite else { return false }
            let literal = DecimalLiteral(text)
            let tolerance = max(1e-8 * max(1, abs(root)), literal?.isApproximation == true ? literal!.halfUnit : 0)
            return abs(value - root) <= tolerance
        }
        func requireSameSet(_ items: [String], _ what: String) throws {
            for item in items where !roots.contains(where: { matches(item, $0) }) {
                throw Stop.rejected("\(what) \(item) isn't an eigenvalue; they are \(roots.map(format).joined(separator: ", "))")
            }
            for root in roots where !items.contains(where: { matches($0, root) }) {
                throw Stop.rejected("\(what) misses the eigenvalue \(format(root))")
            }
        }
        try requireSameSet(answer.values.map { $0.trimmingCharacters(in: .whitespaces) }, "the answer")
        let shown = display.flatMap { $0.components(separatedBy: ",") }.map { item -> String in
            var item = item.trimmingCharacters(in: .whitespaces)
            for prefix in ["λ =", "lambda =", "λ=", "lambda="] where item.hasPrefix(prefix) {
                item = String(item.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            return item
        }
        guard shown.count == roots.count else {
            throw Stop.rejected("the display shows \(shown.count) eigenvalue(s) for \(roots.count)")
        }
        try requireSameSet(shown, "the display")
    }

    // One partial derivative per variable, in the order of `variables` (alphabetical when absent), displayed as a
    // tuple "(2x, 2y)".
    static func checkGradient(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let function = try parse(reading.expression, "expression")
        var names = function.variables.sorted()
        if let listed = reading.variables, !listed.isEmpty {
            names = []
            for text in listed {
                guard let parsed = try? MathExpression(text), case .variable(let name) = parsed.root else {
                    throw Stop.rejected("\"\(text)\" in variables isn't a variable name")
                }
                names.append(name)
            }
        }
        guard !names.isEmpty else { throw Stop.unverifiable("the function has no variables") }
        guard answer.values.count == names.count else {
            throw Stop.rejected("the gradient has \(names.count) component(s) but the answer gives \(answer.values.count)")
        }
        let components = try answer.values.enumerated().map { try parse($1, "answer.values[\($0)]") }
        for (name, component) in zip(names, components) {
            try compareDerivative(of: function, with: component, variable: name, label: "the partial derivative in \(name)")
        }
        let shown = display.joined(separator: " ")
        guard let entries = tupleComponents(shown), entries.count == names.count else {
            throw Stop.rejected("the display \"\(shown)\" should read (\(names.map { "d/d\($0)" }.joined(separator: ", ")))")
        }
        for (entry, component) in zip(entries, components) {
            let parsed = try parseDisplay(entry, line: shown)
            try compareExpressions(component, parsed, labels: ("the answer", "the display"), seed: 0x6AAD)
        }
    }

    // "(2x, 2y, int(t, t, 0, 1))" split at its top-level commas; nil unless it's one bracketed tuple of two or more.
    static func tupleComponents(_ text: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("("), trimmed.hasSuffix(")") else { return nil }
        var parts: [String] = []
        var current = ""
        var depth = 0
        for (index, character) in trimmed.enumerated() {
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            default: break
            }
            if depth == 0, index < trimmed.count - 1 { return nil }
            if index == 0 { continue }
            if depth == 1, character == "," {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else if depth >= 1 {
                current.append(character)
            }
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts.count >= 2 && parts.allSatisfy({ !$0.isEmpty }) ? parts : nil
    }

    // A small model reads a block of stacked bracket rows as one row ("transpose [1 2 3]" for a 2x3). When the LaTeX it
    // wrote shows each matrix's rows, every operand must have that many.
    private static func checkRowsAgainstLatex(_ latex: String, _ operands: [Matrix]) throws {
        let written = latexMatrixRows(latex)
        guard written.count == operands.count else { return }
        for (index, (rows, operand)) in zip(written, operands).enumerated() where rows != operand.rowCount {
            throw Stop.rejected("matrix \(index + 1) was read with \(operand.rowCount) row(s) but the LaTeX shows \(rows)")
        }
    }

    // Rows of each \begin{...matrix} ... \end{...} block, in order.
    static func latexMatrixRows(_ latex: String) -> [Int] {
        var counts: [Int] = []
        var rest = Substring(latex)
        while let begin = rest.range(of: "\\begin{"), let end = rest.range(of: "\\end{", range: begin.upperBound..<rest.endIndex) {
            guard let open = rest[begin.upperBound...].firstIndex(of: "}") else { break }
            var body = String(rest[rest.index(after: open)..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
            while body.hasSuffix("\\\\") { body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces) }
            if !body.isEmpty { counts.append(body.components(separatedBy: "\\\\").count) }
            rest = rest[end.upperBound...]
        }
        return counts
    }
}
