import CoreGraphics
import Foundation

enum InkShape: Equatable, Sendable {
    case line(CGPoint, CGPoint)
    case polyline([CGPoint])
    case polygon([CGPoint])
    case ellipse(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, rotation: CGFloat)
    // A shaft from `tail` to `tip` with two barbs `head` points long folding back from the tip.
    case arrow(tail: CGPoint, tip: CGPoint, head: CGFloat)
    // A round arch: half an ellipse standing on the line from `start` to `end`, rising to `top` over that line's middle
    // ("∩", "∪", "(" at any size; a semicircle when it rises half as far as it spans). Made by InkShape.arch.
    case arc(start: CGPoint, top: CGPoint, end: CGPoint)
    // A smooth open curve through its knots, from the first to the last: a centripetal Catmull-Rom spline, which never
    // loops or cusps between knots. A held stroke that bends without corners becomes one (InkShapeRecognizer.smoothCurve).
    case curve([CGPoint])

    var name: String {
        switch self {
        case .line: "line"
        case .polyline(let points): points.count == 3 ? "angle" : "polyline"
        case .polygon(let corners): corners.count == 3 ? "triangle" : corners.count == 4 ? "rectangle" : "shape"
        case .ellipse(_, let rx, let ry, _): abs(rx - ry) < 0.5 ? "circle" : "oval"
        case .arrow: "arrow"
        case .arc: "arch"
        case .curve: "curve"
        }
    }

    var isClosed: Bool {
        switch self {
        case .polygon, .ellipse: true
        case .line, .polyline, .arrow, .arc, .curve: false
        }
    }

    var center: CGPoint {
        switch self {
        case .line(let a, let b), .arrow(let a, let b, _): CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        case .polyline(let points), .polygon(let points), .curve(let points): CGPoint(x: points.bounds.midX, y: points.bounds.midY)
        case .ellipse(let center, _, _, _): center
        case .arc(let start, let top, let end): CGPoint(x: [start, top, end].bounds.midX, y: [start, top, end].bounds.midY)
        }
    }

    // The arch on `start`-`end` rising as far from that line as `guide` does, its top over the middle; nil when it
    // hardly rises or the ends meet.
    static func arch(from start: CGPoint, toward guide: CGPoint, to end: CGPoint) -> InkShape? {
        guard let frame = archFrame(start: start, end: end) else { return nil }
        let rise = (guide.x - frame.middle.x) * frame.normal.x + (guide.y - frame.middle.y) * frame.normal.y
        guard abs(rise) >= 1 else { return nil }
        return .arc(start: start, top: CGPoint(x: frame.middle.x + frame.normal.x * rise, y: frame.middle.y + frame.normal.y * rise), end: end)
    }

    // The middle of `start`-`end`, the unit direction along it, the unit normal an arch rises along, and half its span.
    static func archFrame(start: CGPoint, end: CGPoint) -> (middle: CGPoint, along: CGPoint, normal: CGPoint, half: CGFloat)? {
        let span = start.distance(to: end)
        guard span >= 1 else { return nil }
        let along = CGPoint(x: (end.x - start.x) / span, y: (end.y - start.y) / span)
        return (CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), along, CGPoint(x: -along.y, y: along.x), span / 2)
    }

    // Where `point` sits against an arch, in its own units: -1 to 1 along the span, 0 to 1 up toward the top. On the
    // arch, x * x + y * y is 1.
    static func archCoordinates(of point: CGPoint, start: CGPoint, top: CGPoint, end: CGPoint) -> CGPoint? {
        guard let frame = archFrame(start: start, end: end) else { return nil }
        let rise = (top.x - frame.middle.x) * frame.normal.x + (top.y - frame.middle.y) * frame.normal.y
        guard abs(rise) >= 1 else { return nil }
        let dx = point.x - frame.middle.x, dy = point.y - frame.middle.y
        return CGPoint(x: (dx * frame.along.x + dy * frame.along.y) / frame.half, y: (dx * frame.normal.x + dy * frame.normal.y) / rise)
    }

    // Barbs fold back this far either side of the shaft.
    static let arrowBarbAngle: CGFloat = .pi / 6.5

    // The two barb ends of an arrow, left then right of the shaft as it points.
    static func arrowBarbs(tail: CGPoint, tip: CGPoint, head: CGFloat) -> (CGPoint, CGPoint) {
        let back = atan2(tail.y - tip.y, tail.x - tip.x)
        let barb = { (turn: CGFloat) in CGPoint(x: tip.x + cos(back + turn) * head, y: tip.y + sin(back + turn) * head) }
        return (barb(-arrowBarbAngle), barb(arrowBarbAngle))
    }

    // Four corners meeting at right angles, to within a fraction of a degree.
    static func isRectangle(_ corners: [CGPoint]) -> Bool {
        guard corners.count == 4 else { return false }
        return corners.indices.allSatisfy { index in
            let a = corners[(index + 3) % 4], b = corners[index], c = corners[(index + 1) % 4]
            let u = CGPoint(x: a.x - b.x, y: a.y - b.y), v = CGPoint(x: c.x - b.x, y: c.y - b.y)
            let lengths = hypot(u.x, u.y) * hypot(v.x, v.y)
            return lengths > 0 && abs(u.x * v.x + u.y * v.y) / lengths < 0.01
        }
    }

    // Scaled by `scale` and turned by `angle` about `pivot`.
    func scaled(_ scale: CGFloat, turnedBy angle: CGFloat, about pivot: CGPoint) -> InkShape {
        let move = { (point: CGPoint) -> CGPoint in
            let dx = (point.x - pivot.x) * scale, dy = (point.y - pivot.y) * scale
            return CGPoint(x: pivot.x + dx * cos(angle) - dy * sin(angle), y: pivot.y + dx * sin(angle) + dy * cos(angle))
        }
        switch self {
        case .line(let a, let b): return .line(move(a), move(b))
        case .polyline(let points): return .polyline(points.map(move))
        case .polygon(let corners): return .polygon(corners.map(move))
        case .ellipse(let center, let rx, let ry, let rotation):
            return .ellipse(center: move(center), radiusX: rx * scale, radiusY: ry * scale, rotation: rotation + angle)
        case .arrow(let tail, let tip, let head): return .arrow(tail: move(tail), tip: move(tip), head: head * scale)
        case .arc(let start, let top, let end): return .arc(start: move(start), top: move(top), end: move(end))
        case .curve(let knots): return .curve(knots.map(move))
        }
    }

    // Dense points along the clean shape; corners are repeated so the stroke spline keeps them sharp.
    func outline(spacing: CGFloat = 3) -> [CGPoint] {
        switch self {
        case .line(let a, let b):
            return Self.densify([a, b], spacing: spacing)
        case .polyline(let points):
            return Self.densify(points, spacing: spacing)
        case .polygon(let corners):
            return Self.densify(corners + [corners[0]], spacing: spacing)
        case .arrow(let tail, let tip, let head):
            // One stroke, as a hand draws it: along the shaft, out one barb and back, then out the other.
            let (left, right) = Self.arrowBarbs(tail: tail, tip: tip, head: head)
            return Self.densify([tail, tip, left, tip, right], spacing: spacing)
        case .arc(let start, let top, let end):
            // Evenly round with no repeated point, so InkShape.recovered tells it from a corner shape.
            guard let frame = Self.archFrame(start: start, end: end) else { return [start, end] }
            let rise = (top.x - frame.middle.x) * frame.normal.x + (top.y - frame.middle.y) * frame.normal.y
            let a = frame.half, b = abs(rise)
            let halfPerimeter = CGFloat.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot()) / 2
            // Even, so the top is one of the points.
            let count = max(12, Int(halfPerimeter / spacing) / 2 * 2)
            return (0...count).map { index in
                let angle = CGFloat.pi * CGFloat(index) / CGFloat(count)
                let x = -cos(angle) * frame.half, y = sin(angle) * rise
                return CGPoint(x: frame.middle.x + frame.along.x * x + frame.normal.x * y, y: frame.middle.y + frame.along.y * x + frame.normal.y * y)
            }
        case .curve(let knots):
            return Self.curvePoints(knots, perSpan: Self.curvePointsPerSpan(knots, spacing: spacing))
        case .ellipse(let center, let rx, let ry, let rotation):
            let count = max(36, Int(2 * .pi * max(rx, ry) / spacing))
            return (0...count).map { index in
                let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(index) / CGFloat(count)
                let x = cos(angle) * rx, y = sin(angle) * ry
                return CGPoint(x: center.x + x * cos(rotation) - y * sin(rotation), y: center.y + x * sin(rotation) + y * cos(rotation))
            }
        }
    }

    // Every span of a curve's outline gets the same number of points, so InkShape.recovered finds its knots again at a
    // fixed stride. Enough that the longest span's points are `spacing` apart; never so many that a short span's points
    // come within the 0.01 that reads as a corner (knots are at least curveKnotGap apart).
    static func curvePointsPerSpan(_ knots: [CGPoint], spacing: CGFloat) -> Int {
        let longest = zip(knots, knots.dropFirst()).map { $0.distance(to: $1) }.max() ?? 0
        return min(max(8, Int((longest * 1.25 / spacing).rounded(.up))), 200)
    }

    // The recognizer puts no two of a curve's knots closer than this.
    static let curveKnotGap: CGFloat = 3

    // `perSpan` points from each knot toward the next, then the last knot.
    static func curvePoints(_ knots: [CGPoint], perSpan: Int) -> [CGPoint] {
        guard knots.count >= 2, let first = knots.first, let last = knots.last, perSpan >= 1 else { return knots }
        // Mirrored past each end, so the curve leaves its ends heading toward the next knot.
        let before = CGPoint(x: 2 * first.x - knots[1].x, y: 2 * first.y - knots[1].y)
        let after = CGPoint(x: 2 * last.x - knots[knots.count - 2].x, y: 2 * last.y - knots[knots.count - 2].y)
        let padded = [before] + knots + [after]
        var points: [CGPoint] = []
        points.reserveCapacity((knots.count - 1) * perSpan + 1)
        for span in 0..<(knots.count - 1) {
            points.append(knots[span])
            for step in 1..<perSpan {
                points.append(catmullRom(padded[span], padded[span + 1], padded[span + 2], padded[span + 3], at: CGFloat(step) / CGFloat(perSpan)))
            }
        }
        points.append(last)
        return points
    }

    // The point `t` (0 to 1) of the way from `p1` to `p2` on a centripetal Catmull-Rom spline (Barry and Goldman's
    // pyramid), which keeps to the knots without loops or overshoot however unevenly they are spaced.
    static func catmullRom(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, at t: CGFloat) -> CGPoint {
        let t0: CGFloat = 0
        let t1 = t0 + max(p0.distance(to: p1), 1e-4).squareRoot()
        let t2 = t1 + max(p1.distance(to: p2), 1e-4).squareRoot()
        let t3 = t2 + max(p2.distance(to: p3), 1e-4).squareRoot()
        let u = t1 + (t2 - t1) * t
        func mix(_ a: CGPoint, _ b: CGPoint, _ ta: CGFloat, _ tb: CGFloat) -> CGPoint {
            let w = (u - ta) / (tb - ta)
            return CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
        }
        let a1 = mix(p0, p1, t0, t1), a2 = mix(p1, p2, t1, t2), a3 = mix(p2, p3, t2, t3)
        return mix(mix(a1, a2, t0, t2), mix(a2, a3, t1, t3), t1, t2)
    }

    private static func densify(_ corners: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        var points: [CGPoint] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let steps = max(1, Int(a.distance(to: b) / spacing))
            points.append(a)
            points.append(a)
            for step in 1..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        if let last = corners.last { points.append(last); points.append(last) }
        return points
    }
}

