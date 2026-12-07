import OSLog
import PencilKit

// The circled words that act on writing around them (asked for on 2026-11-23): "steps" explains the problem it's
// written under or beside, and "define" asks what the word just before it means. The word itself is already gone.
extension InkGestureSession {
    func explainProblem(near word: [InkGestureStrokeRecord], fallback: CGRect, pageID: UUID) {
        let area = Self.area(of: word, fallback: fallback)
        guard environment.explainingMathReader() != nil || environment.mathReader() != nil else {
            logger.notice("Steps asked for at \(Self.describe(area), privacy: .public), but no math reader is set up")
            environment.showStatus("Set up math in Settings to see the steps")
            return
        }
        let drawing = environment.drawing(pageID)
        let line = Self.lineHeight(of: area)
        let around = CGRect(x: area.minX - 900, y: area.minY - line * 6, width: area.width + 1_300, height: area.height + line * 6)
        let problem = Self.problem(near: area, in: strokeRecords(in: drawing, near: around))
        guard !problem.isEmpty, let found = Self.selection(of: Set(problem.map(\.id)), in: drawing, pageID: pageID, bounds: renderBounds(of:)) else {
            logger.info("Nothing written just above or before the steps word at \(Self.describe(area), privacy: .public)")
            trace.log("explain-steps", pageID: pageID, fields: ["word": Self.describe(area), "problem": "none"])
            environment.showStatus("Write steps under or beside a problem")
            return
        }
        logger.info("Explaining the \(problem.count) strokes at \(Self.describe(found.bounds), privacy: .public) for the steps word at \(Self.describe(area), privacy: .public)")
        trace.log("explain-steps", pageID: pageID, fields: ["word": Self.describe(area), "problem": Self.describe(found.bounds),
                                                            "strokes": "\(problem.count)"])
        if selection != nil { endSelection() }
        selection = found
        solveSelection(explains: true)
    }

    func defineWord(before word: [InkGestureStrokeRecord], fallback: CGRect, pageID: UUID) {
        let area = Self.area(of: word, fallback: fallback)
        guard let reader = environment.mathReader() else {
            logger.notice("A definition asked for at \(Self.describe(area), privacy: .public), but no reader is set up")
            environment.showStatus("Set up math in Settings to define words")
            return
        }
        let heights = word.map(\.bounds.height).filter { $0 >= 4 }.sorted()
        let xHeight = heights.isEmpty ? max(8, area.height / 1.6) : heights[heights.count / 2]
        let drawing = environment.drawing(pageID)
        let around = CGRect(x: area.minX - 1_200, y: area.minY - xHeight, width: 1_200 + area.width, height: area.height + xHeight * 2)
        let target = Self.word(before: area, xHeight: xHeight, in: strokeRecords(in: drawing, near: around))
        guard !target.isEmpty else {
            logger.info("No word just before the define word at \(Self.describe(area), privacy: .public)")
            trace.log("define", pageID: pageID, fields: ["word": Self.describe(area), "target": "none"])
            environment.showStatus("Write define just after a word")
            return
        }
        let bounds = target.reduce(CGRect.null) { $0.union($1.bounds) }
        logger.info("Defining the \(target.count) strokes at \(Self.describe(bounds), privacy: .public) before the define word")
        trace.log("define", pageID: pageID, fields: ["word": Self.describe(area), "target": Self.describe(bounds), "strokes": "\(target.count)"])
        if selection != nil { endSelection() }
        askInWords(target, request: .define, reader: reader, pageID: pageID)
    }

    nonisolated static func area(of word: [InkGestureStrokeRecord], fallback: CGRect) -> CGRect {
        let bounds = word.reduce(CGRect.null) { $0.union($1.bounds) }
        return bounds.isNull ? fallback : bounds
    }

    nonisolated static func lineHeight(of word: CGRect) -> CGFloat { max(28, word.height) }

    // The problem a circled "steps" is about: writing just before it on its line, or else writing up to about three
    // lines above it that stands over it. Either way it's grown the way the writing before an "=" is (MathRegion), so
    // a fraction or an integral comes whole.
    nonisolated static func problem(near word: CGRect, in records: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let beside = MathRegion.cluster(leftOf: CGRect(x: word.minX, y: word.midY - 2, width: 20, height: 4), in: records)
        if !beside.isEmpty { return beside }
        let line = lineHeight(of: word)
        let above = records.filter { $0.bounds.midY < word.minY }
        guard let seed = above.filter({ stroke in
            stroke.bounds.minX < word.maxX && stroke.bounds.maxX > word.minX && word.minY - stroke.bounds.maxY <= line * 3
        }).max(by: { $0.bounds.maxY < $1.bounds.maxY }) else { return [] }
        // Grown back from the end of the seed's row, as from an "=" written there.
        let gapLimit = max(60, line * 1.8)
        let row = above
            .filter { $0.bounds.minY <= seed.bounds.midY && $0.bounds.maxY >= seed.bounds.midY && $0.bounds.minX >= seed.bounds.minX }
            .sorted { $0.bounds.minX < $1.bounds.minX }
        var end = seed.bounds.maxX
        for stroke in row {
            guard stroke.bounds.minX - end <= gapLimit else { break }
            end = max(end, stroke.bounds.maxX)
        }
        return MathRegion.cluster(leftOf: CGRect(x: end + 2, y: seed.bounds.midY - 2, width: 20, height: 4), in: above)
    }

    // The word just before a circled "define" on its line: strokes leftwards from it until a gap wider than letters
    // leave inside a word.
    nonisolated static func word(before define: CGRect, xHeight: CGFloat, in records: [InkGestureStrokeRecord]) -> [InkGestureStrokeRecord] {
        let row = records
            .filter { $0.bounds.minY <= define.maxY && $0.bounds.maxY >= define.minY && $0.bounds.midY >= define.minY
                && $0.bounds.midY <= define.maxY && $0.bounds.maxX <= define.minX + xHeight * 0.3 }
            .sorted { $0.bounds.maxX > $1.bounds.maxX }
        guard let nearest = row.first, define.minX - nearest.bounds.maxX <= xHeight * 3 else { return [] }
        let letterGap = xHeight * 0.65
        var taken: [InkGestureStrokeRecord] = []
        var left = nearest.bounds.minX
        for stroke in row {
            guard stroke.bounds.maxX >= left - letterGap else { break }
            taken.append(stroke)
            left = min(left, stroke.bounds.minX)
        }
        return taken.sorted { $0.bounds.minX < $1.bounds.minX }
    }
}
