import CoreGraphics
import Foundation

// Reads handwritten arithmetic ("12+7", "3 x 4", "(2+3)/4") and works out the answer.
enum InkMath {
    struct Solution: Equatable, Sendable {
        let expression: String
        let answer: String
    }

    static func solve(_ recognized: String) -> Solution? {
        let expression = normalize(recognized)
        guard !expression.isEmpty,
              expression.contains(where: { "+-*/^".contains($0) }),
              expression.contains(where: \.isNumber) else { return nil }
        var parser = Parser(characters: Array(expression))
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else { return nil }
        return Solution(expression: expression, answer: format(value))
    }

    // Handwriting readers mix up digits and letters, and write operators several ways.
    static func normalize(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "=" || last == " " || last == "?" { trimmed.removeLast() }
        let mapped = trimmed.map { character -> String in
            switch character {
            case "×", "x", "X", "·", "•": "*"
            case "÷", ":": "/"
            case "−", "–", "—": "-"
            case "l", "I", "|", "i": "1"
            case "o", "O": "0"
            case "s", "S": "5"
            case "z", "Z": "2"
            case "b": "6"
            case "g", "q": "9"
            case ",": "."
            case " ": ""
            default: String(character)
            }
        }.joined()
        return mapped.allSatisfy({ "0123456789.+-*/^()".contains($0) }) ? mapped : ""
    }

    static func format(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-9, abs(value) < 1e15 { return String(Int64(value.rounded())) }
        var text = String(format: "%.4f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    // expression := term (("+" | "-") term)*, term := power (("*" | "/") power)*, power := unary ("^" power)?
    private struct Parser {
        let characters: [Character]
        var index = 0

        var isAtEnd: Bool { index == characters.count }

        mutating func parseExpression() -> Double? {
            guard var value = parseTerm() else { return nil }
            while let op = peek(), op == "+" || op == "-" {
                index += 1
                guard let rhs = parseTerm() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func parseTerm() -> Double? {
            guard var value = parsePower() else { return nil }
            while let op = peek(), op == "*" || op == "/" {
                index += 1
                guard let rhs = parsePower() else { return nil }
                if op == "/" {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                } else {
                    value *= rhs
                }
            }
            return value
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            guard peek() == "^" else { return base }
            index += 1
            guard let exponent = parsePower(), abs(exponent) <= 64 else { return nil }
            return pow(base, exponent)
        }

        mutating func parseUnary() -> Double? {
            if peek() == "-" {
                index += 1
                return parseUnary().map { -$0 }
            }
            if peek() == "(" {
                index += 1
                guard let value = parseExpression(), peek() == ")" else { return nil }
                index += 1
                return value
            }
            let start = index
            while let character = peek(), character.isNumber || character == "." { index += 1 }
            guard index > start else { return nil }
            return Double(String(characters[start..<index]))
        }

        func peek() -> Character? { index < characters.count ? characters[index] : nil }
    }

    // Two short level marks, one just above the other and drawn one after the other.
    static func isEqualsSign(_ first: InkGestureStrokeRecord, _ second: InkGestureStrokeRecord) -> Bool {
        let a = first.bounds, b = second.bounds
        func isBar(_ record: InkGestureStrokeRecord) -> Bool {
            let bounds = record.bounds
            return bounds.width >= 8 && bounds.width <= 90 &&
                bounds.height <= max(6, bounds.width * 0.3) &&
                record.pathLength <= bounds.width * 1.35
        }
        guard isBar(first), isBar(second), second.beganAt - first.endedAt <= 1.5 else { return false }
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let gap = abs(a.midY - b.midY)
        return overlap >= min(a.width, b.width) * 0.6 && gap >= 3 && gap <= max(24, max(a.width, b.width) * 0.9)
    }

    // The writing to the left of an "=" on the same line, read right to left until a wide gap.
    static func expressionStrokes(leftOf equals: CGRect, in content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let band = max(28, equals.width * 1.4)
        let candidates = content
            .filter { $0.bounds.maxX <= equals.minX + 6 && abs($0.bounds.midY - equals.midY) <= band }
            .sorted { $0.bounds.maxX > $1.bounds.maxX }
        var picked: [InkGestureStrokeRecord] = []
        var left = equals.minX
        for stroke in candidates {
            guard left - stroke.bounds.maxX <= max(48, band) else { break }
            picked.append(stroke)
            left = min(left, stroke.bounds.minX)
        }
        return picked
    }
}
