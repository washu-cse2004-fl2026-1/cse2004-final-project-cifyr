import CoreGraphics
import Foundation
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
        start: Date = Date()
    ) -> [PKStroke] {
        var random = SeededGenerator(seed: style.seed &+ UInt64(text.count))
        var cursor: CGFloat = 0
        var clock: TimeInterval = 0
        var strokes: [PKStroke] = []
        for character in text.lowercased() {
            guard let glyph = glyphs[character] else {
                cursor += 0.7
                continue
            }
            let scale = 1 + CGFloat.random(in: -style.jitter...style.jitter, using: &random) * 2
            for glyphStroke in glyph.strokes {
                let points = glyphStroke.map { point -> CGPoint in
                    let wobble = CGPoint(
                        x: CGFloat.random(in: -style.jitter...style.jitter, using: &random),
                        y: CGFloat.random(in: -style.jitter...style.jitter, using: &random)
                    )
                    let x = cursor + (point.x + wobble.x) * scale + point.y * style.slant
                    let y = (point.y + wobble.y) * scale
                    return CGPoint(x: origin.x + x * style.xHeight, y: origin.y - y * style.xHeight)
                }
                let stroke = timedStroke(points, startOffset: clock, pointsPerSecond: style.pointsPerSecond)
                strokes.append(pkStroke(stroke, ink: ink, width: width, start: start))
                clock += stroke.duration + style.strokeGap
            }
            cursor += glyph.advance + style.letterSpacing
        }
        return strokes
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

    static func bounds(of strokes: [PKStroke]) -> CGRect {
        strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
    }

    private static func timedStroke(_ points: [CGPoint], startOffset: TimeInterval, pointsPerSecond: CGFloat) -> TimedStroke {
        let length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        return TimedStroke(points: points, duration: max(0.03, TimeInterval(length / pointsPerSecond)), startOffset: startOffset)
    }

    private static func pkStroke(_ stroke: TimedStroke, ink: PKInk, width: CGFloat, start: Date) -> PKStroke {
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
                force: 1,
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
    private static func dotStroke(_ x: CGFloat, _ y: CGFloat) -> [CGPoint] { [p(x, y), p(x + 0.03, y - 0.03)] }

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
        "+": Glyph(advance: 0.8, strokes: [[p(0.05, 0.5), p(0.65, 0.5)], [p(0.35, 0.8), p(0.35, 0.2)]]),
        "-": Glyph(advance: 0.7, strokes: [[p(0.05, 0.5), p(0.55, 0.5)]]),
        "*": Glyph(advance: 0.7, strokes: [[p(0.05, 0.75), p(0.55, 0.25)], [p(0.55, 0.75), p(0.05, 0.25)]]),
        "/": Glyph(advance: 0.6, strokes: [[p(0.5, 1.2), p(0.05, -0.1)]]),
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