// Turns a held, roughly drawn stroke into a clean line, angle, triangle, rectangle, or ellipse,
// and spots scratch-outs drawn over existing ink.
enum InkShapeRecognizer {
    static let minimumSize: CGFloat = 40

    static func shape(for points: [CGPoint]) -> InkShape? {
        guard points.count >= 4, let first = points.first, let last = points.last else { return nil }
        let bounds = points.bounds
        let size = max(bounds.width, bounds.height)
        guard size >= minimumSize else { return nil }
        let length = pathLength(points)
        let chord = first.distance(to: last)

        if chord >= minimumSize, length <= chord * 1.2,
           points.allSatisfy({ distance(from: $0, toLineThrough: first, last) <= max(5, chord * 0.07) }) {
            return .line(first, InkShapeFollow.magnetized(last, from: first).point)
        }

        let isClosed = chord <= max(16, (bounds.width + bounds.height) * 0.18)
        guard isClosed else { return openShape(points, size: size) }
        guard min(bounds.width, bounds.height) >= minimumSize * 0.5 else { return nil }

        // Judged against the ellipse the stroke leans along too, so a tilted oval isn't mistaken for a corner shape.
        let fit = fittedEllipse(points)
        let spread = min(radialSpread(points, in: bounds), fit.spread)

        let corners = closedCorners(points, tolerance: size * 0.1)
        if spread > 0.075, corners.count == 3 {
            return .polygon(cleanTriangle(corners))
        }
        if spread > 0.075, corners.count == 4 {
            return .polygon(cleanQuadrilateral(corners, bounds: bounds))
        }
        guard spread <= 0.12 else { return nil }
        let tilt = abs(fit.rotation.truncatingRemainder(dividingBy: .pi / 2))
        let level = min(tilt, .pi / 2 - tilt) <= Self.levelTolerance
        // Nearly level or upright (or round, where a tilt means nothing) settles on the axes, sized by its box.
        let round = fit.radiusX / max(fit.radiusY, 1) < 1.18 && fit.radiusY / max(fit.radiusX, 1) < 1.18
        let (center, rx, ry, rotation) = level || round
            ? (CGPoint(x: bounds.midX, y: bounds.midY), bounds.width / 2, bounds.height / 2, CGFloat(0))
            : (fit.center, fit.radiusX, fit.radiusY, fit.rotation)
        let aspect = rx / ry
        if aspect > 0.85, aspect < 1.18 {
            let radius = (rx + ry) / 2
            return .ellipse(center: center, radiusX: radius, radiusY: radius, rotation: 0)
        }
        return .ellipse(center: center, radiusX: rx, radiusY: ry, rotation: rotation)
    }

    // A tilt this close to level or upright was meant to be level or upright.
    static let levelTolerance: CGFloat = .pi / 22
    // Sides or angles this close to equal, or to a right angle, were meant that way.
    static let rightAngleTolerance: CGFloat = .pi / 22
    static let equalSideTolerance: CGFloat = 0.08

    // An open stroke: a round arch (an arc); with corners an arrow (a shaft with a head drawn on in the same stroke) or a
    // polyline; bending without corners, a smooth curve.
    private static func openShape(_ points: [CGPoint], size: CGFloat) -> InkShape? {
        if let arc = roundArc(points) { return arc }
        let corners = simplify(points, tolerance: size * 0.07)
        if let arrow = arrow(corners) { return arrow }
        // More bends than this is writing or a scribble, not a figure.
        guard corners.count >= 3, corners.count <= 5 else { return nil }
        // Asked for on the iPad: held curves came out as straight pieces joined at points.
        if !hasCorner(points, size: size), let curve = smoothCurve(points, size: size) { return curve }
        return .polyline(cleanPolyline(corners))
    }

    // Whether the stroke turns sharply anywhere: at least 25 degrees within 7% of its size either side of a point, and
    // that at least three quarters of the turn within three times that reach. A curve keeps turning past the short reach;
    // a corner's legs run on straight. In the iPad's gesture trace, the angles Etch placed scored 0.83 or more (or turned
    // under 25 degrees: bowed lines) and the polylines it made of held curves 0.44 to 0.70.
    static func hasCorner(_ points: [CGPoint], size: CGFloat) -> Bool {
        let even = densified(points).resampled(count: 97)
        let step = even.pathLength / CGFloat(even.count - 1)
        guard step > 0 else { return false }
        let near = max(1, Int((size * 0.07 / step).rounded()))
        guard even.count > 2 * near else { return false }
        func turn(_ a: Int, _ b: Int, _ c: Int) -> CGFloat {
            let change = atan2(even[c].y - even[b].y, even[c].x - even[b].x) - atan2(even[b].y - even[a].y, even[b].x - even[a].x)
            return abs(atan2(sin(change), cos(change))) * 180 / .pi
        }
        return (near..<(even.count - near)).contains { index in
            let short = turn(index - near, index, index + near)
            guard short >= 25 else { return false }
            let far = min(3 * near, index, even.count - 1 - index)
            return short >= turn(index - far, index, index + far) * 0.75
        }
    }

    // The curve through as few of the stroke's points as keep it within 3% of the stroke's size (1.5 points at least) of
    // every point: its ends and middle, then wherever the stroke strays farthest from the curve so far, up to seven.
    static func smoothCurve(_ points: [CGPoint], size: CGFloat) -> InkShape? {
        let joined = densified(points)
        let path = joined.count > 160 ? joined.resampled(count: 160) : joined
        guard path.count >= 3 else { return nil }
        let tolerance = max(1.5, size * 0.03)
        let total = path.pathLength
        var travelled: CGFloat = 0
        let middle = path.indices.dropFirst().first { index in
            travelled += path[index - 1].distance(to: path[index])
            return travelled >= total / 2
        } ?? path.count / 2
        var picked = [0, min(max(middle, 1), path.count - 2), path.count - 1]
        while true {
            let knots = picked.map { path[$0] }
            let curve = InkShape.curvePoints(knots, perSpan: 16)
            let strays = path.map { point in zip(curve, curve.dropFirst()).map { point.distance(toSegment: $0, $1) }.min() ?? 0 }
            guard let worst = strays.indices.max(by: { strays[$0] < strays[$1] }), strays[worst] > tolerance, picked.count < 7,
                  // A knot right beside another adds a wiggle, not a better fit.
                  picked.allSatisfy({ path[$0].distance(to: path[worst]) >= InkShape.curveKnotGap }) else {
                return .curve(knots)
            }
            picked = (picked + [worst]).sorted()
        }
    }

    // The stroke with no two points more than `spacing` apart: sparse samples are joined by a smooth curve, as the Pencil
    // drew between them, so the bend at a sample isn't read as a corner.
    static func densified(_ points: [CGPoint], spacing: CGFloat = 3) -> [CGPoint] {
        var distinct: [CGPoint] = []
        for point in points where distinct.last.map({ $0.distance(to: point) >= 0.01 }) ?? true { distinct.append(point) }
        guard distinct.count >= 3, let first = distinct.first, let last = distinct.last else { return distinct }
        let padded = [CGPoint(x: 2 * first.x - distinct[1].x, y: 2 * first.y - distinct[1].y)] + distinct
            + [CGPoint(x: 2 * last.x - distinct[distinct.count - 2].x, y: 2 * last.y - distinct[distinct.count - 2].y)]
        var result = [first]
        for span in 0..<(distinct.count - 1) {
            let steps = max(1, Int((distinct[span].distance(to: distinct[span + 1]) / spacing).rounded(.up)))
            for step in 1..<steps {
                result.append(InkShape.catmullRom(padded[span], padded[span + 1], padded[span + 2], padded[span + 3], at: CGFloat(step) / CGFloat(steps)))
            }
            result.append(distinct[span + 1])
        }
        return result
    }

