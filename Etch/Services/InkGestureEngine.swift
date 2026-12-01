import CoreGraphics
import Foundation

struct InkGestureStrokeRecord: Equatable, Sendable {
    let id: UUID
    let points: [CGPoint]
    let beganAt: TimeInterval
    let endedAt: TimeInterval
    // Read many times per stroke by the classifiers; the points never change, so both are worked out once.
    let bounds: CGRect
    let pathLength: CGFloat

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
        bounds = points.bounds
        pathLength = points.pathLength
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
    case deletePage
    // Takes every stroke off the page; pictures and a PDF under it stay. One undo brings the writing back.
    case clearPage
    case menu
    // "30 mph to km/h": written after the circled words, which stay.
    case convert(UnitConversion)
    // Listens, and writes what's said in the writer's hand where the word was.
    case dictate
    // Asks for typed text and writes it in the writer's hand where the word was: a quick way to see the learned hand.
    case typeText
    // Asks for a photo and places it where the word was.
    case image
    // Opens the page editor for the notebook.
    case pages
    // Opens the list of everything that can be written and circled, and the gestures (InkCommandGuide).
    case help
    // Renames the notebook: nil asks for the name, "rename Biology" carries it as written.
    case rename(String?)
    // Makes a notebook and opens it.
    case newNotebook
    // Explains the math problem just above the word or before it on its line, with its worked steps.
    case explainSteps
    // Asks the reader what the word just before it on its line means, and offers the answer under it.
    case define
}

