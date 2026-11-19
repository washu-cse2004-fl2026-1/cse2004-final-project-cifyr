import Foundation
import OSLog

private let formLog = Logger(subsystem: "com.cadenwarren.etch", category: "number-form")

// The same number written another way: "1053/140 to decimal", "0.75 as a fraction", "3/8 to percent", or an answer
// asked for again ("3.9 x 2.7 / 1.4 = 1053/140 =" wants the decimal). Worked out exactly on the iPad.
enum NumberForm: String, Sendable {
    case decimal, fraction, percent

    // The recognizer runs words together ("1053/140todecimal"), so the request is matched with spaces taken out.
    private static var request: Regex<(Substring, Substring)> { #/(?:to|as|in|into|->|→)(?:an?)?(decimals?|fractions?|percent(?:age)?s?|%)$/# }

    // What the text asks for and the number to write, or nil when it asks for no other form.
    static func requested(in text: String) -> (value: Rational, form: NumberForm)? {
        var compact = text.lowercased().filter { !$0.isWhitespace }
        while compact.hasSuffix("=") || compact.hasSuffix("?") { compact.removeLast() }
        if let match = compact.firstMatch(of: request) {
            let word = String(match.output.1)
            let form: NumberForm = word.hasPrefix("dec") ? .decimal : word.hasPrefix("frac") ? .fraction : .percent
            let problem = String(compact[..<match.range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "="))
            guard let value = exact(problem) else { return nil }
            formLog.info("\(text, privacy: .public) asks for \(problem, privacy: .public) as a \(form.rawValue, privacy: .public)")
            return (value, form)
        }
        return chained(compact)
    }

    // "a = p/q =": the answer already written, asked for again, comes back in the other form. Only when the problem
    // before it (if the iPad can work it out) has that value, so a wrong answer isn't dressed up as a decimal.
    private static func chained(_ compact: String) -> (value: Rational, form: NumberForm)? {
        let parts = compact.split(separator: "=", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2, let last = parts.last, let value = exact(last) else { return nil }
        if let first = parts.first, let problem = exact(first), problem != value {
            formLog.notice("\(first, privacy: .public) isn't \(last, privacy: .public); not rewriting it")
            return nil
        }
        if last.contains("/"), value.denominator != 1 {
            formLog.info("\(last, privacy: .public) asked for again; writing it as a decimal")
            return (value, .decimal)
        }
        if last.contains("."), value.denominator != 1, value.denominator <= MathFormat.largestDenominator {
            formLog.info("\(last, privacy: .public) asked for again; writing it as a fraction")
            return (value, .fraction)
        }
        return nil
    }

    private static func exact(_ text: String) -> Rational? {
        let normalized = InkMath.normalize(text)
        guard normalized.contains(where: \.isNumber), let parsed = try? MathExpression(normalized), parsed.variables.isEmpty else { return nil }
        return parsed.exactValue()
    }

    static func write(_ value: Rational, as form: NumberForm) -> String? {
        switch form {
        case .fraction: value.description
        case .decimal: decimal(value)
        case .percent:
            value.numerator.multipliedReportingOverflow(by: 100).overflow ? nil
                : Rational(value.numerator * 100, value.denominator).flatMap(decimal).map { $0 + "%" }
        }
    }

    // Exact when it ends (3/8 is 0.375), otherwise six significant figures (1053/140 is 7.52143).
    static func decimal(_ value: Rational) -> String? {
        let x = value.double
        guard x.isFinite else { return nil }
        if value.denominator == 1 { return value.description }
        var q = value.denominator
        for prime in [2, 5] { while q % prime == 0 { q /= prime } }
        if q == 1 {
            let exact = Decimal(value.numerator) / Decimal(value.denominator)
            let text = NSDecimalNumber(decimal: exact).stringValue
            if text.count <= 14 { return text }
        }
        let places = min(30, max(0, 5 - Int(Foundation.log10(abs(x)).rounded(.down))))
        var text = String(format: "%.\(places)f", x)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    // Numbers written with decimals ("3.9 x 2.7 / 1.4") want a decimal back, not 1053/140.
    static func preferringDecimal(_ lines: [String], problem latex: String) -> [String] {
        guard lines.count == 1, latex.range(of: #"\d\.\d"#, options: .regularExpression) != nil,
              let match = lines[0].firstMatch(of: #/^(-?\d+)\s*/\s*(\d+)(?:\s*≈.*)?$/#),
              let p = Int(match.output.1), let q = Int(match.output.2), let value = Rational(p, q), value.denominator != 1,
              let shown = decimal(value) else { return lines }
        formLog.info("\(latex, privacy: .public) has decimals; writing \(lines[0], privacy: .public) as \(shown, privacy: .public)")
        return [shown]
    }
}