    // Asked for on the iPad: "∩" as well as "⊓". A stroke that stays close to half an ellipse standing on the line
    // between its ends, going round it once from end to end, is a round arch. A square-cornered arch strays far from
    // that half ellipse at its corners (41% of its size), so it stays a polyline, and so does a pointed "Λ".
    static func roundArc(_ points: [CGPoint]) -> InkShape? {
        guard points.count >= 6, let first = points.first, let last = points.last,
              let frame = InkShape.archFrame(start: first, end: last) else { return nil }
        let even = points.resampled(count: 48)
        // The top is where the stroke stands farthest from the line between its ends.
        let heights = even.map { ($0.x - frame.middle.x) * frame.normal.x + ($0.y - frame.middle.y) * frame.normal.y }
        guard let highest = heights.indices.max(by: { abs(heights[$0]) < abs(heights[$1]) }) else { return nil }
        let rise = heights[highest]
        guard abs(rise) >= frame.half * 0.25, abs(rise) <= frame.half * 5,
              let shape = InkShape.arch(from: first, toward: even[highest], to: last),
              case .arc(let start, let top, let end) = shape else { return nil }
        var strays: [CGFloat] = []
        var reached: CGFloat = -1
        var lean: CGFloat = 0, weight: CGFloat = 0
        for point in even {
            guard let local = InkShape.archCoordinates(of: point, start: start, top: top, end: end),
                  local.y >= -0.12, abs(local.x) <= 1.1,
                  // Round from one end to the other: no doubling back along the span.
                  local.x >= reached - 0.1 else { return nil }
            reached = max(reached, local.x)
            strays.append(abs((local.x * local.x + local.y * local.y).squareRoot() - 1))
            let height = max(local.y, 0) * max(local.y, 0)
            lean += local.x * height
            weight += height
        }
        let rms = (strays.map { $0 * $0 }.reduce(0, +) / CGFloat(strays.count)).squareRoot()
        // An arch's top is over its middle. A dome whose height leans well to one side would lose its lean as an arch, so
        // it stays a curve: the dome held on the iPad on 2026-11-18 leaned 0.17 of its half span; level domes, tremor and
        // all, lean under 0.05, and one peaking 40% of the way across leans 0.10.
        guard weight > 0, abs(lean / weight) <= 0.12 else { return nil }
        // A hand's dome is often more a parabola or a sine than an ellipse (12% off it on average, 17% at most); a "Λ"
        // strays 19% on average and 29% at its legs' middles.
        return rms <= 0.13 && (strays.max() ?? 1) <= 0.22 ? shape : nil
    }

    // tail, tip, barb, back to the tip, barb: both barbs short beside the shaft and folding back along it. A head of one
    // barb, or a closed head (tail, tip, barb, barb, tip), counts too.
    private static func arrow(_ corners: [CGPoint]) -> InkShape? {
        guard corners.count >= 3, corners.count <= 5 else { return nil }
        let tail = corners[0], tip = corners[1]
        let shaft = tail.distance(to: tip)
        guard shaft >= minimumSize else { return nil }
        let reach = max(10, shaft * 0.15)
        func foldsBack(_ barb: CGPoint, from point: CGPoint, within limit: CGFloat) -> Bool {
            let length = point.distance(to: barb)
            guard length >= 6, length <= shaft * 0.6 else { return false }
            let back = atan2(tail.y - tip.y, tail.x - tip.x), out = atan2(barb.y - point.y, barb.x - point.x)
            return abs(atan2(sin(out - back), cos(out - back))) <= limit
        }
        func side(_ barb: CGPoint) -> CGFloat { (tip.x - tail.x) * (barb.y - tail.y) - (tip.y - tail.y) * (barb.x - tail.x) }
        let barbs: [CGPoint]
        switch corners.count {
        case 3:
            // One barb alone could be an angle; only a short one folded well back reads as a head.
            guard corners[1].distance(to: corners[2]) <= shaft * 0.45, foldsBack(corners[2], from: tip, within: .pi * 0.28) else { return nil }
            barbs = [corners[2]]
        case 5 where corners[3].distance(to: tip) <= reach:
            guard foldsBack(corners[2], from: tip, within: .pi * 0.36), foldsBack(corners[4], from: corners[3], within: .pi * 0.36) else { return nil }
            barbs = [corners[2], corners[4]]
        case 5 where corners[4].distance(to: tip) <= reach:
            guard foldsBack(corners[2], from: tip, within: .pi * 0.36), foldsBack(corners[3], from: tip, within: .pi * 0.36) else { return nil }
            barbs = [corners[2], corners[3]]
        default:
            return nil
        }
        if barbs.count == 2 { guard side(barbs[0]).sign != side(barbs[1]).sign else { return nil } }
        let head = min(max(barbs.map { tip.distance(to: $0) }.reduce(0, +) / CGFloat(barbs.count), 10), shaft * 0.45)
        return .arrow(tail: tail, tip: InkShapeFollow.magnetized(tip, from: tail).point, head: head)
    }

    // Each leg settles onto a multiple of 45 degrees when it's within the magnet, and a turn near a right angle becomes
    // one; legs keep their lengths.
    private static func cleanPolyline(_ corners: [CGPoint]) -> [CGPoint] {
        guard corners.count >= 2 else { return corners }
        var result = [corners[0]]
        var previous: CGFloat?
        for (a, b) in zip(corners, corners.dropFirst()) {
            let length = a.distance(to: b)
            var heading = atan2(b.y - a.y, b.x - a.x)
            let nearest = (heading / (.pi / 4)).rounded() * (.pi / 4)
            if abs(heading - nearest) <= InkShapeFollow.magnet {
                heading = nearest
            } else if let previous {
                let turn = atan2(sin(heading - previous), cos(heading - previous))
                if abs(abs(turn) - .pi / 2) <= rightAngleTolerance { heading = previous + (turn > 0 ? .pi / 2 : -.pi / 2) }
            }
            previous = heading
            let start = result[result.count - 1]
            result.append(CGPoint(x: start.x + cos(heading) * length, y: start.y + sin(heading) * length))
        }
        return result
    }

    // A rough triangle: a side near level settles level, a corner near square becomes square, and sides near equal
    // become equal (isosceles or equilateral).
    static func cleanTriangle(_ corners: [CGPoint]) -> [CGPoint] {
        guard corners.count == 3 else { return corners }
        var t = leveled(corners)
        let angles = t.indices.map { interiorAngle(t, at: $0) }
        if let right = angles.indices.first(where: { abs(angles[$0] - .pi / 2) <= rightAngleTolerance }) {
            let r = t[right], a = t[(right + 1) % 3], b = t[(right + 2) % 3]
            // The leg nearer the axes keeps its heading; the other turns square to it.
            let (fixed, other, fixedFirst) = axisDeviation(r, a) <= axisDeviation(r, b) ? (a, b, true) : (b, a, false)
            let along = CGPoint(x: fixed.x - r.x, y: fixed.y - r.y)
            let fixedLength = hypot(along.x, along.y)
            var otherLength = r.distance(to: other)
            // A square corner between legs near equal is half a square.
            if abs(otherLength - fixedLength) <= max(otherLength, fixedLength) * equalSideTolerance { otherLength = fixedLength }
            var normal = CGPoint(x: -along.y / fixedLength, y: along.x / fixedLength)
            if (other.x - r.x) * normal.x + (other.y - r.y) * normal.y < 0 { normal = CGPoint(x: -normal.x, y: -normal.y) }
            let squared = CGPoint(x: r.x + normal.x * otherLength, y: r.y + normal.y * otherLength)
            t[(right + 1) % 3] = fixedFirst ? fixed : squared
            t[(right + 2) % 3] = fixedFirst ? squared : fixed
            return t
        }
        let sides = (0..<3).map { t[($0 + 1) % 3].distance(to: t[($0 + 2) % 3]) }  // side i faces corner i
        guard let longest = sides.max(), let shortest = sides.min(), longest > 0 else { return t }
        if (longest - shortest) / longest <= equalSideTolerance {
            // Equilateral on its most level side, the apex on the side it was drawn.
            let base = (0..<3).min { axisDeviation(t[($0 + 1) % 3], t[($0 + 2) % 3]) < axisDeviation(t[($1 + 1) % 3], t[($1 + 2) % 3]) } ?? 0
            return isoscelesApex(t, apex: base, height: nil)
        }
        for apex in 0..<3 {
            let legA = sides[(apex + 1) % 3], legB = sides[(apex + 2) % 3]
            if abs(legA - legB) / max(legA, legB) <= equalSideTolerance { return isoscelesApex(t, apex: apex, height: 0) }
        }
        return t
    }

    // Moves corner `apex` onto the perpendicular bisector of the side facing it. `height` 0 keeps its distance from that
    // side; nil makes the triangle equilateral.
    private static func isoscelesApex(_ t: [CGPoint], apex: Int, height: CGFloat?) -> [CGPoint] {
        let a = t[(apex + 1) % 3], b = t[(apex + 2) % 3], p = t[apex]
        let base = a.distance(to: b)
        guard base > 0 else { return t }
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        var normal = CGPoint(x: -(b.y - a.y) / base, y: (b.x - a.x) / base)
        let drawn = (p.x - mid.x) * normal.x + (p.y - mid.y) * normal.y
        if drawn < 0 { normal = CGPoint(x: -normal.x, y: -normal.y) }
        let rise = height == nil ? base * 3.squareRoot() / 2 : abs(drawn)
        var result = t
        result[apex] = CGPoint(x: mid.x + normal.x * rise, y: mid.y + normal.y * rise)
        return result
    }

