import CoreGraphics
import Foundation
import ImageIO
import OSLog
import Vision

private let segmenterLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting")

// Splits a line of ink into its characters. With the text known (a verified math reading), strokes that share most
// of their width are one mark and marks pair with characters left to right; a line whose mark count doesn't match
// its text is skipped rather than guessed at. Without it, Vision reads the line and its word boxes do the same job.
enum HandwritingSegmenter {
    // Characters a math label can carry that aren't written as their own mark.
    private static let unwritten: Set<Character> = ["*"]

    // Groups of ink indices, left to right. Strokes sharing most of their width are one mark, measured both as
    // written and with the line's slant taken out: a leaning stem slides off its own crossbar as written, while a
    // misjudged slant would pull the bars of an "=" apart. An upright stroke counts as 4 pt wide so a crossbar can
    // claim it. Strokes that touch and share some width (the two strokes of a 4 meeting at the bar's end) are one
    // mark too.
    static func marks(_ inks: [HandwritingInk]) -> [[Int]] {
        let lean = HandwritingMath.slantEstimate(inks.map { $0.points.map { CGPoint(x: $0.x, y: -$0.y) } }, step: 2)
        let slant = lean.weight > 0 ? min(max(lean.mean, -0.2), 0.9) : 0
        func span(_ points: [CGPoint]) -> ClosedRange<CGFloat> {
            let bounds = points.bounds
            let half = max(bounds.width, 4) / 2
            return (bounds.midX - half)...(bounds.midX + half)
        }
        let raw = inks.map { span($0.points) }
        let upright = inks.map { ink in span(ink.points.map { CGPoint(x: $0.x + $0.y * slant, y: $0.y) }) }
        func shared(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> CGFloat {
            let overlap = min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
            return overlap / max(min(a.upperBound - a.lowerBound, b.upperBound - b.lowerBound), 0.001)
        }
        func joined(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> ClosedRange<CGFloat> {
            min(a.lowerBound, b.lowerBound)...max(a.upperBound, b.upperBound)
        }
        let order = inks.indices.sorted { raw[$0].lowerBound < raw[$1].lowerBound }
        var groups: [(raw: ClosedRange<CGFloat>, upright: ClosedRange<CGFloat>, members: [Int])] = []
        for index in order {
            if let last = groups.last {
                let share = max(shared(last.raw, raw[index]), shared(last.upright, upright[index]))
                if share >= 0.7 || (share >= 0.25 && last.members.contains { touching(inks[$0].points, inks[index].points) }) {
                    groups[groups.count - 1] = (joined(last.raw, raw[index]), joined(last.upright, upright[index]), last.members + [index])
                    continue
                }
            }
            groups.append((raw[index], upright[index], [index]))
        }
        return groups.map { $0.members.sorted { inks[$0].start < inks[$1].start } }
    }

    private static func touching(_ a: [CGPoint], _ b: [CGPoint], within gap: CGFloat = 2) -> Bool {
        guard a.bounds.insetBy(dx: -gap, dy: -gap).intersects(b.bounds) else { return false }
        for point in b {
            if a.count == 1, point.distance(to: a[0]) <= gap { return true }
            for (p, q) in zip(a, a.dropFirst()) where point.distance(toSegment: p, q) <= gap { return true }
        }
        return false
    }

    // Pairs ink with `text` (spaces mark word gaps). Nil when the marks and characters don't line up one to one.
    static func align(_ inks: [HandwritingInk], text: String, source: HandwritingLine.Source) -> HandwritingLine? {
        var groups = marks(inks)
        let wanted = text.filter { !$0.isWhitespace }.count
        // A lesson asks for space between characters, so its widest gaps are the character boundaries: pieces of one
        // character (a "d"'s bowl and stem, the strokes of an "H") merge across the narrowest gaps until they match.
        // A confirmed reading's text is certain too, and a pen lift inside an "m" or "k" leaves its pieces nearer each
        // other than letters are; a few extra marks merge the same way, many mean the text isn't this ink's.
        if source == .lesson || (source == .confirmed && groups.count * 2 <= wanted * 3), groups.count > wanted, wanted > 0 {
            groups = mergedAcrossNarrowestGaps(groups, inks: inks, to: wanted)
        }
        for variant in variants(of: text) {
            var characters: [(Character, Bool)] = []
            var pendingSpace = false
            for character in variant {
                if character.isWhitespace { pendingSpace = !characters.isEmpty; continue }
                characters.append((character, pendingSpace))
                pendingSpace = false
            }
            guard characters.count == groups.count else { continue }
            let letters = zip(characters, groups).map { pair, group in
                HandwritingLetter(character: pair.0, inks: group.map { inks[$0] }, startsWord: pair.1)
            }
            return HandwritingLine(letters: letters, source: source)
        }
        segmenterLog.debug("\(groups.count) marks don't match the \(text.filter { !$0.isWhitespace }.count) characters of \(text, privacy: .private); not learning from it")
        return nil
    }

    static func mergedAcrossNarrowestGaps(_ groups: [[Int]], inks: [HandwritingInk], to count: Int) -> [[Int]] {
        func span(_ group: [Int]) -> (minX: CGFloat, maxX: CGFloat) {
            let xs = group.flatMap { inks[$0].points.map(\.x) }
            return (xs.min() ?? 0, xs.max() ?? 0)
        }
        var merged = groups.sorted { span($0).minX < span($1).minX }
        while merged.count > count {
            let gaps = zip(merged, merged.dropFirst()).map { span($1).minX - span($0).maxX }
            guard let narrowest = gaps.indices.min(by: { gaps[$0] < gaps[$1] }) else { break }
            merged[narrowest] = (merged[narrowest] + merged[narrowest + 1]).sorted { inks[$0].start < inks[$1].start }
            merged.remove(at: narrowest + 1)
        }
        return merged
    }

    // The text as given, then without characters a reader adds that the hand doesn't write ("2*x" for "2x").
    private static func variants(of text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = String(trimmed.filter { !unwritten.contains($0) })
        return bare == trimmed ? [trimmed] : [trimmed, bare]
    }

    // MARK: Vision

    // Below this, Vision's reading of a line is a guess, and a guess teaches the hand the wrong letters.
    static let minimumConfidence: Float = 0.9

    // Reads `inks` with Vision's handwriting model and returns each confidently read line, segmented. Runs on the
    // caller's thread; call it off the main actor.
    static func transcribe(_ inks: [HandwritingInk], minimumConfidence: Float = minimumConfidence) -> [HandwritingLine] {
        guard !inks.isEmpty, let picture = HandwritingPicture(inks) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        let handler = VNImageRequestHandler(cgImage: picture.image, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            segmenterLog.error("Vision couldn't read \(inks.count) strokes (\(picture.image.width)x\(picture.image.height) px): \(String(reflecting: error), privacy: .public)")
            return []
        }
        var lines: [HandwritingLine] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            guard candidate.confidence >= minimumConfidence else {
                segmenterLog.debug("Vision read \(candidate.string, privacy: .private) at confidence \(candidate.confidence); too unsure to learn from")
                continue
            }
            lines += segment(candidate, inks: inks, picture: picture)
        }
        segmenterLog.info("Vision read \(request.results?.count ?? 0) lines in \(inks.count) strokes; \(lines.count) usable")
        return lines
    }

    // Each word's strokes are the ones Vision's word box covers most of; inside a word, marks pair with letters.
    private static func segment(_ candidate: VNRecognizedText, inks: [HandwritingInk], picture: HandwritingPicture) -> [HandwritingLine] {
        let text = candidate.string
        var words: [(word: String, box: CGRect)] = []
        // Split on spaces only: "12+7" is one written word, and punctuation is ink like any letter.
        var start: String.Index?
        for index in text.indices + [text.endIndex] {
            let isSpace = index == text.endIndex || text[index].isWhitespace
            if !isSpace, start == nil { start = index }
            guard isSpace, let begin = start else { continue }
            start = nil
            guard let box = try? candidate.boundingBox(for: begin..<index)?.boundingBox else { continue }
            words.append((String(text[begin..<index]), picture.pageRect(normalized: box)))
        }
        guard !words.isEmpty else { return [] }
        var owner = [Int?](repeating: nil, count: inks.count)
        for (index, ink) in inks.enumerated() {
            let bounds = ink.bounds.insetBy(dx: -1, dy: -1)
            let area = max(bounds.width * bounds.height, 1)
            let best = words.indices.max { overlap(bounds, words[$0].box) < overlap(bounds, words[$1].box) }
            if let best, overlap(bounds, words[best].box) / area >= 0.5 { owner[index] = best }
        }
        var letters: [HandwritingLetter] = []
        for (wordIndex, entry) in words.enumerated() {
            let wordInks = inks.indices.filter { owner[$0] == wordIndex }.map { inks[$0] }
            guard let line = align(wordInks, text: entry.word, source: .transcription) else {
                // One unmatched word ends the line: letters after it would be measured across a gap that isn't there.
                break
            }
            var wordLetters = line.letters
            if !letters.isEmpty, !wordLetters.isEmpty { wordLetters[0].startsWord = true }
            letters += wordLetters
        }
        return letters.count >= 2 ? [HandwritingLine(letters: letters, source: .transcription)] : []
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }
}

// Ink drawn black on white at a scale Vision reads well, with the mapping back to page points.
struct HandwritingPicture {
    let image: CGImage
    let pageBounds: CGRect
    let scale: CGFloat

