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
    case color(InkNamedColor)
    case tool(InkGestureTool)
    case width(CGFloat)
    case paper(InkGesturePaper)
    case paste
    case undo
    case redo
    case newPage
    case menu
}

enum InkGestureMilestone: Equatable, Sendable {
    case wrote
    case command(InkGestureSemanticAction)
    case toolSwitched(DrawingToolKind)
    case shapeCleaned
    case scratchedOut
    case selected
    case moved
    case resized
    case menuDrawn
    case colorCycled
    case answerWritten
    case undone
    case redone
}

// Each event is new even when the same milestone repeats, so observers see every one.
struct InkGestureMilestoneEvent: Equatable, Sendable {
    let id = UUID()
    let milestone: InkGestureMilestone
}

enum InkGestureParseOutcome: Equatable, Sendable {
    case action(InkGestureSemanticAction, normalized: String)
    case rejected(normalized: String, reason: String)
}

enum InkGestureSemanticParser {
    // Strict allowlist; fuzzy matching only kicks in when exactly one keyword is a single edit away.
    private static let keywords: [String: InkGestureSemanticAction] = [
        "pen": .tool(.pen), "pens": .tool(.pen), "pencil": .tool(.pen), "p": .tool(.pen),
        "eraser": .tool(.eraser), "erase": .tool(.eraser), "erasers": .tool(.eraser), "e": .tool(.eraser),
        "marker": .tool(.marker), "markers": .tool(.marker), "h": .tool(.marker), "m": .tool(.marker),
        "highlighter": .tool(.marker), "highlight": .tool(.marker),
        "blank": .paper(.blank), "plain": .paper(.blank),
        "line": .paper(.ruled), "lines": .paper(.ruled), "lined": .paper(.ruled),
        "rule": .paper(.ruled), "ruled": .paper(.ruled),
        "grid": .paper(.grid), "grids": .paper(.grid), "graph": .paper(.grid),
        "dot": .paper(.dotted), "dots": .paper(.dotted), "dotted": .paper(.dotted),
        "paste": .paste, "undo": .undo, "redo": .redo,
        "new page": .newPage, "add page": .newPage, "next page": .newPage,
        "menu": .menu, "tools": .menu
    ]

    // Words worth searching for when the top reading isn't a command. Single letters are left out: alone they match too much.
    static let searchVocabulary: [String] = {
        let words = keywords.keys.filter { $0.count >= 3 } + InkColorCatalog.allNames
        return Array(Set(words)).sorted()
    }()

    // The top reading when it's a command; otherwise search matches, used only when they all mean the same thing.
    static func choose(from readings: [String]) -> String? {
        guard let top = readings.first else { return nil }
        if parse(top) != nil { return top }
        let matches = readings.dropFirst().filter { parse($0) != nil }
        let meanings = Set(matches.compactMap(parse).map(meaning))
        guard meanings.count == 1, let match = matches.max(by: { $0.count < $1.count }) else { return top.isEmpty ? nil : top }
        return match
    }

    // Colors are the same when their ink is, so "navy" and "navy blue" agree.
    private static func meaning(_ action: InkGestureSemanticAction) -> String {
        if case .color(let color) = action { return "color \(color.red) \(color.green) \(color.blue)" }
        return String(describing: action)
    }

    static func parse(_ recognizedText: String) -> InkGestureSemanticAction? {
        if case .action(let action, _) = evaluate(recognizedText) { return action }
        return nil
    }

    static func evaluate(_ recognizedText: String) -> InkGestureParseOutcome {
        let token = normalize(recognizedText)
        guard !token.isEmpty else { return .rejected(normalized: token, reason: "no text recognized") }

        if let action = keywords[token] {
            return .action(action, normalized: token)
        }
        if let width = parseWidth(token) {
            return .action(.width(width), normalized: token)
        }
        if let color = InkColorCatalog.color(named: token) {
            return .action(.color(color), normalized: token)
        }
        if let fuzzy = fuzzyKeyword(token) {
            return .action(fuzzy, normalized: token)
        }
        return .rejected(normalized: token, reason: "not a command word")
    }