    // Turned about its middle so its side nearest level or upright is exactly so, when that side is within the tolerance.
    private static func leveled(_ corners: [CGPoint]) -> [CGPoint] {
        let sides = corners.indices.map { (corners[$0], corners[($0 + 1) % corners.count]) }
        guard let closest = sides.min(by: { axisDeviation($0.0, $0.1) < axisDeviation($1.0, $1.1) }) else { return corners }
        let heading = atan2(closest.1.y - closest.0.y, closest.1.x - closest.0.x)
        let nearest = (heading / (.pi / 2)).rounded() * (.pi / 2)
        let turn = nearest - heading
        guard abs(turn) <= levelTolerance, turn != 0 else { return corners }
        let pivot = CGPoint(x: corners.map(\.x).reduce(0, +) / CGFloat(corners.count), y: corners.map(\.y).reduce(0, +) / CGFloat(corners.count))
        return corners.map { point in
            let dx = point.x - pivot.x, dy = point.y - pivot.y
            return CGPoint(x: pivot.x + dx * cos(turn) - dy * sin(turn), y: pivot.y + dx * sin(turn) + dy * cos(turn))
        }
    }

    // How far a side's heading is from level or upright, in radians.
    private static func axisDeviation(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let heading = abs(atan2(b.y - a.y, b.x - a.x)).truncatingRemainder(dividingBy: .pi / 2)
        return min(heading, .pi / 2 - heading)
    }

    private static func interiorAngle(_ corners: [CGPoint], at index: Int) -> CGFloat {
        let count = corners.count
        let p = corners[index], a = corners[(index + count - 1) % count], b = corners[(index + 1) % count]
        let u = atan2(a.y - p.y, a.x - p.x), v = atan2(b.y - p.y, b.x - p.x)
        return abs(atan2(sin(u - v), cos(u - v)))
    }

    // A rough four-sided shape: square corners make a rectangle (level when it's nearly level, a square when its sides
    // are near equal); two pairs of near parallel sides make a parallelogram. Anything else keeps its corners.
    private static func cleanQuadrilateral(_ corners: [CGPoint], bounds: CGRect) -> [CGPoint] {
        let squaredUp = squared(corners, bounds: bounds)
        guard squaredUp == corners else { return squaredUp }
        let angles = corners.indices.map { interiorAngle(corners, at: $0) }
        if angles.allSatisfy({ abs($0 - .pi / 2) <= .pi / 15 }) {
            // The tilt every side agrees on: headings folded onto a quarter turn and averaged as vectors.
            let headings = corners.indices.map { atan2(corners[($0 + 1) % 4].y - corners[$0].y, corners[($0 + 1) % 4].x - corners[$0].x) }
            var tilt = atan2(headings.map { sin($0 * 4) }.reduce(0, +), headings.map { cos($0 * 4) }.reduce(0, +)) / 4
            if abs(tilt) <= levelTolerance { tilt = 0 }
            let u = CGPoint(x: cos(tilt), y: sin(tilt)), v = CGPoint(x: -sin(tilt), y: cos(tilt))
            let along = corners.map { $0.x * u.x + $0.y * u.y }, across = corners.map { $0.x * v.x + $0.y * v.y }
            var (minU, maxU, minV, maxV) = (along.min()!, along.max()!, across.min()!, across.max()!)
            if abs((maxU - minU) - (maxV - minV)) <= max(maxU - minU, maxV - minV) * 0.1 {
                let side = ((maxU - minU) + (maxV - minV)) / 2
                let midU = (minU + maxU) / 2, midV = (minV + maxV) / 2
                (minU, maxU, minV, maxV) = (midU - side / 2, midU + side / 2, midV - side / 2, midV + side / 2)
            }
            let point = { (a: CGFloat, b: CGFloat) in CGPoint(x: u.x * a + v.x * b, y: u.y * a + v.y * b) }
            let rect = [point(minU, minV), point(maxU, minV), point(maxU, maxV), point(minU, maxV)]
            // In the order and from the corner it was drawn, so the outline runs the way the hand did.
            let start = rect.indices.min { rect[$0].distance(to: corners[0]) < rect[$1].distance(to: corners[0]) } ?? 0
            let rotated = Array(rect[start...] + rect[..<start])
            let clockwise = cross(corners) > 0
            return (cross(rotated) > 0) == clockwise ? rotated : [rotated[0]] + rotated.dropFirst().reversed()
        }
        let parallel = { (a: Int, b: Int) -> Bool in
            let h1 = atan2(corners[(a + 1) % 4].y - corners[a].y, corners[(a + 1) % 4].x - corners[a].x)
            let h2 = atan2(corners[(b + 1) % 4].y - corners[b].y, corners[(b + 1) % 4].x - corners[b].x)
            let gap = abs(atan2(sin(h1 - h2), cos(h1 - h2)))
            return min(gap, .pi - gap) <= .pi / 22
        }
        if parallel(0, 2), parallel(1, 3) {
            // Diagonals of a parallelogram halve each other: keep both, centered on their shared middle.
            let middle = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
            let a = CGPoint(x: (corners[2].x - corners[0].x) / 2, y: (corners[2].y - corners[0].y) / 2)
            let b = CGPoint(x: (corners[3].x - corners[1].x) / 2, y: (corners[3].y - corners[1].y) / 2)
            return [
                CGPoint(x: middle.x - a.x, y: middle.y - a.y), CGPoint(x: middle.x - b.x, y: middle.y - b.y),
                CGPoint(x: middle.x + a.x, y: middle.y + a.y), CGPoint(x: middle.x + b.x, y: middle.y + b.y)
            ]
        }
        return corners
    }

    // Twice the signed area: which way round the corners run.
    private static func cross(_ corners: [CGPoint]) -> CGFloat {
        corners.indices.reduce(0) { sum, index in
            let a = corners[index], b = corners[(index + 1) % corners.count]
            return sum + a.x * b.y - b.x * a.y
        }
    }

    // The ellipse the stroke leans along: its tilt from the spread of its points, its size from how far they reach
    // along and across that tilt, and how far they stray from it as a share of its radius.
    static func fittedEllipse(_ points: [CGPoint]) -> (center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, rotation: CGFloat, spread: CGFloat) {
        // Evenly spaced, so a slow, dense stretch of the stroke doesn't pull the tilt toward itself.
        let even = points.resampled(count: 96)
        let count = CGFloat(even.count)
        let mean = CGPoint(x: even.map(\.x).reduce(0, +) / count, y: even.map(\.y).reduce(0, +) / count)
        var sxx: CGFloat = 0, syy: CGFloat = 0, sxy: CGFloat = 0
        for point in even {
            let dx = point.x - mean.x, dy = point.y - mean.y
            sxx += dx * dx; syy += dy * dy; sxy += dx * dy
        }
        let rotation = 0.5 * atan2(2 * sxy, sxx - syy)
        let u = CGPoint(x: cos(rotation), y: sin(rotation)), v = CGPoint(x: -sin(rotation), y: cos(rotation))
        let along = even.map { ($0.x - mean.x) * u.x + ($0.y - mean.y) * u.y }
        let across = even.map { ($0.x - mean.x) * v.x + ($0.y - mean.y) * v.y }
        let (minU, maxU, minV, maxV) = (along.min() ?? 0, along.max() ?? 0, across.min() ?? 0, across.max() ?? 0)
        let rx = max((maxU - minU) / 2, 1), ry = max((maxV - minV) / 2, 1)
        let midU = (minU + maxU) / 2, midV = (minV + maxV) / 2
        let center = CGPoint(x: mean.x + u.x * midU + v.x * midV, y: mean.y + u.y * midU + v.y * midV)
        let radii = zip(along, across).map { a, b -> CGFloat in
            let x = (a - midU) / rx, y = (b - midV) / ry
            return (x * x + y * y).squareRoot()
        }
        let average = radii.reduce(0, +) / count
        let spread = (radii.map { ($0 - average) * ($0 - average) }.reduce(0, +) / count).squareRoot()
        return (center, rx, ry, rotation, spread)
    }

    // A quick back-and-forth stroke: long for its size and reversing direction many times. A path that winds around
    // its middle (a tight double loop around a word) reverses as often, but it circles ink instead of crossing it out.
    static func isScribble(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8 else { return false }
        let bounds = points.bounds
        let size = max(bounds.width, bounds.height)
        guard size >= 36, pathLength(points) >= size * 2.6 else { return false }
        guard max(reversals(points, along: \.x), reversals(points, along: \.y)) >= 4 else { return false }
        return abs(InkGestureEnclosureRecognizer.sweep(points)) < 300
    }

    // Many tight passes back and forth, like ////: a deliberate scratch-out that needs no hold. A quick zigzag
    // (shading, a few passes) still needs the hold.
    static func isDenseScribble(_ points: [CGPoint]) -> Bool {
        guard let (passes, amplitude, advance) = scribblePasses(points), passes >= 9, amplitude >= 28 else { return false }
        return advance / CGFloat(passes) <= amplitude * 0.33
    }

    // A scribble's passes along its dominant axis, how far each reaches, and how far the scribble travels across them.
    private static func scribblePasses(_ points: [CGPoint]) -> (passes: Int, amplitude: CGFloat, advance: CGFloat)? {
        guard isScribble(points) else { return nil }
        let bounds = points.bounds
        let alongX = reversals(points, along: \.x), alongY = reversals(points, along: \.y)
        return alongY >= alongX
            ? (alongY + 1, bounds.height, bounds.width)
            : (alongX + 1, bounds.width, bounds.height)
    }

