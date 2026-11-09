import CoreGraphics
import Foundation

enum InkShape: Equatable, Sendable {
    case line(CGPoint, CGPoint)
    case polyline([CGPoint])
    case polygon([CGPoint])
    case ellipse(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, rotation: CGFloat)

    var name: String {
        switch self {
        case .line: "line"
        case .polyline: "angle"
        case .polygon(let corners): corners.count == 3 ? "triangle" : corners.count == 4 ? "rectangle" : "shape"
        case .ellipse(_, let rx, let ry, _): abs(rx - ry) < 0.5 ? "circle" : "oval"
        }
    }

    var isClosed: Bool {
        switch self {
        case .polygon, .ellipse: true
        case .line, .polyline: false
        }
    }

    var center: CGPoint {
        switch self {
        case .line(let a, let b): CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        case .polyline(let points), .polygon(let points): CGPoint(x: points.bounds.midX, y: points.bounds.midY)
        case .ellipse(let center, _, _, _): center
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
        case .ellipse(let center, let rx, let ry, let rotation):
            let count = max(36, Int(2 * .pi * max(rx, ry) / spacing))
            return (0...count).map { index in
                let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(index) / CGFloat(count)
                let x = cos(angle) * rx, y = sin(angle) * ry
                return CGPoint(x: center.x + x * cos(rotation) - y * sin(rotation), y: center.y + x * sin(rotation) + y * cos(rotation))
            }
        }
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
        guard isClosed else {
            let corners = simplify(points, tolerance: size * 0.08)
            guard corners.count >= 3, corners.count <= 4 else { return nil }
            return .polyline(corners)
        }
        guard min(bounds.width, bounds.height) >= minimumSize * 0.5 else { return nil }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let rx = bounds.width / 2
        let ry = bounds.height / 2
        let spread = radialSpread(points, in: bounds)

        let corners = closedCorners(points, tolerance: size * 0.1)
        if spread > 0.075, corners.count == 3 {
            return .polygon(corners)
        }
        if spread > 0.075, corners.count == 4 {
            return .polygon(squared(corners, bounds: bounds))
        }
        guard spread <= 0.12 else { return nil }
        let aspect = rx / ry
        if aspect > 0.85, aspect < 1.18 {
            let radius = (rx + ry) / 2
            return .ellipse(center: center, radiusX: radius, radiusY: radius, rotation: 0)
        }
        return .ellipse(center: center, radiusX: rx, radiusY: ry, rotation: 0)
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
    // Without a hold only an unmistakable scratch erases; a held zigzag needs less.
    static func scratchOut(_ points: [CGPoint], hand: [CGPoint], held: Bool, content: [InkGestureStrokeRecord]) -> Set<UUID> {
        if isLoopScratch(hand) {
            let covered = loopedOut(by: points, content: content)
            if !covered.isEmpty { return covered }
        }
        guard isDenseScribble(hand) || (held && isScribble(hand)) else { return [] }
        return scratchedOut(by: points, content: content, minimumCrossings: held ? 2 : 3)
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

    // A rough quadrilateral whose sides run near the axes becomes a true axis-aligned rectangle.
    private static func squared(_ corners: [CGPoint], bounds: CGRect) -> [CGPoint] {
        let sidesNearAxes = corners.indices.allSatisfy { index in
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            let angle = abs(atan2(b.y - a.y, b.x - a.x)).truncatingRemainder(dividingBy: .pi / 2)
            return min(angle, .pi / 2 - angle) <= .pi / 9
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
        case .polyline(let points):
            guard points.count >= 2 else { return (base, false) }
            let end = Self.magnetized(tip, from: points[points.count - 2])
            return (.polyline(Array(points.dropLast()) + [end.point]), end.magnetized)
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
