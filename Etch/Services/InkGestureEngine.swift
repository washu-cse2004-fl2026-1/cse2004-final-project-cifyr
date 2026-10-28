import CoreGraphics
import Foundation

struct InkGestureStrokeRecord: Equatable, Sendable {
    let id: UUID
    let points: [CGPoint]
    let beganAt: TimeInterval
    let endedAt: TimeInterval

    init(
        id: UUID = UUID(),
        points: [CGPoint],
        beganAt: TimeInterval,
        endedAt: TimeInterval
    ) {
        self.id = id
        self.points = points
        self.beganAt = beganAt
        self.endedAt = endedAt
    }

    var bounds: CGRect {
        points.reduce(into: CGRect.null) { bounds, point in
            bounds = bounds.union(CGRect(origin: point, size: .zero))
        }
    }

    var pathLength: CGFloat {
        zip(points, points.dropFirst()).reduce(0) { length, pair in
            length + pair.0.distance(to: pair.1)
        }
    }
}

struct InkGestureTapRecord: Equatable, Sendable {
    let location: CGPoint
    let timestamp: TimeInterval
}

enum InkGestureColor: String, CaseIterable, Equatable, Sendable {
    case black
    case red
    case blue
}

enum InkGestureTool: String, Equatable, Sendable {
    case pen
    case eraser
    case marker
}

enum InkGesturePaper: String, Equatable, Sendable {
    case blank
    case ruled
    case grid
    case dotted
}

enum InkGestureSemanticAction: Equatable, Sendable {
    case color(InkGestureColor)
    case tool(InkGestureTool)
    case width(CGFloat)
    case paper(InkGesturePaper)
}

enum InkGestureSemanticParser {
    static func parse(_ recognizedText: String) -> InkGestureSemanticAction? {
        let token = normalize(recognizedText)

        if let color = InkGestureColor(rawValue: token) {
            return .color(color)
        }

        switch token {
        case "pen":
            return .tool(.pen)
        case "eraser":
            return .tool(.eraser)
        case "marker", "highlighter":
            return .tool(.marker)
        case "blank":
            return .paper(.blank)
        case "line", "lined", "rule", "ruled":
            return .paper(.ruled)
        case "grid", "graph":
            return .paper(.grid)
        case "dot", "dots", "dotted":
            return .paper(.dotted)
        default:
            return parseWidth(token)
        }
    }

    private static func normalize(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func parseWidth(_ token: String) -> InkGestureSemanticAction? {
        let pattern = #"^(\d{1,2}(?:\.\d)?) (?:pt|point)$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: token,
                range: NSRange(token.startIndex..., in: token)
              ),
              match.range == NSRange(token.startIndex..., in: token),
              let valueRange = Range(match.range(at: 1), in: token),
              let value = Double(token[valueRange]),
              (1...40).contains(value) else { return nil }
        return .width(CGFloat(value))
    }
}

struct InkGestureEnclosureMatch: Equatable, Sendable {
    let bounds: CGRect
    let selectedStrokeIDs: Set<UUID>
    let closureGap: CGFloat
}

enum InkGestureEnclosureRecognizer {
    static func match(
        enclosure: InkGestureStrokeRecord,
        content: [InkGestureStrokeRecord],
        minimumDimension: CGFloat = 30,
        minimumContainedSampleRatio: CGFloat = 0.58
    ) -> InkGestureEnclosureMatch? {
        let points = deduplicated(enclosure.points)
        guard points.count >= 8 else { return nil }

        let bounds = enclosure.bounds
        let minimum = min(bounds.width, bounds.height)
        let maximum = max(bounds.width, bounds.height)
        guard minimum >= minimumDimension,
              maximum / max(minimum, 1) <= 5.5,
              enclosure.pathLength >= (bounds.width + bounds.height) * 1.25,
              let first = points.first,
              let last = points.last else { return nil }

        let gap = first.distance(to: last)
        let permittedGap = min(48, max(minimum * 0.62, enclosure.pathLength * 0.08))
        guard gap <= permittedGap else { return nil }

        let polygon = points + [first]
        let area = abs(signedArea(of: polygon))
        guard area >= bounds.width * bounds.height * 0.16 else { return nil }

        let selected = content.compactMap { stroke -> UUID? in
            guard stroke.id != enclosure.id, !stroke.points.isEmpty else { return nil }
            let samples = resample(stroke.points, targetCount: 24)
            let contained = samples.filter { pointInPolygon($0, polygon: polygon) }.count
            let ratio = CGFloat(contained) / CGFloat(samples.count)
            return ratio >= minimumContainedSampleRatio ? stroke.id : nil
        }

        guard !selected.isEmpty else { return nil }
        return InkGestureEnclosureMatch(
            bounds: bounds,
            selectedStrokeIDs: Set(selected),
            closureGap: gap
        )
    }