    // Loops piled on top of each other over a word or letter, the way most scratch-outs on the iPad are drawn. Cursive
    // loops ("ee", "ll") travel along the line, so they are short for their size; stacked loops are not.
    static func isLoopScratch(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8 else { return false }
        let bounds = points.bounds
        let size = max(bounds.width, bounds.height)
        guard size >= 22, pathLength(points) >= size * 4.5 else { return false }
        return abs(turning(points)) >= 540
    }

    // What lifting the Pencil would erase. `points` are in page points; `hand` is the same stroke at the tuned zoom.
    // Without a hold only an unmistakable scratch erases: dense, or a quick wiggle (`quick`, see isQuickWiggle). A held
    // zigzag needs less. How close a pass must come to ink is the hand's precision, so zoomed in the ink is measured at
    // the tuned zoom too: at 4.69x on the iPad, reaches in page points took the letters beside a small scratched-out one.
    static func scratchOut(_ points: [CGPoint], hand: [CGPoint], held: Bool, quick: Bool = false, content: [InkGestureStrokeRecord]) -> Set<UUID> {
        let scale = points.pathLength > 0 ? hand.pathLength / points.pathLength : 1
        let zoomedIn = scale > 1.001
        let scribble = zoomedIn ? hand : points
        let ink = !zoomedIn ? content : content.map { record in
            InkGestureStrokeRecord(id: record.id, points: record.points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) },
                                   beganAt: record.beganAt, endedAt: record.endedAt)
        }
        if isLoopScratch(hand) {
            let covered = loopedOut(by: scribble, content: ink)
            if !covered.isEmpty { return covered }
        }
        guard isDenseScribble(hand) || (held && isScribble(hand)) || (quick && isScribble(hand)) else { return [] }
        return scratchedOut(by: scribble, content: ink, minimumCrossings: held ? 2 : 3)
    }

    // Asked for on the iPad: a fast wiggle of about half a second erases without the hold. Six or more passes back and
    // forth across a word, at nine or more a second, no longer than 0.9 s. A few-pass zigzag stays shading. Quick
    // cursive passes this too, but it runs beside ink rather than over it: scratchOut asks for three crossings of ink
    // that fills the wiggle or that it runs right across.
    static func isQuickWiggle(_ points: [CGPoint], duration: TimeInterval) -> Bool {
        guard duration > 0, duration <= 0.9, let (passes, amplitude, advance) = scribblePasses(points),
              passes >= 6, amplitude >= 24, advance / CGFloat(passes) <= amplitude * 0.5 else { return false }
        return Double(passes) / duration >= 9
    }

    // Handwriting scribbles too: a cursive "mum" reverses a dozen times and is several times longer than it is wide.
    // So a scratch-out must lie over ink that mostly fills it; a word written beside a dot or the end of another word
    // erases nothing. Writing beside ink crosses it once at most (a joining stroke, a t-bar), so a scratch must cross
    // what it covers at least `minimumCrossings` times.
    static func scratchedOut(by scribble: [CGPoint], content: [InkGestureStrokeRecord], minimumCrossings: Int = 2) -> Set<UUID> {
        let covered = coveredInk(by: scribble, content: content)
        guard !covered.isEmpty else { return [] }
        let contacts = covered.reduce(0) { $0 + contacts(of: scribble, with: $1.points) }
        guard contacts >= minimumCrossings else { return [] }
        let area = scribble.bounds
        let coveredBounds = covered.reduce(CGRect.null) { $0.union($1.bounds) }
        let overlap = coveredBounds.intersection(area)
        let fills = !overlap.isNull && overlap.width * overlap.height >= area.width * area.height * 0.4
        guard fills || runsAcross(covered, bounds: coveredBounds, scribble: scribble) else { return [] }
        return Set(covered.map(\.id))
    }

    // Loops that circle a word without crossing it are a selection; loops that cross it pass after pass, or pass over
    // nearly all of it (a "+" inside a few turns), scratch it out.
    static func loopedOut(by loops: [CGPoint], content: [InkGestureStrokeRecord]) -> Set<UUID> {
        let covered = coveredInk(by: loops, content: content)
        guard !covered.isEmpty else { return [] }
        let crossings = covered.map { crossings(of: loops, with: $0.points) }
        let total = crossings.reduce(0, +)
        let crossedShare = CGFloat(crossings.filter { $0 > 0 }.count) / CGFloat(covered.count)
        let inkPoints = covered.flatMap(\.points)
        let near = CGFloat(inkPoints.filter { point in loops.contains { $0.distance(to: point) <= 10 } }.count) / CGFloat(max(inkPoints.count, 1))
        let crossesIt = total >= 3 && crossedShare >= 0.5
        let sitsOnIt = near >= 0.8 && total >= 1
        guard (near >= 0.6 || !scratchedOut(by: loops, content: covered, minimumCrossings: 0).isEmpty), crossesIt || sitsOnIt else {
            return []
        }
        return Set(covered.map(\.id))
    }

    private static func coveredInk(by scribble: [CGPoint], content: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let scribbled = strokesScribbled(by: scribble, content: content)
        // Shading inside a drawn outline runs over the outline too, but it fills the shape instead of crossing it out.
        return content.filter { scribbled.contains($0.id) && !isShaded($0, by: scribble) }
    }

    // How many times a scribble goes over a stroke: crossings, or for passes running along it (a zigzag up and down an
    // "l") the passes that touch it. A word written beside ink touches it with a pass or two, so one touch doesn't count.
    static func contacts(of scribble: [CGPoint], with stroke: [CGPoint]) -> Int {
        max(crossings(of: scribble, with: stroke), touchingPasses(of: scribble, with: stroke) - 1)
    }

    // The scribble's passes (pieces between reversals along its long axis) that come within 5 points of the stroke.
    static func touchingPasses(of scribble: [CGPoint], with stroke: [CGPoint]) -> Int {
        guard let first = scribble.first, !stroke.isEmpty else { return 0 }
        let reach = stroke.bounds.insetBy(dx: -5, dy: -5)
        let vertical = scribble.bounds.height >= scribble.bounds.width
        func along(_ point: CGPoint) -> CGFloat { vertical ? point.y : point.x }
        func touches(_ point: CGPoint) -> Bool {
            stroke.count == 1
                ? point.distance(to: stroke[0]) <= 5
                : zip(stroke, stroke.dropFirst()).contains { point.distance(toSegment: $0, $1) <= 5 }
        }
        var count = 0
        var touching = false
        var direction: CGFloat = 0
        var anchor = along(first)
        for point in scribble {
            let delta = along(point) - anchor
            if abs(delta) >= 6 {
                if direction != 0, delta.sign != direction.sign { touching = false }
                direction = delta
                anchor = along(point)
            }
            guard !touching, reach.contains(point), touches(point) else { continue }
            touching = true
            count += 1
        }
        return count
    }

    // Times the scribble's path crosses a stroke's path.
    static func crossings(of scribble: [CGPoint], with stroke: [CGPoint]) -> Int {
        guard stroke.count >= 2, scribble.count >= 2 else { return 0 }
        let reach = stroke.bounds.insetBy(dx: -2, dy: -2)
        var count = 0
        for (a, b) in zip(scribble, scribble.dropFirst()) {
            guard max(a.x, b.x) >= reach.minX, min(a.x, b.x) <= reach.maxX,
                  max(a.y, b.y) >= reach.minY, min(a.y, b.y) <= reach.maxY else { continue }
            for (c, d) in zip(stroke, stroke.dropFirst()) where segmentsCross(a, b, c, d) {
                count += 1
            }
        }
        return count
    }

    private static func segmentsCross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        return (side(c, d, a) > 0) != (side(c, d, b) > 0) && (side(a, b, c) > 0) != (side(a, b, d) > 0)
    }

    // Degrees the heading turns along the path. Steps under 2 points are skipped; there Pencil jitter sets the heading.
    static func turning(_ points: [CGPoint]) -> CGFloat {
        guard var last = points.first else { return 0 }
        var total: CGFloat = 0
        var heading: CGFloat?
        for point in points.dropFirst() where point.distance(to: last) >= 2 {
            let next = atan2(point.y - last.y, point.x - last.x)
            last = point
            if let heading {
                var step = next - heading
                if step > .pi { step -= 2 * .pi } else if step < -.pi { step += 2 * .pi }
                total += step
            }
            heading = next
        }
        return total * 180 / .pi
    }

    // A line or small letter fills little of the scribble's box: it's scratched out when the scribble keeps running
    // over it and past both sides of its narrow direction, which writing resting on a short line never does.
    private static func runsAcross(_ covered: [InkGestureStrokeRecord], bounds: CGRect, scribble: [CGPoint]) -> Bool {
        guard !scribble.isEmpty else { return false }
        let reaches = covered.map { $0.bounds.insetBy(dx: -14, dy: -14) }
        let over = scribble.filter { point in
            covered.indices.contains { index in
                reaches[index].contains(point) && covered[index].points.contains { $0.distance(to: point) <= 14 }
            }
        }.count
        guard CGFloat(over) >= CGFloat(scribble.count) * 0.4 else { return false }
        let area = scribble.bounds
        return bounds.width <= bounds.height
            ? area.minX <= bounds.minX - 4 && area.maxX >= bounds.maxX + 4
            : area.minY <= bounds.minY - 4 && area.maxY >= bounds.maxY + 4
    }

    // The scribble fills in a closed outline it runs over, so it's shading to keep, never a scratch to take away.
    static func isShading(_ scribble: [CGPoint], content: [InkGestureStrokeRecord]) -> Bool {
        let scribbled = strokesScribbled(by: scribble, content: content)
        return content.contains { scribbled.contains($0.id) && isShaded($0, by: scribble) }
    }

    // A closed outline with most of the scribble inside it.
    private static func isShaded(_ outline: InkGestureStrokeRecord, by scribble: [CGPoint]) -> Bool {
        let points = outline.points
        guard points.count >= 6, let first = points.first, let last = points.last, !scribble.isEmpty else { return false }
        let bounds = outline.bounds
        guard first.distance(to: last) <= max(16, min(bounds.width, bounds.height) * 0.3) else { return false }
        let inside = scribble.filter { contains(points, $0) }.count
        return CGFloat(inside) >= CGFloat(scribble.count) * 0.75
    }

    private static func contains(_ polygon: [CGPoint], _ point: CGPoint) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y), point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    // A scratch over empty paper that takes itself away: many passes packed tighter than handwriting, whose arches
    // (the humps of "m", "n", "u") advance about a fifth to a half of their height per pass.
    static func isSelfErasingScratch(_ points: [CGPoint]) -> Bool {
        guard let (passes, amplitude, advance) = scribblePasses(points) else { return false }
        return passes >= 9 && amplitude >= 28 && advance / CGFloat(passes) <= amplitude * 0.15
    }

    // Strokes mostly inside the scratch-out that the scribble actually passes over.
    static func strokesScribbled(by scribble: [CGPoint], content: [InkGestureStrokeRecord]) -> Set<UUID> {
        let area = scribble.bounds.insetBy(dx: -8, dy: -8)
        return Set(content.filter { stroke in
            guard stroke.bounds.intersects(area), !stroke.points.isEmpty else { return false }
            let inside = stroke.points.filter { area.contains($0) }.count
            guard CGFloat(inside) / CGFloat(stroke.points.count) >= 0.5 else { return false }
            // Only scribble points within reach of the stroke's bounds can pass over it; the rest needn't be compared.
            let reach = stroke.bounds.insetBy(dx: -14, dy: -14)
            let near = scribble.filter { reach.contains($0) }
            return stroke.points.contains { point in near.contains { $0.distance(to: point) <= 14 } }
        }.map(\.id))
    }

    // A tick: a short leg down and to the right to its lowest point, then a longer, steeper leg up and to the right,
    // both roughly straight. A "v" has legs alike; a "√" runs on along its top. Points are page points; `scale` is the
    // zoom (screen points per page point), which only the smallest-mark limits use: the size of what's written on the
    // page doesn't change when the iPad zooms, and on the iPad it changed between ticking a box and tapping it.
    static func isCheckMark(_ points: [CGPoint], scale: CGFloat = 1) -> Bool {
        guard points.count >= 3, let first = points.first, let last = points.last else { return false }
        let size = max(points.bounds.width, points.bounds.height)
        let slack = 4 / scale
        // No upper bound: a tick only counts in a box (isCheckBox), which holds it to four times the box's size.
        guard size * scale >= 10, let lowest = points.indices.max(by: { points[$0].y < points[$1].y }) else { return false }
        let vertex = points[lowest]
        let down = Array(points[...lowest]), up = Array(points[lowest...])
        let shortLeg = first.distance(to: vertex), longLeg = vertex.distance(to: last)
        guard first.x < vertex.x, vertex.x < last.x,
              vertex.y - first.y >= size * 0.15, vertex.y - last.y >= size * 0.5, last.y <= first.y + size * 0.1,
              shortLeg >= size * 0.15, longLeg >= shortLeg * 1.2 else { return false }
        return down.pathLength <= shortLeg * 1.35 + slack && up.pathLength <= longLeg * 1.25 + slack
    }

    // Largest box, in page points: the iPad's boxes were 15 to 43.
    static let checkBoxLimit: CGFloat = 120

    // A small box (or ring) drawn in one stroke, with the tick begun in or just above it and bottoming out inside it.
    // The upstroke goes wherever the hand flicks it: on the iPad it swung 2.6 box-heights up and past the right side.
    // Page points, with `scale` as for isCheckMark.
    static func isCheckBox(_ box: InkGestureStrokeRecord, holding tick: [CGPoint], scale: CGFloat = 1) -> Bool {
        let bounds = box.bounds
        let small = min(bounds.width, bounds.height), large = max(bounds.width, bounds.height)
        guard small * scale >= 10, large <= checkBoxLimit, large / small <= 1.8,
              let first = box.points.first, let last = box.points.last, first.distance(to: last) <= max(8 / scale, small * 0.35),
              box.pathLength >= (bounds.width + bounds.height) * 1.6,
              let vertex = tick.max(by: { $0.y < $1.y }), bounds.insetBy(dx: -4 / scale, dy: -6 / scale).contains(vertex),
              let start = tick.first, tick.bounds.height <= bounds.height * 4, tick.bounds.width <= bounds.width * 4 else { return false }
        let entry = bounds.insetBy(dx: -small * 0.3, dy: 0).union(bounds.offsetBy(dx: 0, dy: -small * 0.5))
        return entry.contains(start)
    }

    enum CircleControl: Equatable, Sendable {
        case pen, eraser, highlighter, undo
    }

    // A straight stroke: its ends, if it is no longer than 1.2x its chord and stays close to it.
    static func straightLine(_ points: [CGPoint], minimumLength: CGFloat) -> (start: CGPoint, end: CGPoint)? {
        guard points.count >= 2, let first = points.first, let last = points.last else { return nil }
        let chord = first.distance(to: last)
        guard chord >= minimumLength, pathLength(points) <= chord * 1.2,
              points.allSatisfy({ distance(from: $0, toLineThrough: first, last) <= max(6, chord * 0.07) }) else { return nil }
        return (first, last)
    }

    // 0 is flat; with y pointing down, 45 is "\" (a clockwise turn) and 135 is "/".
    static func angle(from start: CGPoint, to end: CGPoint) -> CGFloat {
        let degrees = atan2(end.y - start.y, end.x - start.x) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 180)
    }

    static func isControlCircle(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8, let first = points.first, let last = points.last else { return false }
        let bounds = points.bounds
        let small = min(bounds.width, bounds.height)
        guard small >= 36, max(bounds.width, bounds.height) / small <= 1.9,
              first.distance(to: last) <= max(24, small * 0.4),
              pathLength(points) >= (bounds.width + bounds.height) * 1.2 else { return false }
        // Round, as a held shape must be to snap to an ellipse: a box with a diagonal is a diagram, not a dial.
        let spread = radialSpread(points, in: bounds)
        if spread > 0.075, (3...4).contains(closedCorners(points, tolerance: max(bounds.width, bounds.height) * 0.1).count) {
            return false
        }
        return spread <= 0.12
    }

    // How far the points stray from the ellipse fitting `bounds`, as a share of its radius.
    private static func radialSpread(_ points: [CGPoint], in bounds: CGRect) -> CGFloat {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let rx = max(bounds.width / 2, 1), ry = max(bounds.height / 2, 1)
        let radii = points.map { point -> CGFloat in
            let dx = (point.x - center.x) / rx
            let dy = (point.y - center.y) / ry
            return (dx * dx + dy * dy).squareRoot()
        }
        let mean = radii.reduce(0, +) / CGFloat(radii.count)
        return (radii.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / CGFloat(radii.count)).squareRoot()
    }

    // An empty circle crossed by a straight line through its middle; the line's angle picks the control.
    static func circleControl(loop: [CGPoint], line: [CGPoint]) -> CircleControl? {
        guard isControlCircle(loop) else { return nil }
        let bounds = loop.bounds
        let diameter = (bounds.width + bounds.height) / 2
        guard let segment = straightLine(line, minimumLength: diameter * 0.55),
              segment.start.distance(to: segment.end) <= diameter * 2.2 else { return nil }
        let start = segment.start, end = segment.end
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        guard middle.distance(to: CGPoint(x: bounds.midX, y: bounds.midY)) <= diameter * 0.35 else { return nil }
        switch angle(from: start, to: end) {
        case ..<22.5, 157.5...: return .pen
        case ..<67.5: return .eraser
        case ..<112.5: return .highlighter
        default: return .undo
        }
    }

    static func pathLength(_ points: [CGPoint]) -> CGFloat {
        points.pathLength
    }

    private static func reversals(_ points: [CGPoint], along axis: KeyPath<CGPoint, CGFloat>) -> Int {
        var count = 0
        var direction: CGFloat = 0
        var anchor = points[0][keyPath: axis]
        for point in points.dropFirst() {
            let delta = point[keyPath: axis] - anchor
            guard abs(delta) >= 6 else { continue }
            if direction != 0, delta.sign != direction.sign { count += 1 }
            direction = delta
            anchor = point[keyPath: axis]
        }
        return count
    }

    private static func distance(from point: CGPoint, toLineThrough a: CGPoint, _ b: CGPoint) -> CGFloat {
        let length = a.distance(to: b)
        guard length > 0 else { return point.distance(to: a) }
        return abs((b.x - a.x) * (a.y - point.y) - (a.x - point.x) * (b.y - a.y)) / length
    }

    // Ramer-Douglas-Peucker.
    private static func simplify(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var farthest = 0
        var maxDistance: CGFloat = 0
        for index in 1..<(points.count - 1) {
            let d = distance(from: points[index], toLineThrough: first, last)
            if d > maxDistance { maxDistance = d; farthest = index }
        }
        guard maxDistance > tolerance else { return [first, last] }
        let left = simplify(Array(points[...farthest]), tolerance: tolerance)
        let right = simplify(Array(points[farthest...]), tolerance: tolerance)
        return left.dropLast() + right
    }

    // Corners of a closed stroke, found from the point farthest from its start so the seam doesn't add a corner.
    private static func closedCorners(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        let start = points[0]
        let pivot = points.indices.max { points[$0].distance(to: start) < points[$1].distance(to: start) } ?? 0
        let rotated = Array(points[pivot...]) + Array(points[..<pivot]) + [points[pivot]]
        var corners = simplify(rotated, tolerance: tolerance)
        corners.removeLast()
        // Merge corners that sit almost on a straight run.
        var changed = true
        while changed, corners.count > 3 {
            changed = false
            for index in corners.indices {
                let previous = corners[(index + corners.count - 1) % corners.count]
                let next = corners[(index + 1) % corners.count]
                if distance(from: corners[index], toLineThrough: previous, next) < tolerance * 0.9 {
                    corners.remove(at: index)
                    changed = true
                    break
                }
            }
        }
        return corners
    }

    // A rough quadrilateral whose sides all run within 12 degrees of the axes becomes a true axis-aligned rectangle; a
    // tilt past that was meant (cleanQuadrilateral keeps it).
    private static func squared(_ corners: [CGPoint], bounds: CGRect) -> [CGPoint] {
        let sidesNearAxes = corners.indices.allSatisfy { index in
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            let angle = abs(atan2(b.y - a.y, b.x - a.x)).truncatingRemainder(dividingBy: .pi / 2)
            return min(angle, .pi / 2 - angle) <= .pi / 15
        }
        guard sidesNearAxes else { return corners }
        var rect = corners.bounds
        // Sides within a tenth of each other were meant equal.
        if abs(rect.width - rect.height) <= max(rect.width, rect.height) * 0.1 {
            let side = (rect.width + rect.height) / 2
            rect = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        }
        return [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)
        ]
    }
}

