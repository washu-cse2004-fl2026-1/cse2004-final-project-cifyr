import OSLog
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

struct InkGestureActiveProposal: Equatable {
    var proposal: InkGestureProposal
    let pageID: UUID
    let selectedStrokeIDs: Set<UUID>
    let beforeGesture: PKDrawing
    let drawingWithGesture: PKDrawing
    var label: String
    var isReading = false
    var recognizedText: String?
}

struct InkMenuState: Equatable {
    // Page coordinates when pageID is set, otherwise editor view coordinates.
    let pageID: UUID?
    let anchor: CGRect
}

struct InkGestureSelection: Equatable {
    let pageID: UUID
    var strokeIDs: Set<UUID>
    var bounds: CGRect
}

// Owns the write -> gesture -> glow -> tap loop so it can run without UIKit and be driven by synthetic strokes in tests.
@MainActor
final class InkGestureSession: ObservableObject {
    struct Environment {
        var drawing: (UUID) -> PKDrawing = { _ in PKDrawing() }
        var applyDrawing: (PKDrawing, UUID) -> Void = { _, _ in }
        var paper: (UUID) -> PaperStyle = { _ in .blank }
        var setPaper: (PaperStyle, UUID) -> Void = { _, _ in }
        var addPage: () -> Void = {}
        var showStatus: (String) -> Void = { _ in }
        var feedback: () -> Void = {}
        var zoomScale: () -> CGFloat = { 1 }
        var visibleRect: (UUID) -> CGRect? = { _ in nil }
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    }

    static let inkPasteboardType = "com.cadenwarren.etch.ink"

    @Published private(set) var proposal: InkGestureActiveProposal?
    @Published private(set) var selection: InkGestureSelection?
    @Published private(set) var lastRejection: String?
    @Published private(set) var menu: InkMenuState?

    let tools: InkToolState
    let history: EditorHistoryController
    var environment = Environment()
    var deferWindow: Duration = .milliseconds(720)
    var recognitionWait: Duration = .milliseconds(1_500)
    var slowRecognitionLabelDelay: Duration = .milliseconds(900)
    let trace: InkGestureTrace

    private let recognizer: any InkGestureTextRecognizing
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture")
    private var deferred: DeferredInteraction?
    private var deferredFlushTask: Task<Void, Never>?
    private var recognitionTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lastToggleAt: TimeInterval = -.infinity
    private var suppressTapMarksUntil: TimeInterval = -.infinity
    private var lastInklessTap: (time: TimeInterval, location: CGPoint)?
    private var moveBase: PKDrawing?
    private var moveBaseIDs: Set<UUID> = []
    private var moveTranslation = CGPoint.zero

    private struct DeferredInteraction {
        enum Kind { case tapOrBar, openArc, arrowShaft }
        let id: UUID
        let pageID: UUID
        let before: PKDrawing
        let after: PKDrawing
        let record: InkGestureStrokeRecord
        let kind: Kind
    }

    init(
        tools: InkToolState,
        history: EditorHistoryController,
        recognizer: any InkGestureTextRecognizing,
        trace: InkGestureTrace = InkGestureTrace()
    ) {
        self.tools = tools
        self.history = history
        self.recognizer = recognizer
        self.trace = trace
    }

    // MARK: Pencil input

    func strokeCommitted(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        guard !history.isReplaying else { return }
        let commit = NotebookStrokeCommit(pageID: pageID, before: before, after: after)
        guard !commit.addedStrokes.isEmpty || !commit.removedStrokeIDs.isEmpty else { return }
        let records = commit.addedStrokes.map(Self.record(for:))
        logger.debug("Stroke commit on page \(pageID.uuidString, privacy: .public): +\(records.count) -\(commit.removedStrokeIDs.count) \(records.map(Self.describe).joined(separator: " | "), privacy: .public)")
        trace.log("stroke", pageID: pageID, fields: [
            "added": "\(records.count)",
            "removed": "\(commit.removedStrokeIDs.count)",
            "zoom": String(format: "%.3f", environment.zoomScale()),
            "tool": tools.tool.rawValue
        ], strokes: records)

        if records.count == 1, let record = records.first, isTapMark(record),
           environment.now() < suppressTapMarksUntil {
            logger.debug("Dropping Pencil tap mark that belongs to a recognized double tap")
            environment.applyDrawing(removing([record.id], from: after), pageID)
            return
        }

        if proposal != nil { dismissProposal(reason: "new stroke") }
        if selection != nil { endSelection() }
        if menu != nil { closeMenu() }

        if let deferred {
            deferredFlushTask?.cancel()
            self.deferred = nil
            if recognizeTwoStrokeGesture(previous: deferred, current: commit) { return }
            recordDrawingChange(pageID: deferred.pageID, before: deferred.before, after: deferred.after, name: "Write")
        }
        processSingleInteraction(commit, records: records)
    }

