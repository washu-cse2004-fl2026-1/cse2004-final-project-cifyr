import OSLog
import PencilKit

// Reads handwritten arithmetic ("12+7", "3 x 4", "(2+3)/4", a fraction stacked over a bar) and works out the answer.
enum InkMath {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "ink-math")

    struct Solution: Equatable, Sendable {
        let expression: String
        let answer: String
    }

    // What stands before an "=": a line of arithmetic (all in `numerator`), or a fraction stacked over `bar`.
    struct Expression: Sendable {
        let numerator: [InkGestureStrokeRecord]
        let bar: InkGestureStrokeRecord?
        let denominator: [InkGestureStrokeRecord]
        // The answer is written at this height, on this rect's bottom edge.
        let answerLine: CGRect

        var strokes: [InkGestureStrokeRecord] { numerator + (bar.map { [$0] } ?? []) + denominator }
        var bounds: CGRect { strokes.reduce(CGRect.null) { $0.union($1.bounds) } }

        // A small mark whose foot is above the middle of the row: an exponent, which the flat reading would run into
        // the digits beside it ("2²" as "22").
        var hasRaisedMarks: Bool {
            let heights = numerator.map(\.bounds.height).sorted()
            guard heights.count >= 2 else { return false }
            let typical = heights[heights.count / 2]
            // The row's own middle, from its full-height marks: a fraction's answer line is at its bar, and an exponent
            // would pull a plain union upward.
            let centres = numerator.filter { $0.bounds.height >= typical * 0.7 }.map(\.bounds.midY).sorted()
            guard !centres.isEmpty else { return false }
            let middle = centres[centres.count / 2]
            return numerator.contains { $0.bounds.height < typical * 0.7 && $0.bounds.height > typical * 0.2 && $0.bounds.maxY < middle - typical * 0.1 }
        }
    }

    struct Reading: Sendable {
        let raw: String
        let solution: Solution?
        // Why nothing is offered, for the log and trace.
        let outcome: String
    }

    static func solve(_ recognized: String) -> Solution? {
        let expression = normalize(recognized)
        guard expression.contains(where: { "+-*/^".contains($0) }), let value = evaluate(expression) else { return nil }
        return Solution(expression: expression, answer: format(value))
    }

    private static func evaluate(_ normalized: String) -> Double? {
        guard !normalized.isEmpty, normalized.contains(where: \.isNumber) else { return nil }
        var parser = Parser(characters: Array(normalized))
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else { return nil }
        // Past 2^53 a Double rounds the last digits ("123456789 x 987654321" came out ...264, not ...269), and under
        // 0.001 four decimals round most of it away ("1/30000" as 0): both are left to the reader's exact math.
        guard abs(value) < 9_007_199_254_740_992, value == 0 || abs(value) >= 0.001 else {
            logger.info("\(normalized, privacy: .public) is \(value), outside what four decimals of a Double write exactly")
            return nil
        }
        return value
    }

    // Handwriting readers mix up digits and letters, and write operators several ways.
    static func normalize(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "=" || last == " " || last == "?" { trimmed.removeLast() }
        // "1,000" groups thousands; any other comma between digits is a decimal comma ("2,5").
        trimmed = trimmed.replacingOccurrences(of: #"(\d),(?=\d{3}(?!\d))"#, with: "$1", options: .regularExpression)
        trimmed = groupingMixedNumbers(trimmed)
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

    // A mixed number: "2 1/2" is 2½. With the space dropped it read 21/2, so "2 1/2 + 1 3/4" was offered as 13.75.
    static func groupingMixedNumbers(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?<![\d.])(\d+)\s+(\d+)\s*/\s*(\d+)(?![\d.])"#, with: "($1+$2/$3)", options: .regularExpression)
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
    // One stroke of an "=": short, flat and straight. `zoom` is screen points per page point: zoomed in, an "=" that
    // looks 18 points wide is 6 on the page, and the writer's iPad turned hundreds of those away at a fixed 8. The
    // limits loosen only zoomed in, so an "=" is judged by its size on screen, never less than on the page.
    static func isEqualsBar(_ record: InkGestureStrokeRecord, zoom: CGFloat = 1) -> Bool {
        let bounds = record.bounds, scale = max(zoom, 1)
        return bounds.width >= 8 / scale && bounds.width <= 90 &&
            bounds.height <= max(6 / scale, bounds.width * 0.3) &&
            record.pathLength <= bounds.width * 1.35
    }

    // `justWritten`: the second bar must follow the first within a moment, as it does when an "=" is being written;
    // one circled later may have been written slowly.
    static func isEqualsSign(_ first: InkGestureStrokeRecord, _ second: InkGestureStrokeRecord, zoom: CGFloat = 1,
                             justWritten: Bool = true) -> Bool {
        let a = first.bounds, b = second.bounds, scale = max(zoom, 1)
        guard isEqualsBar(first, zoom: zoom), isEqualsBar(second, zoom: zoom),
              !justWritten || second.beganAt - first.endedAt <= 1.5 else { return false }
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let gap = abs(a.midY - b.midY)
        return overlap >= min(a.width, b.width) * 0.6 && gap >= 3 / scale && gap <= max(24 / scale, max(a.width, b.width) * 0.9)
    }

    static func expression(leftOf equals: CGRect, in content: [InkGestureStrokeRecord]) -> Expression? {
        if let fraction = fraction(leftOf: equals, in: content) { return fraction }
        let strokes = expressionStrokes(leftOf: equals, in: content)
        guard !strokes.isEmpty else { return nil }
        let bounds = strokes.reduce(CGRect.null) { $0.union($1.bounds) }
        return Expression(numerator: strokes, bar: nil, denominator: [], answerLine: bounds)
    }

    // The writing to the left of an "=" on the same line, read right to left until a wide gap.
    static func expressionStrokes(leftOf equals: CGRect, in content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let band = max(28, equals.width * 1.4)
        // Digits stand above and below the "=" by about half the band; a line written above or below only grazes this.
        let lineTop = equals.minY - band / 2, lineBottom = equals.maxY + band / 2
        let candidates = content
            .filter { $0.bounds.maxX <= equals.minX + 6 && abs($0.bounds.midY - equals.midY) <= band }
            .filter { sharesHeight($0.bounds, top: lineTop, bottom: lineBottom) }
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

    private static func sharesHeight(_ bounds: CGRect, top: CGFloat, bottom: CGFloat) -> Bool {
        // A level stroke ("-", the bar of "+") is nearly zero tall; give it some height so it can land inside the line.
        let height = max(bounds.height, 4)
        let overlap = min(bounds.midY + height / 2, bottom) - max(bounds.midY - height / 2, top)
        return overlap >= height * 0.5
    }

    // A long level stroke just left of the "=", with writing over it and under it, is a fraction bar.
    static func fraction(leftOf equals: CGRect, in content: [InkGestureStrokeRecord]) -> Expression? {
        let level = max(24, equals.height * 2)
        let bars = content.filter { record in
            let bounds = record.bounds
            return bounds.width >= max(36, equals.width * 1.5) &&
                bounds.height <= max(10, bounds.width * 0.12) &&
                record.pathLength <= bounds.width * 1.3 &&
                bounds.maxX <= equals.minX + 6 &&
                equals.minX - bounds.maxX <= max(60, equals.width * 3) &&
                abs(bounds.midY - equals.midY) <= level
        }
        guard let bar = bars.max(by: { $0.bounds.maxX < $1.bounds.maxX }) else { return nil }
        let rest = content.filter { $0.id != bar.id }
        // Ink between the bar and the "=" means the bar is part of a line, like the minus in "100 - 1 =".
        let between = rest.contains {
            $0.bounds.midX > bar.bounds.maxX && $0.bounds.maxX <= equals.minX + 6 && abs($0.bounds.midY - equals.midY) <= level
        }
        guard !between else { return nil }
        let span = bar.bounds.minX...bar.bounds.maxX
        let over = rest.filter { span.contains($0.bounds.midX) && $0.bounds.maxY <= bar.bounds.midY + 4 }
        let under = rest.filter { span.contains($0.bounds.midX) && $0.bounds.minY >= bar.bounds.midY - 4 }
        let numerator = row(of: over) { bar.bounds.minY - $0.bounds.maxY }
        let denominator = row(of: under) { $0.bounds.minY - bar.bounds.maxY }
        guard !numerator.isEmpty, !denominator.isEmpty else {
            logger.debug("A long bar sits before the =, but without writing both over and under it")
            return nil
        }
        let height = numerator.reduce(CGRect.null) { $0.union($1.bounds) }.height
        // Centered on the "=", the answer reads as the fraction's value rather than its numerator's or denominator's.
        let answerLine = CGRect(x: bar.bounds.minX, y: equals.midY - height / 2, width: bar.bounds.width, height: height)
        logger.info("Fraction before the =: \(numerator.count) strokes over a \(Int(bar.bounds.width)) pt bar, \(denominator.count) under")
        return Expression(numerator: numerator, bar: bar, denominator: denominator, answerLine: answerLine)
    }

    // The line of writing nearest the bar: strokes ending close to it, plus whatever shares their height ("+" sits high).
    private static func row(of strokes: [InkGestureStrokeRecord], gap: (InkGestureStrokeRecord) -> CGFloat) -> [InkGestureStrokeRecord] {
        let near = strokes.filter { gap($0) <= 40 }
        guard !near.isEmpty else { return [] }
        let extent = near.reduce(CGRect.null) { $0.union($1.bounds) }
        return strokes.filter { gap($0) <= 40 || sharesHeight($0.bounds, top: extent.minY, bottom: extent.maxY) }
    }

    // Strokes that share most of their width make one mark ("x", "+", a two-stroke 5); slanted digits that touch
    // overlap by under half, so they stay two.
    // A stroke that crosses one beside it is part of the same character too: the writer's 4, a hook with its stem
    // drawn down through the bar at the hook's right edge, overlaps it by a sliver.
    static func markCount(of strokes: [InkGestureStrokeRecord]) -> Int {
        var marks: [(range: ClosedRange<CGFloat>, strokes: [InkGestureStrokeRecord])] = []
        for stroke in strokes.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
            let bounds = stroke.bounds
            // An upright stroke is nearly zero wide; give it some width so it can land inside a crossbar.
            let range = (bounds.midX - max(bounds.width, 4) / 2)...(bounds.midX + max(bounds.width, 4) / 2)
            if let last = marks.last {
                let overlap = min(last.range.upperBound, range.upperBound) - max(last.range.lowerBound, range.lowerBound)
                let narrower = min(last.range.upperBound - last.range.lowerBound, range.upperBound - range.lowerBound)
                let crosses = overlap > 0 && last.strokes.contains { InkShapeRecognizer.crossings(of: stroke.points, with: $0.points) > 0 }
                if overlap >= narrower * 0.7 || crosses {
                    marks[marks.count - 1] = (min(last.range.lowerBound, range.lowerBound)...max(last.range.upperBound, range.upperBound),
                                              last.strokes + [stroke])
                    continue
                }
            }
            marks.append((range, [stroke]))
        }
        return marks.count
    }

    // Reads the expression's parts and answers only when every part is arithmetic that accounts for all its marks.
    static func read(_ expression: Expression, in drawing: PKDrawing, with recognizer: any InkGestureTextRecognizing) async -> Reading {
        let top = await recognizer.recognizedText(drawing: drawing, strokeIDs: Set(expression.numerator.map(\.id))) ?? ""
        guard let bar = expression.bar else {
            switch check(top, strokes: expression.numerator) {
            case .rejected(let why):
                return Reading(raw: top, solution: nil, outcome: why)
            case .value(let normalized, let value):
                guard normalized.contains(where: { "+-*/^".contains($0) }) else {
                    return Reading(raw: top, solution: nil, outcome: "no operator")
                }
                return Reading(raw: top, solution: Solution(expression: normalized, answer: format(value)), outcome: "answer")
            }
        }
        guard !Task.isCancelled else { return Reading(raw: top, solution: nil, outcome: "cancelled") }
        // One at a time: the recognizer holds a single drawing, so overlapping reads would mix numerator and denominator.
        let bottom = await recognizer.recognizedText(drawing: drawing, strokeIDs: Set(expression.denominator.map(\.id))) ?? ""
        let raw = "\(top) / \(bottom)"
        logger.info("Read the fraction over a \(Int(bar.bounds.width)) pt bar as \(raw, privacy: .public)")
        switch (check(top, strokes: expression.numerator), check(bottom, strokes: expression.denominator)) {
        case (.rejected(let why), _):
            return Reading(raw: raw, solution: nil, outcome: "numerator: \(why)")
        case (_, .rejected(let why)):
            return Reading(raw: raw, solution: nil, outcome: "denominator: \(why)")
        case (.value(let n, let numerator), .value(let d, let denominator)):
            guard denominator != 0, (numerator / denominator).isFinite else {
                return Reading(raw: raw, solution: nil, outcome: "denominator is zero")
            }
            return Reading(raw: raw, solution: Solution(expression: "(\(n))/(\(d))", answer: format(numerator / denominator)), outcome: "answer")
        }
    }

    // A reading with a character for every mark written; one that dropped a mark ("23 x 2" read "3x2") isn't used.
    static func accountsForMarks(_ text: String, strokes: [InkGestureStrokeRecord]) -> Bool {
        let characters = text.filter { !$0.isWhitespace }.count, marks = markCount(of: strokes)
        guard characters >= marks else {
            logger.info("Reading \(text, privacy: .public) has \(characters) characters for \(marks) written marks; not trusting it")
            return false
        }
        return true
    }

    private static func thousandsCommas(in text: String) -> Int {
        text.matches(of: /\d,\d{3}(?!\d)/).count
    }

    private enum Part {
        case value(String, Double)
        case rejected(String)
    }

    // A reading with fewer characters than the marks written has dropped one ("23 x 2" read "3x2" offered 6), and
    // a wrong answer is worse than none.
    private static func check(_ text: String, strokes: [InkGestureStrokeRecord]) -> Part {
        let normalized = normalize(text)
        guard let value = evaluate(normalized) else { return .rejected("not arithmetic") }
        let marks = markCount(of: strokes)
        guard normalized.count >= marks - thousandsCommas(in: text) else {
            logger.info("Reading \(text, privacy: .public) has \(normalized.count) characters for \(marks) written marks; not trusting it")
            return .rejected("reading has \(normalized.count) characters for \(marks) marks")
        }
        // The recognizer writes a times dot as "." ("2·3+1" as "2.3+1"): a decimal point is trusted only on the line.
        if normalized.range(of: #"\d\.\d"#, options: .regularExpression) != nil, MathSolver.dotsRaised(strokes) == true {
            logger.info("Reading \(text, privacy: .public) has a decimal point, but the dots stand halfway up like times signs")
            return .rejected("raised dot read as a decimal point")
        }
        return .value(normalized, value)
    }
}
