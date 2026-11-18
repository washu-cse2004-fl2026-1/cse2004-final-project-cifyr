import CoreGraphics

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