    // Toggles pen/eraser once per double tap, however many detectors saw it.
    func pencilDoubleTapped() {
        let now = environment.now()
        if let deferred, deferred.kind == .tapOrBar, isTapMark(deferred.record) {
            deferredFlushTask?.cancel()
            self.deferred = nil
            environment.applyDrawing(removing([deferred.record.id], from: environment.drawing(deferred.pageID)), deferred.pageID)
        }
        guard now - lastToggleAt > 0.6 else { return }
        logger.info("Pencil double tap toggles pen/eraser from \(self.tools.tool.rawValue, privacy: .public)")
        trace.log("double-tap", fields: ["from": tools.tool.rawValue])
        togglePenEraser()
    }

    // A short Pencil touch that left no ink (eraser mode). Location is in view points.
    func inklessPencilTap(at time: TimeInterval, location: CGPoint) {
        guard let previous = lastInklessTap,
              InkGestureClassifier.isQuickDoubleTap([
                  InkGestureTapRecord(location: previous.location, timestamp: previous.time),
                  InkGestureTapRecord(location: location, timestamp: time)
              ]) else {
            lastInklessTap = (time, location)
            return
        }
        logger.info("Two inkless Pencil taps \(Self.describe(previous.location), privacy: .public) -> \(Self.describe(location), privacy: .public); treating as a double tap")
        lastInklessTap = nil
        pencilDoubleTapped()
    }

    func flushDeferred() {
        deferredFlushTask?.cancel()
        guard let deferred else { return }
        self.deferred = nil
        if deferred.kind == .arrowShaft, isMenuLine(deferred.record, existing: deferred.before) {
            logger.info("Long line drawn in open space at \(Self.describe(deferred.record.bounds), privacy: .public); offering the menu")
            setProposal(
                kind: .semantic(.menu),
                label: "Tap for menu",
                bounds: deferred.record.bounds,
                triggerStrokeIDs: [deferred.record.id],
                selectedStrokeIDs: [],
                pageID: deferred.pageID,
                before: deferred.before,
                after: deferred.after
            )
            return
        }
        recordDrawingChange(pageID: deferred.pageID, before: deferred.before, after: deferred.after, name: "Write")
    }

    // MARK: Finger input

    func fingerTap(pageID: UUID?, point: CGPoint) async {
        flushDeferred()
        let padding = 24 / max(environment.zoomScale(), 0.1)

        if menu != nil {
            closeMenu()
            return
        }
        if let selection {
            if pageID == selection.pageID, selection.bounds.insetBy(dx: -padding, dy: -padding).contains(point) { return }
            endSelection()
            return
        }
        guard let current = proposal else { return }
        guard pageID == current.pageID, current.proposal.acceptsFingerTap(at: point, padding: padding) else {
            logger.info("Finger tap at \(Self.describe(point), privacy: .public) missed proposal \(Self.describe(current.proposal.bounds), privacy: .public); keeping marks as ink")
            dismissProposal(reason: "tap outside")
            return
        }
        await confirmProposal()
    }

    func confirmProposal() async {
        guard var current = proposal else { return }
        if current.recognizedText == nil, case .selection = current.proposal.kind, let recognitionTask {
            logger.debug("Tap arrived while handwriting was still being read; waiting for recognition")
            let waiter = Task { await recognitionTask.value }
            let timeout = Task { try? await Task.sleep(for: recognitionWait); waiter.cancel() }
            await waiter.value
            timeout.cancel()
            guard let refreshed = proposal, refreshed.proposal.id == current.proposal.id else { return }
            current = refreshed
        }

        logger.info("Confirmed proposal \(String(describing: current.proposal.kind), privacy: .public)")
        trace.log("confirm", pageID: current.pageID, fields: ["kind": String(describing: current.proposal.kind)])
        switch current.proposal.kind {
        case .semantic(let action):
            confirmSemantic(action, proposal: current)
        case .selection(let ids):
            beginSelection(ids, from: current)
        case .cycleColor:
            let cleaned = removing(current.proposal.triggerStrokeIDs, from: current.drawingWithGesture)
            environment.applyDrawing(cleaned, current.pageID)
            let oldIndex = tools.colorIndex
            let newIndex = (oldIndex + 1) % InkToolState.palette.count
            tools.colorIndex = newIndex
            history.record(name: "Change color") { [weak self] in self?.tools.colorIndex = oldIndex } redo: { [weak self] in self?.tools.colorIndex = newIndex }
            clearProposal()
            environment.showStatus(tools.colorName)
        case .undo, .redo:
            environment.applyDrawing(current.beforeGesture, current.pageID)
            clearProposal()
            if case .undo = current.proposal.kind { history.undo() } else { history.redo() }
            environment.showStatus(current.proposal.kind == .undo ? "Undone" : "Redone")
        case .togglePenEraser:
            environment.applyDrawing(current.beforeGesture, current.pageID)
            clearProposal()
            togglePenEraser()
        }
    }

