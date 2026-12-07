import Foundation
import OSLog

private let listLog = Logger(subsystem: "com.cadenwarren.etch", category: "math-lists")

// What the calculator's one-argument functions can't say, worked out here so the reader's answer can be checked: mod,
// gcd, lcm, nCr and nPr, floor, ceil, round, and a list's mean, median, min, max and sum. Text is the problem as
// written ("17 mod 5", "gcd(12, 18)", "mean(2, 4, 9)"); nil for anything else.
enum MathListFunctions {
    static func value(of written: String) -> Double? {
        let text = written.lowercased().replacingOccurrences(of: "−", with: "-").trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "= "))
        if let match = text.wholeMatch(of: #/(-?\d+)\s*mod\s*(-?\d+)/#), let a = Int(match.output.1), let b = Int(match.output.2), b != 0 {
            return Double(((a % b) + abs(b)) % abs(b))
        }
        if let match = text.wholeMatch(of: #/(\d+)\s*([cp])\s*(\d+)/#), let n = Int(match.output.1), let r = Int(match.output.3) {
            return counting(n, r, choose: match.output.2 == "c")
        }
        guard let match = text.wholeMatch(of: #/([a-z]+)\s*\((.+)\)/#) else { return nil }
        let name = String(match.output.1)
        let arguments = match.output.2.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let numbers = arguments.compactMap { argument -> Double? in
            guard let parsed = try? MathExpression(argument), parsed.variables.isEmpty, let value = try? parsed.evaluate(),
                  value.isFinite else { return nil }
            return value
        }
        guard !numbers.isEmpty, numbers.count == arguments.count else { return nil }
        let whole = numbers.allSatisfy { $0 == $0.rounded() && abs($0) < 1e15 } ? numbers.map { Int($0) } : nil
        let result: Double? = switch (name, numbers.count) {
        case ("mean", _), ("average", _), ("avg", _): numbers.reduce(0, +) / Double(numbers.count)
        case ("median", _): median(numbers)
        case ("min", _): numbers.min()
        case ("max", _): numbers.max()
        case ("sum", _) where numbers.count > 1: numbers.reduce(0, +)
        case ("range", _) where numbers.count > 1: numbers.max()! - numbers.min()!
        case ("gcd", _), ("gcf", _): whole.map { Double($0.map(abs).reduce(0, gcd)) }
        case ("lcm", _): whole.flatMap(lcm).map(Double.init)
        case ("floor", 1): numbers[0].rounded(.down)
        case ("ceil", 1), ("ceiling", 1): numbers[0].rounded(.up)
        case ("round", 1): numbers[0].rounded()
        case ("round", 2) where numbers[1] == numbers[1].rounded() && (0...12).contains(numbers[1]):
            decimalRound(numbers[0], places: Int(numbers[1]))
        case ("c", 2), ("ncr", 2), ("choose", 2), ("binom", 2), ("binomial", 2): whole.flatMap { counting($0[0], $0[1], choose: true) }
        case ("p", 2), ("npr", 2): whole.flatMap { counting($0[0], $0[1], choose: false) }
        default: nil
        }
        if let result { listLog.info("\(written, privacy: .public) is \(result)") }
        return result
    }

    // On the number as written, not its binary value: 1.005 is stored as 1.00499..., and scaling it rounded down to 1.
    static func decimalRound(_ value: Double, places: Int) -> Double? {
        guard value.isFinite, var exact = Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, places, .plain)
        // Through the text: NSDecimalNumber's own doubleValue can land an ulp off (3.14 came back 3.1400000000000001).
        return Double(rounded.description)
    }

    private static func median(_ numbers: [Double]) -> Double {
        let sorted = numbers.sorted(), middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }

    private static func lcm(_ values: [Int]) -> Int? {
        var result = 1
        for value in values {
            guard let next = lcm(result, abs(value)) else { return nil }
            result = next
        }
        return result
    }

    private static func lcm(_ a: Int, _ b: Int) -> Int? {
        guard a != 0, b != 0 else { return 0 }
        let (product, overflow) = (a / gcd(a, b)).multipliedReportingOverflow(by: b)
        return overflow ? nil : product
    }

    // n choose r, or n permute r, exactly while it fits.
    private static func counting(_ n: Int, _ r: Int, choose: Bool) -> Double? {
        guard n >= 0, r >= 0, r <= n, n <= 170 else { return nil }
        // Dividing as it goes keeps every step a whole number of ways: C(n, k+1) = C(n, k) * (n - k) / (k + 1).
        var value = 1.0
        for k in 0..<r {
            value *= Double(n - k)
            if choose { value /= Double(k + 1) }
        }
        return value.rounded()
    }
}
