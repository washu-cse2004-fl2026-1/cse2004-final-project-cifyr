import OSLog
import PencilKit
import UIKit

private let inkImageLog = Logger(subsystem: "com.cadenwarren.etch", category: "ink-image")

extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }

    func distance(toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return distance(to: a) }
        let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / lengthSquared))
        return distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy))
    }
}

extension Array where Element == CGPoint {
    var bounds: CGRect {
        reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    var pathLength: CGFloat {
        zip(self, dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    // Evenly spaced points along the polyline, in one pass, so two shapes can be compared or morphed point for point.
    func resampled(count: Int) -> [CGPoint] {
        guard self.count > 1, count > 1 else { return Array(repeating: first ?? .zero, count: Swift.max(count, 1)) }
        let lengths = zip(self, dropFirst()).map { $0.distance(to: $1) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return Array(repeating: self[0], count: count) }
        var result: [CGPoint] = []
        result.reserveCapacity(count)
        var segment = 0
        var travelled: CGFloat = 0
        for index in 0..<count {
            let target = total * CGFloat(index) / CGFloat(count - 1)
            while segment < lengths.count - 1, travelled + lengths[segment] < target {
                travelled += lengths[segment]
                segment += 1
            }
            let t = lengths[segment] > 0 ? Swift.min(1, (target - travelled) / lengths[segment]) : 0
            let a = self[segment], b = self[segment + 1]
            result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return result
    }

    // Even-odd ray casting, with the points taken as a closed polygon.
    func encloses(_ point: CGPoint) -> Bool {
        var inside = false
        var j = count - 1
        for i in indices {
            let a = self[i], b = self[j]
            if (a.y > point.y) != (b.y > point.y), point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }
}

extension Sequence where Element == PKStroke {
    var renderBounds: CGRect {
        reduce(CGRect.null) { $0.union($1.renderBounds) }
    }
}

extension PKStroke {
    // The stroke in page points: its recorded points, or points `spacing` apart along the curve PencilKit draws.
    nonisolated func points(spacing: CGFloat? = nil) -> [CGPoint] {
        guard let spacing else { return path.map { $0.location.applying(transform) } }
        return path.interpolatedPoints(by: .distance(spacing)).map { $0.location.applying(transform) }
    }
}

// PKStroke.renderBounds runs PencilKit's spline pass on every read, and each commit hands over a rebuilt PKDrawing, so
// PencilKit keeps none of it. A stroke's ID and transform pin its bounds: moves and resizes make new strokes, while the
// endless canvas's ink shift (NotebookCanvasLayout.shiftedInk) keeps the ID and changes only the transform.
struct StrokeBoundsCache {
    private var entries: [UUID: (transform: CGAffineTransform, bounds: CGRect)] = [:]

    mutating func bounds(of stroke: PKStroke) -> CGRect {
        let id = stroke.id, transform = stroke.transform
        if let entry = entries[id], entry.transform == transform { return entry.bounds }
        if entries.count > 20_000 { entries.removeAll(keepingCapacity: true) }
        let bounds = stroke.renderBounds
        entries[id] = (transform, bounds)
        return bounds
    }

    mutating func strokes(in drawing: PKDrawing, intersecting area: CGRect) -> [PKStroke] {
        drawing.strokes.filter { bounds(of: $0).intersects(area) }
    }

    mutating func containsStroke(in drawing: PKDrawing, intersecting area: CGRect) -> Bool {
        drawing.strokes.contains { bounds(of: $0).intersects(area) }
    }
}

extension PKDrawing {
    // The same strokes in the same order. PKDrawing `==` isn't content equality; comparing IDs pairwise allocates
    // nothing, unlike two ID arrays, and stops at the first difference.
    func hasSameStrokes(as other: PKDrawing) -> Bool {
        let mine = strokes, theirs = other.strokes
        return mine.count == theirs.count && zip(mine, theirs).allSatisfy { $0.id == $1.id }
    }

    // PencilKit adapts ink to dark mode when rendering; paper is always light, so ink renders with light traits.
    // Safe off the main thread (Apple's PencilKit sample draws thumbnails on a background queue the same way).
    nonisolated func lightImage(from rect: CGRect, scale: CGFloat) -> UIImage {
        let scale = Self.safeImageScale(for: rect, wanted: scale)
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = self.image(from: rect, scale: scale)
        }
        return image
    }

    // PencilKit renders into one Metal texture and aborts the app past the GPU's limit (16384 px on the iPad Air): a
    // 14,000-point stroke drawn at the canvas's furthest zoom crashed every delete of it. Larger areas render softer.
    static let maximumImagePixels: CGFloat = 8192

    nonisolated static func safeImageScale(for rect: CGRect, wanted: CGFloat) -> CGFloat {
        let longest = max(rect.width, rect.height)
        guard longest.isFinite, longest * wanted > maximumImagePixels else { return wanted }
        let scale = maximumImagePixels / longest
        inkImageLog.notice("Rendering \(rect.debugDescription, privacy: .public) at scale \(scale) instead of \(wanted) to stay inside the GPU's texture limit")
        return scale
    }
}

// Pen widths read "3" or "2.5", never "3.0".
func inkWidthLabel(_ width: CGFloat) -> String {
    width.rounded() == width ? "\(Int(width))" : String(format: "%.1f", width)
}