    static func normalize(_ text: String) -> String {
        var token = text.lowercased()
            .replacingOccurrences(of: #"(\d),(\d)"#, with: "$1.$2", options: .regularExpression)
            .replacingOccurrences(of: #"[\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[!?;:"'`’“”()\[\]{}*_~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        while let last = token.last, ".,-".contains(last) { token.removeLast() }
        while let first = token.first, ",-".contains(first) || (first == "." && !(token.dropFirst().first?.isNumber ?? false)) {
            token.removeFirst()
        }
        return token.trimmingCharacters(in: .whitespaces)
    }

    static let widthRange: ClosedRange<CGFloat> = 0.5...200

    // Handwriting recognition often reads digits as look-alike letters next to "pt".
    private static func parseWidth(_ token: String) -> CGFloat? {
        let pattern = #"^((?:[0-9lio|zsbgq]{1,3})?(?:\.[0-9lioszbgq]{1,2})?)\s*-?\s*(pt|pts|point|points|pf|px)$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)),
              let valueRange = Range(match.range(at: 1), in: token) else { return nil }
        let digits = token[valueRange].map { character -> Character in
            switch character {
            case "l", "i", "|": "1"
            case "o": "0"
            case "z": "2"
            case "s": "5"
            case "b": "6"
            case "g", "q": "9"
            default: character
            }
        }
        guard digits.contains(where: \.isNumber),
              let value = Double(String(digits).hasPrefix(".") ? "0" + String(digits) : String(digits)),
              widthRange.contains(CGFloat(value)) else { return nil }
        return CGFloat(value)
    }

    private static func fuzzyKeyword(_ token: String) -> InkGestureSemanticAction? {
        let compact = token.replacingOccurrences(of: "grey", with: "gray").filter { $0.isLetter }
        guard compact.count >= 5, compact.count == token.filter({ $0 != " " }).count else { return nil }
        var near: [InkGestureSemanticAction] = keywords
            .filter { !$0.key.contains(" ") && $0.key.count >= 5 && editDistance(compact, $0.key) == 1 }
            .map(\.value)
        near += InkColorCatalog.allKeys
            .filter { $0.count >= 5 && editDistance(compact, $0) == 1 }
            .compactMap { InkColorCatalog.color(named: $0).map(InkGestureSemanticAction.color) }
        let actions = Set(near.map { String(describing: $0) })
        guard actions.count == 1 else { return nil }
        return near.first
    }

    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(
                    previous[j] + 1,
                    current[j - 1] + 1,
                    previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                )
            }
            previous = current
        }
        return previous[b.count]
    }
}

struct InkGestureEnclosureMatch: Equatable, Sendable {
    let bounds: CGRect
    let selectedStrokeIDs: Set<UUID>
    let closureGap: CGFloat
}

struct InkGestureEnclosureEvaluation: Equatable, Sendable {
    var match: InkGestureEnclosureMatch?
    var rejection: String?
    var closureGap: CGFloat = 0
    var permittedGap: CGFloat = 0
    var areaRatio: CGFloat = 0
    var bounds: CGRect = .null
    var containedRatios: [UUID: CGFloat] = [:]
}

enum InkGestureEnclosureRecognizer {
    static func match(
        enclosure: InkGestureStrokeRecord,
        content: [InkGestureStrokeRecord],
        minimumDimension: CGFloat = 30,
        minimumContainedSampleRatio: CGFloat = 0.58
    ) -> InkGestureEnclosureMatch? {
        evaluate(
            enclosure: [enclosure],
            content: content,
            minimumDimension: minimumDimension,
            minimumContainedSampleRatio: minimumContainedSampleRatio
        ).match
    }