    init?(_ inks: [HandwritingInk], margin: CGFloat = 16, longestSide: CGFloat = 2048) {
        let bounds = inks.reduce(CGRect.null) { $0.union($1.bounds) }
        guard !bounds.isNull else { return nil }
        let area = bounds.insetBy(dx: -margin, dy: -margin)
        let scale = min(2, longestSide / max(area.width, area.height))
        let width = Int((area.width * scale).rounded(.up)), height = Int((area.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Page y runs down; the bitmap's runs up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -area.minX, y: -area.minY)
        context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let widths = inks.map(\.width).sorted()
        context.setLineWidth(min(max(widths[widths.count / 2], 2), 6))
        for ink in inks {
            guard let first = ink.points.first else { continue }
            context.beginPath()
            context.move(to: first)
            for point in ink.points.dropFirst() { context.addLine(to: point) }
            if ink.points.count == 1 { context.addLine(to: CGPoint(x: first.x + 0.5, y: first.y)) }
            context.strokePath()
        }
        guard let image = context.makeImage() else { return nil }
        self.image = image
        self.pageBounds = area
        self.scale = scale
    }

    // Vision's normalized boxes have their origin at the bottom left.
    func pageRect(normalized box: CGRect) -> CGRect {
        CGRect(
            x: pageBounds.minX + box.minX * pageBounds.width,
            y: pageBounds.minY + (1 - box.maxY) * pageBounds.height,
            width: box.width * pageBounds.width,
            height: box.height * pageBounds.height
        )
    }
}