enum InkGestureMilestone: Equatable, Sendable {
    case command(InkGestureSemanticAction)
    case toolSwitched(DrawingToolKind)
    case shapeCleaned
    case scratchedOut
    case selected
    case moved
    case resized
    case menuDrawn
    case colorCycled
    case answerShown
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
        // No "m" or "h" for marker: a zigzag scribble reads as either.
        "marker": .tool(.marker), "markers": .tool(.marker),
        "highlighter": .tool(.marker), "highlight": .tool(.marker),
        "blank": .paper(.blank), "plain": .paper(.blank),
        "line": .paper(.ruled), "lines": .paper(.ruled), "lined": .paper(.ruled),
        "rule": .paper(.ruled), "ruled": .paper(.ruled),
        "grid": .paper(.grid), "grids": .paper(.grid), "graph": .paper(.grid),
        "dot": .paper(.dotted), "dots": .paper(.dotted), "dotted": .paper(.dotted),
        "paste": .paste, "undo": .undo, "redo": .redo,
        "new page": .newPage, "add page": .newPage, "next page": .newPage,
        // "delete" alone deletes the page too: the glow reads destructive and undo brings the page back.
        "delete": .deletePage, "delete page": .deletePage, "remove page": .deletePage, "delete this page": .deletePage,
        // Asked for on 2026-11-23: "clear to clear all your text from the page".
        "clear": .clearPage, "clear page": .clearPage, "clear all": .clearPage, "clear this page": .clearPage,
        "erase all": .clearPage, "erase page": .clearPage,
        "menu": .menu, "tools": .menu,
        "dictate": .dictate, "dictation": .dictate, "listen": .dictate, "voice": .dictate, "speak": .dictate,
        "text": .typeText, "type": .typeText, "type text": .typeText,
        "image": .image, "images": .image, "photo": .image, "picture": .image,
        "pages": .pages, "page editor": .pages, "edit pages": .pages,
        // Asked for on 2026-11-23, with "rename <name>", "define" and "?" (symbolKeywords).
        "help": .help, "commands": .help, "what can i do": .help,
        "rename": .rename(nil), "rename notebook": .rename(nil), "rename this notebook": .rename(nil), "title": .rename(nil),
        "new notebook": .newNotebook, "new note": .newNotebook,
        "steps": .explainSteps, "explain": .explainSteps, "show steps": .explainSteps, "show work": .explainSteps,
        "define": .define
    ]

    // Written alone, a symbol has no letters for `normalize` to keep.
    static let symbolKeywords: [String: InkGestureSemanticAction] = ["?": .help]

    // Every word the table takes, grouped by what it does and shortest first, for the list a circled "help" opens.
    static var keywordGroups: [(action: InkGestureSemanticAction, words: [String])] {
        var groups: [String: (action: InkGestureSemanticAction, words: [String])] = [:]
        for (word, action) in keywords.merging(symbolKeywords, uniquingKeysWith: { $1 }) {
            groups[meaning(action), default: (action, [])].words.append(word)
        }
        return groups.values.map { group in
            (group.action, group.words.sorted { $0.count != $1.count ? $0.count < $1.count : $0 < $1 })
        }
    }

    // Words worth searching for when the top reading isn't a command. Single letters are left out: alone they match too much.
    static let searchVocabulary: [String] = {
        let words = keywords.keys.filter { $0.count >= 3 } + InkColorCatalog.allNames
        return Array(Set(words)).sorted()
    }()

    // The top reading when it's a command; otherwise search matches, used only when they all mean the same thing.
    // Ink that reads as no text at all is never a command, and a match must be about as long as what was read: a
    // two-letter scrawl can't be "highlighter".
    static func choose(from readings: [String]) -> String? {
        guard let top = readings.first, !top.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if parse(top) != nil { return top }
        let matches = readings.dropFirst().filter { reading in
            guard let action = parse(reading), !exactOnly(action) else { return false }
            return reading.count <= top.count * 2 + 1
        }
        let meanings = Set(matches.compactMap(parse).map(meaning))
        guard meanings.count == 1, let match = matches.max(by: { $0.count < $1.count }) else { return top.isEmpty ? nil : top }
        return match
    }

    // Colors are the same when their ink is, so "navy" and "navy blue" agree.
    private static func meaning(_ action: InkGestureSemanticAction) -> String {
        if case .color(let color) = action { return "color \(color.red) \(color.green) \(color.blue)" }
        return String(describing: action)
    }

    // Whether the reading is the command exactly as spelled, not a near miss fixed by fuzzy matching: only then does a
    // confirmed command say what each written character was.
    static func isLiteral(_ recognizedText: String) -> Bool {
        if UnitConversion.parse(recognizedText) != nil || renameTarget(recognizedText) != nil { return true }
        if symbolKeywords[recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)] != nil { return true }
        let token = normalize(recognizedText)
        return keywords[token] != nil || InkColorCatalog.color(named: token) != nil
    }

    static func parse(_ recognizedText: String) -> InkGestureSemanticAction? {
        if case .action(let action, _) = evaluate(recognizedText) { return action }
        return nil
    }

    static func evaluate(_ recognizedText: String) -> InkGestureParseOutcome {
        let symbol = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let action = symbolKeywords[symbol] { return .action(action, normalized: symbol) }
        let token = normalize(recognizedText)
        guard !token.isEmpty else { return .rejected(normalized: token, reason: "no text recognized") }
        // Before normalizing loses the case that tells mL from ML and the slash in km/h.
        if let conversion = UnitConversion.parse(recognizedText) {
            return .action(.convert(conversion), normalized: token)
        }

        if let action = keywords[token] {
            return .action(action, normalized: token)
        }
        if let name = renameTarget(recognizedText) {
            return .action(.rename(name), normalized: token)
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
    // Compiled once: every circled word is checked against it.
    private static let widthPattern = try! NSRegularExpression(
        pattern: #"^((?:[0-9lio|zsbgq]{1,3})?(?:\.[0-9lioszbgq]{1,2})?)\s*-?\s*(pt|pts|point|points|pf|px)$"#
    )

    private static func parseWidth(_ token: String) -> CGFloat? {
        let expression = widthPattern
        guard let match = expression.firstMatch(in: token, range: NSRange(token.startIndex..., in: token)),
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

    // "rename Biology notes": the name as written, case and all; nil when nothing follows the word.
    static func renameTarget(_ recognizedText: String) -> String? {
        let line = recognizedText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard let match = line.range(of: #"^rename\s+((to|as)\s+)?"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        var name = String(line[match.upperBound...]).trimmingCharacters(in: .whitespaces)
        while let last = name.last, ".,;:".contains(last) { name.removeLast() }
        guard name.contains(where: { $0.isLetter || $0.isNumber }), !["to", "as"].contains(name.lowercased()) else { return nil }
        return name
    }

    // Wiping a page is offered only for the word written as it's spelled: "clean" is one letter from "clear", and a
    // second guess of the recognizer's isn't what was written. The words added on 2026-11-23 are ordinary words in
    // notes too ("title", "steps", "define"), so a near miss ("titles", "stems", "defined") is never taken for one.
    static func exactOnly(_ action: InkGestureSemanticAction) -> Bool {
        switch action {
        case .clearPage, .help, .rename, .newNotebook, .explainSteps, .define: true
        default: false
        }
    }

    private static func fuzzyKeyword(_ token: String) -> InkGestureSemanticAction? {
        let compact = token.replacingOccurrences(of: "grey", with: "gray").filter { $0.isLetter }
        guard compact.count >= 5, compact.count == token.filter({ $0 != " " }).count else { return nil }
        var near: [InkGestureSemanticAction] = keywords
            .filter { !$0.key.contains(" ") && $0.key.count >= 5 && !exactOnly($0.value) && editDistance(compact, $0.key) == 1 }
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
    // Multi-stroke loops are joined end-to-start in drawing order, flipping a stroke when that closes the seam better.
    // `scale` is the session's gestureScale: zoomed in, the size floors shrink with the page, so at 4x a loop around a
    // word 25 page points tall (100 on screen) isn't "too small". Zoomed out they stay as tuned. `content` is gathered
    // only once the stroke passes as a loop.
    static func evaluate(
        enclosure strokes: [InkGestureStrokeRecord],
        content: @autoclosure () -> [InkGestureStrokeRecord],
        minimumDimension: CGFloat = 30,
        minimumContainedSampleRatio: CGFloat = 0.58,
        scale: CGFloat = 1
    ) -> InkGestureEnclosureEvaluation {
        let handScale = scale.isFinite && scale > 0 ? scale : 1
        let scale = scale.isFinite ? max(scale, 1) : 1
        let minimumDimension = minimumDimension / scale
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

        let bounds = points.bounds
        let pathLength = points.pathLength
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
        let wide = isWideSweep(points, bounds: bounds, pathLength: pathLength, handScale: handScale)
        let permittedGap = wide ? max(permittedClosureGap(for: bounds, floor: 22 / scale), perimeter(of: bounds) * wideSweepGapShare)
            : permittedClosureGap(for: bounds, floor: 22 / scale)
        evaluation.closureGap = gap
        evaluation.permittedGap = permittedGap
        guard gap <= permittedGap else {
            evaluation.rejection = "loop open (gap \(Int(gap)) > \(Int(permittedGap)))"
            return evaluation
        }
        guard pathLength >= (wide ? perimeter(of: bounds) * 0.6 : (bounds.width + bounds.height) * 1.2) else {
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
        for stroke in content() where !enclosureIDs.contains(stroke.id) && !stroke.points.isEmpty {
            let samples = stroke.points.resampled(count: 24)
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
    static func permittedClosureGap(for bounds: CGRect, floor: CGFloat = 22) -> CGFloat {
        max(floor, min(bounds.width, bounds.height) * 0.62, perimeter(of: bounds) * 0.17)
    }

    // Ramanujan's ellipse perimeter.
    static func perimeter(of bounds: CGRect) -> CGFloat {
        let a = bounds.width / 2, b = bounds.height / 2
        return CGFloat.pi * (3 * (a + b) - ((3 * a + b) * (a + 3 * b)).squareRoot())
    }

    // A big, quick loop is often left a third open: on the iPad (2026-11-25/30) a C a page tall, a three-quarter loop
    // drawn in 0.3 s and loops whose end curled inside all came back "loop open". Writing is never this big, and arches,
    // brackets and lines don't turn this far, so a loop large in the hand that went most of the way round may stay open
    // by a third of its perimeter (an arch measured 0.41, the real loops 0.21-0.32).
    static let wideSweepGapShare: CGFloat = 0.34
    // In the hand's movement (page points times gestureScale); the iPad's real ones measured 210 and up.
    static let wideSweepMinimumSize: CGFloat = 120

    static func isWideSweep(_ points: [CGPoint], bounds: CGRect, pathLength: CGFloat, handScale: CGFloat) -> Bool {
        guard min(bounds.width, bounds.height) * handScale >= wideSweepMinimumSize else { return false }
        // Turned at least 230 degrees, or (begun inside it, so the turn reads short) drawn longer than its own outline.
        return abs(sweep(points)) >= 230 || pathLength >= perimeter(of: bounds) * 1.2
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
            gap = min(gap, last.distance(toSegment: a, b))
        }
        for (a, b) in zip(tail, tail.dropFirst()) {
            gap = min(gap, first.distance(toSegment: a, b))
        }
        return gap
    }

    // Degrees the path turns around the middle of its bounds, measured with the bounds squashed to a square
    // so long loops around a line of writing count the same as round ones.
    static func sweep(_ points: [CGPoint]) -> CGFloat {
        let bounds = points.bounds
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
            if point.distance(toSegment: start, end) <= 2 {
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

    // `maximumGap` is the longest pause allowed between the bars. Strokes are in screen points; `scale` is the zoom
    // (screen points per page point at the page fit).
    static func isColorCycleMark(_ strokes: [InkGestureStrokeRecord], maximumGap: TimeInterval = 0.65, scale: CGFloat = 1) -> Bool {
        guard strokes.count == 2 else { return false }
        let spatial = strokes.sorted { $0.bounds.midX < $1.bounds.midX }
        let first = spatial[0]
        let second = spatial[1]
        let chronological = strokes.sorted { $0.beganAt < $1.beganAt }
        let timingGap = chronological[1].beganAt - chronological[0].endedAt
        guard let firstLean = barLean(first), let secondLean = barLean(second),
              timingGap >= -0.05,
              timingGap <= maximumGap,
              // Slanted writing leans both bars alike; "/\" and "\/" lean apart.
              abs(firstLean - secondLean) <= 12 else { return false }

        let separation = second.bounds.midX - first.bounds.midX
        let averageHeight = (first.bounds.height + second.bounds.height) / 2
        let overlap = max(0, min(first.bounds.maxY, second.bounds.maxY) - max(first.bounds.minY, second.bounds.minY))
        // Short bars are often drawn as far apart as they are tall (measured: 40 pt bars 40 pt apart). The 58 is on the
        // page: at 6x on the iPad, bars 13 page points apart measured 78 on screen and were turned away.
        return separation >= 7 && separation <= min(58 * max(scale, 1), averageHeight * 1.1) &&
            overlap / max(first.bounds.height, second.bounds.height) >= 0.58
    }

    // A long, flat, straight stroke: the menu line, or half of a circle-and-line dial.
    static func isFlatLine(_ stroke: InkGestureStrokeRecord) -> Bool {
        let bounds = stroke.bounds
        return stroke.points.count >= 2 &&
            bounds.width >= 48 &&
            bounds.height <= max(12, bounds.width * 0.18) &&
            stroke.pathLength <= bounds.width * 1.3
    }

    // Bars of "||" lean up to this far from upright: slanted handwriting draws them at 10-20 degrees.
    static let barLeanLimit: CGFloat = 22

    // Degrees a quick straight upright stroke leans right at its top (negative leans left); nil for anything else.
    static func barLean(_ stroke: InkGestureStrokeRecord) -> CGFloat? {
        guard isBarShaped(stroke), stroke.endedAt >= stroke.beganAt, stroke.endedAt - stroke.beganAt <= 0.8 else { return nil }
        return lean(stroke)
    }

    // A straight stroke at least 28 points tall standing within barLeanLimit of upright, however long it took.
    static func isBarShaped(_ stroke: InkGestureStrokeRecord) -> Bool {
        let bounds = stroke.bounds
        guard stroke.points.count >= 2, bounds.height >= 28,
              let first = stroke.points.first, let last = stroke.points.last,
              abs(last.y - first.y) >= bounds.height * 0.82,
              let lean = lean(stroke), abs(lean) <= barLeanLimit else { return false }
        let chord = first.distance(to: last)
        guard stroke.pathLength <= chord * 1.2 else { return false }
        // Straight: no point strays from the line between its ends by more than a wobble.
        let dx = last.x - first.x, dy = last.y - first.y
        return stroke.points.allSatisfy { abs(dy * ($0.x - first.x) - dx * ($0.y - first.y)) / max(chord, 1) <= max(5, chord * 0.1) }
    }

    private static func lean(_ stroke: InkGestureStrokeRecord) -> CGFloat? {
        guard let first = stroke.points.first, let last = stroke.points.last, first.y != last.y else { return nil }
        let (top, bottom) = first.y < last.y ? (first, last) : (last, first)
        return atan2(top.x - bottom.x, bottom.y - top.y) * 180 / .pi
    }

}

enum InkGestureProposalKind: Equatable, Sendable {
    case semantic(InkGestureSemanticAction)
    case selection(Set<UUID>)
    case togglePenEraser
    case cycleColor
    case previousColor
    // The answer to handwritten math, one entry per written line, starting at `origin` (the first line's baseline start)
    // in letters `xHeight` tall. Empty while Claude is still working it out.
    case writeAnswer([String], origin: CGPoint, xHeight: CGFloat)
    case undo
    case redo

    // Short enough for every log line: a selection says how many strokes, not which.
    var logName: String {
        if case .selection(let ids) = self { return "selection(\(ids.count))" }
        return String(describing: self)
    }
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
    let glow: InkGestureGlow

    init(
        id: UUID = UUID(),
        kind: InkGestureProposalKind,
        bounds: CGRect,
        triggerStrokeIDs: Set<UUID>,
        glow: InkGestureGlow = .action
    ) {
        self.id = id
        self.kind = kind
        self.bounds = bounds
        self.triggerStrokeIDs = triggerStrokeIDs
        self.glow = glow
    }

    func acceptsFingerTap(at point: CGPoint, padding: CGFloat = 18) -> Bool {
        bounds.insetBy(dx: -padding, dy: -padding).contains(point)
    }
}