// After a shape snaps, the Pencil keeps moving it until it lifts: a line's far end and an angle's last corner follow the
// tip, and a closed shape grows and turns about its center so the spot that was under the tip stays under it.
struct InkShapeFollow {
    // Within 5 degrees of level, upright or a diagonal, a line settles on it; a closed shape settles unturned.
    static let magnet: CGFloat = .pi / 36

    let base: InkShape
    let anchor: CGPoint

    func shape(at tip: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        switch base {
        case .line(let start, _):
            let end = Self.magnetized(tip, from: start)
            return (.line(start, end.point), end.magnetized)
        case .arrow(let tail, _, let head):
            let end = Self.magnetized(tip, from: tail)
            return (.arrow(tail: tail, tip: end.point, head: head), end.magnetized)
        case .polyline(let points):
            guard points.count >= 2 else { return (base, false) }
            let end = Self.magnetized(tip, from: points[points.count - 2])
            return (.polyline(Array(points.dropLast()) + [end.point]), end.magnetized)
        case .arc(let start, _, let end):
            return swung(from: start, end: end, to: tip)
        case .curve(let knots):
            guard let start = knots.first, let end = knots.last else { return (base, false) }
            return swung(from: start, end: end, to: tip)
        case .polygon, .ellipse:
            let pivot = base.center
            let from = anchor.distance(to: pivot), to = tip.distance(to: pivot)
            // Too near the middle to read a size or a turn from.
            guard from >= 12, to >= 1 else { return (base, true) }
            var turn = atan2(tip.y - pivot.y, tip.x - pivot.x) - atan2(anchor.y - pivot.y, anchor.x - pivot.x)
            turn = atan2(sin(turn), cos(turn))
            let settled = abs(turn) <= Self.magnet
            if settled { turn = 0 }
            return (base.scaled(min(max(to / from, 0.05), 40), turnedBy: turn, about: pivot), settled)
        }
    }