    // Multi-stroke loops are joined end-to-start in drawing order, flipping a stroke when that closes the seam better.
    static func evaluate(
        enclosure strokes: [InkGestureStrokeRecord],
        content: [InkGestureStrokeRecord],
        minimumDimension: CGFloat = 30,
        minimumContainedSampleRatio: CGFloat = 0.58
    ) -> InkGestureEnclosureEvaluation {
        var evaluation = InkGestureEnclosureEvaluation()
        let ordered = strokes.sorted { $0.beganAt < $1.beganAt }
        var joined: [CGPoint] = []
        for stroke in ordered {
            let forward = deduplicated(stroke.points)
            guard let lastJoined = joined.last, let first = forward.first, let last = forward.last else {
                joined += forward
                continue
            }
            joined += lastJoined.distance(to: first) <= lastJoined.distance(to: last) ? forward : forward.reversed()
        }
        let points = deduplicated(joined)
        guard points.count >= 8 else {
            evaluation.rejection = "too few points (\(points.count))"
            return evaluation
        }

        let bounds = points.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
        let pathLength = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        evaluation.bounds = bounds
        let minimum = min(bounds.width, bounds.height)
        let maximum = max(bounds.width, bounds.height)
        guard minimum >= minimumDimension else {
            evaluation.rejection = "too small (\(Int(minimum)) < \(Int(minimumDimension)))"
            return evaluation
        }
        guard maximum / max(minimum, 1) <= 6.5 else {
            evaluation.rejection = "too thin (aspect \(String(format: "%.1f", maximum / max(minimum, 1))))"
            return evaluation
        }
        guard let first = points.first else { return evaluation }

        // Gap is checked before wrap-around so a half loop reports "loop open" and can wait for its second stroke.
        let gap = closureGap(points)
        let permittedGap = permittedClosureGap(for: bounds)
        evaluation.closureGap = gap
        evaluation.permittedGap = permittedGap
        guard gap <= permittedGap else {
            evaluation.rejection = "loop open (gap \(Int(gap)) > \(Int(permittedGap)))"
            return evaluation
        }
        guard pathLength >= (bounds.width + bounds.height) * 1.2 else {
            evaluation.rejection = "does not wrap around (path \(Int(pathLength)))"
            return evaluation
        }

        let polygon = points + [first]
        let area = abs(signedArea(of: polygon))
        evaluation.areaRatio = area / max(bounds.width * bounds.height, 1)
        guard evaluation.areaRatio >= 0.16 else {
            evaluation.rejection = "encloses too little area (\(String(format: "%.2f", evaluation.areaRatio)))"
            return evaluation
        }

        let enclosureIDs = Set(strokes.map(\.id))
        var selected: Set<UUID> = []
        for stroke in content where !enclosureIDs.contains(stroke.id) && !stroke.points.isEmpty {
            let samples = resample(stroke.points, targetCount: 24)
            let contained = samples.filter { pointInPolygon($0, polygon: polygon) }.count
            let ratio = CGFloat(contained) / CGFloat(samples.count)
            evaluation.containedRatios[stroke.id] = ratio
            let center = CGPoint(x: stroke.bounds.midX, y: stroke.bounds.midY)
            if ratio >= minimumContainedSampleRatio || (ratio >= 0.3 && pointInPolygon(center, polygon: polygon)) {
                selected.insert(stroke.id)
            }
        }

        guard !selected.isEmpty else {
            evaluation.rejection = "no ink inside"
            return evaluation
        }
        evaluation.match = InkGestureEnclosureMatch(bounds: bounds, selectedStrokeIDs: selected, closureGap: gap)
        return evaluation
    }

    // Tolerance grows with the loop: a big loop around a paragraph can stay open by much more than a loop around one word.
    static func permittedClosureGap(for bounds: CGRect) -> CGFloat {
        let a = bounds.width / 2, b = bounds.height / 2
        // Ramanujan's ellipse perimeter.
        let perimeter = CGFloat.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
        return max(22, min(bounds.width, bounds.height) * 0.62, perimeter * 0.17)
    }

