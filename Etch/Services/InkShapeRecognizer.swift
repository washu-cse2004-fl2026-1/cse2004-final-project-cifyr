import CoreGraphics
import Foundation

enum InkShape: Equatable, Sendable {
    case line(CGPoint, CGPoint)
    case polyline([CGPoint])
    case polygon([CGPoint])
    case ellipse(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat)

    var name: String {
        switch self {
        case .line: "line"
        case .polyline: "angle"
        case .polygon(let corners): corners.count == 3 ? "triangle" : corners.count == 4 ? "rectangle" : "shape"
        case .ellipse(_, let rx, let ry): abs(rx - ry) < 0.5 ? "circle" : "oval"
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
        case .ellipse(let center, let rx, let ry):
            let count = max(36, Int(2 * .pi * max(rx, ry) / spacing))
            return (0...count).map { index in
                let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(index) / CGFloat(count)
                return CGPoint(x: center.x + cos(angle) * rx, y: center.y + sin(angle) * ry)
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
            return .line(first, last)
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
        let radii = points.map { point -> CGFloat in
            let dx = (point.x - center.x) / rx
            let dy = (point.y - center.y) / ry
            return (dx * dx + dy * dy).squareRoot()
        }
        let mean = radii.reduce(0, +) / CGFloat(radii.count)
        let spread = (radii.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / CGFloat(radii.count)).squareRoot()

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
            return .ellipse(center: center, radiusX: radius, radiusY: radius)
        }
        return .ellipse(center: center, radiusX: rx, radiusY: ry)
    }

    // A quick back-and-forth stroke: long for its size and reversing direction many times.
    static func isScribble(_ points: [CGPoint]) -> Bool {
        guard points.count >= 8 else { return false }
        let bounds = points.bounds
        let size = max(bounds.width, bounds.height)
        guard size >= 36, pathLength(points) >= size * 2.6 else { return false }
        return max(reversals(points, along: \.x), reversals(points, along: \.y)) >= 4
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

    // Handwriting scribbles too: a cursive "mum" reverses a dozen times and is several times longer than it is wide.
    // So a scratch-out must lie over ink that mostly fills it; a word written beside a dot or the end of another word
    // erases nothing.
    static func scratchedOut(by scribble: [CGPoint], content: [InkGestureStrokeRecord]) -> Set<UUID> {
        let covered = strokesScribbled(by: scribble, content: content)
        guard !covered.isEmpty else { return [] }
        let area = scribble.bounds
        let coveredBounds = content.filter { covered.contains($0.id) }.reduce(CGRect.null) { $0.union($1.bounds) }
        let overlap = coveredBounds.intersection(area)
        guard !overlap.isNull, overlap.width * overlap.height >= area.width * area.height * 0.4 else { return [] }
        return covered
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
        return small >= 36 && max(bounds.width, bounds.height) / small <= 1.9 &&
            first.distance(to: last) <= max(24, small * 0.4) &&
            pathLength(points) >= (bounds.width + bounds.height) * 1.2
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
        let rect = corners.bounds
        return [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)
        ]
    }
}
