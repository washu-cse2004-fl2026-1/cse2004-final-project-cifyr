import PencilKit
import UIKit

// Builds Pencil-like strokes (handwriting, loops, arrows, taps) for tests, simulator runs, and the practice page art.
enum InkGestureSynthesizer {
    struct Style: Sendable {
        var xHeight: CGFloat = 22
        var slant: CGFloat = 0.12
        var jitter: CGFloat = 0.035
        var letterSpacing: CGFloat = 0.28
        var pointsPerSecond: CGFloat = 340
        var strokeGap: TimeInterval = 0.09
        var seed: UInt64 = 1

        static let neat = Style()
        static let quick = Style(xHeight: 26, slant: 0.22, jitter: 0.06, letterSpacing: 0.22, pointsPerSecond: 520, seed: 7)
        static let small = Style(xHeight: 15, slant: 0.05, jitter: 0.045, letterSpacing: 0.32, pointsPerSecond: 260, seed: 19)
        static let all: [Style] = [.neat, .quick, .small]
    }

    struct TimedStroke {
        let points: [CGPoint]
        let duration: TimeInterval
        let startOffset: TimeInterval
    }

    static func handwriting(
        _ text: String,
        origin: CGPoint,
        style: Style = .neat,
        ink: PKInk = PKInk(.pen, color: .black),
        width: CGFloat = 3,
        start: Date = Date(),
        hand: HandwritingHand? = nil
    ) -> [PKStroke] {
        if let hand {
            return handwriting(text, origin: origin, style: style, ink: ink, width: width, start: start, in: hand)
        }
        var cursor: CGFloat = 0
        var marks: [Mark] = []
        for character in text.lowercased() {
            guard let glyph = glyphs[character] else {
                cursor += 0.7
                continue
            }
            marks.append(Mark(strokes: glyph.strokes, x: cursor))
            cursor += glyph.advance + style.letterSpacing
        }
        return strokes(for: marks, origin: origin, style: style, seed: style.seed &+ UInt64(text.count), ink: ink, width: width, start: start)
    }

    // The same text in the writer's learned hand: their samples where learned, stock letters reshaped elsewhere.
    private static func handwriting(
        _ text: String,
        origin: CGPoint,
        style base: Style,
        ink: PKInk,
        width: CGFloat,
        start: Date,
        in hand: HandwritingHand
    ) -> [PKStroke] {
        let style = hand.style(xHeight: base.xHeight, seed: base.seed)
        let picker = HandwritingGlyphPicker(hand: hand)
        var cursor: CGFloat = 0
        var marks: [Mark] = []
        for character in text.lowercased() {
            guard let glyph = picker.next(character) else {
                cursor += character == " " ? picker.wordSpace : 0.7
                continue
            }
            marks.append(Mark(strokes: glyph.strokes, x: cursor, baseline: glyph.baselineShift))
            cursor += glyph.advance + style.letterSpacing
        }
        return strokes(for: marks, origin: origin, style: style, seed: style.seed &+ UInt64(text.count), ink: ink, width: width, start: start, force: hand.force)
    }

    // A shape placed in x-height units, y up from the first baseline. MathAnswerWriter lays these out; `handwriting`
    // places one per character at size 1 on baseline 0.
    struct Mark: Sendable {
        var strokes: [[CGPoint]]
        var x: CGFloat
        var baseline: CGFloat = 0
        var size: CGFloat = 1
        // The baseline the slant leans from, so a raised exponent leans with its line instead of its own baseline.
        var slantOrigin: CGFloat = 0
        // Root bars and tall brackets keep their exact length, or they'd stop short of the ink they span.
        var rigid = false
    }

    struct GlyphMetrics: Sendable, Equatable {
        let advance: CGFloat
        let bottom: CGFloat
        let top: CGFloat
    }

    // Case-sensitive, unlike `handwriting`, which lowercases everything; capitals fall back to lowercase.
    static func glyphStrokes(_ character: Character) -> [[CGPoint]]? {
        glyph(for: character)?.strokes
    }

