import PencilKit
import UIKit

// A closed shape's fill is an ordinary stroke: one wide dab of ink clipped to the shape's outline. Being ink, it
// moves, turns, saves, exports and undoes with the outline without anything new on the page.
enum ShapeFill {
    static let opacity: CGFloat = 0.3
    static let inks = IslandInkFan.inks

    // The closed outline a fill would sit inside, in page points; nil for a stroke that doesn't close.
    static func outline(of stroke: PKStroke) -> [CGPoint]? {
        guard !isFill(stroke) else { return nil }
        let points = stroke.points(spacing: 3)
        guard points.count > 8, let first = points.first, let last = points.last else { return nil }
        let bounds = points.bounds
        guard max(bounds.width, bounds.height) >= InkShapeRecognizer.minimumSize,
              first.distance(to: last) <= max(24, min(bounds.width, bounds.height) * 0.3) else { return nil }
        return points
    }

    static func stroke(inside outline: [CGPoint], ink: InkNamedColor) -> PKStroke {
        let bounds = outline.bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let size = hypot(bounds.width, bounds.height) + 8
        let points = [center, CGPoint(x: center.x + 0.5, y: center.y)].enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: TimeInterval(index) * 0.01, size: CGSize(width: size, height: size),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let mask = UIBezierPath()
        mask.move(to: outline[0])
        outline.dropFirst().forEach { mask.addLine(to: $0) }
        mask.close()
        return PKStroke(ink: PKInk(.monoline, color: ink.uiColor.withAlphaComponent(opacity)),
                        path: PKStrokePath(controlPoints: points, creationDate: Date()), transform: .identity, mask: mask)
    }

    // Written ink is many points; a fill is a single clipped dab.
    static func isFill(_ stroke: PKStroke) -> Bool {
        stroke.mask != nil && stroke.path.count == 2 && (stroke.path.first?.size.width ?? 0) >= InkShapeRecognizer.minimumSize
    }

    // The outline it's clipped to, on the page.
    static func area(of fill: PKStroke) -> CGRect {
        guard let mask = fill.mask else { return .null }
        var points: [CGPoint] = []
        mask.cgPath.applyWithBlock { element in
            let count = switch element.pointee.type {
            case .moveToPoint, .addLineToPoint: 1
            case .addQuadCurveToPoint: 2
            case .addCurveToPoint: 3
            default: 0
            }
            for index in 0..<count { points.append(element.pointee.points[index].applying(fill.transform)) }
        }
        return points.bounds
    }

    // A fill and its outline cover the same area, wherever they've been moved or turned together.
    static func fill(of outline: PKStroke, among strokes: [PKStroke]) -> PKStroke? {
        guard let shape = self.outline(of: outline) else { return nil }
        let bounds = shape.bounds
        return strokes.first { isFill($0) && matches(area(of: $0), bounds) }
    }

    // Only a stroke whose bounds reach the fill's area can trace it, so the rest aren't traced. An outline's points lie
    // inside its render bounds and within 3 points of the area, so those bounds meet the area widened by 4.
    static func outlineStroke(of fill: PKStroke, among strokes: [PKStroke], bounds: (PKStroke) -> CGRect = { $0.renderBounds }) -> PKStroke? {
        let area = area(of: fill)
        let reach = area.insetBy(dx: -4, dy: -4)
        return strokes.first { stroke in
            bounds(stroke).intersects(reach) && outline(of: stroke).map { matches(area, $0.bounds) } ?? false
        }
    }

    // The palette ink a fill was made with.
    static func ink(of fill: PKStroke) -> InkNamedColor? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard fill.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return inks.first { abs($0.red - red) < 0.02 && abs($0.green - green) < 0.02 && abs($0.blue - blue) < 0.02 }
    }

    // Selecting either one takes the other along.
    static func partners(of ids: Set<UUID>, in strokes: [PKStroke], bounds: (PKStroke) -> CGRect = { $0.renderBounds }) -> Set<UUID> {
        // Most pages have no fills; a large looped selection shouldn't trace every outline to find none.
        guard strokes.contains(where: isFill) else { return ids }
        var result = ids
        for stroke in strokes where ids.contains(stroke.id) {
            let partner = isFill(stroke) ? outlineStroke(of: stroke, among: strokes, bounds: bounds) : fill(of: stroke, among: strokes)
            if let partner { result.insert(partner.id) }
        }
        return result
    }

    private static func matches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.maxX - b.maxX) <= 3 && abs(a.maxY - b.maxY) <= 3
    }
}
