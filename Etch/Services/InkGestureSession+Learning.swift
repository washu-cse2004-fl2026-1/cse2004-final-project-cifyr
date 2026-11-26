import OSLog
import PencilKit

// Worked steps written onto a page, watched for a while: erased soon after, the writer knew the rules they named;
// still there after `workKeptAfter`, the writer kept them. Marked by creation date, which a move, recolor or reweight
// keeps while giving the stroke a new ID.
struct LearnerWatchEntry: Equatable {
    let pageID: UUID
    let marks: Set<TimeInterval>
    // The answer written with the steps: gone too, the writer took back the whole answer (an undo), which says nothing
    // about the rules.
    var answerMarks: Set<TimeInterval> = []
    let skills: [String]
    let writtenAt: TimeInterval
}

extension InkGestureSession {
    static let workKeptAfter: TimeInterval = 600

    // Steps for an answer asked for with Explain, when the reader gave some. Laid out under the problem, clear of other
    // ink on the page.
    func workLayout(for reading: MathReading, region: MathRegion.Region, answer: CGRect, xHeight: CGFloat,
                    hand: HandwritingHand?, drawing: PKDrawing, triggers: Set<UUID>, pageID: UUID) -> MathWorkLayout? {
        guard reading.kind != .question, let steps = reading.answer?.work, !steps.isEmpty else { return nil }
        let skills = reading.skills ?? []
        let problemIDs = Set(region.strokes.map(\.id)).union(triggers)
        let problem = region.strokes.reduce(CGRect.null) { $0.union($1.bounds) }
        let others = drawing.strokes.filter { !problemIDs.contains($0.id) }.map(renderBounds(of:))
        return MathWorkLayout.layout(steps: steps, skills: skills, problem: problem, answer: answer, xHeight: xHeight, hand: hand,
                                     avoiding: others, page: environment.sheetBounds(pageID))
    }

    func watchWork(_ written: [(line: Int, strokes: [PKStroke])], layout: MathWorkLayout, answer: [PKStroke], pageID: UUID) {
        guard let learner = environment.learner else { return }
        let now = environment.now()
        let answerMarks = Set(answer.map(\.path.creationDate.timeIntervalSinceReferenceDate))
        var named: Set<String> = []
        for (line, strokes) in written where layout.lines.indices.contains(line) && !layout.lines[line].skills.isEmpty {
            named.formUnion(layout.lines[line].skills)
            learnerWatch.append(LearnerWatchEntry(pageID: pageID, marks: Set(strokes.map(\.path.creationDate.timeIntervalSinceReferenceDate)),
                                                  answerMarks: answerMarks, skills: layout.lines[line].skills, writtenAt: now))
        }
        // Skills no line names stand with the steps as a whole: erasing them all says the writer didn't need them.
        let unnamed = layout.skills.filter { !named.contains($0) }
        if !unnamed.isEmpty {
            learnerWatch.append(LearnerWatchEntry(pageID: pageID, marks: Set(written.flatMap(\.strokes).map(\.path.creationDate.timeIntervalSinceReferenceDate)),
                                                  answerMarks: answerMarks, skills: unnamed, writtenAt: now))
        }
        learner.explained(layout.skills)
        logger.info("Watching \(written.count) written steps for \(layout.skills.joined(separator: ", "), privacy: .public)")
    }

