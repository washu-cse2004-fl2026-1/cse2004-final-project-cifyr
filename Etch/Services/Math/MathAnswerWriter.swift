import OSLog
import PencilKit

private let mathAnswerLog = Logger(subsystem: "com.cadenwarren.etch", category: "math-answer")

// Writes a solver's display lines ("x^3/3 + C", "sqrt(2)/2", "[19 22]") in the synthesizer's hand. Layout is in
// x-height units with y up from the first line's baseline; the synthesizer adds slant, jitter and timing.
enum MathAnswerWriter {
    static let exponentScale: CGFloat = 0.6
    // Space between one line's lowest ink and the next line's highest, in x-heights.
    static let lineGap: CGFloat = 0.6
    static let minimumLinePitch: CGFloat = 2.6
    static let matrixRowGap: CGFloat = 0.6
    static let matrixColumnGap: CGFloat = 1.1

    // `hand` is the writer's learned hand; nil writes in the stock hand.
    static func strokes(lines: [String], origin: CGPoint, xHeight: CGFloat, ink: PKInk, width: CGFloat, hand: HandwritingHand? = nil) -> [PKStroke] {
        mathAnswerLog.debug("Writing \(lines.count) answer lines at (\(origin.x), \(origin.y)), x-height \(xHeight)\(hand == nil ? "" : " in the learned hand"): \(lines.joined(separator: " | "), privacy: .public)")
        let (marks, style, seed) = plan(lines: lines, xHeight: xHeight, hand: hand)
        let strokes = InkGestureSynthesizer.strokes(for: marks, origin: origin, style: style, seed: seed, ink: ink, width: width, start: Date(), force: hand?.force ?? 1)
        mathAnswerLog.debug("Wrote \(lines.count) answer lines as \(strokes.count) strokes")
        return strokes
    }

    // The ink's extent in page points when the first baseline starts at `origin`, padded for pen width.
    // The same pen paths strokes(lines:...) writes, for previewing the answer before it becomes ink.
    static func paths(lines: [String], origin: CGPoint, xHeight: CGFloat, hand: HandwritingHand? = nil) -> [[CGPoint]] {
        let (marks, style, seed) = plan(lines: lines, xHeight: xHeight, hand: hand)
        return InkGestureSynthesizer.paths(for: marks, origin: origin, style: style, seed: seed)
    }

    static func frame(lines: [String], origin: CGPoint, xHeight: CGFloat, hand: HandwritingHand? = nil) -> CGRect {
        let (marks, style, seed) = plan(lines: lines, xHeight: xHeight, hand: hand)
        let points = InkGestureSynthesizer.paths(for: marks, origin: origin, style: style, seed: seed).flatMap { $0 }
        guard let first = points.first else { return CGRect(origin: origin, size: .zero) }
        let bounds = points.reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        return bounds.insetBy(dx: -xHeight * 0.1, dy: -xHeight * 0.1)
    }

    static func size(lines: [String], xHeight: CGFloat, hand: HandwritingHand? = nil) -> CGSize {
        frame(lines: lines, origin: .zero, xHeight: xHeight, hand: hand).size
    }

    // MARK: Layout

    private typealias Mark = InkGestureSynthesizer.Mark

    private indirect enum Node {
        case glyph(Character)
        case space
        case superscript([Node])
        case root([Node])
    }

    // Marks laid out from a left edge at x = 0 and a baseline at y = 0.
    private struct Box {
        var marks: [Mark] = []
        var width: CGFloat = 0
        var top: CGFloat = 0
        var bottom: CGFloat = 0

        mutating func place(_ other: Box, x: CGFloat, raise: CGFloat = 0, moveSlant: Bool = false) {
            marks += other.marks.map { mark in
                var moved = mark
                moved.x += x
                moved.baseline += raise
                if moveSlant { moved.slantOrigin += raise }
                return moved
            }
            top = max(top, other.top + raise)
            bottom = min(bottom, other.bottom + raise)
            width = max(width, x + other.width)
        }
    }

    private static func plan(lines: [String], xHeight: CGFloat, hand: HandwritingHand?) -> ([Mark], InkGestureSynthesizer.Style, UInt64) {
        let style = hand?.style(xHeight: xHeight) ?? InkGestureSynthesizer.Style(xHeight: xHeight)
        let picker = HandwritingGlyphPicker(hand: hand)
        var page = Box()
        var baseline: CGFloat = 0
        var previousBottom: CGFloat?
        for block in blocks(lines) {
            let box: Box
            switch block {
            case .text(let line): box = layout(parse(line), size: 1, style: style, picker: picker)
            case .matrix(let rows, let mark): box = matrix(rows, mark: mark, style: style, picker: picker)
            }
            let top = max(box.top, 1.4)
            let bottom = min(box.bottom, 0)
            if let previousBottom {
                baseline -= max(minimumLinePitch, -previousBottom + lineGap + top)
            }
            page.place(box, x: 0, raise: baseline, moveSlant: true)
            previousBottom = bottom
        }
        let seed = style.seed &+ UInt64(lines.reduce(0) { $0 + $1.count })
        return (page.marks, style, seed)
    }

