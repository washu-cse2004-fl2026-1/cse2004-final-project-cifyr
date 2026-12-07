import Foundation
import OSLog

extension MathVerifier {
    // Display lines are what gets written on the page, so each one must say what the verified fields say.

    private static let undefinedWords: Set<String> = ["undefined", "does not exist"]
    private static let noSolutionWords: Set<String> = ["no real solution", "no real solutions"]

    static func isUndefinedLine(_ line: String) -> Bool { undefinedWords.contains(line.lowercased()) }

    static func requireUndefinedDisplay(_ display: [String]) throws {
        guard display.count == 1, isUndefinedLine(display[0]) else {
            throw Stop.rejected("no value was given, so the display should say undefined, but it says "
                + "\"\(display.joined(separator: " / "))\"")
        }
    }

    // "exact", "exact ≈ decimal" or, after a relation, "≈ decimal": every part after the first "≈" is approximate.
    static func valueParts(_ text: String, firstIsApproximate: Bool = false) throws
        -> [(text: String, approximate: Bool)] {
        // A trailing ° or % names what the value counts ("30°" for an angle asked for in degrees, "25%" for a percent
        // change worked out as (b - a)/a*100): the number itself is what's checked.
        let parts = text.components(separatedBy: "≈").map { part in
            var trimmed = part.trimmingCharacters(in: .whitespaces)
            if let last = trimmed.last, last == "°" || last == "%" { trimmed.removeLast() }
            return trimmed.trimmingCharacters(in: .whitespaces)
        }
        guard parts.allSatisfy({ !$0.isEmpty }) else { throw Stop.rejected("the display \"\(text)\" has an empty part") }
        return parts.enumerated().map { ($1, $0 > 0 || firstIsApproximate) }
    }

    static func parseDisplay(_ text: String, line: String) throws -> MathExpression {
        do {
            return try MathExpression(text)
        } catch {
            throw Stop.rejected("the display \"\(line)\" doesn't read as math: \(error)")
        }
    }

    // How one displayed part compares with a verified value; a part that's malformed for its role is rejected.
    static func displayedAgreement(_ part: (text: String, approximate: Bool), line: String, computed: Double,
                                           uncertainty: Double, binding: [String: Double] = [:],
                                           exact: Rational? = nil) throws -> Agreement {
        if part.approximate {
            guard let literal = DecimalLiteral(part.text), literal.significantDigits >= 3 else {
                throw Stop.rejected("\"\(part.text)\" after ≈ in \"\(line)\" isn't a decimal to 3 or more significant figures")
            }
            return agreement(claimText: part.text, claimed: literal.value, computed: computed, uncertainty: uncertainty,
                             approximate: true)
        }
        let shown = try parseDisplay(part.text, line: line)
        if let exact, DecimalLiteral(part.text)?.isApproximation != true, let shownExact = shown.exactValue() {
            return shownExact == exact ? .agrees : .disagrees
        }
        let unknown = shown.variables.subtracting(binding.keys)
        guard unknown.isEmpty else {
            throw Stop.rejected("the display \"\(line)\" uses \(unknown.sorted().joined(separator: ", ")), which the answer doesn't")
        }
        guard let value = try? shown.evaluateDetailed(binding), value.value.isFinite else {
            throw Stop.rejected("the display \"\(line)\" isn't a finite number")
        }
        return agreement(claimText: part.text, claimed: value.value, computed: computed,
                         uncertainty: uncertainty + 4 * value.roundingError)
    }

    static func checkDisplayedValue(_ line: String, computed: Double, uncertainty: Double,
                                            exact: Rational? = nil) throws {
        guard !isUndefinedLine(line) else { throw Stop.rejected("the display says undefined but the value is \(format(computed))") }
        for part in try valueParts(line) {
            try require(try displayedAgreement(part, line: line, computed: computed, uncertainty: uncertainty, exact: exact),
                        what: "the display \"\(line)\"")
        }
        logger.debug("Display \"\(line)\" matches \(computed)")
    }

    // One line per solution ("x = 2", "x = ln(3)/2 ≈ 0.5493", "x ≈ 0.7391"), as a set equal to the verified values.
    static func checkSolveDisplay(_ display: [String], variable: String, texts: [String], values: [MathExpression],
                                          bindings: [[String: Double]]) throws {
        if values.isEmpty {
            guard display.count == 1, noSolutionWords.contains(display[0].lowercased()) else {
                throw Stop.rejected("there is no real solution but the display says \"\(display.joined(separator: " / "))\"")
            }
            return
        }
        guard display.count == values.count else {
            throw Stop.rejected("the display shows \(display.count) line(s) for \(values.count) solution(s)")
        }
        var unmatched = Array(values.indices)
        for line in display {
            let parts = try solutionParts(line, variable: variable)
            let match = try unmatched.first { index in
                try bindings.allSatisfy { binding in
                    guard let target = try? values[index].evaluateDetailed(binding), target.value.isFinite else { return true }
                    var full = binding
                    full[variable] = nil
                    return try parts.allSatisfy {
                        try displayedAgreement($0, line: line, computed: target.value,
                                               uncertainty: 4 * target.roundingError, binding: full) == .agrees
                    }
                }
            }
            guard let match else {
                throw Stop.rejected("the display \"\(line)\" isn't one of the solutions \(texts.joined(separator: ", "))")
            }
            unmatched.removeAll { $0 == match }
            logger.debug("Display \"\(line)\" matches the solution \(texts[match])")
        }
    }