    func dismissProposal(reason: String) {
        guard let current = proposal else { return }
        logger.info("Proposal \(String(describing: current.proposal.kind), privacy: .public) kept as ink: \(reason, privacy: .public)")
        trace.log("dismiss", pageID: current.pageID, fields: ["reason": reason, "kind": String(describing: current.proposal.kind)])
        recordDrawingChange(pageID: current.pageID, before: current.beforeGesture, after: current.drawingWithGesture, name: "Write")
        clearProposal()
    }

    // MARK: Selection

    func copySelection() {
        guard let selection else { return }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        guard !strokes.isEmpty else { return }
        let drawing = PKDrawing(strokes: strokes)
        var item: [String: Any] = [Self.inkPasteboardType: drawing.dataRepresentation()]
        if let png = Self.lightImage(of: drawing).pngData() { item[UTType.png.identifier] = png }
        UIPasteboard.general.setItems([item])
        logger.info("Copied \(strokes.count) strokes as editable ink")
        environment.showStatus("Copied")
    }

    func duplicateSelection() {
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let copies = drawing.strokes
            .filter { selection.strokeIDs.contains($0.id) }
            .map { Self.copy($0, translatedBy: CGPoint(x: 32, y: 32)) }
        guard !copies.isEmpty else { return }
        let updated = PKDrawing(strokes: drawing.strokes + copies)
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: "Duplicate ink")
        self.selection = Self.selection(of: Set(copies.map(\.id)), in: updated, pageID: selection.pageID)
        environment.showStatus("Duplicated")
    }

    func deleteSelection() {
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let updated = removing(selection.strokeIDs, from: drawing)
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: "Delete ink")
        self.selection = nil
        environment.showStatus("Deleted")
    }

    // Translation is in page coordinates; call with `finished: true` once to record a single undo step.
    // Moved strokes get fresh IDs because PKCanvasView does not redraw a stroke whose transform changed under the same ID.
    func moveSelection(by translation: CGPoint, finished: Bool) {
        guard let selection else { return }
        if moveBase == nil {
            moveBase = environment.drawing(selection.pageID)
            moveBaseIDs = selection.strokeIDs
        }
        guard let base = moveBase else { return }
        moveTranslation = translation
        var movedIDs: Set<UUID> = []
        let moved = PKDrawing(strokes: base.strokes.map { stroke in
            guard moveBaseIDs.contains(stroke.id) else { return stroke }
            let copy = Self.copy(stroke, translatedBy: translation)
            movedIDs.insert(copy.id)
            return copy
        })
        environment.applyDrawing(moved, selection.pageID)
        self.selection = Self.selection(of: movedIDs, in: moved, pageID: selection.pageID) ?? selection
        guard finished else { return }
        moveBase = nil
        moveBaseIDs = []
        moveTranslation = .zero
        recordDrawingChange(pageID: selection.pageID, before: base, after: moved, name: "Move ink")
        logger.info("Moved \(movedIDs.count) strokes by \(Self.describe(translation), privacy: .public)")
    }

    func endSelection() {
        if moveBase != nil { moveSelection(by: moveTranslation, finished: true) }
        selection = nil
    }

    // MARK: Recognition

    private func processSingleInteraction(_ commit: NotebookStrokeCommit, records: [InkGestureStrokeRecord]) {
        if records.count == 1, let record = records.first, tools.tool != .eraser {
            let content = commit.before.strokes.map(Self.record(for:))
            let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: [record], content: content)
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
            if evaluation.rejection == "no ink inside", isMenuBar(evaluation.bounds) {
                logger.info("Empty bar drawn at \(Self.describe(evaluation.bounds), privacy: .public); offering the menu")
                setProposal(
                    kind: .semantic(.menu),
                    label: "Tap for menu",
                    bounds: evaluation.bounds,
                    triggerStrokeIDs: [record.id],
                    selectedStrokeIDs: [],
                    pageID: commit.pageID,
                    before: commit.before,
                    after: commit.after
                )
                return
            }
            if let direction = InkGestureClassifier.arrowDirection(record) {
                logger.info("Arrow recognized pointing \(direction == .left ? "left" : "right", privacy: .public)")
                setProposal(
                    kind: direction == .left ? .undo : .redo,
                    label: direction == .left ? "Tap to undo" : "Tap to redo",
                    bounds: record.bounds,
                    triggerStrokeIDs: [record.id],
                    selectedStrokeIDs: [],
                    pageID: commit.pageID,
                    before: commit.before,
                    after: commit.after
                )
                return
            }
            if let kind = deferredKind(for: record, enclosureRejection: evaluation.rejection, hasContent: !content.isEmpty) {
                deferInteraction(commit, record: record, kind: kind)
                return
            }
        }
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Write")
    }

    private func recognizeTwoStrokeGesture(previous: DeferredInteraction, current: NotebookStrokeCommit) -> Bool {
        guard previous.pageID == current.pageID,
              current.addedStrokes.count == 1,
              let currentStroke = current.addedStrokes.first else { return false }
        let currentRecord = Self.record(for: currentStroke)
        let records = [previous.record, currentRecord]
        let triggerIDs = Set(records.map(\.id))

        switch previous.kind {
        case .tapOrBar:
            let taps = records.map {
                InkGestureTapRecord(location: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), timestamp: $0.endedAt)
            }
            if records.allSatisfy(isTapMark(_:)), InkGestureClassifier.isQuickDoubleTap(taps) {
                logger.info("Pencil tip double tap recognized from tap marks")
                environment.applyDrawing(removing(triggerIDs, from: current.after), current.pageID)
                guard environment.now() - lastToggleAt > 0.6 else { return true }
                togglePenEraser()
                return true
            }
            if InkGestureClassifier.isColorCycleMark(records) {
                // Adjacent ascenders ("ld", "ll", "d b") look like || too; a deliberate mark is drawn in clear space.
                let markBounds = records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) }.insetBy(dx: -10, dy: -6)
                if previous.before.strokes.contains(where: { $0.renderBounds.intersects(markBounds) }) {
                    logger.debug("Color-cycle bars rejected: they touch existing ink, so they are probably letter stems")
                    return false
                }
                logger.info("Color-cycle bars recognized")
                setProposal(
                    kind: .cycleColor,
                    label: "Tap for next color",
                    bounds: records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) },
                    triggerStrokeIDs: triggerIDs,
                    selectedStrokeIDs: [],
                    pageID: current.pageID,
                    before: previous.before,
                    after: current.after
                )
                return true
            }
            logger.debug("Two-stroke check rejected: not a double tap or color bars")
            return false
        case .arrowShaft:
            guard let direction = InkGestureClassifier.twoStrokeArrowDirection(shaft: previous.record, head: currentRecord) else {
                logger.debug("Line was not followed by an arrowhead")
                return false
            }
            logger.info("Two-stroke arrow recognized pointing \(direction == .left ? "left" : "right", privacy: .public)")
            setProposal(
                kind: direction == .left ? .undo : .redo,
                label: direction == .left ? "Tap to undo" : "Tap to redo",
                bounds: records.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) },
                triggerStrokeIDs: triggerIDs,
                selectedStrokeIDs: [],
                pageID: current.pageID,
                before: previous.before,
                after: current.after
            )
            return true
        case .openArc:
            let content = previous.before.strokes.map(Self.record(for:))
            let evaluation = InkGestureEnclosureRecognizer.evaluate(enclosure: records, content: content)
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
        recognitionTask = Task { [weak self] in
            let text = await recognizer.recognizedText(drawing: after, strokeIDs: match.selectedStrokeIDs)
            guard let self, !Task.isCancelled, self.proposal?.proposal.id == proposalID else { return }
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
        trace.log("recognized", pageID: current.pageID, fields: [
            "raw": text ?? "<nil>",
            "outcome": String(describing: outcome),
            "ms": "\(Int(elapsed * 1000))"
        ])
        switch outcome {
        case .action(let action, let normalized):
            logger.info("Handwriting \(text ?? "", privacy: .public) -> \(normalized, privacy: .public) -> \(String(describing: action), privacy: .public) in \(Int(elapsed * 1000)) ms")
            current.proposal = InkGestureProposal(
                id: proposalID,
                kind: .semantic(action),
                bounds: current.proposal.bounds,
                triggerStrokeIDs: current.proposal.triggerStrokeIDs,
                generation: current.proposal.generation,
                createdAt: environment.now(),
                glow: .action
            )
            current.label = Self.label(for: action)
            lastRejection = nil
        case .rejected(let normalized, let reason):
            logger.info("Handwriting \(text ?? "<nil>", privacy: .public) -> \(normalized, privacy: .public) is not a command (\(reason, privacy: .public)); offering selection")
            current.label = "Tap to select"
            lastRejection = "Read \"\(text ?? "")\": \(reason)"
        }
        withAnimation(Self.motion(.easeOut(duration: 0.14))) { proposal = current }
    }

    private func setProposal(
        kind: InkGestureProposalKind,
        label: String,
        bounds: CGRect,
        triggerStrokeIDs: Set<UUID>,
        selectedStrokeIDs: Set<UUID>,
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing,
        isReading: Bool = false
    ) {
        generation &+= 1
        lastRejection = nil
        let glow: InkGestureGlow = if case .selection = kind { .selection } else { .action }
        logger.info("Proposal \(String(describing: kind), privacy: .public) at \(Self.describe(bounds), privacy: .public)")
        trace.log("propose", pageID: pageID, fields: ["kind": String(describing: kind), "bounds": Self.describe(bounds)])
        withAnimation(Self.motion(.easeOut(duration: 0.16))) {
            proposal = InkGestureActiveProposal(
                proposal: InkGestureProposal(
                    kind: kind,
                    bounds: bounds,
                    triggerStrokeIDs: triggerStrokeIDs,
                    generation: generation,
                    createdAt: environment.now(),
                    glow: glow
                ),
                pageID: pageID,
                selectedStrokeIDs: selectedStrokeIDs,
                beforeGesture: before,
                drawingWithGesture: after,
                label: label,
                isReading: isReading
            )
        }
        environment.feedback()
    }

    private func clearProposal() {
        recognitionTask?.cancel()
        recognitionTask = nil
        withAnimation(Self.motion(.easeOut(duration: 0.12))) { proposal = nil }
    }

    // MARK: Actions

    private func confirmSemantic(_ action: InkGestureSemanticAction, proposal: InkGestureActiveProposal) {
        let removedIDs = proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs)
        let cleaned = removing(removedIDs, from: proposal.drawingWithGesture)
        environment.applyDrawing(cleaned, proposal.pageID)
        clearProposal()
        if case .menu = action {
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            openMenu(pageID: proposal.pageID, anchor: proposal.proposal.bounds)
            return
        }
        apply(action, pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, anchor: proposal.proposal.bounds)
    }

    // Menu picks reuse the same actions and history as circled words, with no command ink to restore.
    func performMenuAction(_ action: InkGestureSemanticAction, pageID: UUID) {
        logger.info("Menu action \(String(describing: action), privacy: .public)")
        trace.log("menu-action", pageID: pageID, fields: ["action": String(describing: action)])
        let current = environment.drawing(pageID)
        let anchor: CGRect = if let menu, menu.pageID == pageID {
            menu.anchor
        } else {
            environment.visibleRect(pageID) ?? .zero
        }
        switch action {
        case .undo, .redo, .newPage, .menu, .paste:
            closeMenu()
        default:
            break
        }
        apply(action, pageID: pageID, before: current, after: current, anchor: anchor)
    }

    func openMenu(pageID: UUID?, anchor: CGRect) {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu opened") }
        if selection != nil { endSelection() }
        logger.info("Ink menu opened at \(Self.describe(anchor), privacy: .public)")
        trace.log("menu-open", pageID: pageID, fields: ["anchor": Self.describe(anchor)])
        withAnimation(Self.motion(.snappy(duration: 0.2))) { menu = InkMenuState(pageID: pageID, anchor: anchor) }
        environment.feedback()
    }

    func closeMenu() {
        guard menu != nil else { return }
        withAnimation(Self.motion(.easeOut(duration: 0.14))) { menu = nil }
    }

    private func apply(_ action: InkGestureSemanticAction, pageID: UUID, before: PKDrawing, after cleaned: PKDrawing, anchor: CGRect) {
        switch action {
        case .color(let color):
            let newIndex = InkGestureColor.allCases.firstIndex(of: color) ?? 0
            let oldIndex = tools.colorIndex
            tools.colorIndex = newIndex
            recordStateChange(name: "Set color", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.colorIndex = undo ? oldIndex : newIndex
            }
            environment.showStatus(color.rawValue.capitalized)
        case .tool(let gestureTool):
            let newTool: DrawingToolKind = switch gestureTool {
            case .pen: .pen
            case .eraser: .eraser
            case .marker: .highlighter
            }
            let oldTool = tools.tool
            if newTool != oldTool { tools.previousTool = oldTool }
            tools.tool = newTool
            recordStateChange(name: "Set tool", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.tool = undo ? oldTool : newTool
            }
            environment.showStatus(newTool.title)
        case .width(let width):
            let oldWidth = tools.penWidth
            tools.penWidth = Double(width)
            recordStateChange(name: "Set width", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.penWidth = undo ? oldWidth : Double(width)
            }
            environment.showStatus("\(Self.format(width)) point")
        case .paper(let gesturePaper):
            let newPaper: PaperStyle = switch gesturePaper {
            case .blank: .blank
            case .ruled: .ruled
            case .grid: .grid
            case .dotted: .dotted
            }
            let oldPaper = environment.paper(pageID)
            environment.setPaper(newPaper, pageID)
            recordStateChange(name: "Set paper", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.environment.setPaper(undo ? oldPaper : newPaper, pageID)
            }
            environment.showStatus(newPaper.title)
        case .paste:
            paste(at: CGPoint(x: anchor.midX, y: anchor.midY), pageID: pageID, base: cleaned, before: before)
        case .undo:
            environment.applyDrawing(before, pageID)
            history.undo()
            environment.showStatus("Undone")
        case .redo:
            environment.applyDrawing(before, pageID)
            history.redo()
            environment.showStatus("Redone")
        case .newPage:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.addPage()
        case .menu:
            openMenu(pageID: pageID, anchor: anchor)
        }
    }

    private func paste(at center: CGPoint, pageID: UUID, base: PKDrawing, before: PKDrawing) {
        guard let data = UIPasteboard.general.data(forPasteboardType: Self.inkPasteboardType) else {
            logger.info("Paste requested but the pasteboard has no Etch ink")
            recordDrawingChange(pageID: pageID, before: before, after: base, name: "Write")
            environment.showStatus("Nothing to paste")
            return
        }
        do {
            let pasted = try PKDrawing(data: data)
            let offset = CGPoint(x: center.x - pasted.bounds.midX, y: center.y - pasted.bounds.midY)
            let copies = pasted.strokes.map { Self.copy($0, translatedBy: offset) }
            let updated = PKDrawing(strokes: base.strokes + copies)
            environment.applyDrawing(updated, pageID)
            recordDrawingChange(pageID: pageID, before: before, after: updated, name: "Paste ink")
            selection = Self.selection(of: Set(copies.map(\.id)), in: updated, pageID: pageID)
            environment.showStatus("Pasted")
        } catch {
            logger.error("Pasteboard ink could not be decoded (\(data.count) bytes): \(String(reflecting: error), privacy: .public)")
            recordDrawingChange(pageID: pageID, before: before, after: base, name: "Write")
            environment.showStatus("Paste failed: copied ink is unreadable")
        }
    }

    private func beginSelection(_ ids: Set<UUID>, from proposal: InkGestureActiveProposal) {
        let cleaned = removing(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
        environment.applyDrawing(cleaned, proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Select ink")
        clearProposal()
        selection = Self.selection(of: ids, in: cleaned, pageID: proposal.pageID)
        logger.info("Selection started with \(ids.count) strokes")
    }

    func togglePenEraser() {
        lastToggleAt = environment.now()
        // A third tap right after a double tap should not leave a dot or start another toggle.
        suppressTapMarksUntil = lastToggleAt + 0.5
        lastInklessTap = nil
        let oldTool = tools.tool
        let newTool: DrawingToolKind
        if oldTool == .eraser {
            newTool = tools.previousTool == .eraser ? .pen : tools.previousTool
        } else {
            tools.previousTool = oldTool
            newTool = .eraser
        }
        tools.tool = newTool
        history.record(name: "Toggle eraser") { [weak self] in self?.tools.tool = oldTool } redo: { [weak self] in self?.tools.tool = newTool }
        environment.feedback()
        environment.showStatus(newTool.title)
    }

    private func recordStateChange(
        name: String,
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing,
        apply: @escaping (_ undo: Bool) -> Void
    ) {
        history.record(name: name) { [weak self] in
            apply(true)
            self?.environment.applyDrawing(before, pageID)
        } redo: { [weak self] in
            apply(false)
            self?.environment.applyDrawing(after, pageID)
        }
    }

    private func recordDrawingChange(pageID: UUID, before: PKDrawing, after: PKDrawing, name: String) {
        guard before != after else { return }
        history.record(name: name) { [weak self] in
            self?.environment.applyDrawing(before, pageID)
        } redo: { [weak self] in
            self?.environment.applyDrawing(after, pageID)
        }
    }

    private func deferInteraction(_ commit: NotebookStrokeCommit, record: InkGestureStrokeRecord, kind: DeferredInteraction.Kind) {
        let interaction = DeferredInteraction(
            id: UUID(),
            pageID: commit.pageID,
            before: commit.before,
            after: commit.after,
            record: record,
            kind: kind
        )
        deferred = interaction
        deferredFlushTask?.cancel()
        let window = deferWindow
        deferredFlushTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled, let self, self.deferred?.id == interaction.id else { return }
            self.flushDeferred()
        }
    }

    private func deferredKind(for record: InkGestureStrokeRecord, enclosureRejection: String?, hasContent: Bool) -> DeferredInteraction.Kind? {
        let bounds = record.bounds
        if isTapMark(record) || (
            bounds.height >= 28 &&
            bounds.width <= max(10, bounds.height * 0.28) &&
            record.pathLength <= bounds.height * 1.35
        ) {
            return .tapOrBar
        }
        if InkGestureClassifier.isArrowShaft(record) {
            return .arrowShaft
        }
        // A large curved stroke that failed only for being open may be the first half of a two-stroke loop.
        if hasContent, enclosureRejection?.hasPrefix("loop open") == true || enclosureRejection?.hasPrefix("does not wrap") == true,
           min(bounds.width, bounds.height) >= 30,
           record.pathLength >= (bounds.width + bounds.height) * 0.7 {
            return .openArc
        }
        return nil
    }

    // A Pencil tip tap is nearly a point; anything larger is a short handwriting stroke such as the stem of an "r".
    // A drawn menu bar: closed, empty, and clearly wider than tall, unlike circles drawn in diagrams.
    private func isMenuBar(_ bounds: CGRect) -> Bool {
        bounds.width >= 110 && bounds.height >= 30 && bounds.width / max(bounds.height, 1) >= 2.2
    }

    // Measured on an iPad Air: deliberate tip taps are 0-7 pt marks lasting under 0.1 s.
    private func isTapMark(_ record: InkGestureStrokeRecord) -> Bool {
        max(record.bounds.width, record.bounds.height) <= 7 &&
            record.pathLength <= 9 &&
            record.endedAt - record.beganAt <= 0.15
    }

    // A straight horizontal line well clear of other ink; underlines sit too close to their words to qualify.
    private func isMenuLine(_ record: InkGestureStrokeRecord, existing: PKDrawing) -> Bool {
        let bounds = record.bounds
        guard bounds.width >= 160,
              bounds.height <= max(14, bounds.width * 0.08),
              record.pathLength <= bounds.width * 1.15 else { return false }
        let clearance = bounds.insetBy(dx: -8, dy: -32)
        return !existing.strokes.contains { $0.renderBounds.intersects(clearance) }
    }

    private func traceEnclosure(_ evaluation: InkGestureEnclosureEvaluation, pageID: UUID, strokeCount: Int) {
        if let rejection = evaluation.rejection {
            logger.debug("Enclosure (\(strokeCount) stroke) rejected: \(rejection, privacy: .public) gap=\(Int(evaluation.closureGap)) permitted=\(Int(evaluation.permittedGap)) area=\(evaluation.areaRatio)")
            if evaluation.bounds.width >= 30 || evaluation.bounds.height >= 30 {
                lastRejection = "Loop: \(rejection)"
            }
        } else {
            logger.info("Enclosure (\(strokeCount) stroke) matched \(evaluation.match?.selectedStrokeIDs.count ?? 0) strokes, gap=\(Int(evaluation.closureGap))")
        }
        trace.log("enclosure", pageID: pageID, fields: [
            "strokes": "\(strokeCount)",
            "rejection": evaluation.rejection ?? "",
            "gap": "\(Int(evaluation.closureGap))",
            "permittedGap": "\(Int(evaluation.permittedGap))",
            "areaRatio": String(format: "%.2f", evaluation.areaRatio),
            "selected": "\(evaluation.match?.selectedStrokeIDs.count ?? 0)",
            "ratios": evaluation.containedRatios.values.map { String(format: "%.2f", $0) }.sorted().joined(separator: ",")
        ])
    }

    // MARK: Helpers

    static func record(for stroke: PKStroke) -> InkGestureStrokeRecord {
        let points = stroke.path.interpolatedPoints(by: .distance(8)).map { $0.location.applying(stroke.transform) }
        let began = stroke.path.creationDate.timeIntervalSinceReferenceDate
        let duration = max(stroke.path.last?.timeOffset ?? 0, 0.01)
        return InkGestureStrokeRecord(id: stroke.id, points: points, beganAt: began, endedAt: began + duration)
    }

    static func label(for action: InkGestureSemanticAction) -> String {
        switch action {
        case .color(let color): "Tap for \(color.rawValue)"
        case .tool(let tool): "Tap for \(tool == .marker ? "highlighter" : tool.rawValue)"
        case .width(let width): "Tap for \(format(width)) point"
        case .paper(let paper): "Tap for \(paper.rawValue) paper"
        case .paste: "Tap to paste"
        case .undo: "Tap to undo"
        case .redo: "Tap to redo"
        case .newPage: "Tap for a new page"
        case .menu: "Tap for menu"
        }
    }

    private static func motion(_ animation: Animation) -> Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : animation
    }

    static func lightImage(of drawing: PKDrawing) -> UIImage {
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: drawing.bounds.insetBy(dx: -12, dy: -12), scale: 2)
        }
        return image
    }

    private static func format(_ width: CGFloat) -> String {
        width.rounded() == width ? "\(Int(width))" : String(format: "%.1f", width)
    }

    private static func copy(_ stroke: PKStroke, translatedBy offset: CGPoint) -> PKStroke {
        PKStroke(
            ink: stroke.ink,
            path: stroke.path,
            transform: stroke.transform.concatenating(CGAffineTransform(translationX: offset.x, y: offset.y)),
            mask: stroke.mask,
            randomSeed: stroke.randomSeed,
            id: UUID()
        )
    }

    private static func selection(of ids: Set<UUID>, in drawing: PKDrawing, pageID: UUID) -> InkGestureSelection? {
        let bounds = drawing.strokes.filter { ids.contains($0.id) }.reduce(CGRect.null) { $0.union($1.renderBounds) }
        guard !bounds.isNull else { return nil }
        return InkGestureSelection(pageID: pageID, strokeIDs: ids, bounds: bounds)
    }

    private func removing(_ ids: Set<UUID>, from drawing: PKDrawing) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.filter { !ids.contains($0.id) })
    }

    private static func describe(_ record: InkGestureStrokeRecord) -> String {
        "\(record.points.count)pts \(describe(record.bounds)) len=\(Int(record.pathLength)) dur=\(Int((record.endedAt - record.beganAt) * 1000))ms"
    }

    static func describe(_ rect: CGRect) -> String {
        rect.isNull ? "null" : "(\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)))"
    }

    static func describe(_ point: CGPoint) -> String {
        "(\(Int(point.x)),\(Int(point.y)))"
    }
}