    private enum Block {
        case text(String)
        // `mark` follows the closing bracket on the last row: the solver's unsure "?".
        case matrix([[String]], mark: String?)
    }

    private static func blocks(_ lines: [String]) -> [Block] {
        var result: [Block] = []
        for line in lines {
            // "[3 4] ?" is a matrix's last row marked unsure, not a line of text after a one-row matrix.
            let suffix = " " + MathSolver.unsureMark
            let marked = line.hasSuffix(suffix) && matrixRow(String(line.dropLast(suffix.count))) != nil
            guard let cells = matrixRow(marked ? String(line.dropLast(suffix.count)) : line) else {
                result.append(.text(line))
                continue
            }
            let mark = marked ? MathSolver.unsureMark : nil
            if case .matrix(let rows, nil) = result.last {
                result[result.count - 1] = .matrix(rows + [cells], mark: mark)
            } else {
                result.append(.matrix([cells], mark: mark))
            }
        }
        return result
    }

    // "[19 22]" or "[1, -2]"; a bracket that only opens the line ("[a, b) interval") stays text.
    private static func matrixRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, trimmed.first == "[", trimmed.last == "]" else { return nil }
        let inner = trimmed.dropFirst().dropLast()
        guard !inner.contains("["), !inner.contains("]") else { return nil }
        let separators: (Character) -> Bool = inner.contains(",") ? { $0 == "," } : { $0 == " " || $0 == "\t" }
        let cells = inner.split(whereSeparator: separators).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return cells.isEmpty ? nil : cells
    }

    private static func matrix(_ rows: [[String]], mark: String?, style: InkGestureSynthesizer.Style, picker: HandwritingGlyphPicker) -> Box {
        let cells = rows.map { $0.map { layout(parse($0), size: 1, style: style, picker: picker) } }
        let columns = cells.map(\.count).max() ?? 0
        let widths = (0..<columns).map { column in cells.compactMap { $0.indices.contains(column) ? $0[column].width : nil }.max() ?? 0 }
        let bracketWidth: CGFloat = 0.3
        let firstColumn = bracketWidth + 0.45
        var starts: [CGFloat] = []
        var x = firstColumn
        for width in widths {
            starts.append(x)
            x += width + matrixColumnGap
        }
        let contentEnd = x - matrixColumnGap

        var box = Box()
        var baseline: CGFloat = 0
        var rowTop: CGFloat = 0
        for (index, row) in cells.enumerated() {
            let top = max(row.map(\.top).max() ?? 0, 1.4)
            let bottom = min(row.map(\.bottom).min() ?? 0, 0)
            if index == 0 {
                rowTop = top
            } else {
                baseline = box.bottom - matrixRowGap - top
            }
            for (column, cell) in row.enumerated() {
                // Centred in the column, the way hand-written matrices line up digits of different widths.
                box.place(cell, x: starts[column] + (widths[column] - cell.width) / 2, raise: baseline, moveSlant: true)
            }
            box.bottom = min(box.bottom, baseline + bottom)
        }
        let top = rowTop + 0.2
        let bottom = box.bottom - 0.25
        // A tall bracket leans from its middle while each row leans from its own baseline, so the top row drifts left
        // into the opening bracket and the bottom row right into the closing one. Pad each side by that drift.
        let middle = (top + bottom) / 2
        let lean = max(0, -middle) * style.slant
        box.marks = box.marks.map { mark in
            var moved = mark
            moved.x += lean
            return moved
        }
        let right = contentEnd + lean + 0.45 + max(0, middle - baseline) * style.slant
        box.marks.insert(Mark(strokes: [InkGestureSynthesizer.sharp([p(bracketWidth, top), p(0, top), p(0, bottom), p(bracketWidth, bottom)])], x: 0, slantOrigin: middle, rigid: true), at: 0)
        box.marks.append(Mark(strokes: [InkGestureSynthesizer.sharp([p(0, top), p(bracketWidth, top), p(bracketWidth, bottom), p(0, bottom)])], x: right, slantOrigin: middle, rigid: true))
        box.top = max(box.top, top)
        box.bottom = bottom
        box.width = right + bracketWidth
        if let mark {
            box.place(layout(parse(mark), size: 1, style: style, picker: picker), x: box.width + picker.wordSpace, raise: baseline,
                      moveSlant: true)
        }
        return box
    }

    private static func layout(_ nodes: [Node], size: CGFloat, style: InkGestureSynthesizer.Style, picker: HandwritingGlyphPicker) -> Box {
        var box = Box()
        var cursor: CGFloat = 0
        var lastTop: CGFloat = 1
        for node in nodes {
            switch node {
            case .space:
                cursor += picker.wordSpace * size
            case .glyph(let character):
                guard let glyph = picker.next(character) else {
                    mathAnswerLog.debug("No glyph for \(String(character), privacy: .public); leaving a gap")
                    cursor += 0.7 * size
                    continue
                }
                box.marks.append(Mark(strokes: glyph.strokes, x: cursor, baseline: glyph.baselineShift * size, size: size))
                box.top = max(box.top, glyph.top * size)
                box.bottom = min(box.bottom, glyph.bottom * size)
                box.width = cursor + glyph.advance * size
                lastTop = glyph.top * size
                cursor += (glyph.advance + style.letterSpacing) * size
            case .superscript(let inner):
                let exponent = layout(inner, size: size * exponentScale, style: style, picker: picker)
                // Sits on the shoulder of what it raises: higher after a digit or bracket than after an x.
                let raise = max(0.7 * size, lastTop - 0.55 * size)
                let x = cursor - style.letterSpacing * size * 0.5
                box.place(exponent, x: x, raise: raise)
                cursor = x + exponent.width + style.letterSpacing * size
                lastTop = exponent.top + raise
            case .root(let inner):
                let radicand = layout(inner, size: size, style: style, picker: picker)
                let bar = max(radicand.top, 1.0 * size) + 0.35 * size
                let floor = min(radicand.bottom, 0) - 0.1 * size
                let inset = 0.78 * size
                let end = inset + radicand.width + 0.3 * size
                let sign = InkGestureSynthesizer.sharp([p(0, 0.5 * size), p(0.14 * size, 0.6 * size), p(0.36 * size, floor), p(0.64 * size, bar), p(end, bar)], inset: 0.06 * size)
                box.marks.append(Mark(strokes: [sign], x: cursor, rigid: true))
                box.place(radicand, x: cursor + inset)
                box.top = max(box.top, bar)
                box.bottom = min(box.bottom, floor)
                box.width = max(box.width, cursor + end)
                lastTop = bar
                cursor += end + style.letterSpacing * size
            }
        }
        return box
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: Parsing

    private static func parse(_ text: String) -> [Node] {
        parse(Array(text)[...])
    }

    private static func parse(_ text: ArraySlice<Character>) -> [Node] {
        var nodes: [Node] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == " " {
                if case .space = nodes.last {} else { nodes.append(.space) }
                index += 1
            } else if let afterPi = standalonePi(in: text, at: index) {
                nodes.append(.glyph("π"))
                index = afterPi
            } else if starts(text, at: index, with: "sqrt("), !isLetter(text, before: index) {
                let open = index + 4
                guard let close = matchingParen(in: text, open: open) else {
                    nodes += "sqrt(".map(Node.glyph)
                    index = open + 1
                    continue
                }
                nodes.append(.root(parse(text[(open + 1)..<close])))
                index = close + 1
            } else if character == "√" {
                let (group, next) = operand(in: text, from: index + 1)
                nodes.append(.root(group))
                index = next
            } else if character == "^" {
                let (group, next) = operand(in: text, from: index + 1)
                nodes.append(.superscript(group))
                index = next
            } else {
                nodes.append(.glyph(character))
                index += 1
            }
        }
        return nodes
    }

    // What "^" or "√" applies to: a parenthesised group (parens dropped), "pi", a signed number, or one character.
    private static func operand(in text: ArraySlice<Character>, from start: Int) -> ([Node], Int) {
        guard start < text.endIndex else { return ([], start) }
        if text[start] == "(" {
            let close = matchingParen(in: text, open: start) ?? text.endIndex
            return (parse(text[(start + 1)..<close]), min(close + 1, text.endIndex))
        }
        if let afterPi = standalonePi(in: text, at: start) { return ([.glyph("π")], afterPi) }
        var end = start
        if text[end] == "-" || text[end] == "+" { end += 1 }
        let digits = end
        while end < text.endIndex, text[end].isNumber || text[end] == "." { end += 1 }
        if end == digits, end < text.endIndex, text[end] != " " { end += 1 }
        return (text[start..<end].map(Node.glyph), end)
    }

    private static func standalonePi(in text: ArraySlice<Character>, at index: Int) -> Int? {
        guard starts(text, at: index, with: "pi"), !isLetter(text, before: index) else { return nil }
        let after = index + 2
        if after < text.endIndex, text[after].isLetter { return nil }
        return after
    }

    private static func starts(_ text: ArraySlice<Character>, at index: Int, with prefix: String) -> Bool {
        let prefix = Array(prefix)
        guard index + prefix.count <= text.endIndex else { return false }
        return Array(text[index..<(index + prefix.count)]) == prefix
    }

    private static func isLetter(_ text: ArraySlice<Character>, before index: Int) -> Bool {
        index > text.startIndex && text[index - 1].isLetter
    }

    private static func matchingParen(in text: ArraySlice<Character>, open: Int) -> Int? {
        var depth = 0
        for index in open..<text.endIndex {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }
}