    private static func solutionParts(_ line: String, variable: String) throws -> [(text: String, approximate: Bool)] {
        guard !isUndefinedLine(line), !noSolutionWords.contains(line.lowercased()) else {
            throw Stop.rejected("the display says \"\(line)\" but solutions were given")
        }
        let equals = line.firstIndex(of: "=")
        let approx = line.firstIndex(of: "≈")
        guard let relation = [equals, approx].compactMap({ $0 }).min() else {
            throw Stop.rejected("the display \"\(line)\" should read \"\(variable) = value\"")
        }
        let left = line[..<relation].trimmingCharacters(in: .whitespaces)
        guard let named = try? MathExpression(left), case .variable(let name) = named.root, name == variable else {
            throw Stop.rejected("the display \"\(line)\" doesn't solve for \(variable)")
        }
        let right = String(line[line.index(after: relation)...])
        return try valueParts(right, firstIsApproximate: relation == approx)
    }

    // Derivatives, antiderivatives and simplified forms: continuation lines start with + or -, and an antiderivative's
    // display may end in "+ C".
    static func checkExpressionDisplay(_ display: [String], matches answer: MathExpression,
                                               withConstant: Bool) throws {
        guard !display.contains(where: isUndefinedLine) else {
            throw Stop.rejected("the display says undefined but the answer is \(answer.source)")
        }
        for line in display.dropFirst() where line.first != "+" && line.first != "-" {
            throw Stop.rejected("the continued display line \"\(line)\" doesn't start with + or -")
        }
        var text = display.joined(separator: " ")
        guard !text.contains("≈") else { throw Stop.rejected("the display \"\(text)\" is approximate, not the answer") }
        if withConstant, let constant = text.range(of: #"\+\s*C\s*$"#, options: .regularExpression) {
            text.removeSubrange(constant)
        }
        let shown = try parseDisplay(text, line: text)
        let unknown = shown.variables.subtracting(answer.variables)
        guard unknown.isEmpty else {
            throw Stop.rejected("the display \"\(text)\" uses \(unknown.sorted().joined(separator: ", ")), which the answer doesn't")
        }
        try compareExpressions(answer, shown, labels: ("the answer", "the display"), seed: 0xD15A)
    }

    // One "[a b c]" line per row; a determinant may show its value alone.
    static func checkMatrixDisplay(_ display: [String], operation: MathReading.MatrixOperation,
                                           expected: Matrix, uncertainty: Matrix) throws {
        if [.determinant, .trace, .rank, .dot].contains(operation), display.count == 1, !display[0].hasPrefix("[") {
            try checkDisplayedValue(display[0], computed: expected.rows[0][0], uncertainty: uncertainty.rows[0][0])
            return
        }
        if expected.rowCount == 1, display.count == 1, let entries = tupleComponents(display[0]) {
            guard entries.count == expected.columnCount else {
                throw Stop.rejected("the display \"\(display[0])\" has \(entries.count) entries, not \(expected.columnCount)")
            }
            for (j, entry) in entries.enumerated() {
                try require(try displayedAgreement((entry, false), line: display[0], computed: expected.rows[0][j],
                                                   uncertainty: uncertainty.rows[0][j]),
                            what: "the displayed entry \(j + 1) \"\(entry)\"")
            }
            return
        }
        guard display.count == expected.rowCount else {
            throw Stop.rejected("the display has \(display.count) row(s) but the result has \(expected.rowCount)")
        }
        for (i, line) in display.enumerated() {
            guard line.hasPrefix("["), line.hasSuffix("]"), !line.contains("≈") else {
                throw Stop.rejected("the display row \"\(line)\" should read [a b c]")
            }
            let entries = line.dropFirst().dropLast().split(whereSeparator: \.isWhitespace).map(String.init)
            guard entries.count == expected.columnCount else {
                throw Stop.rejected("the display row \"\(line)\" has \(entries.count) entries, not \(expected.columnCount)")
            }
            for (j, entry) in entries.enumerated() {
                try require(try displayedAgreement((entry, false), line: line, computed: expected.rows[i][j],
                                                   uncertainty: uncertainty.rows[i][j]),
                            what: "the displayed entry (\(i + 1), \(j + 1)) \"\(entry)\"")
            }
        }
    }
}