    // Settles watched steps: mostly gone means erased, still there after `workKeptAfter` means kept.
    func reviewLearnerWork() {
        guard !learnerWatch.isEmpty, let learner = environment.learner else { return }
        let now = environment.now()
        var marksByPage: [UUID: Set<TimeInterval>] = [:]
        var waiting: [LearnerWatchEntry] = []
        for entry in learnerWatch {
            guard environment.isLoaded(entry.pageID) else {
                waiting.append(entry)
                continue
            }
            // As saved, not as shown: steps lifted for a drag or hidden under a proposal are still there.
            let page = persistableDrawing(for: entry.pageID, shown: environment.drawing(entry.pageID))
            let marks = marksByPage[entry.pageID] ?? Set(page.strokes.map(\.path.creationDate.timeIntervalSinceReferenceDate))
            marksByPage[entry.pageID] = marks
            let left = entry.marks.intersection(marks).count
            if left * 2 < entry.marks.count, entry.answerMarks.intersection(marks).count * 2 < entry.answerMarks.count {
                logger.info("Steps for \(entry.skills.joined(separator: ", "), privacy: .public) went with their answer; learning nothing from it")
            } else if left * 2 < entry.marks.count {
                logger.info("Steps for \(entry.skills.joined(separator: ", "), privacy: .public) were erased (\(left) of \(entry.marks.count) strokes left)")
                trace.log("learner", pageID: entry.pageID, fields: ["erased": entry.skills.joined(separator: ", ")])
                learner.erased(entry.skills)
            } else if now - entry.writtenAt >= Self.workKeptAfter {
                logger.info("Steps for \(entry.skills.joined(separator: ", "), privacy: .public) were kept")
                trace.log("learner", pageID: entry.pageID, fields: ["kept": entry.skills.joined(separator: ", ")])
                learner.kept(entry.skills)
            } else {
                waiting.append(entry)
            }
        }
        learnerWatch = waiting
    }

    // A circled line of words that asks something: it ends in "?" or opens with a question word. Math is the selection
    // bar's Solve, not this.
    nonisolated static func isQuestion(_ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 4, words.contains(where: \.isLetter), words.contains(" ") || words.hasSuffix("?") else { return false }
        if words.hasSuffix("?") { return true }
        let first = words.lowercased().split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
        return ["what", "why", "how", "who", "when", "where", "which", "define", "explain"].contains(first)
    }

    // The circled question goes to the reader; the answer shows faintly under it and a tap writes it.
    func askQuestion(about selected: InkGestureSelection, request: MathRegion.Region.Request = .question) {
        guard let reader = environment.mathReader() else {
            logger.info("A \(String(describing: request), privacy: .public) was asked, but no reader is set up to answer it")
            environment.showStatus(request == .define ? "Set up math in Settings to define words" : "Set up math in Settings to answer this")
            return
        }
        let drawing = environment.drawing(selected.pageID)
        let records = drawing.strokes.filter { selected.strokeIDs.contains($0.id) }.map(cachedRecord)
        guard !records.isEmpty else { return }
        let bounds = records.reduce(CGRect.null) { $0.union($1.bounds) }
        logger.info("Asking the selected question \(selected.recognizedText ?? "", privacy: .public) at \(Self.describe(bounds), privacy: .public)")
        trace.log("question", pageID: selected.pageID, fields: ["raw": selected.recognizedText ?? "", "bounds": Self.describe(bounds)])
        endSelection()
        askInWords(records, request: request, reader: reader, pageID: selected.pageID)
    }

    // Writing asked about in words (a circled question, a word to define): the answer shows faintly under it, from its
    // left edge, and a tap writes it.
    func askInWords(_ records: [InkGestureStrokeRecord], request: MathRegion.Region.Request, reader: @escaping MathRemoteReader, pageID: UUID) {
        let bounds = records.reduce(CGRect.null) { $0.union($1.bounds) }
        let heights = records.map(\.bounds.height).filter { $0 >= 4 }.sorted()
        let xHeight = min(40, max(8, (heights.isEmpty ? 24 : heights[heights.count / 2]) / 1.4))
        // The answer reads as a reply: under the question, from its left edge.
        let anchor = CGRect(x: bounds.minX, y: bounds.maxY + xHeight * 0.4, width: 0, height: 0)
        let region = MathRegion.Region(request: request, strokes: records, problem: records)
        let job = MathJob(pageID: pageID, equals: anchor, triggers: [], local: nil, region: region, reader: reader,
                          xHeight: xHeight, bounds: bounds.union(anchor))
        flushDeferred()
        mathOfferTask?.cancel()
        mathOfferTask = nil
        mathJob?.task?.cancel()
        mathJob = nil
        askMath(job)
    }
}
