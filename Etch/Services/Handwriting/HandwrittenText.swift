import OSLog
import PencilKit

private let textLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwritten-text")

// Prose in the writer's hand, word-wrapped at a right margin and continued where the last phrase stopped: the ink
// dictation leaves on the page. Unlike MathAnswerWriter it reads no math ("1/2" is a slash, not a fraction).
struct HandwrittenText {
    // Baseline to baseline, in x-heights: room for ascenders, descenders and a little air.
    static let linePitch: CGFloat = 3.4

    // Where the next word goes, in page points.
    struct Cursor: Equatable {
        // Left edge every wrapped line returns to.
        var left: CGFloat
        var x: CGFloat
        var baseline: CGFloat
        // Lines wrap before this x; writing stops when a line's baseline would pass `bottom`.
        var right: CGFloat
        var bottom: CGFloat
        var xHeight: CGFloat

        var atLineStart: Bool { x <= left + 0.5 }
    }

    struct Laid {
        let marks: [InkGestureSynthesizer.Mark]
        let style: InkGestureSynthesizer.Style
        let seed: UInt64
        // Origin the marks are relative to: the first line's left edge at its baseline.
        let origin: CGPoint
        let cursor: Cursor
        // Words that didn't fit above `bottom`, in order; empty when everything was laid out.
        let leftOver: String
    }

    // Lays `text` out from `cursor`, one space after what's already there, wrapping whole words; a word longer than
    // a line breaks where the line ends.
    static func lay(_ text: String, from cursor: Cursor, hand: HandwritingHand?) -> Laid {
        let size = cursor.xHeight
        let style = hand?.style(xHeight: size) ?? InkGestureSynthesizer.Style(xHeight: size)
        let picker = HandwritingGlyphPicker(hand: hand)
        let origin = CGPoint(x: cursor.left, y: cursor.baseline)
        let limit = max((cursor.right - cursor.left) / size, 4)
        var marks: [InkGestureSynthesizer.Mark] = []
        var x = (cursor.x - cursor.left) / size
        var baseline: CGFloat = 0
        var lines = 0
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var placed = 0
        wordLoop: for word in words {
            // A long word that runs out of page partway is taken back, so leftOver holds it whole and no half of it
            // is written.
            let before = (marks: marks.count, x: x, baseline: baseline, lines: lines)
            let glyphs = word.map { character in (character, picker.next(character)) }
            let space = x > 0 ? picker.wordSpace : 0
            let width = glyphs.reduce(CGFloat(0)) { $0 + ($1.1?.advance ?? 0.7) + style.letterSpacing }
            if x > 0, x + space + width > limit {
                guard canAddLine(lines: lines + 1, cursor: cursor) else { break wordLoop }
                lines += 1
                baseline -= linePitch
                x = 0
            } else {
                x += space
            }
            for (character, glyph) in glyphs {
                let advance = (glyph?.advance ?? 0.7) + style.letterSpacing
                if x > 0, x + advance > limit, width > limit {
                    guard canAddLine(lines: lines + 1, cursor: cursor) else {
                        marks.removeSubrange(before.marks...)
                        (x, baseline, lines) = (before.x, before.baseline, before.lines)
                        break wordLoop
                    }
                    lines += 1
                    baseline -= linePitch
                    x = 0
                }
                if let glyph {
                    marks.append(InkGestureSynthesizer.Mark(strokes: glyph.strokes, x: x, baseline: baseline + glyph.baselineShift, size: 1,
                                                            slantOrigin: baseline))
                } else {
                    textLog.debug("No glyph for \(String(character), privacy: .public); leaving a gap")
                }
                x += advance
            }
            placed += 1
        }
        var next = cursor
        next.x = cursor.left + x * size
        next.baseline = cursor.baseline + CGFloat(lines) * linePitch * size
        let leftOver = words.dropFirst(placed).joined(separator: " ")
        if !leftOver.isEmpty { textLog.info("Ran out of page: \(words.count - placed) words left over") }
        let seed = style.seed &+ UInt64(text.count) &+ UInt64(max(0, cursor.baseline.rounded()))
        return Laid(marks: marks, style: style, seed: seed, origin: origin, cursor: next, leftOver: leftOver)
    }

    private static func canAddLine(lines: Int, cursor: Cursor) -> Bool {
        cursor.baseline + CGFloat(lines) * linePitch * cursor.xHeight <= cursor.bottom
    }

    static func strokes(_ laid: Laid, ink: PKInk, width: CGFloat, hand: HandwritingHand?) -> [PKStroke] {
        InkGestureSynthesizer.strokes(for: laid.marks, origin: laid.origin, style: laid.style, seed: laid.seed, ink: ink,
                                      width: width, start: Date(), force: hand?.force ?? 1)
    }

    static func paths(_ laid: Laid) -> [[CGPoint]] {
        InkGestureSynthesizer.paths(for: laid.marks, origin: laid.origin, style: laid.style, seed: laid.seed)
    }
}