    // An arch or curve keeps its shape, swung and stretched about its start so its end stays under the tip.
    private func swung(from start: CGPoint, end: CGPoint, to tip: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        let moved = Self.magnetized(tip, from: start)
        let from = end.distance(to: start), to = moved.point.distance(to: start)
        guard from >= 1, to >= 1 else { return (base, false) }
        let turn = atan2(moved.point.y - start.y, moved.point.x - start.x) - atan2(end.y - start.y, end.x - start.x)
        return (base.scaled(to / from, turnedBy: turn, about: start), moved.magnetized)
    }

    // `end` swung onto the nearest multiple of 45 degrees around `start` when it's within the magnet.
    static func magnetized(_ end: CGPoint, from start: CGPoint) -> (point: CGPoint, magnetized: Bool) {
        let length = start.distance(to: end)
        guard length >= 1 else { return (end, false) }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let nearest = (angle / (.pi / 4)).rounded() * (.pi / 4)
        guard abs(angle - nearest) <= magnet else { return (end, false) }
        return (CGPoint(x: start.x + cos(nearest) * length, y: start.y + sin(nearest) * length), true)
    }
}

// A clean shape on the page reshapes by its handles: a line's or arrow's ends, an angle's or polygon's corners, an
// ellipse's four axis ends, a curve's ends and middle.
extension InkShape {
    var handles: [CGPoint] {
        switch self {
        case .line(let a, let b), .arrow(let a, let b, _):
            return [a, b]
        case .polyline(let points), .polygon(let points):
            return points
        case .arc(let start, let top, let end):
            return [start, top, end]
        case .curve(let knots):
            return Self.curveHandleKnots(knots).map { knots[$0] }
        case .ellipse(let center, let rx, let ry, let rotation):
            let u = CGPoint(x: cos(rotation), y: sin(rotation)), v = CGPoint(x: -sin(rotation), y: cos(rotation))
            return [
                CGPoint(x: center.x + u.x * rx, y: center.y + u.y * rx), CGPoint(x: center.x + v.x * ry, y: center.y + v.y * ry),
                CGPoint(x: center.x - u.x * rx, y: center.y - u.y * rx), CGPoint(x: center.x - v.x * ry, y: center.y - v.y * ry)
            ]
        }
    }

    // The knots a curve shows as handles: its ends and the knot nearest its middle.
    static func curveHandleKnots(_ knots: [CGPoint]) -> [Int] {
        guard knots.count >= 3 else { return Array(knots.indices) }
        let along = curveKnotPositions(knots)
        let middle = (1..<(knots.count - 1)).min { abs(along[$0] - 0.5) < abs(along[$1] - 0.5) } ?? 1
        return [0, middle, knots.count - 1]
    }

    // How far along the curve each knot sits, 0 at the start to 1 at the end, by the lengths between knots.
    static func curveKnotPositions(_ knots: [CGPoint]) -> [CGFloat] {
        var run: [CGFloat] = [0]
        for (a, b) in zip(knots, knots.dropFirst()) { run.append(run[run.count - 1] + a.distance(to: b)) }
        let total = run.last ?? 0
        return total > 0 ? run.map { $0 / total } : run
    }

    // Sides within this share of each other settle equal while a handle is dragged: a square, a circle.
    static let dragEqualTolerance: CGFloat = 0.06

    // The shape with handle `index` dragged to `point`, and whether it settled on a snap (level, upright, 45 degrees,
    // square, circle). A line's or arrow's end swings about the other end; a rectangle stays a rectangle with the
    // opposite corner pinned; an ellipse's axis end moves along its axis with the opposite end pinned; any other corner
    // goes where it's taken.
    func movingHandle(_ index: Int, to point: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        switch self {
        case .line(let a, let b):
            let moved = InkShapeFollow.magnetized(point, from: index == 0 ? b : a)
            return (index == 0 ? .line(moved.point, b) : .line(a, moved.point), moved.magnetized)
        case .arrow(let tail, let tip, let head):
            let moved = InkShapeFollow.magnetized(point, from: index == 0 ? tip : tail)
            return (index == 0 ? .arrow(tail: moved.point, tip: tip, head: head) : .arrow(tail: tail, tip: moved.point, head: head), moved.magnetized)
        case .polyline(var points):
            guard points.indices.contains(index), points.count >= 2 else { return (self, false) }
            let moved = InkShapeFollow.magnetized(point, from: index == 0 ? points[1] : points[index - 1])
            points[index] = moved.point
            return (.polyline(points), moved.magnetized)
        case .arc(let start, let top, let end):
            guard (0...2).contains(index), let frame = Self.archFrame(start: start, end: end) else { return (self, false) }
            let rise = (top.x - frame.middle.x) * frame.normal.x + (top.y - frame.middle.y) * frame.normal.y
            guard index == 1 else {
                // An end goes where it's taken; the arch keeps its height.
                let (from, to) = index == 0 ? (point, end) : (start, point)
                guard let moved = Self.archFrame(start: from, end: to) else { return (self, false) }
                let raised = CGPoint(x: moved.middle.x + moved.normal.x * rise, y: moved.middle.y + moved.normal.y * rise)
                return (.arc(start: from, top: raised, end: to), false)
            }
            // The top raises or lowers the arch; as tall as half its span, it settles on a semicircle.
            var height = (point.x - frame.middle.x) * frame.normal.x + (point.y - frame.middle.y) * frame.normal.y
            let round = abs(abs(height) - frame.half) <= frame.half * 2 * Self.dragEqualTolerance
            if round { height = height < 0 ? -frame.half : frame.half }
            guard abs(height) >= 4 else { return (self, false) }
            return (.arc(start: start, top: CGPoint(x: frame.middle.x + frame.normal.x * height, y: frame.middle.y + frame.normal.y * height), end: end), round)
        case .curve(let knots):
            // The handle's knot goes where it's taken and the rest follow less the farther along they are, down to none
            // at the far end (or both ends, for the middle), so the curve bends smoothly instead of kinking.
            let grabbed = Self.curveHandleKnots(knots)
            guard grabbed.indices.contains(index) else { return (self, false) }
            let held = grabbed[index]
            let along = Self.curveKnotPositions(knots), at = along[held]
            let offset = CGPoint(x: point.x - knots[held].x, y: point.y - knots[held].y)
            let moved = knots.indices.map { knot -> CGPoint in
                let share: CGFloat = knot == held ? 1
                    : along[knot] < at ? along[knot] / at
                    : at < 1 ? (1 - along[knot]) / (1 - at) : 0
                return CGPoint(x: knots[knot].x + offset.x * share, y: knots[knot].y + offset.y * share)
            }
            return (.curve(moved), false)
        case .polygon(var corners):
            guard corners.indices.contains(index) else { return (self, false) }
            guard Self.isRectangle(corners) else {
                corners[index] = point
                return (.polygon(corners), false)
            }
            return Self.resizedRectangle(corners, dragging: index, to: point)
        case .ellipse(_, let rx, let ry, let rotation):
            guard (0..<4).contains(index) else { return (self, false) }
            let u = CGPoint(x: cos(rotation), y: sin(rotation)), v = CGPoint(x: -sin(rotation), y: cos(rotation))
            let axis = index % 2 == 0 ? u : v
            let sign: CGFloat = index < 2 ? 1 : -1
            let pinned = handles[(index + 2) % 4]
            // Never flipped through the pinned end nor squashed flat.
            let reach = max(((point.x - pinned.x) * axis.x + (point.y - pinned.y) * axis.y) * sign, 8)
            var radius = reach / 2
            let other = index % 2 == 0 ? ry : rx
            let round = abs(radius - other) <= max(radius, other) * Self.dragEqualTolerance
            if round { radius = other }
            let moved = CGPoint(x: pinned.x + axis.x * sign * radius, y: pinned.y + axis.y * sign * radius)
            let shape = InkShape.ellipse(center: moved, radiusX: index % 2 == 0 ? radius : rx, radiusY: index % 2 == 0 ? ry : radius, rotation: rotation)
            return (shape, round)
        }
    }

