import CoreGraphics
import Foundation

// A character in the writer's style rather than a copy of one time they wrote it: their samples are averaged into one
// shape (how they write it over time, not any single instance), then drawn partway toward the stock letter so it
// stays easy to read. The stock pull is strongest with few samples and eases as more are learned.
enum HandwritingBlend {
    static let pointsPerStroke = 28
    // Share of the stock letter in the blend: half with one sample, easing to this floor with many.
    static let stockFloor: CGFloat = 0.25
    static let stockWithOneSample: CGFloat = 0.5
    // How far apart (average point distance over the letter's height) a letter and the stock one may be and still be
    // blended. Further apart they're built differently (an "n" begun at its foot, the stock's at its top), and mixing
    // point by point leaves neither: seen as a hook for the writer's "n".
    static let maximumMismatch: CGFloat = 0.22
    // Share of the samples the agreeing group must hold before the letter counts as known.
    static let minimumAgreement: CGFloat = 0.4
    static let trustedGroup = 3
    // How near the stock letter an outnumbered group must be: the writer's three N's were 0.12 from it; three arches
    // filed as "N" pass the looser `maximumMismatch`.
    static let outnumberedFit: CGFloat = 0.15

    static func stockWeight(samples: Int) -> CGFloat {
        guard samples > 1 else { return stockWithOneSample }
        return max(stockFloor, stockWithOneSample - CGFloat(samples - 1) * 0.05)
    }

    // The writer's samples averaged with the stock letter, or nil when nothing can be built without copying one
    // sample (then the caller writes the stock letter). Every stroke comes back with `pointsPerStroke` points.
    static func blended(samples: [[[CGPoint]]], stock: [[CGPoint]]?) -> [[CGPoint]]? {
        guard let consensus = consensus(samples) else { return nil }
        // Samples that mostly disagree mean the letter isn't known yet (seen: three stray humps outvoting five varied
        // real "n"s from notes); the stock letter reads better until more of the writer's own come in. Unless a group
        // of `trustedGroup` agrees and is also built like the letter: on the writer's pages Vision filed arches, V's
        // and a λ under "N", outnumbering their three real N's, and strays rarely match each other and the letter both.
        if samples.count >= 3, CGFloat(consensus.count) < CGFloat(samples.count) * minimumAgreement {
            guard consensus.count >= trustedGroup, let stock,
                  let fit = mismatch(of: consensus.shape, toStock: stock), fit <= outnumberedFit else { return nil }
            return blend(consensus.shape, toward: stock, weight: stockWeight(samples: consensus.count))
        }
        if let stock, let pulled = blend(consensus.shape, toward: stock, weight: stockWeight(samples: consensus.count)) {
            return pulled
        }
        // Alone, one sample would be a copy; two or more are already their average.
        return consensus.count >= 2 ? consensus.shape : nil
    }

    static func mean(_ samples: [[[CGPoint]]]) -> [[CGPoint]]? { consensus(samples)?.shape }

    // The largest group of samples built alike, averaged point by point after pairing and turning each stroke to
    // match, with how many went in. Samples read from notes include strays (the hump of an "m" or an "r" filed as
    // "n"); the group that agrees with the most others is the writer's letter, and strays never anchor it. Ties go to
    // the earlier sample, the more typical one (HandwritingHand.trusted sorts them).
    static func consensus(_ samples: [[[CGPoint]]]) -> (shape: [[CGPoint]], count: Int)? {
        let shapes = samples.filter { !$0.isEmpty }.map(resampled)
        guard !shapes.isEmpty else { return nil }
        func agreeing(with reference: [[CGPoint]]) -> [[[CGPoint]]] {
            shapes.compactMap { shape in
                guard shape.count == reference.count, let paired = matched(shape, to: reference),
                      mismatch(paired, reference) <= maximumMismatch else { return nil }
                return paired
            }
        }
        var best: [[[CGPoint]]] = []
        for reference in shapes {
            let group = agreeing(with: reference)
            if group.count > best.count { best = group }
        }
        guard let first = best.first else { return nil }
        var sum = first.map { $0.map { _ in CGPoint.zero } }
        for shape in best {
            for (s, stroke) in shape.enumerated() {
                for (p, point) in stroke.enumerated() { sum[s][p].x += point.x; sum[s][p].y += point.y }
            }
        }
        let n = CGFloat(best.count)
        return (sum.map { $0.map { CGPoint(x: $0.x / n, y: $0.y / n) } }, best.count)
    }

