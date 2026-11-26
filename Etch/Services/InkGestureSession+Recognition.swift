import OSLog
import PencilKit

extension InkGestureSession {
    func processSingleInteraction(_ commit: NotebookStrokeCommit, records: [InkGestureStrokeRecord]) {
        if records.count == 1, let record = records.first, tools.tool != .eraser {
            // The ink near the stroke is gathered only for a loop that passes the shape checks; most strokes are writing.
            let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [record], content: strokeRecords(in: commit.before, near: record.bounds),
                                                                    scale: gestureScale)
            traceEnclosure(evaluation, pageID: commit.pageID, strokeCount: 1)
            if let match = evaluation.match {
                proposeEnclosure(
                    match: match,
                    triggerIDs: [record.id],
                    pageID: commit.pageID,
                    before: commit.before,
                    after: commit.after
                )
                return
            }
            if evaluation.rejection == "no ink inside", proposeAreaSelection(loop: record, commit: commit) {
                return
            }
            if let kind = deferredKind(for: record, enclosureRejection: evaluation.rejection,
                                       hasContent: hasStrokes(in: commit.before, near: record.bounds)) {
                deferInteraction(commit, record: record, kind: kind)
                return
            }
        }
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Write", changed: commit.changesStrokes)
    }

    // A loop with no ink inside still offers to select the pictures in it, or on a PDF or picture page the area itself,
    // so part of the page can be captured. Ignored, the loop stays as ink.
    private func proposeAreaSelection(loop record: InkGestureStrokeRecord, commit: NotebookStrokeCommit) -> Bool {
        let polygon = record.points
        let enclosed = environment.images(commit.pageID).filter { polygon.encloses(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        if !enclosed.isEmpty {
            logger.info("Loop around \(enclosed.count) placed images; offering to select them")
        } else if environment.hasBackground(commit.pageID), min(record.bounds.width, record.bounds.height) >= Self.areaSelectionMinimum {
            logger.info("Empty loop at \(Self.describe(record.bounds), privacy: .public) on a background page; offering to select the area")
        } else {
            return false
        }
        setProposal(
            kind: .selection([]),
            label: "Tap to select",
            bounds: record.bounds,
            triggerStrokeIDs: [record.id],
            selectedStrokeIDs: [],
            pageID: commit.pageID,
            before: commit.before,
            after: commit.after
        )
        return true
    }

    func recognizeTwoStrokeGesture(previous: DeferredInteraction, current: NotebookStrokeCommit) -> Bool {
        guard previous.pageID == current.pageID,
              current.addedStrokes.count == 1,
              let currentStroke = current.addedStrokes.first else { return false }
        let currentRecord = cachedRecord(currentStroke)
        let records = [previous.record, currentRecord]
        let triggerIDs = Set(records.map(\.id))

        switch previous.kind {
        case .colorBars:
            let bars = previous.earlier + [previous.record]
            if bars.count == 2, InkGestureClassifier.isColorCycleMark([handScaled(previous.record), handScaled(currentRecord)], scale: gestureScale),
               currentRecord.bounds.midX > previous.record.bounds.midX {
                logger.debug("Third color bar; waiting for a pause to offer the previous color")
                deferInteraction(current, record: currentRecord, kind: .colorBars, before: previous.before, earlier: bars)
                return true
            }
            logger.debug("Writing went on after two bars; they were letter stems")
            return false
        case .dial:
            logger.debug("Writing went on after a circle and a line; it was a symbol such as θ")
            return false
        default:
            break
        }

        let previousHand = handScaled(previous.record), currentHand = handScaled(currentRecord)
        if let control = InkShapeRecognizer.circleControl(loop: previousHand.points, line: currentHand.points)
            ?? InkShapeRecognizer.circleControl(loop: currentHand.points, line: previousHand.points) {
            // θ, Φ and ⊕ in a formula sit among other symbols; a dial is drawn in clear space.
            let bounds = records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) }
            let loop = InkShapeRecognizer.isControlCircle(previousHand.points) ? previous.record : currentRecord
            let margin = (loop.bounds.width + loop.bounds.height) / 2 * 0.35
            if hasInk(in: previous.before, intersecting: bounds.insetBy(dx: -margin, dy: -margin)) {
                logger.debug("Circle-and-line control rejected: other ink is close by, so it is probably a symbol")
            } else {
                logger.debug("Circle-and-line control \(String(describing: control), privacy: .public); waiting for a pause")
                deferInteraction(current, record: currentRecord, kind: .dial(control), before: previous.before, earlier: [previous.record])
                return true
            }
        }

        switch previous.kind {
        case .tapOrBar:
            let taps = records.map {
                InkGestureTapRecord(location: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), timestamp: $0.endedAt)
            }
            // Two quick tip taps wait for a third: "=", ";" and dotted letters make pairs of tiny marks too.
            if records.allSatisfy(isTapMark(_:)), InkGestureClassifier.isQuickDoubleTap(taps, maximumDistance: tripleTapRadius) {
                logger.debug("Two tip taps; waiting for a third to switch to the eraser")
                deferInteraction(current, record: currentRecord, kind: .tapPair, before: previous.before, earlier: [previous.record])
                return true
            }
            if InkGestureClassifier.isColorCycleMark([previousHand, currentHand], scale: gestureScale) {
                // Adjacent ascenders ("ld", "ll", "d b") look like || too; a deliberate mark is drawn in clear space, by
                // half its height on each side, as wide as a letter at that size.
                let height = records.map(\.bounds.height).max() ?? 0
                let markBounds = records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) }.insetBy(dx: -max(10, height * 0.5), dy: -6)
                if hasInk(in: previous.before, intersecting: markBounds) {
                    logger.debug("Color-cycle bars rejected: they touch existing ink, so they are probably letter stems")
                    return false
                }
                logger.debug("Color-cycle bars recognized; waiting for a pause before offering them")
                deferInteraction(current, record: currentRecord, kind: .colorBars, before: previous.before, earlier: [previous.record])
                return true
            }
            logger.debug("Two-stroke check rejected: not a double tap or color bars")
            return false
        case .flatLine:
            // A line and a mark at its end is an arrow, a tick or punctuation: writing, never a command.
            return false
        case .tapPair:
            guard let first = previous.earlier.first, isTapMark(currentRecord),
                  InkGestureClassifier.isQuickDoubleTap([
                      InkGestureTapRecord(location: Self.center(of: previous.record), timestamp: previous.record.endedAt),
                      InkGestureTapRecord(location: Self.center(of: currentRecord), timestamp: currentRecord.endedAt)
                  ], maximumDistance: tripleTapRadius),
                  Self.center(of: currentRecord).distance(to: Self.center(of: first)) <= tripleTapRadius else {
                logger.debug("Tip tap pair was not followed by a third tap; keeping the dots")
                return false
            }
            logger.info("Pencil tip triple tap recognized from tap marks")
            environment.applyDrawing(removing(triggerIDs.union([first.id]), from: current.after), current.pageID)
            guard environment.now() - lastToggleAt > 0.6 else { return true }
            togglePenEraser(fromTaps: true)
            return true
        case .controlPart, .colorBars, .dial:
            return false
        case .openArc:
            // A dome and the line under it is a diagram (a semicircle, a "D"); a loop drawn in two strokes curves twice.
            if InkShapeRecognizer.straightLine(currentRecord.points, minimumLength: 30) != nil {
                logger.debug("A straight line after an open arc is a diagram, not the loop's second half")
                return false
            }
            // Seen on the iPad: "ed" written just before a loop around "red" was taken as the loop's first half, so the
            // loop held only the "r". An open stroke the next one wraps around is what's being circled.
            let wrapped = previous.record.points.filter { currentRecord.points.encloses($0) }.count
            if !previous.record.points.isEmpty, CGFloat(wrapped) >= CGFloat(previous.record.points.count) * 0.6 {
                logger.debug("The open stroke sits inside the loop drawn after it; it's writing being circled, not the loop's first half")
                return false
            }
            let evaluation = InkGestureEnclosureRecognizer.evaluate(
                enclosure: records, content: strokeRecords(in: previous.before, near: records.reduce(CGRect.null) { $0.union($1.bounds) }),
                scale: gestureScale)
            traceEnclosure(evaluation, pageID: current.pageID, strokeCount: 2)
            guard let match = evaluation.match else { return false }
            proposeEnclosure(
                match: match,
                triggerIDs: triggerIDs,
                pageID: current.pageID,
                before: previous.before,
                after: current.after
            )
            return true
        }
    }

    func proposeControl(
        _ control: InkShapeRecognizer.CircleControl,
        records: [InkGestureStrokeRecord],
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing
    ) {
        let kind: InkGestureProposalKind = switch control {
        case .pen: .semantic(.tool(.pen))
        case .eraser: .semantic(.tool(.eraser))
        case .highlighter: .semantic(.tool(.marker))
        case .undo: .undo
        }
        let label = if case .semantic(let action) = kind { Self.label(for: action) } else { "Tap to undo" }
        setProposal(
            kind: kind,
            label: label,
            bounds: records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) },
            triggerStrokeIDs: Set(records.map(\.id)),
            selectedStrokeIDs: [],
            pageID: pageID,
            before: before,
            after: after
        )
    }

    private func proposeEnclosure(
        match: InkGestureEnclosureMatch,
        triggerIDs: Set<UUID>,
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing
    ) {
        setProposal(
            kind: .selection(match.selectedStrokeIDs),
            label: "Reading…",
            bounds: match.bounds,
            triggerStrokeIDs: triggerIDs,
            selectedStrokeIDs: match.selectedStrokeIDs,
            pageID: pageID,
            before: before,
            after: after,
            isReading: true
        )
        guard let proposalID = proposal?.proposal.id else { return }
        let recognizer = recognizer
        let started = environment.now()
        recognitionTask?.cancel()
        readingProposalID = proposalID
        recognitionTask = Task { [weak self] in
            let readings = await recognizer.readings(
                drawing: after,
                strokeIDs: match.selectedStrokeIDs,
                vocabulary: InkGestureSemanticParser.searchVocabulary
            ) { InkGestureSemanticParser.parse($0) != nil }
            let text = InkGestureSemanticParser.choose(from: readings)
            guard let self else { return }
            defer { if self.readingProposalID == proposalID { self.readingProposalID = nil } }
            guard !Task.isCancelled, self.proposal?.proposal.id == proposalID else { return }
            self.applyRecognition(text, proposalID: proposalID, elapsed: self.environment.now() - started)
        }
        // The label waits for recognition so it appears once; a slow read falls back to selection and may still upgrade.
        let slowRead = slowRecognitionLabelDelay
        Task { [weak self] in
            try? await Task.sleep(for: slowRead)
            guard let self, var current = self.proposal, current.proposal.id == proposalID, current.isReading else { return }
            self.logger.info("Handwriting still being read after \(slowRead, privacy: .public); showing selection label meanwhile")
            current.isReading = false
            current.label = "Tap to select"
            self.proposal = current
        }
    }

    private func applyRecognition(_ text: String?, proposalID: UUID, elapsed: TimeInterval) {
        guard var current = proposal, current.proposal.id == proposalID else { return }
        current.isReading = false
        current.recognizedText = text
        let outcome = InkGestureSemanticParser.evaluate(text ?? "")
        #if DEBUG
        print("ETCH-PERF read \(text ?? "<nil>") in \(Int(elapsed * 1000)) ms")
        #endif
        trace.log("recognized", pageID: current.pageID, fields: [
            "raw": text ?? "<nil>",
            "outcome": String(describing: outcome),
            "ms": "\(Int(elapsed * 1000))"
        ])
        // Circled math is asked about from its selection; read as a command ("x2=" as an ink name) it would vanish.
        let circledMath = pendingSelection.flatMap { circledEquals($0, text: text) } != nil
        switch outcome {
        case .action(let action, let normalized) where !circledMath:
            logger.info("Handwriting \(text ?? "", privacy: .public) -> \(normalized, privacy: .public) -> \(String(describing: action), privacy: .public) in \(Int(elapsed * 1000)) ms")
            current.proposal = InkGestureProposal(
                id: proposalID,
                kind: .semantic(action),
                bounds: current.proposal.bounds,
                triggerStrokeIDs: current.proposal.triggerStrokeIDs,
                glow: action == .deletePage || action == .clearPage ? .destructive : .action
            )
            current.label = Self.label(for: action)
            setRejection(nil)
        case .action(_, let normalized):
            logger.info("Handwriting \(text ?? "", privacy: .public) -> \(normalized, privacy: .public) reads as a command, but the loop holds an =; offering selection")
            current.label = "Tap to select"
        case .rejected(let normalized, let reason):
            logger.info("Handwriting \(text ?? "<nil>", privacy: .public) -> \(normalized, privacy: .public) is not a command (\(reason, privacy: .public)); offering selection")
            current.label = "Tap to select"
            setRejection("Read \"\(text ?? "")\": \(reason)")
        }
        proposal = current
    }

    func setProposal(
        kind: InkGestureProposalKind,
        label: String,
        bounds: CGRect,
        triggerStrokeIDs: Set<UUID>,
        selectedStrokeIDs: Set<UUID>,
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing,
        isReading: Bool = false,
        hidesTriggers: Bool = true
    ) {
        // A new proposal replaces any "=" still being worked out; its job would only finish for a proposal that's gone.
        if let job = mathJob {
            job.task?.cancel()
            mathJob = nil
        }
        setRejection(nil)
        // In the order they were drawn, so joined they're the loop's path (loopOutline).
        let triggers = after.strokes.filter { triggerStrokeIDs.contains($0.id) }.sorted { $0.path.creationDate < $1.path.creationDate }
        let outline = triggers.map { Self.finePoints(of: $0) }
        let outlineWidth = Self.typicalWidth(of: triggers) ?? 3
        let glow: InkGestureGlow = if case .selection = kind { .selection } else { .action }
        logger.info("Proposal \(kind.logName, privacy: .public) at \(Self.describe(bounds), privacy: .public)")
        trace.log("propose", pageID: pageID, fields: ["kind": kind.logName, "bounds": Self.describe(bounds)])
        proposal = InkGestureActiveProposal(
            proposal: InkGestureProposal(
                kind: kind,
                bounds: bounds,
                triggerStrokeIDs: triggerStrokeIDs,
                glow: glow
            ),
            pageID: pageID,
            selectedStrokeIDs: selectedStrokeIDs,
            beforeGesture: before,
            drawingWithGesture: after,
            label: label,
            isReading: isReading,
            outline: outline,
            outlineWidth: outlineWidth,
            hidesTriggers: hidesTriggers
        )
        // The overlay draws the marks as a moving dashed line until they're tapped or written past. Hidden only once the
        // proposal is set, so a save of the page already counts them (persistableDrawing).
        if hidesTriggers { environment.applyDrawing(removing(triggerStrokeIDs, from: after), pageID) }
        environment.feedback()
    }

    func clearProposal() {
        if let job = mathJob, job.proposalID == proposal?.proposal.id || proposal == nil {
            job.task?.cancel()
            mathJob = nil
        }
        recognitionTask?.cancel()
        recognitionTask = nil
        readingProposalID = nil
        grabbedProposalID = nil
        proposal = nil
    }
}