    private static func resizedRectangle(_ corners: [CGPoint], dragging index: Int, to point: CGPoint) -> (shape: InkShape, magnetized: Bool) {
        let pinned = corners[(index + 2) % 4]
        let side = CGPoint(x: corners[1].x - corners[0].x, y: corners[1].y - corners[0].y)
        let length = hypot(side.x, side.y)
        guard length > 0 else { return (.polygon(corners), false) }
        let u = CGPoint(x: side.x / length, y: side.y / length), v = CGPoint(x: -u.y, y: u.x)
        let project = { (p: CGPoint) in (u: (p.x - pinned.x) * u.x + (p.y - pinned.y) * u.y, v: (p.x - pinned.x) * v.x + (p.y - pinned.y) * v.y) }
        let was = project(corners[index])
        var now = project(point)
        // It can shrink to a sliver but not turn inside out past the pinned corner.
        now.u = was.u.sign == .minus ? min(now.u, -4) : max(now.u, 4)
        now.v = was.v.sign == .minus ? min(now.v, -4) : max(now.v, 4)
        let square = abs(abs(now.u) - abs(now.v)) <= max(abs(now.u), abs(now.v)) * dragEqualTolerance
        if square {
            let side = (abs(now.u) + abs(now.v)) / 2
            now = (now.u.sign == .minus ? -side : side, now.v.sign == .minus ? -side : side)
        }
        var result = corners
        for offset in 1...3 {
            let k = (index + offset) % 4
            guard k != (index + 2) % 4 else { continue }
            let corner = project(corners[k])
            // An adjacent corner sits along one side from the pinned corner; it keeps to that side.
            result[k] = abs(corner.u) >= abs(corner.v)
                ? CGPoint(x: pinned.x + u.x * now.u, y: pinned.y + u.y * now.u)
                : CGPoint(x: pinned.x + v.x * now.v, y: pinned.y + v.y * now.v)
        }
        result[index] = CGPoint(x: pinned.x + u.x * now.u + v.x * now.v, y: pinned.y + u.y * now.u + v.y * now.v)
        return (.polygon(result), square)
    }

    // The clean shape a stroke made by InkGestureSession.stroke(for:) traces, read back from its points: corners are
    // where a point repeats, and an ellipse has none. Nil for anything else, such as handwriting.
    static func recovered(from points: [CGPoint]) -> InkShape? {
        guard points.count >= 4 else { return nil }
        let tolerance: CGFloat = 0.75
        var corners: [CGPoint] = []
        for (a, b) in zip(points, points.dropFirst()) where a.distance(to: b) < 0.01 {
            if corners.last.map({ $0.distance(to: a) >= 0.01 }) ?? true { corners.append(a) }
        }
        if corners.count >= 2 {
            let segments = Array(zip(corners, corners.dropFirst()))
            guard points.allSatisfy({ point in segments.contains { point.distance(toSegment: $0.0, $0.1) <= tolerance } }) else { return nil }
            if corners.count >= 4, corners[0].distance(to: corners[corners.count - 1]) <= tolerance {
                return .polygon(Array(corners.dropLast()))
            }
            if corners.count == 5, corners[1].distance(to: corners[3]) <= tolerance {
                let head = corners[1].distance(to: corners[2])
                let (left, right) = arrowBarbs(tail: corners[0], tip: corners[1], head: head)
                if left.distance(to: corners[2]) <= tolerance, right.distance(to: corners[4]) <= tolerance {
                    return .arrow(tail: corners[0], tip: corners[1], head: head)
                }
            }
            return corners.count == 2 ? .line(corners[0], corners[1]) : .polyline(corners)
        }
        guard corners.isEmpty, let first = points.first, let last = points.last else { return nil }
        if first.distance(to: last) > tolerance {
            return recoveredArch(from: points, tolerance: tolerance) ?? recoveredCurve(from: points)
        }
        let count = points.count - 1
        let ring = points.dropLast()
        let center = CGPoint(x: ring.map(\.x).reduce(0, +) / CGFloat(count), y: ring.map(\.y).reduce(0, +) / CGFloat(count))
        // The outline starts at the top of the unturned ellipse: (0, -ry) turned by its rotation.
        let ry = first.distance(to: center)
        guard ry >= 1 else { return nil }
        let rotation = atan2(first.x - center.x, -(first.y - center.y))
        let angle = { (index: Int) in -CGFloat.pi / 2 + 2 * .pi * CGFloat(index) / CGFloat(count) }
        let u = CGPoint(x: cos(rotation), y: sin(rotation))
        guard let widest = (0..<count).max(by: { abs(cos(angle($0))) < abs(cos(angle($1))) }), abs(cos(angle(widest))) > 0.5 else { return nil }
        let rx = abs(((points[widest].x - center.x) * u.x + (points[widest].y - center.y) * u.y) / cos(angle(widest)))
        let v = CGPoint(x: -sin(rotation), y: cos(rotation))
        // Each point where the outline put it; a pinch since moved them all alike, so the count needn't match outline().
        let fits = points.indices.allSatisfy { index in
            let x = cos(angle(index)) * rx, y = sin(angle(index)) * ry
            return points[index].distance(to: CGPoint(x: center.x + u.x * x + v.x * y, y: center.y + u.y * x + v.y * y)) <= tolerance
        }
        guard fits else { return nil }
        let shape = InkShape.ellipse(center: center, radiusX: rx, radiusY: ry, rotation: rotation)
        // Drawn as a circle when its radii match, so it reads back unturned, as the recognizer makes it.
        return abs(rx - ry) < 0.5 ? .ellipse(center: center, radiusX: ry, radiusY: ry, rotation: 0) : shape
    }

    // Open and round: an arch, if every point sits on the half ellipse through its ends and middle.
    private static func recoveredArch(from points: [CGPoint], tolerance: CGFloat) -> InkShape? {
        guard let first = points.first, let last = points.last, let line = archFrame(start: first, end: last),
              let highest = points.max(by: { abs(($0.x - line.middle.x) * line.normal.x + ($0.y - line.middle.y) * line.normal.y) <
                                             abs(($1.x - line.middle.x) * line.normal.x + ($1.y - line.middle.y) * line.normal.y) }),
              let arch = arch(from: first, toward: highest, to: last), case .arc(let start, let top, let end) = arch,
              let frame = archFrame(start: start, end: end) else { return nil }
        let size = min(frame.half, top.distance(to: frame.middle))
        let fits = points.allSatisfy { point in
            guard let local = archCoordinates(of: point, start: start, top: top, end: end) else { return false }
            return abs((local.x * local.x + local.y * local.y).squareRoot() - 1) * size <= tolerance
        }
        return fits ? arch : nil
    }

    // A curve's outline has the same number of points in every span (curvePointsPerSpan), so its knots are every so
    // many points: the stride at which rebuilding the curve from them lands on every point, to float precision. Its knots
    // must bend away from the line between its ends, as every curve the recognizer makes does; evenly spaced points
    // along a straight line fit any stride.
    private static func recoveredCurve(from points: [CGPoint]) -> InkShape? {
        let spans = points.count - 1
        guard spans >= 16, let first = points.first, let last = points.last else { return nil }
        for count in 2...6 where spans % count == 0 && spans / count >= 8 {
            let stride = spans / count
            let knots = Swift.stride(from: 0, through: spans, by: stride).map { points[$0] }
            guard knots.contains(where: { $0.distance(toSegment: first, last) >= 1 }) else { continue }
            let rebuilt = curvePoints(knots, perSpan: stride)
            if rebuilt.count == points.count, zip(points, rebuilt).allSatisfy({ $0.distance(to: $1) <= 0.05 }) { return .curve(knots) }
        }
        return nil
    }
}
