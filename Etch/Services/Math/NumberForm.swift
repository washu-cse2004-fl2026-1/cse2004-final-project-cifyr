import Foundation
import OSLog

private let formLog = Logger(subsystem: "com.cadenwarren.etch", category: "number-form")

// The same number written another way: "1053/140 to decimal", "0.75 as a fraction", "3/8 to percent", or an answer
// asked for again ("3.9 x 2.7 / 1.4 = 1053/140 =" wants the decimal). Worked out exactly on the iPad.
enum NumberForm: String, Sendable {
    case decimal, fraction, percent, scientific, mixed

    // The recognizer runs words together ("1053/140todecimal"), so the request is matched with spaces taken out.
    private static var request: Regex<(Substring, Substring)> {
        #/(?:to|as|in|into|->|→)(?:an?)?(decimals?|fractions?|percent(?:age)?s?|%|sci(?:entific)?(?:notation)?|standardform|mixed(?:numbers?|fractions?)?)$/#
    }

    // A number to rewrite: exact when it fits a fraction, and always as a Double (6.02e23 doesn't fit a fraction).
    struct Amount: Equatable, Sendable {
        let exact: Rational?
        let double: Double
        // As written, when it was scientific notation, so "6.02e23 to decimal" keeps every digit.
        var literal: String?

        // Calculator syntax, for the reading's expression and values.
        var text: String { exact?.description ?? literal ?? "\(double)" }
    }

    // What the text asks for and the number to write, or nil when it asks for no other form.
    static func requested(in text: String) -> (value: Amount, form: NumberForm)? {
        var compact = InkMath.groupingMixedNumbers(text).lowercased().filter { !$0.isWhitespace }
        while compact.hasSuffix("=") || compact.hasSuffix("?") { compact.removeLast() }
        if let match = compact.firstMatch(of: request) {
            let word = String(match.output.1)
            let form: NumberForm = word.hasPrefix("dec") ? .decimal : word.hasPrefix("frac") ? .fraction
                : word.hasPrefix("sci") || word.hasPrefix("standard") ? .scientific : word.hasPrefix("mixed") ? .mixed : .percent
            let problem = String(compact[..<match.range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: "="))
            guard let value = amount(problem) else { return nil }
            formLog.info("\(text, privacy: .public) asks for \(problem, privacy: .public) as a \(form.rawValue, privacy: .public)")
            return (value, form)
        }
        return chained(compact)
    }

    // "a = p/q =": the answer already written, asked for again, comes back in the other form. Only when the problem
    // before it (if the iPad can work it out) has that value, so a wrong answer isn't dressed up as a decimal.
    private static func chained(_ compact: String) -> (value: Amount, form: NumberForm)? {
        let parts = compact.split(separator: "=", omittingEmptySubsequences: true).map(String.init)
        // The problem must be one the iPad works out to that same value: "x^2 = 0.25" is an equation, not 1/4 asked for.
        guard parts.count >= 2, let first = parts.first, let last = parts.last, let value = amount(last), let exact = value.exact,
              let problem = amount(first)?.exact else { return nil }
        guard problem == exact else {
            formLog.notice("\(first, privacy: .public) isn't \(last, privacy: .public); not rewriting it")
            return nil
        }
        if last.contains("/"), exact.denominator != 1 {
            formLog.info("\(last, privacy: .public) asked for again; writing it as a decimal")
            return (value, .decimal)
        }
        if last.contains("."), exact.denominator != 1, exact.denominator <= MathFormat.largestDenominator {
            formLog.info("\(last, privacy: .public) asked for again; writing it as a fraction")
            return (value, .fraction)
        }
        return nil
    }

    private static func amount(_ text: String) -> Amount? {
        // "75%" is 3/4; "6.02e23" and "6.02x10^23" are scientific notation, which InkMath's letters don't allow.
        if text.hasSuffix("%") {
            guard let whole = amount(String(text.dropLast())) else { return nil }
            let exact = whole.exact.flatMap { value in
                value.denominator.multipliedReportingOverflow(by: 100).overflow ? nil : Rational(value.numerator, value.denominator * 100)
            }
            return Amount(exact: exact, double: whole.double / 100)
        }
        if let literal = DecimalLiteral(text), literal.exponent != 0 {
            return Amount(exact: Rational.decimal(literal.value), double: literal.value, literal: text)
        }
        let normalized = InkMath.normalize(text)
        guard normalized.contains(where: \.isNumber), let parsed = try? MathExpression(normalized), parsed.variables.isEmpty,
              let value = try? parsed.evaluate(), value.isFinite else { return nil }
        return Amount(exact: parsed.exactValue(), double: value)
    }

    static func write(_ value: Amount, as form: NumberForm) -> String? {
        switch form {
        case .fraction: return value.exact?.description
        case .decimal:
            if let exact = value.exact { return decimal(exact) }
            if let literal = value.literal, let written = DecimalLiteral(literal)?.decimalValue {
                return NSDecimalNumber(decimal: written).stringValue
            }
            return MathFormat.decimal(value.double)
        case .scientific: return MathFormat.scientific(value.double)
        case .mixed:
            guard let exact = value.exact else { return nil }
            return exact.denominator == 1 || abs(exact.numerator) < exact.denominator ? exact.description
                : "\(exact.numerator / exact.denominator) \(abs(exact.numerator % exact.denominator))/\(exact.denominator)"
        case .percent:
            guard let exact = value.exact else { return MathFormat.decimal(value.double * 100) + "%" }
            return exact.numerator.multipliedReportingOverflow(by: 100).overflow ? nil
                : Rational(exact.numerator * 100, exact.denominator).flatMap(decimal).map { $0 + "%" }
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
        // At least one place: 2000000/3 cut to six figures read as the whole number 666667.
        let places = min(30, max(1, 5 - Int(Foundation.log10(abs(x)).rounded(.down))))
        var text = String(format: "%.\(places)f", x)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    // "1.204e24" is how a calculator shows it; on paper it's 1.204×10^24.
    static func handwritten(_ lines: [String]) -> [String] {
        lines.map { $0.replacingOccurrences(of: #"(\d(?:\.\d+)?)[eE]([-+]?)(\d+)"#, with: "$1×10^$2$3", options: .regularExpression)
            .replacingOccurrences(of: "^+", with: "^") }
    }

    // Numbers written with decimals ("3.9 x 2.7 / 1.4") want a decimal back, not 1053/140.
    static func preferringDecimal(_ lines: [String], problem latex: String) -> [String] {
        guard lines.count == 1, latex.range(of: #"\d\.\d"#, options: .regularExpression) != nil,
              !latex.localizedCaseInsensitiveContains("fraction"),
              let match = lines[0].firstMatch(of: #/^(-?\d+)\s*/\s*(\d+)(?:\s*≈.*)?$/#),
              let p = Int(match.output.1), let q = Int(match.output.2), let value = Rational(p, q), value.denominator != 1,
              let shown = decimal(value) else { return lines }
        formLog.info("\(latex, privacy: .public) has decimals; writing \(lines[0], privacy: .public) as \(shown, privacy: .public)")
        return [shown]
    }
}
