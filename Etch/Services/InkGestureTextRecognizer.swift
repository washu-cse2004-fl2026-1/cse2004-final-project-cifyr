import OSLog
import PencilKit

protocol InkGestureTextRecognizing: Sendable {
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String?
    // The top reading first. When `accepts` turns it down, the `vocabulary` words PencilKit also finds
    // covering the strokes follow, best matches only.
    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String]
    // Reads strokes just written, while the writer pauses, so a loop drawn around exactly them is read at once.
    func readAhead(drawing: PKDrawing, strokeIDs: Set<UUID>, vocabulary: [String], accepts: @Sendable (String) -> Bool) async
}

extension InkGestureTextRecognizing {
    func readAhead(drawing: PKDrawing, strokeIDs: Set<UUID>, vocabulary: [String], accepts: @Sendable (String) -> Bool) async {}

    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String] {
        [await recognizedText(drawing: drawing, strokeIDs: strokeIDs)].compactMap { $0 }
    }
}

actor InkGestureTextRecognizer: InkGestureTextRecognizing {
    private let recognizer: PKStrokeRecognizer
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "text-recognizer")
    // A search match must cover this much of the circled ink, so a command word inside a longer note doesn't count.
    static let searchCoverage = 0.8
    static let searchStrokeLimit = 40
    static let searchCandidateLimit = 12
    static let searchBudget: Duration = .milliseconds(450)
    // The tap waits on the search, so it stops at `searchBudget`; tests of what it finds pass more, so the answer
    // doesn't depend on how busy the Mac is.
    let budget: Duration

    // Vocabulary words ordered by how few letter edits turn the reading into them; far-off words are dropped.
    static func nearest(to reading: String, in vocabulary: [String], limit: Int) -> [String] {
        let read = reading.lowercased().filter(\.isLetter)
        guard !read.isEmpty else { return [] }
        let allowed = max(2, read.count / 2)
        var scored: [(word: String, distance: Int)] = []
        for word in vocabulary {
            let distance = InkGestureSemanticParser.editDistance(read, word.lowercased().filter(\.isLetter))
            if distance <= allowed { scored.append((word, distance)) }
        }
        scored.sort { $0.distance != $1.distance ? $0.distance < $1.distance : $0.word < $1.word }
        return scored.prefix(limit).map(\.word)
    }

    init(preferredLanguages: [Locale.Language]? = nil, searchBudget: Duration = InkGestureTextRecognizer.searchBudget) {
        recognizer = PKStrokeRecognizer(preferredLanguages: preferredLanguages)
        budget = searchBudget
    }

    // Recognizes only the strokes the loop selected so surrounding notes never leak into the command text.
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        await takeTurn()
        defer { endTurn() }
        return await read(Self.centerline(of: selected(drawing, strokeIDs)))
    }

    // PencilKit's recognizer holds one drawing. Awaiting it lets another read in, which could swap the drawing between
    // this read's update and its text: a cancelled "12x7=" read handed its 84 to a new "5+5=". One read at a time.
    private var reading = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func takeTurn() async {
        guard reading else {
            reading = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func endTurn() {
        if waiting.isEmpty { reading = false } else { waiting.removeFirst().resume() }
    }

    // Readings of strokes read ahead, by what the strokes are; a few, since only the latest words get looped.
    private var readAheads: [(key: String, readings: [String])] = []
    static let readAheadLimit = 4

    static func readAheadKey(_ strokes: [PKStroke]) -> String {
        strokes.map { "\($0.id.uuidString):\(InkMerge.fingerprint($0))" }.sorted().joined(separator: ";")
    }

    func readAhead(drawing: PKDrawing, strokeIDs: Set<UUID>, vocabulary: [String], accepts: @Sendable (String) -> Bool) async {
        let key = Self.readAheadKey(selected(drawing, strokeIDs))
        guard !key.isEmpty, !readAheads.contains(where: { $0.key == key }) else { return }
        await takeTurn()
        defer { endTurn() }
        guard !Task.isCancelled else { return }
        let found = await search(drawing: drawing, strokeIDs: strokeIDs, vocabulary: vocabulary, accepts: accepts)
        guard !Task.isCancelled else { return }
        readAheads.append((key, found))
        if readAheads.count > Self.readAheadLimit { readAheads.removeFirst(readAheads.count - Self.readAheadLimit) }
        logger.debug("Read ahead \(strokeIDs.count) strokes as \(found, privacy: .public)")
    }

    // PencilKit's search looks through its other readings, so a scrawled "teal" read as "tea" is still found.
    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String] {
        await takeTurn()
        defer { endTurn() }
        let key = Self.readAheadKey(selected(drawing, strokeIDs))
        if let early = readAheads.first(where: { $0.key == key }) {
            logger.info("Loop read from the reading taken while the writer paused: \(early.readings, privacy: .public)")
            return early.readings
        }
        return await search(drawing: drawing, strokeIDs: strokeIDs, vocabulary: vocabulary, accepts: accepts)
    }

    // How many times PencilKit was asked to read; tests check a read-ahead saves one.
    private(set) var searchCount = 0

    private func search(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String] {
        searchCount += 1
        let centerline = Self.centerline(of: selected(drawing, strokeIDs))
        #if DEBUG
        let started = ContinuousClock.now
        defer { print("ETCH-PERF readings \(centerline.strokes.count) strokes total \(ContinuousClock.now - started)") }
        #endif
        let top = await read(centerline)
        #if DEBUG
        print("ETCH-PERF top read \(top ?? "<nil>") after \(ContinuousClock.now - started)")
        #endif
        if let top, accepts(top) { return [top] }
        // Commands are a few short words; a circled paragraph is a selection, so it isn't searched at all.
        let words = top?.split(whereSeparator: \.isWhitespace).count ?? 0
        guard centerline.strokes.count <= Self.searchStrokeLimit, (top?.count ?? 0) <= 24, words <= 3 else {
            return [top ?? ""]
        }
        guard let top, !top.isEmpty else { return [] }
        let ids = Set(centerline.strokes.map(\.id))
        // Each search costs ~120 ms on an iPad Air once a loop holds a couple dozen strokes, so only the words
        // spelled closest to what was read are tried, within a fixed budget.
        let candidates = Self.nearest(to: top, in: vocabulary, limit: Self.searchCandidateLimit)
        let deadline = ContinuousClock.now + budget
        var best: [String] = []
        var bestCoverage = 0.0
        for word in candidates {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            let coverage = await recognizer.coverage(of: word, strokeIDs: ids)
            guard coverage >= Self.searchCoverage else { continue }
            if coverage > bestCoverage {
                best = [word]
                bestCoverage = coverage
            } else if coverage == bestCoverage {
                best.append(word)
            }
        }
        logger.info("Top reading \(top, privacy: .public) is not usable; search of \(candidates, privacy: .public) found \(best, privacy: .public)")
        return [top] + best
    }

    private func selected(_ drawing: PKDrawing, _ strokeIDs: Set<UUID>) -> [PKStroke] {
        drawing.strokes.filter { strokeIDs.contains($0.id) }
    }

    private func read(_ drawing: PKDrawing) async -> String? {
        await recognizer.updateDrawing(drawing)
        guard !Task.isCancelled else { return nil }
        return await recognizer.recognizedText()
    }

    static let centerlineWidth: CGFloat = 2.5

    // Each stroke redrawn as a thin, even black line through its middle, so wide highlighter or marker
    // letters read like pen. Only the parts left after partial erasing are kept.
    static func centerline(of strokes: [PKStroke]) -> PKDrawing {
        let ink = PKInk(.monoline, color: .black)
        let range = PKInk.InkType.monoline.validWidthRange
        let width = min(max(centerlineWidth, range.lowerBound), range.upperBound)
        var result: [PKStroke] = []
        for stroke in strokes {
            let ranges = stroke.maskedPathRanges.isEmpty && stroke.mask == nil
                ? [0...CGFloat(max(stroke.path.count - 1, 0))]
                : stroke.maskedPathRanges
            for visible in ranges {
                let points = stroke.path.interpolatedPoints(in: visible, by: .distance(2)).map { point in
                    PKStrokePoint(
                        location: point.location.applying(stroke.transform),
                        timeOffset: point.timeOffset,
                        size: CGSize(width: width, height: width),
                        opacity: 1,
                        force: 1,
                        azimuth: 0,
                        altitude: .pi / 2
                    )
                }
                guard !points.isEmpty else { continue }
                result.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)))
            }
        }
        return PKDrawing(strokes: result)
    }
}

extension PKStrokeRecognizer {
    // Search results aren't Sendable, so they're reduced to a number here, on the recognizer's own actor.
    func coverage(of query: String, strokeIDs: Set<UUID>, fullWordsOnly: Bool = true) async -> Double {
        guard !strokeIDs.isEmpty else { return 0 }
        let results = await search(query, fullWordsOnly: fullWordsOnly)
        return results.map { Double($0.strokes.intersection(strokeIDs).count) / Double(strokeIDs.count) }.max() ?? 0
    }
}
