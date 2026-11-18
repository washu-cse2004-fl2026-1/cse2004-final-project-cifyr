import Foundation

// Whether two sets of answer lines say the same thing: "x^3/3 + C" and "(1/3)x^3", "-3, 3" and "3, -3", matrix rows and
// tuples entry by entry. Used to require two independent readings to agree before an answer is offered, so it leans
// toward "different": a false "same" lets a misreading through, a false "different" only refuses.
enum MathEquivalence {
    static func same(_ a: [String], _ b: [String]) -> Bool {
        // A matrix's rows are ordered: [1 2] over [3 4] is not [3 4] over [1 2].
        if !a.isEmpty, a.allSatisfy({ $0.hasPrefix("[") }) || b.allSatisfy({ $0.hasPrefix("[") }) {
            return a.count == b.count && zip(a, b).allSatisfy { sameItem($0, $1) }
        }
        var remaining = items(b)
        for item in items(a) {
            guard let match = remaining.firstIndex(where: { sameItem(item, $0) }) else { return false }
            remaining.remove(at: match)
        }
        return remaining.isEmpty
    }

    private static func items(_ lines: [String]) -> [String] {
        lines.flatMap { line -> [String] in
            line.hasPrefix("[") || line.hasPrefix("(") ? [line] : topLevel(line)
        }
        .map { item in
            var item = item.trimmingCharacters(in: .whitespaces)
            if let range = item.range(of: #"\s*\+\s*C$"#, options: .regularExpression) { item.removeSubrange(range) }
            return item
        }
    }

    // "2, y = (1, 3)" splits at its first comma only: commas inside brackets belong to their tuple or call.
    private static func topLevel(_ line: String) -> [String] {
        var parts: [String] = [], current = "", depth = 0
        var characters = Array(line)[...]
        while let character = characters.popFirst() {
            if "([{".contains(character) { depth += 1 }
            if ")]}".contains(character) { depth -= 1 }
            if character == ",", depth == 0, characters.first == " " {
                parts.append(current)
                current = ""
                characters = characters.dropFirst()
                continue
            }
            current.append(character)
        }
        parts.append(current)
        return parts
    }

    static func sameItem(_ a: String, _ b: String) -> Bool {
        if a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return true }
        // "ln(3)/2 ≈ 0.5493": both the exact part and the decimal must agree.
        if a.contains("≈") || b.contains("≈") {
            let (exactA, decimalA) = approximation(a), (exactB, decimalB) = approximation(b)
            // sameItem, not sameValue: "x = ln(3)/2" has an "=" no expression parses.
            guard sameItem(exactA, exactB) else { return false }
            if let decimalA, let decimalB { return sameValue(decimalA, decimalB, relative: 1e-3) }
            return true
        }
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
        return sameValue(a, b)
    }

    private static func approximation(_ text: String) -> (exact: String, decimal: String?) {
        let parts = text.components(separatedBy: "≈").map { $0.trimmingCharacters(in: .whitespaces) }
        return (parts[0].isEmpty ? (parts.last ?? text) : parts[0], parts.count > 1 && !parts[0].isEmpty ? parts[1] : nil)
    }

    // Equal at points on both sides of zero; a point where only one of them is defined (ln(x) and ln|x| at x < 0, sqrt
    // of a negative) makes them different, and at least three points must compare.
    private static func sameValue(_ a: String, _ b: String, relative: Double = 1e-6) -> Bool {
        guard let left = try? MathExpression(MathLatex.calculatorSyntax(a)),
              let right = try? MathExpression(MathLatex.calculatorSyntax(b)) else { return false }
        let names = left.variables.union(right.variables).sorted()
        let samples: [Double] = [-1.73, -0.61, 0.37, 0.98, 1.59, 2.21]
        var compared = 0
        for (index, base) in samples.enumerated() {
            var bindings: [String: Double] = [:]
            for (offset, name) in names.enumerated() { bindings[name] = base + Double(offset) * 0.29 * (index.isMultiple(of: 2) ? 1 : -1) }
            let x = try? left.evaluate(bindings), y = try? right.evaluate(bindings)
            let xFinite = x.map(\.isFinite) ?? false, yFinite = y.map(\.isFinite) ?? false
            if xFinite != yFinite { return false }
            guard let x, let y, xFinite else { continue }
            // A number is compared to its own size: against 1, a look that read 1e-19 as 1e-20 agreed with the first.
            let scale = names.isEmpty ? max(abs(x), abs(y)) : max(1, abs(x), abs(y))
            if abs(x - y) > relative * scale { return false }
            compared += 1
        }
        return compared >= (names.isEmpty ? 1 : 3)
    }
}
