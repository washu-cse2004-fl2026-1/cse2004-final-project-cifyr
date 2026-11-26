import PencilKit
@testable import Etch

// How the live suites grade an offered answer against the known one; MathGradingTests keeps it honest.
enum MathGrading {
    // A bare number offered for an answer with units ("21.6" for "21.6 N"), equal to it within 0.5%.
    static func unitlessMatch(_ offered: [String], against expected: [String]) -> Bool {
        guard offered.count == expected.count, !expected.isEmpty else { return false }
        return zip(offered, expected).allSatisfy { shown, wanted in
            guard let unit = MathQuantity.unit(of: wanted), !unit.isEmpty, MathQuantity.unit(of: shown) == nil,
                  let number = Double(shown.trimmingCharacters(in: .whitespaces)),
                  let wantedNumber = Double(wanted.trimmingCharacters(in: .whitespaces).dropLast(unit.count).trimmingCharacters(in: .whitespaces))
            else { return false }
            return abs(number - wantedNumber) <= 5e-3 * max(abs(number), abs(wantedNumber))
        }
    }

    // Offered and expected agree as multisets of items; items split on ", " (a solve line "2, -3") and compare by
    // value at sample points, so "x + 1" matches "1 + x" and "(x - 1)e^x" matches "x e^x - e^x".
    static func grade(_ offered: [String], against expected: [String]) -> Bool {
        func items(_ lines: [String]) -> [String] {
            lines.flatMap { line -> [String] in
                line.hasPrefix("[") || line.hasPrefix("(") ? [line] : line.components(separatedBy: ", ")
            }
            .map { item in
                var item = item.trimmingCharacters(in: .whitespaces)
                if let range = item.range(of: #"\s*\+\s*C$"#, options: .regularExpression) { item.removeSubrange(range) }
                return item
            }
        }
        var remaining = items(expected)
        for item in items(offered) {
            guard let match = remaining.firstIndex(where: { same(item, $0) }) else { return false }
            remaining.remove(at: match)
        }
        return remaining.isEmpty
    }

    static func same(_ a: String, _ b: String) -> Bool {
        if a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return true }
        // "λ = 3" against a bare "3": a single named value answers it.
        if a.contains("=") != b.contains("="), let named = [a, b].first(where: { $0.contains("=") }), let bare = [a, b].first(where: { !$0.contains("=") }) {
            let parts = named.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].count <= 2, parts[0].allSatisfy(\.isLetter) { return same(parts[1], bare) }
        }
        // "y = 1" against "y = 1": the names must agree, the values by value.
        if let ae = a.firstIndex(of: "="), let be = b.firstIndex(of: "=") {
            return a[..<ae].trimmingCharacters(in: .whitespaces) == b[..<be].trimmingCharacters(in: .whitespaces)
                && same(String(a[a.index(after: ae)...]), String(b[b.index(after: be)...]))
        }
        // Rows "[1 -1]" and tuples "(2x, 2y)": entry by entry.
        for (open, close, separator) in [("[", "]", " "), ("(", ")", ",")] where a.hasPrefix(open) && b.hasPrefix(open) && a.hasSuffix(close) && b.hasSuffix(close) {
            let split = { (s: String) in s.dropFirst().dropLast().components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            let (left, right) = (split(a), split(b))
            if left.count == right.count, left.count > 1 { return zip(left, right).allSatisfy { same($0, $1) } }
        }
        // Quantities in the same unit ("21.57 N" and "21.6 N") match to 0.5%; their figures depend on the data.
        let quantity = try! Regex(#"^\s*([+\-−]?(?:\d+\.?\d*|\.\d+)(?:[eE][+\-]?\d+)?)\s*([A-Za-zμΩ][A-Za-zμΩ0-9/^*() ]*)$"#)
        if let qa = a.wholeMatch(of: quantity), let qb = b.wholeMatch(of: quantity),
           let na = Double(String(qa.output[1].substring ?? "")), let nb = Double(String(qb.output[1].substring ?? "")) {
            let ua = String(qa.output[2].substring ?? "").replacingOccurrences(of: " ", with: "")
            let ub = String(qb.output[2].substring ?? "").replacingOccurrences(of: " ", with: "")
            return ua == ub && abs(na - nb) <= 5e-3 * max(abs(na), abs(nb))
        }
        // Arbitrary constants match whatever they're called: "C1*cos(x) + C2*sin(x)" against "A*cos(x) + B*sin(x)".
        func renamed(_ text: String) -> String {
            var names: [String] = []
            let numbered = MathVerifier.numberedConstants(text)
            for match in numbered.matches(of: /\b[A-Z](?:_\d+)?\b/) where !names.contains(String(match.output)) { names.append(String(match.output)) }
            return names.enumerated().reduce(numbered) { text, item in
                text.replacingOccurrences(of: "\\b\(item.element)\\b", with: "K_\(item.offset + 1)", options: .regularExpression)
            }
        }
        guard let left = try? MathExpression(MathLatex.calculatorSyntax(renamed(a))), let right = try? MathExpression(MathLatex.calculatorSyntax(renamed(b))) else { return false }
        // A decimal to 4 or more figures ("1.64493" for pi^2/6) matches to its own last digit.
        for (text, other) in [(a, right), (b, left)] {
            // literal.value, not Double(text): "1.204×10^24" is a literal Double can't read.
            if let literal = DecimalLiteral(text), literal.isApproximation, other.variables.isEmpty,
               let exact = try? other.evaluate() {
                return abs(literal.value - exact) <= literal.halfUnit * (1 + 1e-9)
            }
        }
        let names = left.variables.union(right.variables).sorted()
        for sample in 0..<4 {
            var bindings: [String: Double] = [:]
            for (index, name) in names.enumerated() { bindings[name] = 0.37 + Double(sample) * 0.61 + Double(index) * 0.29 }
            guard let x = try? left.evaluate(bindings), let y = try? right.evaluate(bindings), x.isFinite, y.isFinite else { return false }
            if abs(x - y) > 1e-6 * max(1, abs(x), abs(y)) { return false }
        }
        return true
    }

    // The device's own recognizer, as the notebook passes it; ETCH_DIGIT_CHECK=0 measures without it.
    static func transcriber(_ environment: [String: String]) -> MathSolver.Transcriber? {
        guard environment["ETCH_DIGIT_CHECK"] != "0" else { return nil }
        return { strokes in
            await InkGestureTextRecognizer().recognizedText(drawing: PKDrawing(strokes: strokes), strokeIDs: Set(strokes.map(\.id)))
        }
    }
}