    // How far the loop is from closing. An end that overshoots or crosses back over the start counts as closed.
    static func closureGap(_ points: [CGPoint]) -> CGFloat {
        guard let first = points.first, let last = points.last, points.count >= 4 else { return .infinity }
        let quarter = max(2, points.count / 4)
        let head = Array(points.prefix(quarter))
        let tail = Array(points.suffix(quarter))
        var gap = first.distance(to: last)
        // Only a path that went all the way around can pass its own start; an arrow's barb folding back can't.
        guard abs(sweep(points)) >= 320 else { return gap }
        for (a, b) in zip(head, head.dropFirst()) {
            gap = min(gap, distanceFromSegment(last, start: a, end: b))
        }
        for (a, b) in zip(tail, tail.dropFirst()) {
            gap = min(gap, distanceFromSegment(first, start: a, end: b))
        }
        return gap
    }

    // Degrees the path turns around the middle of its bounds, measured with the bounds squashed to a square
    // so long loops around a line of writing count the same as round ones.
    static func sweep(_ points: [CGPoint]) -> CGFloat {
        let bounds = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let halfWidth = max(bounds.width / 2, 1), halfHeight = max(bounds.height / 2, 1)
        var total: CGFloat = 0
        var previous: CGFloat?
        for point in points {
            let angle = atan2((point.y - bounds.midY) / halfHeight, (point.x - bounds.midX) / halfWidth)
            if let previous {
                var step = angle - previous
                if step > .pi { step -= 2 * .pi } else if step < -.pi { step += 2 * .pi }
                total += step
            }
            previous = angle
        }
        return total * 180 / .pi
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
        maximumInterval: TimeInterval = 0.35,
        maximumDistance: CGFloat = 12
    ) -> Bool {
        guard taps.count == 2 else { return false }
        let interval = taps[1].timestamp - taps[0].timestamp
        // Real double taps land 0.1-0.25 s apart on the same spot; faster pairs are the tip bouncing.
        return interval >= 0.05 && interval <= maximumInterval &&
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

    // Shaft is a long, flat line; the head is a smaller chevron drawn at one end of it.
    static func isArrowShaft(_ stroke: InkGestureStrokeRecord) -> Bool {
        let bounds = stroke.bounds
        return stroke.points.count >= 2 &&
            bounds.width >= 48 &&
            bounds.height <= max(12, bounds.width * 0.18) &&
            stroke.pathLength <= bounds.width * 1.3
    }

    static func twoStrokeArrowDirection(shaft: InkGestureStrokeRecord, head: InkGestureStrokeRecord) -> InkGestureDirection? {
        guard isArrowShaft(shaft) else { return nil }
        let line = shaft.bounds
        let chevron = head.bounds
        guard chevron.height >= 12,
              chevron.height <= max(80, line.width * 0.8),
              chevron.width >= 6,
              chevron.width <= line.width * 0.6,
              abs(chevron.midY - line.midY) <= max(12, chevron.height * 0.4),
              head.pathLength >= chevron.height * 1.2 else { return nil }

        // The chevron's apex sits on the shaft end it points toward, and its arms open back along the shaft.
        let reach = max(16, chevron.width * 0.8)
        if abs(chevron.minX - line.minX) <= reach, chevron.midX < line.midX,
           let apex = head.points.min(by: { $0.x < $1.x }), abs(apex.y - line.midY) <= chevron.height * 0.35 + 6 {
            return .left
        }
        if abs(chevron.maxX - line.maxX) <= reach, chevron.midX > line.midX,
           let apex = head.points.max(by: { $0.x < $1.x }), abs(apex.y - line.midY) <= chevron.height * 0.35 + 6 {
            return .right
        }
        return nil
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
    case previousColor
    // The answer to handwritten arithmetic, written at `origin` (its baseline start) in letters `xHeight` tall.
    case writeAnswer(String, origin: CGPoint, xHeight: CGFloat)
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

extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}
