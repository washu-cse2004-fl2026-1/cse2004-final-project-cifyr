import PencilKit
import SwiftUI

// Pure stroke and geometry helpers the session uses; none of them touch its state.
extension InkGestureSession {
    // An "O", "L" or "1" that ends in a pause is a letter, not a shape to clean up: some letter-sized ink on the same
    // line beside it stands at least two thirds its height. Diagram shapes stand half again as tall as the labels
    // beside them, at least. Letters are narrow; a tall ascender still counts as one.
    static func isWritingSized(_ bounds: CGRect, beside drawing: PKDrawing) -> Bool {
        let height = max(bounds.height, 1)
        let line = bounds.insetBy(dx: -height * 1.5, dy: 0)
        return drawing.strokes.contains { other in
            let rect = other.renderBounds
            guard rect.intersects(line), !bounds.contains(rect),
                  rect.width < Self.objectSize, rect.height < max(Self.objectSize, height * 0.9) else { return false }
            let overlap = min(rect.maxY, bounds.maxY) - max(rect.minY, bounds.minY)
            return overlap >= rect.height * 0.5 && rect.height * 1.5 > height
        }
    }

    static func polygon(_ polygon: [CGPoint], contains point: CGPoint) -> Bool {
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

    // Beside the captured area: right if it fits on the page, then left, below, above; otherwise nudged over it.
    nonisolated static func placement(for size: CGSize, beside area: CGRect, on page: CGSize, gap: CGFloat = 24) -> CGRect {
        let pageRect = CGRect(origin: .zero, size: page)
        let candidates = [
            CGRect(x: area.maxX + gap, y: area.minY, width: size.width, height: size.height),
            CGRect(x: area.minX - gap - size.width, y: area.minY, width: size.width, height: size.height),
            CGRect(x: area.minX, y: area.maxY + gap, width: size.width, height: size.height),
            CGRect(x: area.minX, y: area.minY - gap - size.height, width: size.width, height: size.height)
        ]
        if let fit = candidates.first(where: { pageRect.contains($0) }) { return fit }
        let nudged = CGRect(x: area.minX + gap * 2, y: area.minY + gap * 2, width: size.width, height: size.height)
        return CGRect(
            x: min(max(0, nudged.minX), max(0, page.width - size.width)),
            y: min(max(0, nudged.minY), max(0, page.height - size.height)),
            width: size.width,
            height: size.height
        )
    }

    nonisolated static func snappedAngle(_ radians: CGFloat) -> CGFloat {
        let step = CGFloat.pi / 4
        let nearest = (radians / step).rounded() * step
        return abs(radians - nearest) < 5 * .pi / 180 ? nearest : radians
    }

    static func images(_ images: [PageImage], enclosedBy loop: [CGPoint]) -> Set<UUID> {
        guard loop.count >= 3 else { return [] }
        return Set(images.filter { polygon(loop, contains: CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map(\.id))
    }

    // The loop's own path, joined in drawing order when it took more than one stroke.
    static func loopOutline(of proposal: InkGestureActiveProposal) -> [CGPoint] {
        proposal.drawingWithGesture.strokes
            .filter { proposal.proposal.triggerStrokeIDs.contains($0.id) }
            .sorted { $0.path.creationDate < $1.path.creationDate }
            .flatMap { finePoints(of: $0) }
    }

    static func center(of record: InkGestureStrokeRecord) -> CGPoint {
        CGPoint(x: record.bounds.midX, y: record.bounds.midY)
    }

    static func couldBeControlPart(_ record: InkGestureStrokeRecord) -> Bool {
        InkShapeRecognizer.isControlCircle(record.points) || InkShapeRecognizer.straightLine(record.points, minimumLength: 30) != nil
    }

    // Roughly level and at least 160 pt long.
    static func menuLineSegment(_ record: InkGestureStrokeRecord) -> (start: CGPoint, end: CGPoint)? {
        guard let segment = InkShapeRecognizer.straightLine(record.points, minimumLength: 160) else { return nil }
        let angle = InkShapeRecognizer.angle(from: segment.start, to: segment.end)
        return angle <= 20 || angle >= 160 ? segment : nil
    }

    // Puts hidden strokes back where they sat in `order` (the page as drawn), so overlapping ink and highlighter keep
    // their layering; anything written since stays on top.
    static func merging(_ strokes: [PKStroke], into drawing: PKDrawing, order: PKDrawing? = nil) -> PKDrawing {
        let present = Set(drawing.strokes.map(\.id))
        let missing = strokes.filter { !present.contains($0.id) }
        guard !missing.isEmpty else { return drawing }
        guard let order else { return PKDrawing(strokes: missing + drawing.strokes) }
        // Each hidden stroke follows the nearest stroke before it in `order` that's still on the page.
        let missingIDs = Set(missing.map(\.id))
        var anchored: [UUID?: [PKStroke]] = [:]
        var anchor: UUID?
        for stroke in order.strokes {
            if missingIDs.contains(stroke.id) {
                anchored[anchor, default: []].append(stroke)
            } else if present.contains(stroke.id) {
                anchor = stroke.id
            }
        }
        let inOrder = Set(anchored.values.joined().map(\.id))
        var result = missing.filter { !inOrder.contains($0.id) } + (anchored[nil] ?? [])
        for stroke in drawing.strokes {
            result.append(stroke)
            if let following = anchored[stroke.id] { result += following }
        }
        return PKDrawing(strokes: result)
    }

    static func finePoints(of stroke: PKStroke, spacing: CGFloat = 3) -> [CGPoint] {
        stroke.path.interpolatedPoints(by: .distance(spacing)).map { $0.location.applying(stroke.transform) }
    }

    // Seconds the Pencil stayed within `distance` page points (4 at the tuned zoom) of where it lifted.
    static func restingTime(of stroke: PKStroke, within distance: CGFloat = 4) -> TimeInterval {
        let points = Array(stroke.path)
        guard let last = points.last else { return 0 }
        var resting: TimeInterval = 0
        for point in points.reversed() {
            guard point.location.distance(to: last.location) <= distance else { break }
            resting = last.timeOffset - point.timeOffset
        }
        return resting
    }

    static func stroke(for shape: InkShape, like original: PKStroke) -> PKStroke {
        let reference = Array(original.path)
        let sizes = reference.map(\.size.width).sorted()
        return stroke(for: shape, ink: original.ink, width: sizes.isEmpty ? 3 : sizes[sizes.count / 2],
                      template: reference.first, created: original.path.creationDate)
    }

    static func stroke(for shape: InkShape, ink: PKInk, width: CGFloat, template: PKStrokePoint? = nil, created: Date = Date()) -> PKStroke {
        let points = shape.outline().enumerated().map { index, location in
            PKStrokePoint(
                location: location,
                timeOffset: TimeInterval(index) * 0.004,
                size: CGSize(width: width, height: width),
                opacity: template?.opacity ?? 1,
                force: template?.force ?? 1,
                azimuth: template?.azimuth ?? 0,
                altitude: template?.altitude ?? .pi / 2
            )
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: created))
    }

    static func record(for stroke: PKStroke) -> InkGestureStrokeRecord {
        record(for: stroke, spacing: 8)
    }

    static func record(for stroke: PKStroke, spacing: CGFloat) -> InkGestureStrokeRecord {
        let points = stroke.path.interpolatedPoints(by: .distance(spacing)).map { $0.location.applying(stroke.transform) }
        let began = stroke.path.creationDate.timeIntervalSinceReferenceDate
        let duration = max(stroke.path.last?.timeOffset ?? 0, 0.01)
        return InkGestureStrokeRecord(id: stroke.id, points: points, beganAt: began, endedAt: began + duration)
    }

    static func label(for action: InkGestureSemanticAction) -> String {
        switch action {
        case .color(let color): "Tap for \(color.name)"
        case .tool(let tool): "Tap for \(tool == .marker ? "highlighter" : tool.rawValue)"
        case .width(let width): "Tap for \(inkWidthLabel(width)) point"
        case .paper(let paper): "Tap for \(paper.rawValue) paper"
        case .paste: "Tap to paste"
        case .undo: "Tap to undo"
        case .redo: "Tap to redo"
        case .newPage: "Tap for a new page"
        case .deletePage: "Tap to delete this page"
        case .menu: "Tap for menu"
        case .convert(let conversion): "\(conversion.summary) · tap to write"
        case .dictate: "Tap to dictate"
        case .image: "Tap to place an image"
        case .pages: "Tap for the page editor"
        }
    }

    static func motion(_ animation: Animation) -> Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : animation
    }

    // Moves the points rather than transforming the stroke, so the pen keeps its width when a shape is stretched.
    static func reshaped(_ stroke: PKStroke, by transform: CGAffineTransform) -> PKStroke {
        let points = stroke.path.map { point in
            PKStrokePoint(
                location: point.location.applying(stroke.transform).applying(transform),
                timeOffset: point.timeOffset,
                size: point.size,
                opacity: point.opacity,
                force: point.force,
                azimuth: point.azimuth,
                altitude: point.altitude
            )
        }
        return PKStroke(
            ink: stroke.ink,
            path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
            transform: .identity,
            mask: stroke.mask,
            randomSeed: stroke.randomSeed,
            id: UUID()
        )
    }

    static func copy(_ stroke: PKStroke, translatedBy offset: CGPoint) -> PKStroke {
        copy(stroke, transformedBy: CGAffineTransform(translationX: offset.x, y: offset.y))
    }

    static func copy(_ stroke: PKStroke, transformedBy transform: CGAffineTransform) -> PKStroke {
        PKStroke(
            ink: stroke.ink,
            path: stroke.path,
            transform: stroke.transform.concatenating(transform),
            mask: stroke.mask,
            randomSeed: stroke.randomSeed,
            id: UUID()
        )
    }

    static func selection(
        of ids: Set<UUID>,
        images imageIDs: Set<UUID> = [],
        in drawing: PKDrawing,
        placed images: [PageImage] = [],
        pageID: UUID
    ) -> InkGestureSelection? {
        // A shape and its fill go together, however either was picked.
        let ids = ShapeFill.partners(of: ids, in: drawing.strokes)
        let selected = drawing.strokes.filter { ids.contains($0.id) }
        let inkBounds = selected.reduce(CGRect.null) { $0.union(ShapeFill.isFill($1) ? ShapeFill.area(of: $1) : $1.renderBounds) }
        let bounds = images.filter { imageIDs.contains($0.id) }.reduce(inkBounds) { $0.union($1.frame) }
        guard !bounds.isNull else { return nil }
        return InkGestureSelection(pageID: pageID, strokeIDs: ids, imageIDs: imageIDs, bounds: bounds)
    }

    // Part of the page with nothing on it to move: only captured, copied or shared.
    static func areaSelection(outline: [CGPoint], pageID: UUID) -> InkGestureSelection? {
        guard outline.count >= 3 else { return nil }
        let bounds = outline.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        return InkGestureSelection(pageID: pageID, strokeIDs: [], bounds: bounds, outline: outline)
    }

    static func describe(_ record: InkGestureStrokeRecord) -> String {
        "\(record.points.count)pts \(describe(record.bounds)) len=\(Int(record.pathLength)) dur=\(Int((record.endedAt - record.beganAt) * 1000))ms"
    }

    static func describe(_ rect: CGRect) -> String {
        rect.isNull ? "null" : "(\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)))"
    }

    static func describe(_ point: CGPoint) -> String {
        "(\(Int(point.x)),\(Int(point.y)))"
    }
}
