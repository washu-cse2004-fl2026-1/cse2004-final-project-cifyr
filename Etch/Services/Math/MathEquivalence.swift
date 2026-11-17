import Foundation

// Whether two sets of answer lines say the same thing: "x^3/3 + C" and "(1/3)x^3", "-3, 3" and "3, -3", matrix rows and
// tuples entry by entry. Used to require two independent readings to agree before an answer is offered.
enum MathEquivalence {
    static func same(_ a: [String], _ b: [String]) -> Bool {
        var remaining = items(b)
        for item in items(a) {
            guard let match = remaining.firstIndex(where: { sameItem(item, $0) }) else { return false }
            remaining.remove(at: match)
        }
        return remaining.isEmpty
    }

    private static func items(_ lines: [String]) -> [String] {
        lines.flatMap { line -> [String] in
            line.hasPrefix("[") || line.hasPrefix("(") ? [line] : line.components(separatedBy: ", ")
        }
        .map { item in
            var item = item.trimmingCharacters(in: .whitespaces)
            if let range = item.range(of: #"\s*\+\s*C$"#, options: .regularExpression) { item.removeSubrange(range) }
            return item
        }
    }

    static func sameItem(_ a: String, _ b: String) -> Bool {
        if a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return true }
        if let ae = a.firstIndex(of: "="), let be = b.firstIndex(of: "=") {
            return a[..<ae].trimmingCharacters(in: .whitespaces) == b[..<be].trimmingCharacters(in: .whitespaces)
                && sameItem(String(a[a.index(after: ae)...]), String(b[b.index(after: be)...]))
        }
        for (open, close, separator) in [("[", "]", " "), ("(", ")", ",")]
        where a.hasPrefix(open) && b.hasPrefix(open) && a.hasSuffix(close) && b.hasSuffix(close) {
            let split = { (s: String) in
                s.dropFirst().dropLast().components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            let (left, right) = (split(a), split(b))
            if left.count == right.count, left.count > 1 { return zip(left, right).allSatisfy { sameItem($0, $1) } }
        }
        guard let left = try? MathExpression(MathLatex.calculatorSyntax(approximate(a))),
              let right = try? MathExpression(MathLatex.calculatorSyntax(approximate(b))) else { return false }
        let names = left.variables.union(right.variables).sorted()
        for sample in 0..<4 {
            var bindings: [String: Double] = [:]
            for (index, name) in names.enumerated() { bindings[name] = 0.37 + Double(sample) * 0.61 + Double(index) * 0.29 }
            guard let x = try? left.evaluate(bindings), let y = try? right.evaluate(bindings), x.isFinite, y.isFinite else { return false }
            if abs(x - y) > 1e-6 * max(1, abs(x), abs(y)) { return false }
        }
        return true
    }

    // "ln(3)/2 ≈ 0.5493": the exact part speaks for the line.
    private static func approximate(_ text: String) -> String {
        text.components(separatedBy: "≈").first?.trimmingCharacters(in: .whitespaces) ?? text
    }
}