    static func metrics(of character: Character) -> GlyphMetrics? {
        guard let glyph = glyph(for: character) else { return nil }
        let ys = glyph.strokes.flatMap { $0 }.map(\.y)
        return GlyphMetrics(advance: glyph.advance, bottom: ys.min() ?? 0, top: ys.max() ?? 0)
    }

    private static func glyph(for character: Character) -> Glyph? {
        glyphs[character] ?? character.lowercased().first.flatMap { glyphs[$0] }
    }

    // Page points for every stroke, with the hand's slant, size wobble and point jitter, in drawing order.
    static func paths(for marks: [Mark], origin: CGPoint, style: Style, seed: UInt64) -> [[CGPoint]] {
        var random = SeededGenerator(seed: seed)
        var paths: [[CGPoint]] = []
        for mark in marks {
            let wobbleScale = 1 + CGFloat.random(in: -style.jitter...style.jitter, using: &random) * 2
            let scale = mark.rigid ? 1 : wobbleScale
            for glyphStroke in mark.strokes {
                paths.append(glyphStroke.map { point -> CGPoint in
                    let wobble = CGPoint(
                        x: CGFloat.random(in: -style.jitter...style.jitter, using: &random),
                        y: CGFloat.random(in: -style.jitter...style.jitter, using: &random)
                    )
                    let x = mark.x + (point.x + wobble.x) * scale * mark.size + (point.y * mark.size + mark.baseline - mark.slantOrigin) * style.slant
                    let y = mark.baseline + (point.y + wobble.y) * scale * mark.size
                    return CGPoint(x: origin.x + x * style.xHeight, y: origin.y - y * style.xHeight)
                })
            }
        }
        return paths
    }

    static func strokes(
        for marks: [Mark],
        origin: CGPoint,
        style: Style,
        seed: UInt64,
        ink: PKInk,
        width: CGFloat,
        start: Date,
        force: CGFloat = 1
    ) -> [PKStroke] {
        var clock: TimeInterval = 0
        return paths(for: marks, origin: origin, style: style, seed: seed).map { points in
            let stroke = timedStroke(points, startOffset: clock, pointsPerSecond: style.pointsPerSecond)
            clock += stroke.duration + style.strokeGap
            return pkStroke(stroke, ink: ink, width: width, start: start, force: force)
        }
    }

    // An irregular, slightly open loop around `rect`, drawn the way a hand circles a word.
    static func loop(
        around rect: CGRect,
        padding: CGFloat = 16,
        gapFraction: CGFloat = 0.04,
        wobble: CGFloat = 0.08,
        overshoot: CGFloat = 0,
        width: CGFloat = 3,
        start: Date = Date(),
        seed: UInt64 = 3
    ) -> PKStroke {
        var random = SeededGenerator(seed: seed)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width / 2 + padding
        let ry = rect.height / 2 + padding
        let sweep = 2 * CGFloat.pi * (1 - gapFraction + overshoot)
        let count = 72
        let startAngle = -CGFloat.pi * 0.6
        let points = (0...count).map { index -> CGPoint in
            let t = CGFloat(index) / CGFloat(count)
            let angle = startAngle - sweep * t
            let radial = 1 + CGFloat.random(in: -wobble...wobble, using: &random) * 0.5 + sin(t * .pi * 3) * wobble * 0.5
            return CGPoint(x: center.x + cos(angle) * rx * radial, y: center.y + sin(angle) * ry * radial)
        }
        return pkStroke(timedStroke(points, startOffset: 0, pointsPerSecond: 700), ink: PKInk(.pen, color: .black), width: width, start: start)
    }

    static func line(from: CGPoint, to: CGPoint, start: Date = Date(), pointsPerSecond: CGFloat = 400) -> PKStroke {
        let count = max(2, Int(from.distance(to: to) / 4))
        let points = (0...count).map { index -> CGPoint in
            let t = CGFloat(index) / CGFloat(count)
            return CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        }
        return pkStroke(timedStroke(points, startOffset: 0, pointsPerSecond: pointsPerSecond), ink: PKInk(.pen, color: .black), width: 3, start: start)
    }

