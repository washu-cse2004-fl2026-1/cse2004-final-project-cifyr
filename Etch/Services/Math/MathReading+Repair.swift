import Foundation

// Small models file a reading under the wrong kind, leave a field empty, or write a result only as a display line;
// these put it right from what the page shows, before MathVerifier checks it. Ollama and Gemini readings go through
// `repaired(for:)` once; Claude's readings are used as they come.
extension MathReading {
    func repaired(for hint: MathHint) -> MathReading { Self.filledIn(Self.reclassified(self, hint: hint)) }

    // A result the model wrote only as a display line is taken from that line. Safe: MathVerifier checks the result
    // against the problem, and the display against the result.
    static func filledIn(_ reading: MathReading) -> MathReading {
        if reading.kind == .gradient, let answer = reading.answer {
            // "2x, 2y" is the tuple (2x, 2y) without its brackets.
            var lines = answer.displayLines
            if lines.count == 1, !lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("("), lines[0].contains(",") {
                lines = ["(" + lines[0].trimmingCharacters(in: .whitespaces) + ")"]
            }
            let components = answer.values.isEmpty ? MathVerifier.tupleComponents(lines.joined(separator: " ")) : nil
            if lines != answer.displayLines || components != nil {
                MathReadingLog.logger.info("Filled the gradient's display \(lines) and components \(components ?? answer.values)")
                return reading.replacingAnswer(
                    MathReading.Answer(displayLines: lines, values: components ?? answer.values, expression: answer.expression, matrix: answer.matrix)
                )
            }
        }
        if reading.kind == .matrix, let answer = reading.answer, answer.displayLines.isEmpty, let matrix = answer.matrix, !matrix.isEmpty {
            let rows = matrix.map { "[" + $0.joined(separator: " ") + "]" }
            MathReadingLog.logger.info("Filled the matrix display lines from answer.matrix: \(rows.joined(separator: " "))")
            return reading.replacingAnswer(
                MathReading.Answer(displayLines: rows, values: answer.values, expression: answer.expression, matrix: matrix)
            )
        }
        // An expression that doesn't parse ("x = 1") is no better than none, when the display line does.
        guard [.derivative, .indefiniteIntegral, .simplify].contains(reading.kind), let answer = reading.answer,
              answer.expression.map({ $0.isEmpty || (try? MathExpression($0)) == nil }) ?? true,
              !answer.displayLines.isEmpty else { return reading }
        var result = answer.displayLines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        if reading.kind == .indefiniteIntegral, let range = result.range(of: #"\s*\+\s*C$"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        guard (try? MathExpression(result)) != nil else { return reading }
        MathReadingLog.logger.info("Filled answer.expression from the display line: \(result)")
        return reading.replacingAnswer(
            MathReading.Answer(displayLines: answer.displayLines, values: answer.values, expression: result, matrix: answer.matrix)
        )
    }

    // Small models file a problem under the wrong kind or leave its problem field empty. What the page shows decides:
    // an expression before "=" is a value or a simplification, never an equation, and one with letters is not a number.
    static func reclassified(_ reading: MathReading, hint: MathHint) -> MathReading {
        var kind = reading.kind
        var expression = reading.expression.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        var variable = reading.variable
        var lower = reading.lower
        var matrixOperation = reading.matrixOperation
        var matrices = reading.matrices
        // The writer's own "=" read into the problem ("\sqrt{10} =" with "=" as its right side) leaves nothing after it.
        let right = reading.equation.map { $0.right.trimmingCharacters(in: CharacterSet.whitespaces.union(["="])) }
        // "(x + 2)^2 =" read as the equation (x + 2)^2 = 0: the writer asked for the left side, not its roots.
        if hint.base == .equals, kind == .solve, reading.equations == nil, right.map({ ["", "0"].contains($0) }) ?? true {
            expression = reading.equation?.left ?? expression
            kind = .simplify
        }
        // "d/dx 7 =" read as a differential equation with nothing on its right: a derivative to take. Only when the
        // function is in that variable or constant, since "d/dx u" more likely misread the x.
        if hint.base == .equals, kind == .differentialEquation, reading.equations == nil, right == "",
           let left = reading.equation?.left,
           let match = MathLatex.calculatorSyntax(left).wholeMatch(of: /\s*d\s*\/\s*d([a-z])\s*(.+)/),
           let function = try? MathExpression(String(match.output.2)),
           function.variables.isSubset(of: [String(match.output.1)]) {
            kind = .derivative
            expression = String(match.output.2).trimmingCharacters(in: .whitespaces)
            variable = String(match.output.1)
        }
        // "pH of 0.001 M HCl", "molar mass of NaCl": chemistry asked in words, written as the device's own calls.
        if [.quantity, .arithmetic, .evaluate, .simplify, .other].contains(kind),
           let phrased = MathQuantity.phrase(reading.latex) ?? expression.flatMap(MathQuantity.phrase) {
            kind = .quantity
            expression = phrased
        }
        // "pH = -log(0.001)", "F = (2 N)(3)": the name is a label, the value is the right side.
        if [.arithmetic, .evaluate, .simplify, .quantity].contains(kind), let text = expression,
           let match = text.wholeMatch(of: /\s*[A-Za-z][A-Za-z_0-9]*\s*=\s*([^=]+)/) {
            expression = String(match.output.1)
        }
        if kind == .limit, expression == nil || lower == nil, let parts = limitParts(reading.latex) {
            variable = variable ?? parts.variable
            lower = lower ?? parts.point
            expression = expression ?? parts.function
        }
        if expression == nil, [.arithmetic, .evaluate, .simplify, .quantity].contains(kind) {
            let fromLatex = MathLatex.calculatorSyntax(reading.latex).droppingTrailingEquals
            let parses = kind == .quantity ? (try? MathQuantity.prepare(fromLatex)).flatMap { try? MathExpression($0) } != nil
                : (try? MathExpression(fromLatex)) != nil
            if !fromLatex.isEmpty, !fromLatex.contains("="), parses { expression = fromLatex }
        }
        // "(8.99e9 N m^2/C^2)(2e-6 C)..." read as bare arithmetic: the LaTeX kept the units, so it's a quantity.
        if [.arithmetic, .evaluate].contains(kind) {
            let withUnits = MathLatex.calculatorSyntax(reading.latex).droppingTrailingEquals
            if !withUnits.contains("="), let measured = try? MathQuantity.evaluate(withUnits), !measured.dimension.isNone {
                kind = .quantity
                expression = withUnits
            }
        }
        // "eigenvalues [[2 1],[1 2]]" in the expression: a matrix operation written as text.
        if [.arithmetic, .evaluate, .simplify, .other].contains(kind), let text = expression,
           let written = writtenMatrixOperation(text) {
            kind = .matrix
            matrixOperation = written.operation
            matrices = [written.rows]
            expression = nil
        }
        // ∫∫ read as one integral (the outer variable left over in the integrand): rebuilt from the LaTeX.
        // Also when the reader wrote nested int( calls but left the bounds a single integral needs empty.
        if [.definiteIntegral, .evaluate].contains(kind), !(expression ?? "").contains("int(") || (kind == .definiteIntegral && lower == nil),
           let nested = nestedIntegral(reading.latex) {
            kind = .evaluate
            expression = nested
            variable = nil
            lower = nil
        }
        // A power or a multiple written outside the brackets, read as a matrix alone.
        if kind == .matrix, let only = matrices, only.count == 1 {
            if [.power, .multiply, nil].contains(matrixOperation), let exponent = matrixExponent(reading.latex) {
                matrixOperation = .power
                matrices = only + [[[exponent]]]
            } else if [.scale, .multiply, nil].contains(matrixOperation), let factor = matrixScalar(reading.latex) {
                matrixOperation = .scale
                matrices = [[[factor]]] + only
            }
        }
        if [.arithmetic, .evaluate].contains(kind), let expression, let parsed = try? MathExpression(expression), !parsed.variables.isEmpty {
            kind = .simplify
        }
        // "y' = 2y, y(0) = 3": a condition beside the equation, read as a second equation or left out.
        var equation = reading.equation
        var equations = reading.equations
        if kind == .system, let all = equations,
           let ode = all.first(where: { MathVerifier.derivativeNames($0.left + $0.right) != $0.left + $0.right }) {
            let conditions = all.filter { $0 != ode }.flatMap { initialConditions("\($0.left) = \($0.right)") }
            if conditions.count == all.count - 1 {
                kind = .differentialEquation
                equation = ode
                equations = conditions.isEmpty ? nil : conditions
            }
        }
        // "dy/dx = 2y" with the equation left out: the LaTeX has it.
        if kind == .differentialEquation, equation == nil {
            let sides = MathLatex.calculatorSyntax(reading.latex).components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            if sides.count == 2, !sides[0].isEmpty, !sides[1].isEmpty { equation = MathReading.Equation(left: sides[0], right: sides[1]) }
        }
        if kind == .differentialEquation, equations?.isEmpty ?? true {
            let found = initialConditions(reading.latex)
            if !found.isEmpty { equations = found }
        }
        let changed = kind != reading.kind || expression != reading.expression || lower != reading.lower
            || variable != reading.variable || matrixOperation != reading.matrixOperation || matrices != reading.matrices
            || equation != reading.equation || equations != reading.equations
        let adjusted = changed ? MathReading(
            readable: reading.readable, kind: kind, latex: reading.latex, variable: variable,
            // A system's unknowns aren't an ODE's dependent variable.
            variables: kind == .differentialEquation && reading.kind == .system ? nil : reading.variables,
            expression: expression, equation: kind == .simplify ? nil : equation, equations: equations,
            lower: lower, upper: reading.upper, matrixOperation: matrixOperation, matrices: matrices,
            answer: reading.answer, skills: reading.skills
        ) : reading
        if changed {
            MathReadingLog.logger.info("Reclassified a \(reading.kind.rawValue, privacy: .public) reading as \(kind.rawValue, privacy: .public) with expression \(expression ?? "nil")")
        }
        return splittingLetterProducts(adjusted)
    }

    // "\begin{bmatrix}1&1\\0&1\end{bmatrix}^3": the power written outside the brackets.
    static func matrixExponent(_ latex: String) -> String? {
        // A whole-number power only: "^{1/2}" or "^{2.5}" is not "^1" or "^2".
        latex.firstMatch(of: /(?:\\end\{[a-z]*matrix\}|\]\s*\])\s*\^\s*(?:\{\s*(-?\d+)\s*\}|(-?\d)(?![\d.\/]))/)
            .map { String($0.output.1 ?? $0.output.2 ?? "") }
    }

    // "3\begin{bmatrix}...": the number written before the brackets.
    static func matrixScalar(_ latex: String) -> String? {
        latex.firstMatch(of: /^\s*(-?\d+(?:\.\d+)?)\s*(?:\\cdot|\\times)?\s*\\(?:left)?\(?\s*\\?begin\{/).map { String($0.output.1) }
    }

    // "\int_0^1\int_0^2 xy\,dy\,dx" as "int(int(x*y, y, 0, 2), x, 0, 1)": the ∫ nearest the integrand goes with the
    // first differential. Nil unless there are two or more ∫ and one differential for each.
    static func nestedIntegral(_ latex: String) -> String? {
        var rest = latex.droppingTrailingEquals
        var bounds: [(String, String)] = []
        let piece = #"(\{[^{}]*\}|[^\s\^_\\{}])"#
        let integral = try! NSRegularExpression(pattern: #"^\s*\\int_"# + piece + #"\^"# + piece + #"\s*"#)
        while let match = integral.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let low = Range(match.range(at: 1), in: rest), let high = Range(match.range(at: 2), in: rest),
              let whole = Range(match.range, in: rest) {
            let unbrace = { (text: Substring) in MathLatex.calculatorSyntax(String(text).trimmingCharacters(in: CharacterSet(charactersIn: "{}"))) }
            bounds.append((unbrace(rest[low]), unbrace(rest[high])))
            rest = String(rest[whole.upperBound...])
        }
        guard bounds.count >= 2 else { return nil }
        var differentials: [String] = []
        // LaTeX's thin, medium and negative spaces before each differential (\, \; \!), not a bare ";".
        let trailing = try! NSRegularExpression(pattern: #"(?:\\[,;:!]|\s)*d([a-z])\s*$"#)
        while differentials.count < bounds.count,
              let match = trailing.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let name = Range(match.range(at: 1), in: rest), let whole = Range(match.range, in: rest) {
            differentials.insert(String(rest[name]), at: 0)
            rest = String(rest[..<whole.lowerBound])
        }
        guard differentials.count == bounds.count, Set(differentials).count == differentials.count else { return nil }
        var body = MathLatex.calculatorSyntax(rest).trimmingCharacters(in: .whitespaces)
        // "xyz" in the integrand is a product of the variables of integration.
        let letters = Set(differentials.compactMap(\.first))
        body = body.replacing(/[a-z]{2,}(?![a-z(])/) { match in
            let word = String(match.output)
            return word.allSatisfy({ letters.contains($0) }) ? word.map(String.init).joined(separator: "*") : word
        }
        guard (try? MathExpression(body)) != nil else { return nil }
        // Written outermost first; the first differential is innermost.
        for (index, (low, high)) in bounds.enumerated().reversed() {
            body = "int(\(body), \(differentials[bounds.count - 1 - index]), \(low), \(high))"
        }
        return (try? MathExpression(body)) != nil ? body : nil
    }

    // "y(0) = 3", "y'(0) = 1" written beside an equation.
    static func initialConditions(_ text: String) -> [MathReading.Equation] {
        text.replacingOccurrences(of: "′", with: "'").matches(of: /y('{0,2})\(\s*([^()]+?)\s*\)\s*=\s*([^,;=\\]+?)\s*(?=$|,|;|\\\\|\\,|\s+y)/)
            .map { MathReading.Equation(left: "y\($0.output.1)(\($0.output.2))", right: MathLatex.calculatorSyntax(String($0.output.3))) }
    }

    // "lim_{x \to \infty} \frac{3x^2 + 1}{x^2}" as (x, inf, (3x^2 + 1)/(x^2)).
    static func limitParts(_ latex: String) -> (variable: String, point: String, function: String)? {
        guard let match = latex.firstMatch(of: /\\?lim_\{?\s*([A-Za-z])\s*(?:\\to|\\rightarrow|→|->)\s*([^}]+?)\s*\}?\s+(.+)$/)
        else { return nil }
        let function = MathLatex.calculatorSyntax(String(match.output.3)).droppingTrailingEquals
        let point = MathLatex.calculatorSyntax(String(match.output.2)).replacingOccurrences(of: "∞", with: "inf")
        guard (try? MathExpression(function)) != nil, (try? MathExpression(point)) != nil else { return nil }
        return (String(match.output.1), point, function)
    }

    // "det [[1 2],[3 4]]", "eigenvalues([[2, 1], [1, 2]])": the operation and the rows.
    static func writtenMatrixOperation(_ text: String) -> (operation: MathReading.MatrixOperation, rows: [[String]])? {
        guard let match = text.wholeMatch(of: /\s*(eigenvalues|det|determinant|trace|tr|rank|transpose|inverse)\s*\(?\s*\[\s*\[(.+)\]\s*\]\s*\)?\s*/)
        else { return nil }
        let operation: MathReading.MatrixOperation = switch String(match.output.1) {
        case "eigenvalues": .eigenvalues
        case "det", "determinant": .determinant
        case "trace", "tr": .trace
        case "rank": .rank
        case "transpose": .transpose
        default: .inverse
        }
        let rows = String(match.output.2).split(separator: /\]\s*,?\s*\[/).map { row in
            row.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
        }
        guard let width = rows.first?.count, width > 0, rows.allSatisfy({ $0.count == width }) else { return nil }
        return (operation, rows)
    }

    // "2xy" for 2*x*y when x and y are the problem's own single-letter variables and "xy" isn't one: small models write
    // products the way they're handwritten, which calculator syntax reads as one name.
    static func splittingLetterProducts(_ reading: MathReading) -> MathReading {
        let problem = [reading.expression, reading.equation?.left, reading.equation?.right].compactMap { $0 }
            + (reading.equations ?? []).flatMap { [$0.left, $0.right] }
        let names = problem.compactMap { try? MathExpression($0) }.reduce(Set<String>()) { $0.union($1.variables) }
        let letters = Set(names.filter { $0.count == 1 }.compactMap(\.first))
        guard letters.count >= 2, let answer = reading.answer else { return reading }
        func split(_ text: String) -> String {
            text.replacing(/[A-Za-z]{2,}(?![A-Za-z_(])/) { match in
                let word = String(match.output)
                guard !names.contains(word), word.allSatisfy({ letters.contains($0) }),
                      MathExpression.Function.named(word) == nil, MathExpression.constantNames[word] == nil,
                      MathExpression.Calculus(rawValue: word) == nil else { return word }
                return word.map(String.init).joined(separator: "*")
            }
        }
        let fixed = MathReading.Answer(displayLines: answer.displayLines.map(split), values: answer.values.map(split),
                                       expression: answer.expression.map(split), matrix: answer.matrix, work: answer.work)
        guard fixed != answer else { return reading }
        MathReadingLog.logger.info("Split letter products in the answer: \(answer.expression ?? answer.values.joined(separator: ", ")) -> \(fixed.expression ?? fixed.values.joined(separator: ", "))")
        return reading.replacingAnswer(fixed)
    }

}