    private static func deduplicated(_ points: [CGPoint]) -> [CGPoint] {
        points.reduce(into: []) { result, point in
            if result.last?.distance(to: point) ?? .infinity > 0.5 {
                result.append(point)
            }
        }
    }

    private static func signedArea(of polygon: [CGPoint]) -> CGFloat {
        zip(polygon, polygon.dropFirst()).reduce(0) { area, pair in
            area + pair.0.x * pair.1.y - pair.1.x * pair.0.y
        } / 2
    }

    private static func pointInPolygon(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 4 else { return false }
        var inside = false
        for index in 0..<(polygon.count - 1) {
            let start = polygon[index]
            let end = polygon[index + 1]
            if distanceFromSegment(point, start: start, end: end) <= 2 {
                return true
            }
            let crossesY = (start.y > point.y) != (end.y > point.y)
            guard crossesY else { continue }
            let crossingX = (end.x - start.x) * (point.y - start.y) / (end.y - start.y) + start.x
            if point.x < crossingX {
                inside.toggle()
            }
        }
        return inside
    }

    private static func distanceFromSegment(_ point: CGPoint, start: CGPoint, end: CGPoint) -> CGFloat {
        let delta = CGPoint(x: end.x - start.x, y: end.y - start.y)
        let lengthSquared = delta.x * delta.x + delta.y * delta.y
        guard lengthSquared > 0 else { return point.distance(to: start) }
        let projection = ((point.x - start.x) * delta.x + (point.y - start.y) * delta.y) / lengthSquared
        let t = min(1, max(0, projection))
        let nearest = CGPoint(x: start.x + delta.x * t, y: start.y + delta.y * t)
        return point.distance(to: nearest)
    }

    private static func resample(_ points: [CGPoint], targetCount: Int) -> [CGPoint] {
        guard points.count > 1, targetCount > 1 else { return points }
        let lengths = zip(points, points.dropFirst()).map { $0.distance(to: $1) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return [points[0]] }

        return (0..<targetCount).map { index in
            let target = total * CGFloat(index) / CGFloat(targetCount - 1)
            var traversed: CGFloat = 0
            for segmentIndex in lengths.indices {
                let next = traversed + lengths[segmentIndex]
                if target <= next || segmentIndex == lengths.indices.last {
                    let segmentLength = max(lengths[segmentIndex], 0.001)
                    let fraction = (target - traversed) / segmentLength
                    let start = points[segmentIndex]
                    let end = points[segmentIndex + 1]
                    return CGPoint(
                        x: start.x + (end.x - start.x) * fraction,
                        y: start.y + (end.y - start.y) * fraction
                    )
                }
                traversed = next
            }
            return points.last ?? .zero
        }
    }
}

enum InkGestureDirection: Equatable, Sendable {
    case left
    case right
}

enum InkGestureClassifier {
    static func isQuickDoubleTap(
        _ taps: [InkGestureTapRecord],
        maximumInterval: TimeInterval = 0.38,
        maximumDistance: CGFloat = 32
    ) -> Bool {
        guard taps.count == 2 else { return false }
        let interval = taps[1].timestamp - taps[0].timestamp
        return interval > 0 && interval <= maximumInterval &&
            taps[0].location.distance(to: taps[1].location) <= maximumDistance
    }

    static func isColorCycleMark(_ strokes: [InkGestureStrokeRecord]) -> Bool {
        guard strokes.count == 2 else { return false }
        let spatial = strokes.sorted { $0.bounds.midX < $1.bounds.midX }
        let first = spatial[0]
        let second = spatial[1]
        let chronological = strokes.sorted { $0.beganAt < $1.beganAt }
        let timingGap = chronological[1].beganAt - chronological[0].endedAt
        guard isVerticalLine(first), isVerticalLine(second),
              timingGap >= -0.05,
              timingGap <= 0.65 else { return false }

        let separation = second.bounds.midX - first.bounds.midX
        let averageHeight = (first.bounds.height + second.bounds.height) / 2
        let overlap = max(0, min(first.bounds.maxY, second.bounds.maxY) - max(first.bounds.minY, second.bounds.minY))
        return separation >= 7 && separation <= min(58, averageHeight * 0.9) &&
            overlap / max(first.bounds.height, second.bounds.height) >= 0.58
    }