    // `hold` keeps the tip resting at the last point before lifting, the way a writer asks for a clean shape.
    static func polyline(_ points: [CGPoint], start: Date = Date(), pointsPerSecond: CGFloat = 420, hold: TimeInterval = 0) -> PKStroke {
        var dense: [CGPoint] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let count = max(1, Int(a.distance(to: b) / 4))
            for index in 0..<count {
                let t = CGFloat(index) / CGFloat(count)
                dense.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        if let last = points.last { dense.append(last) }
        let stroke = pkStroke(timedStroke(dense, startOffset: 0, pointsPerSecond: pointsPerSecond), ink: PKInk(.pen, color: .black), width: 3, start: start)
        guard hold > 0, let last = stroke.path.last else { return stroke }
        let resting = (1...6).map { step in
            PKStrokePoint(
                location: CGPoint(x: last.location.x + CGFloat(step % 2) * 0.6, y: last.location.y),
                timeOffset: last.timeOffset + hold * TimeInterval(step) / 6,
                size: last.size,
                opacity: last.opacity,
                force: last.force,
                azimuth: last.azimuth,
                altitude: last.altitude
            )
        }
        return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: Array(stroke.path) + resting, creationDate: stroke.path.creationDate))
    }

    static func arrow(from tail: CGPoint, to tip: CGPoint, start: Date = Date()) -> PKStroke {
        let direction: CGFloat = tip.x > tail.x ? -1 : 1
        let head = abs(tip.x - tail.x) * 0.3
        return polyline([
            tail, tip,
            CGPoint(x: tip.x + direction * head, y: tip.y - head * 0.75),
            tip,
            CGPoint(x: tip.x + direction * head, y: tip.y + head * 0.75)
        ], start: start)
    }

    static func tap(at point: CGPoint, start: Date = Date()) -> PKStroke {
        pkStroke(
            TimedStroke(points: [point, CGPoint(x: point.x + 0.6, y: point.y + 0.4)], duration: 0.04, startOffset: 0),
            ink: PKInk(.pen, color: .black),
            width: 3,
            start: start
        )
    }

    // Ink Etch wrote (answers, dictation, guides) rather than the writer: every point upright with no azimuth, and time
    // exactly proportional to distance. A finger stroke is upright too but never moves at one speed throughout.
    static func isSynthesized(_ stroke: PKStroke) -> Bool {
        let points = Array(stroke.path)
        guard points.count >= 2, let last = points.last, last.timeOffset > 0 else { return false }
        // PencilKit stores the angles a little rounded: an azimuth of 0 reads back as about -5e-5.
        guard points.allSatisfy({ abs($0.azimuth) < 1e-3 && abs($0.altitude - .pi / 2) < 1e-3 }) else { return false }
        var travelled: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) { travelled.append(travelled.last! + a.location.distance(to: b.location)) }
        guard let total = travelled.last, total > 0 else { return false }
        return zip(points, travelled).allSatisfy { point, distance in
            abs(point.timeOffset - last.timeOffset * TimeInterval(distance / total)) <= 1e-3 * last.timeOffset + 1e-4
        }
    }

    static func bounds(of strokes: [PKStroke]) -> CGRect {
        strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
    }

    private static func timedStroke(_ points: [CGPoint], startOffset: TimeInterval, pointsPerSecond: CGFloat) -> TimedStroke {
        let length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        return TimedStroke(points: points, duration: max(0.03, TimeInterval(length / pointsPerSecond)), startOffset: startOffset)
    }

    private static func pkStroke(_ stroke: TimedStroke, ink: PKInk, width: CGFloat, start: Date, force: CGFloat = 1) -> PKStroke {
        let lengths = zip(stroke.points, stroke.points.dropFirst()).map { $0.distance(to: $1) }
        let total = max(lengths.reduce(0, +), 0.001)
        var travelled: CGFloat = 0
        let controlPoints = stroke.points.enumerated().map { index, point -> PKStrokePoint in
            if index > 0 { travelled += lengths[index - 1] }
            return PKStrokePoint(
                location: point,
                timeOffset: stroke.duration * TimeInterval(travelled / total),
                size: CGSize(width: width, height: width),
                opacity: 1,
                force: force,
                azimuth: 0,
                altitude: .pi / 2
            )
        }
        let path = PKStrokePath(controlPoints: controlPoints, creationDate: start.addingTimeInterval(stroke.startOffset))
        return PKStroke(ink: ink, path: path)
    }

    // Single-line letterforms in x-height units, y up, baseline at 0.
    private struct Glyph {
        let advance: CGFloat
        let strokes: [[CGPoint]]
    }

    private static func arc(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ from: CGFloat, _ to: CGFloat) -> [CGPoint] {
        let steps = max(6, Int(abs(to - from) / 12))
        return (0...steps).map { index in
            let degrees = from + (to - from) * CGFloat(index) / CGFloat(steps)
            let radians = degrees * .pi / 180
            return CGPoint(x: cx + cos(radians) * rx, y: cy + sin(radians) * ry)
        }
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static let bowl = arc(0.42, 0.5, 0.42, 0.5, 0, 360)
    // PencilKit smooths a path through its control points, so a three-point "V" loses its vertex. A point just either
    // side of each corner holds it sharp; points along the sides would pick up jitter and wiggle.
    static func sharp(_ corners: [CGPoint], inset: CGFloat = 0.06) -> [CGPoint] {
        var points: [CGPoint] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let length = a.distance(to: b)
            let t = length > 0 ? min(inset / length, 0.3) : 0
            points += [a, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), CGPoint(x: b.x - (b.x - a.x) * t, y: b.y - (b.y - a.y) * t)]
        }
        if let last = corners.last { points.append(last) }
        return points
    }

    private static let brace: [CGPoint] = arc(0.45, 1.25, 0.2, 0.2, 90, 180) + arc(0.05, 0.82, 0.2, 0.2, 0, -90)
        + arc(0.05, 0.42, 0.2, 0.2, 90, 0) + arc(0.45, 0.0, 0.2, 0.2, 180, 270)
    private static func dotStroke(_ x: CGFloat, _ y: CGFloat) -> [CGPoint] { [p(x, y), p(x + 0.03, y - 0.03)] }
    // One full sine period from x 0.05 to 0.65, for "~" and the two strokes of "≈".
    private static func wave(_ y: CGFloat) -> [CGPoint] {
        (0...12).map { step in
            let t = CGFloat(step) / 12
            return p(0.05 + 0.6 * t, y + 0.09 * sin(t * 2 * .pi))
        }
    }

    private static let glyphs: [Character: Glyph] = [
        "a": Glyph(advance: 0.9, strokes: [arc(0.42, 0.5, 0.42, 0.5, 20, 380) + [p(0.86, 1), p(0.86, 0)]]),
        "b": Glyph(advance: 0.85, strokes: [[p(0, 1.6), p(0, 0)], arc(0.42, 0.5, 0.42, 0.5, 180, 540)]),
        "c": Glyph(advance: 0.8, strokes: [arc(0.45, 0.5, 0.45, 0.5, 45, 315)]),
        "d": Glyph(advance: 0.9, strokes: [arc(0.42, 0.5, 0.42, 0.5, 0, 360), [p(0.86, 1.6), p(0.86, 0)]]),
        "e": Glyph(advance: 0.9, strokes: [[p(0.04, 0.5), p(0.9, 0.5)] + arc(0.47, 0.5, 0.45, 0.5, 0, 320)]),
        "f": Glyph(advance: 0.6, strokes: [arc(0.55, 1.3, 0.25, 0.25, 30, 180) + [p(0.3, 0)], [p(0.05, 1), p(0.6, 1)]]),
        "g": Glyph(advance: 0.9, strokes: [bowl, [p(0.86, 1), p(0.86, -0.3)] + arc(0.46, -0.3, 0.4, 0.32, 0, -170)]),
        "h": Glyph(advance: 0.85, strokes: [[p(0, 1.6), p(0, 0)], arc(0.4, 0.6, 0.4, 0.4, 180, 0) + [p(0.8, 0)]]),
        "i": Glyph(advance: 0.25, strokes: [[p(0.1, 1), p(0.1, 0)], dotStroke(0.1, 1.38)]),
        "j": Glyph(advance: 0.5, strokes: [[p(0.4, 1)] + arc(0.15, -0.3, 0.25, 0.3, 0, -180), dotStroke(0.4, 1.38)]),
        "k": Glyph(advance: 0.8, strokes: [[p(0, 1.6), p(0, 0)], [p(0.7, 1), p(0.02, 0.42), p(0.75, 0)]]),
        "l": Glyph(advance: 0.2, strokes: [[p(0, 1.6), p(0, 0)]]),
        "m": Glyph(advance: 1.25, strokes: [
            [p(0, 1), p(0, 0)],
            arc(0.3, 0.65, 0.3, 0.35, 180, 0) + [p(0.6, 0)],
            arc(0.9, 0.65, 0.3, 0.35, 180, 0) + [p(1.2, 0)]
        ]),
        "n": Glyph(advance: 0.85, strokes: [[p(0, 1), p(0, 0)], arc(0.4, 0.6, 0.4, 0.4, 180, 0) + [p(0.8, 0)]]),
        "o": Glyph(advance: 0.9, strokes: [arc(0.44, 0.5, 0.44, 0.5, 90, 450)]),
        "p": Glyph(advance: 0.9, strokes: [[p(0, 1), p(0, -0.6)], arc(0.42, 0.5, 0.42, 0.5, 180, 540)]),
        "q": Glyph(advance: 0.9, strokes: [bowl, [p(0.86, 1), p(0.86, -0.6)]]),
        "r": Glyph(advance: 0.65, strokes: [[p(0, 1), p(0, 0)], arc(0.4, 0.55, 0.4, 0.42, 180, 60)]),
        "s": Glyph(advance: 0.75, strokes: [arc(0.38, 0.75, 0.3, 0.25, 30, 270) + arc(0.38, 0.25, 0.3, 0.25, 90, -150)]),
        "t": Glyph(advance: 0.6, strokes: [[p(0.25, 1.45), p(0.25, 0.15)] + arc(0.45, 0.15, 0.2, 0.15, 180, 300), [p(0, 1), p(0.6, 1)]]),
        "u": Glyph(advance: 0.85, strokes: [[p(0, 1)] + arc(0.4, 0.4, 0.4, 0.4, 180, 360) + [p(0.8, 1)], [p(0.8, 1), p(0.8, 0)]]),
        "v": Glyph(advance: 0.85, strokes: [[p(0, 1), p(0.4, 0), p(0.8, 1)]]),
        "w": Glyph(advance: 1.25, strokes: [[p(0, 1), p(0.3, 0), p(0.6, 0.8), p(0.9, 0), p(1.2, 1)]]),
        "x": Glyph(advance: 0.85, strokes: [[p(0, 1), p(0.8, 0)], [p(0.8, 1), p(0, 0)]]),
        "y": Glyph(advance: 0.85, strokes: [[p(0, 1), p(0.4, 0)], [p(0.8, 1), p(0.15, -0.6)]]),
        "z": Glyph(advance: 0.85, strokes: [[p(0, 1), p(0.8, 1), p(0, 0), p(0.8, 0)]]),
        "0": Glyph(advance: 0.9, strokes: [arc(0.42, 0.7, 0.4, 0.7, 90, 450)]),
        "1": Glyph(advance: 0.55, strokes: [[p(0.1, 1.1), p(0.42, 1.4), p(0.42, 0)]]),
        "2": Glyph(advance: 0.85, strokes: [arc(0.4, 1.02, 0.38, 0.38, 160, -20) + [p(0, 0), p(0.82, 0)]]),
        "3": Glyph(advance: 0.8, strokes: [arc(0.36, 1.05, 0.34, 0.35, 150, -90) + arc(0.36, 0.35, 0.38, 0.35, 90, -150)]),
        "4": Glyph(advance: 0.9, strokes: [[p(0.6, 0), p(0.6, 1.4), p(0, 0.45), p(0.85, 0.45)]]),
        "5": Glyph(advance: 0.85, strokes: [[p(0.75, 1.4), p(0.12, 1.4), p(0.06, 0.8)] + arc(0.4, 0.45, 0.42, 0.45, 130, -140)]),
        "6": Glyph(advance: 0.9, strokes: [[p(0.7, 1.4), p(0.03, 0.45)] + arc(0.44, 0.42, 0.41, 0.42, 180, 540)]),
        "7": Glyph(advance: 0.85, strokes: [[p(0, 1.4), p(0.8, 1.4), p(0.25, 0)]]),
        "8": Glyph(advance: 0.85, strokes: [arc(0.4, 1.05, 0.32, 0.33, 270, 630), arc(0.4, 0.37, 0.38, 0.37, 90, 450)]),
        "9": Glyph(advance: 0.85, strokes: [arc(0.4, 1.0, 0.38, 0.38, 0, 360) + [p(0.7, 0)]]),
        ".": Glyph(advance: 0.25, strokes: [dotStroke(0.05, 0.03)]),
        ";": Glyph(advance: 0.3, strokes: [dotStroke(0.1, 0.75), [p(0.12, 0.1), p(0.02, -0.25)]]),
        ":": Glyph(advance: 0.3, strokes: [dotStroke(0.1, 0.75), dotStroke(0.1, 0.05)]),
        "=": Glyph(advance: 0.75, strokes: [[p(0.05, 0.68), p(0.6, 0.68)], [p(0.05, 0.32), p(0.6, 0.32)]]),
        "≈": Glyph(advance: 0.75, strokes: [wave(0.7), wave(0.34)]),
        "~": Glyph(advance: 0.75, strokes: [wave(0.5)]),
        "+": Glyph(advance: 0.8, strokes: [[p(0.05, 0.5), p(0.65, 0.5)], [p(0.35, 0.8), p(0.35, 0.2)]]),
        "-": Glyph(advance: 0.7, strokes: [[p(0.05, 0.5), p(0.55, 0.5)]]),
        "*": Glyph(advance: 0.7, strokes: [[p(0.05, 0.75), p(0.55, 0.25)], [p(0.55, 0.75), p(0.05, 0.25)]]),
        "/": Glyph(advance: 0.6, strokes: [[p(0.5, 1.2), p(0.05, -0.1)]]),
        // Math answers: brackets reach a little past digit height and below the baseline, like a hand fencing a group.
        "(": Glyph(advance: 0.45, strokes: [arc(0.5, 0.62, 0.42, 0.88, 118, 242)]),
        ")": Glyph(advance: 0.45, strokes: [arc(-0.1, 0.62, 0.42, 0.88, 62, -62)]),
        "[": Glyph(advance: 0.45, strokes: [sharp([p(0.32, 1.45), p(0.05, 1.45), p(0.05, -0.2), p(0.32, -0.2)])]),
        "]": Glyph(advance: 0.45, strokes: [sharp([p(0, 1.45), p(0.27, 1.45), p(0.27, -0.2), p(0, -0.2)])]),
        "{": Glyph(advance: 0.55, strokes: [brace]),
        "}": Glyph(advance: 0.55, strokes: [brace.map { p(0.5 - $0.x, $0.y) }]),
        "|": Glyph(advance: 0.3, strokes: [[p(0.1, 1.5), p(0.1, -0.25)]]),
        ",": Glyph(advance: 0.3, strokes: [sharp([p(0.12, 0.1), p(0.13, 0.02), p(0.02, -0.25)])]),
        "'": Glyph(advance: 0.25, strokes: [[p(0.14, 1.5), p(0.06, 1.1)]]),
        "!": Glyph(advance: 0.3, strokes: [[p(0.1, 1.45), p(0.1, 0.4)], dotStroke(0.1, 0.03)]),
        // Answers in percent and degrees ("37.5%", "30°") were written with a gap where these go.
        "%": Glyph(advance: 1.0, strokes: [arc(0.22, 1.18, 0.17, 0.24, 90, 450), [p(0.9, 1.45), p(0.1, -0.05)], arc(0.78, 0.25, 0.17, 0.24, 90, 450)]),
        "°": Glyph(advance: 0.45, strokes: [arc(0.2, 1.3, 0.16, 0.16, 90, 450)]),
        // After an AI answer the device couldn't vouch for.
        "?": Glyph(advance: 0.65, strokes: [arc(0.3, 1.2, 0.27, 0.25, 160, -60) + [p(0.3, 0.75), p(0.3, 0.45)], dotStroke(0.3, 0.03)]),
        "<": Glyph(advance: 0.75, strokes: [sharp([p(0.6, 0.9), p(0.05, 0.5), p(0.6, 0.1)])]),
        ">": Glyph(advance: 0.75, strokes: [sharp([p(0.05, 0.9), p(0.6, 0.5), p(0.05, 0.1)])]),
        "√": Glyph(advance: 1.3, strokes: [sharp([p(0, 0.5), p(0.14, 0.6), p(0.36, -0.1), p(0.64, 1.3), p(1.3, 1.3)])]),
        "π": Glyph(advance: 1.0, strokes: [
            sharp([p(0, 0.82), p(0.12, 0.96), p(0.95, 0.98)]),
            sharp([p(0.28, 0.97), p(0.24, 0.35), p(0.1, 0)]),
            [p(0.68, 0.97), p(0.66, 0.15)] + arc(0.8, 0.15, 0.14, 0.15, 180, 330)
        ]),
        "∂": Glyph(advance: 0.85, strokes: [arc(0.38, 0.38, 0.34, 0.36, 20, 380) + arc(0.25, 0.75, 0.55, 0.75, 0, 110)]),
        "Σ": Glyph(advance: 0.95, strokes: [sharp([p(0.85, 1.4), p(0.05, 1.4), p(0.5, 0.7), p(0.05, 0), p(0.85, 0)])]),
        "∞": Glyph(advance: 1.2, strokes: [arc(0.3, 0.5, 0.27, 0.25, 0, 360) + arc(0.84, 0.5, 0.27, 0.25, 180, -180)]),
        "→": Glyph(advance: 1.0, strokes: [[p(0.05, 0.5), p(0.85, 0.5)], sharp([p(0.62, 0.7), p(0.88, 0.5), p(0.62, 0.3)])]),
        "θ": Glyph(advance: 0.75, strokes: [arc(0.33, 0.7, 0.3, 0.7, 90, 450), [p(0.06, 0.7), p(0.6, 0.7)]]),
        "×": Glyph(advance: 0.7, strokes: [[p(0.08, 0.8), p(0.55, 0.2)], [p(0.55, 0.8), p(0.08, 0.2)]]),
        "·": Glyph(advance: 0.35, strokes: [dotStroke(0.12, 0.5)]),
        "∫": Glyph(advance: 0.75, strokes: [arc(0.55, 1.5, 0.16, 0.16, 20, 180) + [p(0.35, -0.3)] + arc(0.19, -0.3, 0.16, 0.16, 0, -160)]),
        // Capitals stand at digit height.
        "A": Glyph(advance: 1.0, strokes: [sharp([p(0, 0), p(0.45, 1.4), p(0.9, 0)]), [p(0.18, 0.55), p(0.72, 0.55)]]),
        "B": Glyph(advance: 0.95, strokes: [
            [p(0, 1.4), p(0, 0)],
            [p(0, 1.4)] + arc(0.42, 1.05, 0.33, 0.35, 90, -90) + arc(0.45, 0.35, 0.38, 0.35, 90, -90) + [p(0, 0)]
        ]),
        "C": Glyph(advance: 1.1, strokes: [arc(0.65, 0.7, 0.62, 0.7, 50, 310)]),
        "D": Glyph(advance: 1.0, strokes: [[p(0, 1.4), p(0, 0)], [p(0, 1.4), p(0.25, 1.4)] + arc(0.25, 0.7, 0.62, 0.7, 90, -90) + [p(0, 0)]]),
        "E": Glyph(advance: 0.9, strokes: [sharp([p(0.75, 1.4), p(0, 1.4), p(0, 0), p(0.75, 0)]), [p(0, 0.72), p(0.6, 0.72)]]),
        "F": Glyph(advance: 0.85, strokes: [sharp([p(0.75, 1.4), p(0, 1.4), p(0, 0)]), [p(0, 0.72), p(0.6, 0.72)]]),
        "G": Glyph(advance: 1.3, strokes: [arc(0.65, 0.7, 0.62, 0.7, 45, 355) + [p(0.85, 0.64)]]),
        "H": Glyph(advance: 1.05, strokes: [[p(0, 1.4), p(0, 0)], [p(0.85, 1.4), p(0.85, 0)], [p(0, 0.72), p(0.85, 0.72)]]),
        "I": Glyph(advance: 0.6, strokes: [[p(0, 1.4), p(0.4, 1.4)], [p(0.2, 1.4), p(0.2, 0)], [p(0, 0), p(0.4, 0)]]),
        "J": Glyph(advance: 0.95, strokes: [[p(0.75, 1.4), p(0.75, 0.35)] + arc(0.4, 0.35, 0.35, 0.35, 0, -180)]),
        "K": Glyph(advance: 0.95, strokes: [[p(0, 1.4), p(0, 0)], sharp([p(0.8, 1.4), p(0.02, 0.6), p(0.85, 0)])]),
        "L": Glyph(advance: 0.85, strokes: [sharp([p(0, 1.4), p(0, 0), p(0.7, 0)])]),
        "M": Glyph(advance: 1.3, strokes: [sharp([p(0, 0), p(0.05, 1.4), p(0.55, 0.4), p(1.05, 1.4), p(1.1, 0)])]),
        "N": Glyph(advance: 1.05, strokes: [sharp([p(0, 0), p(0, 1.4), p(0.85, 0), p(0.85, 1.4)])]),
        "O": Glyph(advance: 1.3, strokes: [arc(0.6, 0.7, 0.6, 0.7, 90, 450)]),
        "P": Glyph(advance: 0.95, strokes: [[p(0, 1.4), p(0, 0)], [p(0, 1.4)] + arc(0.4, 1.05, 0.35, 0.35, 90, -90) + [p(0, 0.7)]]),
        "Q": Glyph(advance: 1.3, strokes: [arc(0.6, 0.7, 0.6, 0.7, 90, 450), [p(0.75, 0.3), p(1.15, -0.1)]]),
        "R": Glyph(advance: 1.0, strokes: [
            [p(0, 1.4), p(0, 0)],
            [p(0, 1.4)] + arc(0.4, 1.05, 0.35, 0.35, 90, -90) + [p(0, 0.7)],
            [p(0.35, 0.7), p(0.85, 0)]
        ]),
        "S": Glyph(advance: 0.95, strokes: [arc(0.45, 1.05, 0.38, 0.35, 30, 270) + arc(0.45, 0.35, 0.4, 0.35, 90, -150)]),
        "T": Glyph(advance: 1.0, strokes: [[p(0, 1.4), p(0.9, 1.4)], [p(0.45, 1.4), p(0.45, 0)]]),
        "U": Glyph(advance: 1.05, strokes: [[p(0, 1.4), p(0, 0.45)] + arc(0.42, 0.45, 0.42, 0.45, 180, 360) + [p(0.84, 1.4)]]),
        "V": Glyph(advance: 1.05, strokes: [sharp([p(0, 1.4), p(0.45, 0), p(0.9, 1.4)])]),
        "W": Glyph(advance: 1.45, strokes: [sharp([p(0, 1.4), p(0.3, 0), p(0.65, 1.1), p(1.0, 0), p(1.3, 1.4)])]),
        "X": Glyph(advance: 1.0, strokes: [[p(0, 1.4), p(0.85, 0)], [p(0.85, 1.4), p(0, 0)]]),
        "Y": Glyph(advance: 1.05, strokes: [[p(0, 1.4), p(0.45, 0.7)], sharp([p(0.9, 1.4), p(0.45, 0.7), p(0.45, 0)])]),
        "Z": Glyph(advance: 1.0, strokes: [sharp([p(0, 1.4), p(0.85, 1.4), p(0, 0), p(0.85, 0)])]),
    ]
}

private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
