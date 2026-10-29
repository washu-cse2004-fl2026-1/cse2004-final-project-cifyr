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
    // Page-coordinate paths of the trigger strokes, drawn by the overlay while the strokes are hidden from the page.
    var outline: [[CGPoint]] = []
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
    // Room to draw the second half of a circle-and-line control; measured pairs on the iPad were up to 1 s apart.
    var controlPairWindow: Duration = .milliseconds(1_300)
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
    private var lastEraserTap: (time: TimeInterval, location: CGPoint)?
    private var recentErasures: [(time: TimeInterval, pageID: UUID, before: PKDrawing, after: PKDrawing)] = []
    private var revertErasuresUntil: TimeInterval = -.infinity
    // A long line drawn near writing doesn't show a proposal, but a finger tap on it soon after still opens the menu.
    private var recentLine: (pageID: UUID, strokeID: UUID, start: CGPoint, end: CGPoint, time: TimeInterval)?
    private var moveBase: PKDrawing?
    private var moveBaseIDs: Set<UUID> = []
    private var moveTranslation = CGPoint.zero

    private struct DeferredInteraction {
        enum Kind { case tapOrBar, openArc, arrowShaft, controlPart }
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

    // `penHold` is how long the Pencil rested still before lifting, as measured from the touch itself.
    func strokeCommitted(pageID: UUID, before: PKDrawing, after: PKDrawing, penHold: TimeInterval = 0) {
        guard !history.isReplaying else { return }
        var commit = NotebookStrokeCommit(pageID: pageID, before: before, after: after)
        guard !commit.addedStrokes.isEmpty || !commit.removedStrokeIDs.isEmpty else { return }
        if commit.addedStrokes.isEmpty, handleErasure(commit) { return }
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

        if let current = proposal {
            let hidden = hiddenStrokes(of: current)
            dismissProposal(reason: "new stroke")
            if current.pageID == pageID, !hidden.isEmpty {
                commit = NotebookStrokeCommit(pageID: pageID, before: Self.merging(hidden, into: before), after: Self.merging(hidden, into: after))
            }
        }
        if selection != nil { endSelection() }
        if menu != nil { closeMenu() }

        if let deferred {
            deferredFlushTask?.cancel()
            self.deferred = nil
            if recognizeTwoStrokeGesture(previous: deferred, current: commit) { return }
            recordDrawingChange(pageID: deferred.pageID, before: deferred.before, after: deferred.after, name: "Write")
        }
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool != .eraser,
           max(penHold, Self.restingTime(of: stroke)) >= Self.holdThreshold,
           handleHeldStroke(stroke, commit: commit) {
            return
        }
        processSingleInteraction(commit, records: records)
    }

    // Long enough to be deliberate; writing rests under 0.1 s at the end of a stroke.
    static let holdThreshold: TimeInterval = 0.25

    // A held scribble over ink erases it; a held rough shape is redrawn clean. Returns true if it handled the stroke.
    private func handleHeldStroke(_ stroke: PKStroke, commit: NotebookStrokeCommit) -> Bool {
        let points = Self.finePoints(of: stroke)
        if InkShapeRecognizer.isScribble(points) {
            let content = commit.before.strokes.map(Self.record(for:))
            let covered = InkShapeRecognizer.strokesScribbled(by: points, content: content)
            if !covered.isEmpty {
                let cleaned = removing(covered.union([stroke.id]), from: commit.after)
                environment.applyDrawing(cleaned, commit.pageID)
                recordDrawingChange(pageID: commit.pageID, before: commit.before, after: cleaned, name: "Scratch out")
                logger.info("Held scribble erased \(covered.count) strokes")
                trace.log("scratch-out", pageID: commit.pageID, fields: ["erased": "\(covered.count)"])
                environment.feedback()
                environment.showStatus("Erased")
                return true
            }
        }
        guard let shape = InkShapeRecognizer.shape(for: points) else {
            logger.debug("Held stroke at \(Self.describe(stroke.renderBounds), privacy: .public) is not a shape")
            return false
        }
        let clean = Self.stroke(for: shape, like: stroke)
        let after = PKDrawing(strokes: commit.after.strokes.map { $0.id == stroke.id ? clean : $0 })
        environment.applyDrawing(after, commit.pageID)
        logger.info("Held stroke snapped to a \(shape.name, privacy: .public)")
        trace.log("shape", pageID: commit.pageID, fields: ["shape": shape.name])
        environment.feedback()
        // The clean shape still counts as a loop or line, so circling words with it works the same.
        let snapped = NotebookStrokeCommit(pageID: commit.pageID, before: commit.before, after: after)
        processSingleInteraction(snapped, records: [Self.record(for: clean)])
        return true
    }

    // An eraser tap that removed ink may be the first half of a double tap back to the pen; keep it to restore.
    private func handleErasure(_ commit: NotebookStrokeCommit) -> Bool {
        let now = environment.now()
        if now < revertErasuresUntil {
            logger.info("Restoring \(commit.removedStrokeIDs.count) strokes erased by the double tap")
            environment.applyDrawing(commit.before, commit.pageID)
            return true
        }
        guard tools.tool == .eraser else { return false }
        recentErasures.removeAll { now - $0.time > 1 }
        recentErasures.append((now, commit.pageID, commit.before, commit.after))
        return false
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

    // A short Pencil touch in eraser mode, in view points. Eraser taps can't be confused with writing,
    // so they get looser limits than pen taps, and ink they happened to erase comes back.
    func eraserTap(at time: TimeInterval, location: CGPoint) {
        guard tools.tool == .eraser else { return }
        guard let previous = lastEraserTap,
              InkGestureClassifier.isQuickDoubleTap([
                  InkGestureTapRecord(location: previous.location, timestamp: previous.time),
                  InkGestureTapRecord(location: location, timestamp: time)
              ], maximumInterval: 0.5, maximumDistance: 32) else {
            lastEraserTap = (time, location)
            return
        }
        logger.info("Two eraser taps \(Self.describe(previous.location), privacy: .public) -> \(Self.describe(location), privacy: .public); switching back")
        lastEraserTap = nil
        restoreRecentErasures()
        pencilDoubleTapped()
    }

    private func restoreRecentErasures() {
        let now = environment.now()
        revertErasuresUntil = now + 0.4
        let erasures = recentErasures.filter { now - $0.time <= 0.8 }
        recentErasures.removeAll()
        for pageID in Set(erasures.map(\.pageID)) {
            let pageErasures = erasures.filter { $0.pageID == pageID }
            let removedIDs = pageErasures.reduce(into: Set<UUID>()) { ids, erasure in
                let remaining = Set(erasure.after.strokes.map(\.id))
                ids.formUnion(erasure.before.strokes.map(\.id).filter { !remaining.contains($0) })
            }
            let restored = pageErasures.flatMap(\.before.strokes).filter { removedIDs.contains($0.id) }
            let current = environment.drawing(pageID)
            let currentIDs = Set(current.strokes.map(\.id))
            var seen: Set<UUID> = []
            let missing = restored.filter { !currentIDs.contains($0.id) && seen.insert($0.id).inserted }
            guard !missing.isEmpty else { continue }
            let updated = PKDrawing(strokes: current.strokes + missing)
            environment.applyDrawing(updated, pageID)
            recordDrawingChange(pageID: pageID, before: current, after: updated, name: "Restore ink")
            logger.info("Restored \(missing.count) strokes erased by the double tap")
        }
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
        if let line = Self.menuLineSegment(deferred.record) {
            recentLine = (deferred.pageID, deferred.record.id, line.start, line.end, environment.now())
        }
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
        guard let current = proposal else {
            openMenuFromRecentLine(pageID: pageID, point: point, padding: padding)
            return
        }
        guard pageID == current.pageID, current.proposal.acceptsFingerTap(at: point, padding: padding) else {
            logger.info("Finger tap at \(Self.describe(point), privacy: .public) missed proposal \(Self.describe(current.proposal.bounds), privacy: .public); keeping marks as ink")
            dismissProposal(reason: "tap outside")
            return
        }
        await confirmProposal()
    }

    private func openMenuFromRecentLine(pageID: UUID?, point: CGPoint, padding: CGFloat) {
        guard let line = recentLine, line.pageID == pageID, environment.now() - line.time <= 5 else { return }
        recentLine = nil
        guard Self.distance(from: point, toSegment: line.start, line.end) <= padding + 8 else { return }
        let drawing = environment.drawing(line.pageID)
        guard drawing.strokes.contains(where: { $0.id == line.strokeID }) else { return }
        let cleaned = removing([line.strokeID], from: drawing)
        environment.applyDrawing(cleaned, line.pageID)
        recordDrawingChange(pageID: line.pageID, before: drawing, after: cleaned, name: "Open menu")
        logger.info("Finger tap on a line drawn near writing; opening the menu there")
        trace.log("menu-line-tap", pageID: line.pageID)
        let bounds = CGRect(x: min(line.start.x, line.end.x), y: min(line.start.y, line.end.y), width: abs(line.end.x - line.start.x), height: abs(line.end.y - line.start.y))
        openMenu(pageID: line.pageID, anchor: bounds)
    }

    private static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return point.distance(to: a) }
        let t = max(0, min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
        return point.distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy))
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
            let oldColor = tools.inkColor
            let newColor = InkNamedColor.palette[(tools.colorIndex + 1) % InkNamedColor.palette.count]
            tools.inkColor = newColor
            history.record(name: "Change color") { [weak self] in self?.tools.inkColor = oldColor } redo: { [weak self] in self?.tools.inkColor = newColor }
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
        let hidden = hiddenStrokes(of: current)
        if !hidden.isEmpty {
            environment.applyDrawing(Self.merging(hidden, into: environment.drawing(current.pageID)), current.pageID)
        }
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

        if let control = InkShapeRecognizer.circleControl(loop: previous.record.points, line: currentRecord.points)
            ?? InkShapeRecognizer.circleControl(loop: currentRecord.points, line: previous.record.points) {
            logger.info("Circle-and-line control recognized: \(String(describing: control), privacy: .public)")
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
                triggerStrokeIDs: triggerIDs,
                selectedStrokeIDs: [],
                pageID: current.pageID,
                before: previous.before,
                after: current.after
            )
            return true
        }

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
        case .controlPart:
            return false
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
        let triggers = after.strokes.filter { triggerStrokeIDs.contains($0.id) }
        let outline = triggers.map { Self.finePoints(of: $0) }
        // The overlay draws the marks as a moving dashed line until they're tapped or written past.
        environment.applyDrawing(removing(triggerStrokeIDs, from: after), pageID)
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
                isReading: isReading,
                outline: outline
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
            let oldColor = tools.inkColor
            tools.inkColor = color
            recordStateChange(name: "Set color", pageID: pageID, before: before, after: cleaned) { [weak self] undo in
                self?.tools.inkColor = undo ? oldColor : color
            }
            environment.showStatus(color.title)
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
            // PencilKit caps each ink's width, so say so instead of silently drawing thinner than asked.
            let penLimit = PKInkingTool.InkType.pen.validWidthRange
            if tools.tool == .pen, !penLimit.contains(width) {
                let shown = min(max(width, penLimit.lowerBound), penLimit.upperBound)
                environment.showStatus("\(Self.format(width)) point, pen draws \(Self.format((shown * 10).rounded() / 10))")
            } else {
                environment.showStatus("\(Self.format(width)) point")
            }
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
        lastEraserTap = nil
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
        let window = Self.couldBeControlPart(record) ? max(deferWindow, controlPairWindow) : deferWindow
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
        if Self.couldBeControlPart(record) {
            return .controlPart
        }
        return nil
    }

    private static func couldBeControlPart(_ record: InkGestureStrokeRecord) -> Bool {
        InkShapeRecognizer.isControlCircle(record.points) || InkShapeRecognizer.straightLine(record.points, minimumLength: 30) != nil
    }

    // Roughly level and at least 160 pt long.
    private static func menuLineSegment(_ record: InkGestureStrokeRecord) -> (start: CGPoint, end: CGPoint)? {
        guard let segment = InkShapeRecognizer.straightLine(record.points, minimumLength: 160) else { return nil }
        let angle = InkShapeRecognizer.angle(from: segment.start, to: segment.end)
        return angle <= 20 || angle >= 160 ? segment : nil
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

    // A level line well clear of other ink offers the menu right away; underlines sit too close to their words.
    private func isMenuLine(_ record: InkGestureStrokeRecord, existing: PKDrawing) -> Bool {
        guard Self.menuLineSegment(record) != nil else { return false }
        let clearance = record.bounds.insetBy(dx: -8, dy: -32)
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

    private func hiddenStrokes(of current: InkGestureActiveProposal) -> [PKStroke] {
        let visible = Set(environment.drawing(current.pageID).strokes.map(\.id))
        return current.drawingWithGesture.strokes.filter {
            current.proposal.triggerStrokeIDs.contains($0.id) && !visible.contains($0.id)
        }
    }

    private static func merging(_ strokes: [PKStroke], into drawing: PKDrawing) -> PKDrawing {
        let ids = Set(drawing.strokes.map(\.id))
        return PKDrawing(strokes: strokes.filter { !ids.contains($0.id) } + drawing.strokes)
    }

    static func finePoints(of stroke: PKStroke) -> [CGPoint] {
        stroke.path.interpolatedPoints(by: .distance(3)).map { $0.location.applying(stroke.transform) }
    }

    // Seconds the Pencil stayed within 4 pt of where it lifted.
    static func restingTime(of stroke: PKStroke) -> TimeInterval {
        let points = Array(stroke.path)
        guard let last = points.last else { return 0 }
        var resting: TimeInterval = 0
        for point in points.reversed() {
            guard point.location.distance(to: last.location) <= 4 else { break }
            resting = last.timeOffset - point.timeOffset
        }
        return resting
    }

    static func stroke(for shape: InkShape, like original: PKStroke) -> PKStroke {
        let reference = Array(original.path)
        let sizes = reference.map(\.size.width).sorted()
        let width = sizes.isEmpty ? 3 : sizes[sizes.count / 2]
        let template = reference.first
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
        return PKStroke(ink: original.ink, path: PKStrokePath(controlPoints: points, creationDate: original.path.creationDate))
    }

    static func record(for stroke: PKStroke) -> InkGestureStrokeRecord {
        let points = stroke.path.interpolatedPoints(by: .distance(8)).map { $0.location.applying(stroke.transform) }
        let began = stroke.path.creationDate.timeIntervalSinceReferenceDate
        let duration = max(stroke.path.last?.timeOffset ?? 0, 0.01)
        return InkGestureStrokeRecord(id: stroke.id, points: points, beganAt: began, endedAt: began + duration)
    }

    static func label(for action: InkGestureSemanticAction) -> String {
        switch action {
        case .color(let color): "Tap for \(color.name)"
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