    static func arrowDirection(_ stroke: InkGestureStrokeRecord) -> InkGestureDirection? {
        let points = stroke.points
        let bounds = stroke.bounds
        guard points.count >= 5,
              bounds.width >= 48,
              bounds.height >= 20,
              bounds.width / bounds.height >= 1.35,
              stroke.pathLength >= bounds.width * 1.45 else { return nil }

        let leftCandidate = arrowScore(points: points, bounds: bounds, direction: .left)
        let rightCandidate = arrowScore(points: points, bounds: bounds, direction: .right)
        guard max(leftCandidate, rightCandidate) >= 5 else { return nil }
        guard abs(leftCandidate - rightCandidate) >= 2 else { return nil }
        return leftCandidate > rightCandidate ? .left : .right
    }

    private static func isVerticalLine(_ stroke: InkGestureStrokeRecord) -> Bool {
        let bounds = stroke.bounds
        guard stroke.points.count >= 2,
              bounds.height >= 28,
              bounds.width <= max(8, bounds.height * 0.22),
              stroke.endedAt >= stroke.beganAt,
              stroke.endedAt - stroke.beganAt <= 0.8,
              let first = stroke.points.first,
              let last = stroke.points.last else { return false }
        return abs(last.y - first.y) >= bounds.height * 0.82 &&
            stroke.pathLength <= bounds.height * 1.28
    }

    private static func arrowScore(
        points: [CGPoint],
        bounds: CGRect,
        direction: InkGestureDirection
    ) -> Int {
        let tipX = direction == .right ? bounds.maxX : bounds.minX
        let tailX = direction == .right ? bounds.minX : bounds.maxX
        let tipTolerance = bounds.width * 0.1
        let tailTolerance = bounds.width * 0.16
        let tipPoints = points.filter { abs($0.x - tipX) <= tipTolerance }
        guard let tip = tipPoints.min(by: { abs($0.y - bounds.midY) < abs($1.y - bounds.midY) }) else { return 0 }

        var score = 0
        if abs(tip.y - bounds.midY) <= bounds.height * 0.28 { score += 1 }
        if tipPoints.count >= 2 { score += 1 }

        let tailPoints = points.filter { abs($0.x - tailX) <= tailTolerance }
        if tailPoints.contains(where: { abs($0.y - tip.y) <= max(8, bounds.height * 0.22) }) {
            score += 2
        }

        let headDepth = bounds.width * 0.48
        let headPoints = points.filter { point in
            let behindTip = direction == .right ? tip.x - point.x : point.x - tip.x
            return behindTip >= bounds.width * 0.12 && behindTip <= headDepth
        }
        if headPoints.contains(where: { $0.y <= tip.y - bounds.height * 0.18 }) { score += 1 }
        if headPoints.contains(where: { $0.y >= tip.y + bounds.height * 0.18 }) { score += 1 }

        let shaftSpan = points.filter { abs($0.y - tip.y) <= max(8, bounds.height * 0.2) }
        if let minimumX = shaftSpan.map(\.x).min(), let maximumX = shaftSpan.map(\.x).max(),
           maximumX - minimumX >= bounds.width * 0.55 {
            score += 1
        }
        return score
    }
}

enum InkGestureProposalKind: Equatable, Sendable {
    case semantic(InkGestureSemanticAction)
    case selection(Set<UUID>)
    case togglePenEraser
    case cycleColor
    case undo
    case redo
}

enum InkGestureGlow: Equatable, Sendable {
    case action
    case selection
    case destructive
}

struct InkGestureProposal: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: InkGestureProposalKind
    let bounds: CGRect
    let triggerStrokeIDs: Set<UUID>
    let generation: UInt64
    let createdAt: TimeInterval
    let glow: InkGestureGlow

    init(
        id: UUID = UUID(),
        kind: InkGestureProposalKind,
        bounds: CGRect,
        triggerStrokeIDs: Set<UUID>,
        generation: UInt64,
        createdAt: TimeInterval,
        glow: InkGestureGlow = .action
    ) {
        self.id = id
        self.kind = kind
        self.bounds = bounds
        self.triggerStrokeIDs = triggerStrokeIDs
        self.generation = generation
        self.createdAt = createdAt
        self.glow = glow
    }

    func acceptsFingerTap(at point: CGPoint, padding: CGFloat = 18) -> Bool {
        bounds.insetBy(dx: -padding, dy: -padding).contains(point)
    }
}

enum InkGestureTransientState: Equatable, Sendable {
    case idle(generation: UInt64)
    case proposed(InkGestureProposal)

    var generation: UInt64 {
        switch self {
        case .idle(let generation): generation
        case .proposed(let proposal): proposal.generation
        }
    }
}

struct InkGestureRecognitionGeneration: Equatable, Sendable {
    private(set) var current: UInt64 = 0

    mutating func next() -> UInt64 {
        current &+= 1
        return current
    }

    mutating func invalidate() {
        current &+= 1
    }

    func isCurrent(_ candidate: UInt64) -> Bool {
        candidate == current
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}