    // Average point distance between two lined-up letters, over the letter's height (at least one x-height, so a
    // flat mark like "-" isn't judged as if it were tiny).
    static func mismatch(_ a: [[CGPoint]], _ b: [[CGPoint]]) -> CGFloat {
        let ys = b.flatMap { $0 }.map(\.y)
        let height = max((ys.max() ?? 1) - (ys.min() ?? 0), 1)
        let points = CGFloat(b.reduce(0) { $0 + $1.count })
        return zip(a, b).reduce(0) { $0 + distance($1.0, $1.1) } / max(points, 1) / height
    }

    // `a` moved `weight` of the way toward `b`, after `b` is placed over `a` (same left edge, same baseline). Nil when
    // the two don't have the same number of strokes.
    static func blend(_ a: [[CGPoint]], toward b: [[CGPoint]], weight: CGFloat) -> [[CGPoint]]? {
        guard let (left, paired) = placed(b, over: a), mismatch(paired, left) <= maximumMismatch else { return nil }
        return zip(left, paired).map { mine, theirs in
            zip(mine, theirs).map { CGPoint(x: $0.x + ($1.x - $0.x) * weight, y: $0.y + ($1.y - $0.y) * weight) }
        }
    }

    // How far a letter is from the stock one placed over it; nil when their strokes don't pair up.
    static func mismatch(of shape: [[CGPoint]], toStock stock: [[CGPoint]]) -> CGFloat? {
        placed(stock, over: shape).map { mismatch($0.stock, $0.mine) }
    }

    // `stock` moved to `mine`'s left edge and paired stroke for stroke with it, both resampled.
    private static func placed(_ stock: [[CGPoint]], over mine: [[CGPoint]]) -> (mine: [[CGPoint]], stock: [[CGPoint]])? {
        let left = resampled(mine)
        guard left.count == stock.count else { return nil }
        let shift = (left.flatMap { $0 }.map(\.x).min() ?? 0) - (stock.flatMap { $0 }.map(\.x).min() ?? 0)
        let right = resampled(stock.map { $0.map { CGPoint(x: $0.x + shift, y: $0.y) } })
        return matched(right, to: left).map { (left, $0) }
    }

    // `strokes` reordered and turned so each lines up with the stroke of `reference` nearest it; nil on a mismatch.
    static func matched(_ strokes: [[CGPoint]], to reference: [[CGPoint]]) -> [[CGPoint]]? {
        guard strokes.count == reference.count else { return nil }
        var remaining = Array(strokes.indices)
        var result: [[CGPoint]] = []
        for target in reference {
            guard let best = remaining.min(by: { distance(strokes[$0], target) < distance(strokes[$1], target) }) else { return nil }
            remaining.removeAll { $0 == best }
            let stroke = strokes[best]
            result.append(distance(stroke.reversed(), target) < distance(stroke, target) ? stroke.reversed() : stroke)
        }
        return result
    }

    static func resampled(_ strokes: [[CGPoint]]) -> [[CGPoint]] {
        strokes.map { resample($0, count: pointsPerStroke) }
    }

    // Evenly spaced along the stroke's length; a dot becomes `count` copies of itself.
    static func resample(_ stroke: [CGPoint], count: Int) -> [CGPoint] {
        guard let first = stroke.first else { return [] }
        let lengths = zip(stroke, stroke.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        let total = lengths.reduce(0, +)
        guard total > 0, count > 1 else { return Array(repeating: first, count: max(count, 1)) }
        var points: [CGPoint] = []
        var segment = 0, travelled: CGFloat = 0
        for index in 0..<count {
            let target = total * CGFloat(index) / CGFloat(count - 1)
            while segment < lengths.count - 1, travelled + lengths[segment] < target {
                travelled += lengths[segment]
                segment += 1
            }
            let piece = lengths[segment]
            let t = piece > 0 ? min(max((target - travelled) / piece, 0), 1) : 0
            let a = stroke[segment], b = stroke[segment + 1]
            points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return points
    }

    private static func distance(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        zip(a, b).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
    }
}