// Appends one JSON object per gesture event when diagnostics are on, so failed Pencil attempts can be replayed later.
final class InkGestureTrace: @unchecked Sendable {
    static let enabledKey = "gestureDiagnostics"
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture-trace")
    private let lock = NSLock()
    private let defaults: UserDefaults
    let fileURL: URL

    init(defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.defaults = defaults
        self.fileURL = fileURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diagnostics", isDirectory: true)
            .appendingPathComponent("gesture-trace.jsonl")
    }

    var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    func log(_ event: String, pageID: UUID? = nil, fields: [String: String] = [:], strokes: [InkGestureStrokeRecord] = []) {
        guard isEnabled else { return }
        var object: [String: Any] = fields
        object["event"] = event
        object["time"] = ISO8601DateFormatter().string(from: Date())
        if let pageID { object["page"] = pageID.uuidString }
        if !strokes.isEmpty {
            object["strokes"] = strokes.map { stroke in
                [
                    "id": stroke.id.uuidString,
                    "began": stroke.beganAt,
                    "ended": stroke.endedAt,
                    "points": stroke.points.map { [Double($0.x), Double($0.y)] }
                ] as [String: Any]
            }
        }
        lock.lock()
        defer { lock.unlock() }
        do {
            var line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            line.append(0x0A)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: fileURL, options: .atomic)
            }
        } catch {
            logger.error("Could not append \(event, privacy: .public) to gesture trace at \(self.fileURL.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }
}
