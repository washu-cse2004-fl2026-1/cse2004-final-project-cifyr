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
    var outlineWidth: CGFloat = 3
}

struct InkMenuState: Equatable {
    // Page coordinates when pageID is set, otherwise editor view coordinates.
    let pageID: UUID?
    let anchor: CGRect
    // Opened from the tool rail: the menu sits beside the rail instead of below its anchor.
    var beside = false
}

struct InkGestureSelection: Equatable {
    let pageID: UUID
    var strokeIDs: Set<UUID>
    var imageIDs: Set<UUID> = []
    var bounds: CGRect
    // The loop that made the selection, in page points, so a capture keeps exactly that shape.
    var outline: [CGPoint]?

    enum Corner: CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }
}

enum SelectionDragPhase: Equatable {
    case began, changed, ended
}

// The part of a selection a finger grabbed: the body moves it, a corner resizes it.
enum SelectionGrip: Equatable {
    case body
    case corner(InkGestureSelection.Corner)
    case rotate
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
        // Removes the page as one undo step; the editor refuses to remove a notebook's only page.
        var deletePage: (UUID) -> Void = { _ in }
        var showStatus: (String) -> Void = { _ in }
        var feedback: () -> Void = {}
        var zoomScale: () -> CGFloat = { 1 }
        var visibleRect: (UUID) -> CGRect? = { _ in nil }
        // Plays the used-up command ink leaving the page; the strokes are already gone from the drawing.
        var dissolveInk: ([PKStroke], UUID) -> Void = { _, _ in }
        var images: (UUID) -> [PageImage] = { _ in [] }
        // `persist` is false for the frames of a drag still in progress.
        var setImages: ([PageImage], UUID, _ persist: Bool) -> Void = { _, _, _ in }
        // A drag floats a picture of the selected ink above the page and slides only that, so frames stay cheap.
        var liftInk: ([PKStroke], [UUID: CGRect], UUID) -> Void = { _, _, _ in }
        var moveLiftedInk: (CGAffineTransform) -> Void = { _ in }
        var dropLiftedInk: () -> Void = {}
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    }

    static let inkPasteboardType = "com.cadenwarren.etch.ink"

    @Published private(set) var proposal: InkGestureActiveProposal? {
        didSet { refreshPendingSelection() }
    }
    // A loop around plain ink already acts selected: a finger can drag it or use its buttons; the Pencil writes past it.
    private(set) var pendingSelection: InkGestureSelection?
    // Kept apart from the published state so a drag redraws only the overlay, not the whole editor, every frame.
    let dragState = SelectionDragState()
    @Published private(set) var selection: InkGestureSelection?
    @Published private(set) var lastRejection: String?
    @Published private(set) var menu: InkMenuState?
    // The last thing the writer finished with a gesture; the guided tour listens to it.
    @Published private(set) var milestone: InkGestureMilestoneEvent?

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
    private var deferred: DeferredInteraction? {
        didSet { if hasPendingInk != (deferred != nil) { hasPendingInk = deferred != nil } }
    }
    // A stroke held back for a moment in case it's half of a gesture; undo can still take it back.
    @Published private(set) var hasPendingInk = false
    private var deferredFlushTask: Task<Void, Never>?
    private var recognitionTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lastToggleAt: TimeInterval = -.infinity
    private var suppressTapMarksUntil: TimeInterval = -.infinity
    private var lastEraserTap: (time: TimeInterval, location: CGPoint, page: EraserTapPage?)?
    private var recentErasures: [(time: TimeInterval, pageID: UUID, before: PKDrawing, after: PKDrawing, entry: UUID?)] = []
    private var revertErasuresUntil: TimeInterval = -.infinity
    // A long line drawn near writing doesn't show a proposal, but a finger tap on it soon after still opens the menu.
    private var recentLine: (pageID: UUID, strokeID: UUID, start: CGPoint, end: CGPoint, time: TimeInterval, entry: UUID?)?
    private var strokeSerial: UInt64 = 0
    private var mathTask: Task<Void, Never>?
    private var drag: SelectionDrag?
    // The page whose selected ink is off it for a drag; saving it then would write the page without that ink.
    var liftedPageID: UUID? { drag?.pageID }
    private var recordCache: [UUID: InkGestureStrokeRecord] = [:]

    // A move or resize in progress. The selected strokes leave the page while a picture of them follows the finger;
    // they come back once, transformed, against the page as it is then, so ink written mid-drag survives and a drag the
    // system cancels (no end event) can't later put back an old page.
    private struct SelectionDrag {
        let name: String
        let pageID: UUID
        let originals: [PKStroke]
        // The page with the originals in place, for an exact undo when nothing else changed during the drag.
        let pageBefore: PKDrawing
        let imageFrames: [UUID: CGRect]
        let bounds: CGRect
        // The selection's loop when the drag began, so captures afterwards keep its shape.
        let outline: [CGPoint]?
        let reshapes: Bool
        var transform: CGAffineTransform = .identity
    }

    private struct DeferredInteraction {
        enum Kind { case tapOrBar, tapPair, openArc, flatLine, controlPart }
        let id: UUID
        let pageID: UUID
        let before: PKDrawing
        let after: PKDrawing
        let record: InkGestureStrokeRecord
        let kind: Kind
        // Earlier strokes of the same gesture, e.g. the first tip tap of a pair waiting for its third.
        var earlier: [InkGestureStrokeRecord] = []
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
        #if DEBUG
        let commitStarted = ContinuousClock.now
        defer {
            let took = ContinuousClock.now - commitStarted
            if took > .milliseconds(8) { print("ETCH-PERF slow commit on \(before.strokes.count) strokes took \(took)") }
        }
        #endif
        var commit = NotebookStrokeCommit(pageID: pageID, before: before, after: after)
        guard !commit.addedStrokes.isEmpty || !commit.removedStrokeIDs.isEmpty else { return }
        if commit.addedStrokes.isEmpty, environment.now() < revertErasuresUntil {
            logger.info("Restoring \(commit.removedStrokeIDs.count) strokes erased by the taps that switched back to the pen")
            environment.applyDrawing(commit.before, commit.pageID)
            return
        }
        let records = commit.addedStrokes.map(Self.record(for:))
        strokeSerial &+= 1
        if !records.isEmpty, tools.tool != .eraser { reach(.wrote) }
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
            if current.pageID == pageID, records.count == 1, extendProposal(current, hidden: hidden, with: records[0], after: after) {
                return
            }
            dismissProposal(reason: "new stroke")
            if current.pageID == pageID, !hidden.isEmpty {
                commit = NotebookStrokeCommit(pageID: pageID, before: Self.merging(hidden, into: before), after: Self.merging(hidden, into: after))
            }
        }
        if selection != nil {
            // A drag left open lands before this stroke, which gets its own undo step that keeps the landed ink.
            if let open = drag, open.pageID == pageID, let placed = finishDrag(historyBase: commit.before) {
                commit = NotebookStrokeCommit(
                    pageID: pageID,
                    before: PKDrawing(strokes: commit.before.strokes + placed.strokes),
                    after: PKDrawing(strokes: commit.after.strokes + placed.strokes)
                )
            }
            endSelection()
        }
        if menu != nil { closeMenu() }

        if let deferred {
            deferredFlushTask?.cancel()
            self.deferred = nil
            if recognizeTwoStrokeGesture(previous: deferred, current: commit) { return }
            recordDrawingChange(pageID: deferred.pageID, before: deferred.before, after: deferred.after, name: "Write")
        }
        if commit.addedStrokes.isEmpty {
            recordErasure(commit)
            return
        }
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool != .eraser,
           InkShapeRecognizer.isDenseScribble(Self.finePoints(of: stroke)),
           scratchOut(stroke, points: Self.finePoints(of: stroke), commit: commit, reason: "Dense scribble", mustCover: true) {
            return
        }
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool != .eraser,
           max(penHold, Self.restingTime(of: stroke)) >= Self.holdThreshold,
           handleHeldStroke(stroke, commit: commit) {
            return
        }
        processSingleInteraction(commit, records: records)
        if records.count == 1, let record = records.first { checkForEquation(record, pageID: pageID, before: commit.before) }
    }

    // "12+7=": once an "=" follows writing, read what's before it and offer the answer, as dashes on the "=".
    private func checkForEquation(_ record: InkGestureStrokeRecord, pageID: UUID, before: PKDrawing) {
        guard tools.tool == .pen, proposal == nil,
              let previousStroke = before.strokes.max(by: { $0.path.creationDate < $1.path.creationDate }) else { return }
        let previous = Self.record(for: previousStroke)
        guard InkMath.isEqualsSign(previous, record) else { return }
        let equals = previous.bounds.union(record.bounds)
        let leftward = CGRect(x: equals.minX - 900, y: equals.midY - 200, width: 900 + equals.width, height: 400)
        let content = strokeRecords(in: environment.drawing(pageID), near: leftward).filter { $0.id != previous.id && $0.id != record.id }
        guard let expression = InkMath.expression(leftOf: equals, in: content) else {
            logger.debug("An = was drawn with nothing written before it")
            return
        }
        flushDeferred()
        let serial = strokeSerial
        let drawing = environment.drawing(pageID)
        let expressionBounds = expression.bounds
        logger.info("An = follows \(expression.strokes.count) strokes\(expression.bar == nil ? "" : " stacked as a fraction"); reading them as arithmetic")
        let recognizer = recognizer
        mathTask?.cancel()
        mathTask = Task { [weak self] in
            let reading = await InkMath.read(expression, in: drawing, with: recognizer)
            guard let self, !Task.isCancelled else { return }
            guard self.strokeSerial == serial, self.proposal == nil, self.selection == nil else {
                self.logger.debug("Writing moved on before the arithmetic was read; not offering an answer")
                return
            }
            guard let solution = reading.solution else {
                self.logger.info("Read \(reading.raw, privacy: .public) before the =; no answer: \(reading.outcome, privacy: .public)")
                self.trace.log("math", pageID: pageID, fields: ["raw": reading.raw, "outcome": reading.outcome])
                return
            }
            self.logger.info("Read \(reading.raw, privacy: .public) as \(solution.expression, privacy: .public) = \(solution.answer, privacy: .public)")
            self.trace.log("math", pageID: pageID, fields: ["raw": reading.raw, "answer": solution.answer])
            // Digits stand 1.4 x-heights tall in the handwriting the answer is written in.
            let xHeight = max(8, expression.answerLine.height / 1.4)
            let origin = CGPoint(x: equals.maxX + xHeight * 0.45, y: expression.answerLine.maxY)
            let current = self.environment.drawing(pageID)
            self.setProposal(
                kind: .writeAnswer(solution.answer, origin: origin, xHeight: xHeight),
                label: "Tap for \(solution.answer)",
                bounds: equals.union(expressionBounds),
                triggerStrokeIDs: [previous.id, record.id],
                selectedStrokeIDs: [],
                pageID: pageID,
                before: current,
                after: current,
                hidesTriggers: false
            )
        }
    }

    // A stroke drawn onto a waiting proposal can turn it into a bigger gesture: a line through a circled word makes the
    // circle a tool dial, and a third bar after "||" steps back through the colors instead of forward.
    private func extendProposal(_ current: InkGestureActiveProposal, hidden: [PKStroke], with record: InkGestureStrokeRecord, after: PKDrawing) -> Bool {
        let triggers = current.drawingWithGesture.strokes.filter { current.proposal.triggerStrokeIDs.contains($0.id) }
        let combined = Self.merging(hidden, into: after)
        if triggers.count == 1, let loop = triggers.first,
           let control = InkShapeRecognizer.circleControl(loop: Self.finePoints(of: loop), line: record.points) {
            logger.info("Line drawn through a waiting loop makes it a tool dial: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: [Self.record(for: loop), record], pageID: current.pageID, before: current.beforeGesture, after: combined)
            return true
        }
        if current.proposal.kind == .cycleColor,
           let lastBar = triggers.map(Self.record(for:)).max(by: { $0.bounds.midX < $1.bounds.midX }),
           InkGestureClassifier.isColorCycleMark([lastBar, record]), record.bounds.midX > lastBar.bounds.midX {
            logger.info("Third bar drawn after the color bars; offering the previous color in the cycle")
            setProposal(
                kind: .previousColor,
                label: "Tap for \(tools.cycledColor(by: -1).name)",
                bounds: current.proposal.bounds.union(record.bounds),
                triggerStrokeIDs: current.proposal.triggerStrokeIDs.union([record.id]),
                selectedStrokeIDs: [],
                pageID: current.pageID,
                before: current.beforeGesture,
                after: combined
            )
            return true
        }
        return false
    }

    // Long enough to be deliberate; writing rests under 0.1 s at the end of a stroke.
    static let holdThreshold: TimeInterval = 0.25

    // A held scribble over ink erases it; a held rough shape is redrawn clean. Returns true if it handled the stroke.
    private func handleHeldStroke(_ stroke: PKStroke, commit: NotebookStrokeCommit) -> Bool {
        let points = Self.finePoints(of: stroke)
        if InkShapeRecognizer.isScribble(points) {
            if scratchOut(stroke, points: points, commit: commit, reason: "Held scribble") { return true }
            // Scribbling and holding is always an erase; over empty paper it takes away only itself.
            environment.applyDrawing(removing([stroke.id], from: commit.after), commit.pageID)
            logger.info("Held scribble over empty paper removed itself")
            trace.log("scratch-out", pageID: commit.pageID, fields: ["erased": "0"])
            environment.feedback()
            return true
        }
        guard let shape = InkShapeRecognizer.shape(for: points) else {
            logger.debug("Held stroke at \(Self.describe(stroke.renderBounds), privacy: .public) is not a shape")
            return false
        }
        let clean = Self.stroke(for: shape, like: stroke)
        let after = PKDrawing(strokes: commit.after.strokes.map { $0.id == stroke.id ? clean : $0 })
        environment.applyDrawing(after, commit.pageID)
        logger.info("Held stroke snapped to a \(shape.name, privacy: .public)")
        reach(.shapeCleaned)
        trace.log("shape", pageID: commit.pageID, fields: ["shape": shape.name])
        environment.feedback()
        // The clean shape still counts as a loop or line, so circling words with it works the same.
        let snapped = NotebookStrokeCommit(pageID: commit.pageID, before: commit.before, after: after)
        processSingleInteraction(snapped, records: [Self.record(for: clean)])
        return true
    }

    // Erases the ink a scribble passes over. A dense scratch-out with no hold must also mostly cover what it erases, so
    // tight cursive written across a stray mark never erases it.
    private func scratchOut(_ stroke: PKStroke, points: [CGPoint], commit: NotebookStrokeCommit, reason: String, mustCover: Bool = false) -> Bool {
        let area = Self.bounds(of: points)
        let content = strokeRecords(in: commit.before, near: area)
        let covered = InkShapeRecognizer.strokesScribbled(by: points, content: content)
        guard !covered.isEmpty else { return false }
        if mustCover {
            let coveredBounds = content.filter { covered.contains($0.id) }.reduce(CGRect.null) { $0.union($1.bounds) }
            let overlap = coveredBounds.intersection(area)
            guard !overlap.isNull, overlap.width * overlap.height >= area.width * area.height * 0.4 else {
                logger.debug("Dense scribble barely covers \(covered.count) strokes; keeping it as ink")
                return false
            }
        }
        let cleaned = removing(covered.union([stroke.id]), from: commit.after)
        environment.dissolveInk(commit.before.strokes.filter { covered.contains($0.id) }, commit.pageID)
        environment.applyDrawing(cleaned, commit.pageID)
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: cleaned, name: "Scratch out")
        logger.info("\(reason, privacy: .public) erased \(covered.count) strokes")
        trace.log("scratch-out", pageID: commit.pageID, fields: ["erased": "\(covered.count)", "reason": reason])
        environment.feedback()
        environment.showStatus("Erased")
        reach(.scratchedOut)
        return true
    }

    // An eraser tap that removed ink may be the start of the taps back to the pen; keep it so it can be put back.
    private func recordErasure(_ commit: NotebookStrokeCommit) {
        let entry = recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Erase")
        guard tools.tool == .eraser else { return }
        let now = environment.now()
        recentErasures.removeAll { now - $0.time > 1.2 }
        recentErasures.append((now, commit.pageID, commit.before, commit.after, entry))
    }

    // Toggles pen/eraser once per double tap, however many detectors saw it.
    func pencilDoubleTapped() {
        let now = environment.now()
        if let deferred, deferred.kind == .tapOrBar || deferred.kind == .tapPair, isTapMark(deferred.record) {
            deferredFlushTask?.cancel()
            self.deferred = nil
            let marks = Set([deferred.record.id] + deferred.earlier.map(\.id))
            environment.applyDrawing(removing(marks, from: environment.drawing(deferred.pageID)), deferred.pageID)
        }
        guard now - lastToggleAt > 0.6 else { return }
        logger.info("Pencil double tap toggles pen/eraser from \(self.tools.tool.rawValue, privacy: .public)")
        trace.log("double-tap", fields: ["from": tools.tool.rawValue])
        togglePenEraser()
    }

    // Where an eraser tap landed on the page, so only ink under the taps is put back.
    struct EraserTapPage: Equatable {
        let pageID: UUID
        let point: CGPoint
    }

    // A short Pencil touch in eraser mode, in view points. Eraser taps can't be confused with writing,
    // so they get looser limits than pen taps, and ink the two taps themselves erased comes back.
    func eraserTap(at time: TimeInterval, location: CGPoint, page: EraserTapPage? = nil) {
        guard tools.tool == .eraser else { return }
        guard let previous = lastEraserTap,
              InkGestureClassifier.isQuickDoubleTap([
                  InkGestureTapRecord(location: previous.location, timestamp: previous.time),
                  InkGestureTapRecord(location: location, timestamp: time)
              ], maximumInterval: 0.5, maximumDistance: 32) else {
            lastEraserTap = (time, location, page)
            return
        }
        lastEraserTap = nil
        // Right after a switch the taps are just erasing; restoring without switching would undo the erase.
        guard environment.now() - lastToggleAt > 0.6 else {
            logger.info("Two eraser taps right after a tool switch; keeping them as erasing")
            return
        }
        logger.info("Two eraser taps \(Self.describe(previous.location), privacy: .public) -> \(Self.describe(location), privacy: .public); switching back")
        trace.log("double-tap", fields: ["from": tools.tool.rawValue])
        restoreErasures(near: [previous.page, page].compactMap { $0 })
        togglePenEraser()
    }

    // Puts back strokes the taps erased. Without tap positions (older callers), everything erased just now comes back.
    private func restoreErasures(near taps: [EraserTapPage]) {
        let now = environment.now()
        revertErasuresUntil = now + 0.4
        let erasures = recentErasures.filter { now - $0.time <= 1.2 }
        recentErasures.removeAll()
        let reach = 18 / max(environment.zoomScale(), 0.1)
        func touchedByTap(_ stroke: PKStroke, on pageID: UUID) -> Bool {
            let pageTaps = taps.filter { $0.pageID == pageID }.map(\.point)
            guard !taps.isEmpty else { return true }
            guard !pageTaps.isEmpty, pageTaps.contains(where: { stroke.renderBounds.insetBy(dx: -reach, dy: -reach).contains($0) }) else { return false }
            let points = Self.finePoints(of: stroke)
            return pageTaps.contains { tap in points.contains { $0.distance(to: tap) <= reach } }
        }
        var restoredEverything = true
        var plans: [(pageID: UUID, missing: [PKStroke])] = []
        for pageID in Set(erasures.map(\.pageID)) {
            let pageErasures = erasures.filter { $0.pageID == pageID }
            let removed = pageErasures.flatMap { erasure -> [PKStroke] in
                let remaining = Set(erasure.after.strokes.map(\.id))
                return erasure.before.strokes.filter { !remaining.contains($0.id) }
            }
            let current = environment.drawing(pageID)
            let currentIDs = Set(current.strokes.map(\.id))
            var seen: Set<UUID> = []
            let erased = removed.filter { !currentIDs.contains($0.id) && seen.insert($0.id).inserted }
            let missing = erased.filter { touchedByTap($0, on: pageID) }
            if missing.count != erased.count { restoredEverything = false }
            if !missing.isEmpty { plans.append((pageID, missing)) }
        }
        // Erase steps leave the history only when all their ink comes back; otherwise the restore is its own step.
        let undone = restoredEverything && history.discardNewest(Set(erasures.compactMap(\.entry)))
        for plan in plans {
            let current = environment.drawing(plan.pageID)
            let updated = PKDrawing(strokes: current.strokes + plan.missing)
            environment.applyDrawing(updated, plan.pageID)
            if !undone { recordDrawingChange(pageID: plan.pageID, before: current, after: updated, name: "Restore ink") }
            logger.info("Restored \(plan.missing.count) strokes erased by the double tap")
        }
    }

    func flushDeferred() {
        deferredFlushTask?.cancel()
        guard let deferred else { return }
        self.deferred = nil
        if deferred.kind == .flatLine, isMenuLine(deferred.record, existing: deferred.before) {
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
        let entry = recordDrawingChange(pageID: deferred.pageID, before: deferred.before, after: deferred.after, name: "Write")
        if let line = Self.menuLineSegment(deferred.record) {
            recentLine = (deferred.pageID, deferred.record.id, line.start, line.end, environment.now(), entry)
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
        // Tapping what's selected lets it go, the same as tapping anywhere else.
        if selection != nil {
            endSelection()
            return
        }
        guard let current = proposal else {
            if openMenuFromRecentLine(pageID: pageID, point: point, padding: padding) { return }
            if let pageID { selectObject(at: point, pageID: pageID, tolerance: padding * 0.6) }
            return
        }
        guard pageID == current.pageID, current.proposal.acceptsFingerTap(at: point, padding: padding) else {
            logger.info("Finger tap at \(Self.describe(point), privacy: .public) missed proposal \(Self.describe(current.proposal.bounds), privacy: .public); keeping marks as ink")
            dismissProposal(reason: "tap outside")
            return
        }
        await confirmProposal()
    }

    private func openMenuFromRecentLine(pageID: UUID?, point: CGPoint, padding: CGFloat) -> Bool {
        guard let line = recentLine, line.pageID == pageID, environment.now() - line.time <= 5 else { return false }
        recentLine = nil
        guard Self.distance(from: point, toSegment: line.start, line.end) <= padding + 8 else { return false }
        let drawing = environment.drawing(line.pageID)
        guard drawing.strokes.contains(where: { $0.id == line.strokeID }) else { return false }
        let cleaned = removing([line.strokeID], from: drawing)
        environment.applyDrawing(cleaned, line.pageID)
        // The line was a command, so drop its writing step instead of adding an "open menu" step undo would replay.
        if !history.discardNewest(Set([line.entry].compactMap { $0 })) {
            recordDrawingChange(pageID: line.pageID, before: drawing, after: cleaned, name: "Open menu")
        }
        logger.info("Finger tap on a line drawn near writing; opening the menu there")
        trace.log("menu-line-tap", pageID: line.pageID)
        reach(.menuDrawn)
        let bounds = CGRect(x: min(line.start.x, line.end.x), y: min(line.start.y, line.end.y), width: abs(line.end.x - line.start.x), height: abs(line.end.y - line.start.y))
        openMenu(pageID: line.pageID, anchor: bounds)
        return true
    }

    // Objects are strokes at least this big; letters are smaller, so a stray tap on writing selects nothing.
    static let objectSize: CGFloat = 48

    // A finger tap on a drawn object (on its line, or inside a closed shape) selects it so it can be moved or resized.
    private func selectObject(at point: CGPoint, pageID: UUID, tolerance: CGFloat) {
        let drawing = environment.drawing(pageID)
        let hits = drawing.strokes.compactMap { stroke -> (stroke: PKStroke, area: CGFloat)? in
            let bounds = stroke.renderBounds
            guard max(bounds.width, bounds.height) >= Self.objectSize,
                  bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return nil }
            let points = Self.finePoints(of: stroke)
            let onLine = zip(points, points.dropFirst()).contains { Self.distance(from: point, toSegment: $0.0, $0.1) <= tolerance }
            let gap = points.first.flatMap { first in points.last.map { first.distance(to: $0) } } ?? .infinity
            let closed = points.count > 8 && gap <= max(24, min(bounds.width, bounds.height) * 0.3)
            guard onLine || (closed && Self.polygon(points, contains: point)) else { return nil }
            return (stroke, bounds.width * bounds.height)
        }
        guard let hit = hits.min(by: { $0.area < $1.area }) else {
            // Ink sits above pictures, so a tap only reaches a picture when it missed the ink.
            guard let image = environment.images(pageID).last(where: { $0.frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }) else { return }
            logger.info("Finger tap selected a placed image at \(Self.describe(image.frame), privacy: .public)")
            withAnimation(Self.motion(Self.selectionSpring)) {
                selection = InkGestureSelection(pageID: pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
            }
            environment.feedback()
            reach(.selected)
            return
        }
        logger.info("Finger tap selected a drawn object at \(Self.describe(hit.stroke.renderBounds), privacy: .public)")
        trace.log("tap-select", pageID: pageID, fields: ["bounds": Self.describe(hit.stroke.renderBounds)])
        withAnimation(Self.motion(Self.selectionSpring)) {
            selection = Self.selection(of: [hit.stroke.id], in: drawing, pageID: pageID)
        }
        environment.feedback()
        reach(.selected)
    }

    private static func polygon(_ polygon: [CGPoint], contains point: CGPoint) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y), point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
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
            dissolve(current.proposal.triggerStrokeIDs, of: current)
            environment.applyDrawing(cleaned, current.pageID)
            let oldColor = tools.inkColor
            let newColor = tools.cycledColor(by: 1)
            tools.inkColor = newColor
            recordStateChange(name: "Change color", pageID: current.pageID, before: current.beforeGesture, after: cleaned) { [weak self] undo in
                self?.tools.inkColor = undo ? oldColor : newColor
            }
            clearProposal()
            environment.showStatus(tools.colorName)
            reach(.colorCycled)
        case .previousColor:
            let cleaned = removing(current.proposal.triggerStrokeIDs, from: current.drawingWithGesture)
            dissolve(current.proposal.triggerStrokeIDs, of: current)
            environment.applyDrawing(cleaned, current.pageID)
            let oldColor = tools.inkColor
            let newColor = tools.cycledColor(by: -1)
            tools.inkColor = newColor
            recordStateChange(name: "Change color", pageID: current.pageID, before: current.beforeGesture, after: cleaned) { [weak self] undo in
                self?.tools.inkColor = undo ? oldColor : newColor
            }
            clearProposal()
            environment.showStatus(tools.colorName)
            reach(.colorCycled)
        case .writeAnswer(let answer, let origin, let xHeight):
            clearProposal()
            let drawing = environment.drawing(current.pageID)
            // Written in the ink and width of the "=", so the answer matches the writer's hand.
            let equals = drawing.strokes.first { current.proposal.triggerStrokeIDs.contains($0.id) }
            let widths = equals.map { Array($0.path).map(\.size.width).sorted() } ?? []
            let ink = equals?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color)
            let width = widths.isEmpty ? CGFloat(tools.penWidth) : widths[widths.count / 2]
            let strokes = InkGestureSynthesizer.handwriting(
                answer,
                origin: origin,
                style: InkGestureSynthesizer.Style(xHeight: xHeight),
                ink: ink,
                width: width
            )
            let updated = PKDrawing(strokes: drawing.strokes + strokes)
            environment.applyDrawing(updated, current.pageID)
            recordDrawingChange(pageID: current.pageID, before: drawing, after: updated, name: "Write answer")
            logger.info("Wrote the answer \(answer, privacy: .public) as \(strokes.count) strokes")
            reach(.answerWritten)
        case .undo, .redo:
            dissolve(current.proposal.triggerStrokeIDs, of: current)
            environment.applyDrawing(current.beforeGesture, current.pageID)
            clearProposal()
            if case .undo = current.proposal.kind { history.undo() } else { history.redo() }
            reach(current.proposal.kind == .undo ? .undone : .redone)
            environment.showStatus(current.proposal.kind == .undo ? "Undone" : "Redone")
        case .togglePenEraser:
            dissolve(current.proposal.triggerStrokeIDs, of: current)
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

    // MARK: History

    // Pending marks are settled first so undo takes back what the writer last saw, including a stroke still waiting.
    func undo() {
        settleForHistory()
        logger.info("Undo \(self.history.newestName ?? "nothing", privacy: .public)")
        history.undo()
        reach(.undone)
    }

    func redo() {
        settleForHistory()
        history.redo()
        reach(.redone)
    }

    private func settleForHistory() {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "undo or redo") }
        if selection != nil { endSelection() }
        closeMenu()
    }

    // MARK: Selection

    func copySelection() {
        finishDrag()
        guard let selection else { return }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        guard !strokes.isEmpty else {
            environment.showStatus("Pictures can't be copied yet")
            return
        }
        let drawing = PKDrawing(strokes: strokes)
        var item: [String: Any] = [Self.inkPasteboardType: drawing.dataRepresentation()]
        if let png = Self.lightImage(of: drawing).pngData() { item[UTType.png.identifier] = png }
        UIPasteboard.general.setItems([item])
        logger.info("Copied \(strokes.count) strokes as editable ink")
        environment.showStatus("Copied")
    }

    func duplicateSelection() {
        finishDrag()
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let images = environment.images(selection.pageID)
        let offset = CGPoint(x: 32, y: 32)
        let copies = drawing.strokes
            .filter { selection.strokeIDs.contains($0.id) }
            .map { Self.copy($0, translatedBy: offset) }
        let imageCopies = images
            .filter { selection.imageIDs.contains($0.id) }
            .map { PageImage(id: UUID(), filename: $0.filename, frame: $0.frame.offsetBy(dx: offset.x, dy: offset.y)) }
        guard !copies.isEmpty || !imageCopies.isEmpty else { return }
        let updated = PKDrawing(strokes: drawing.strokes + copies)
        let updatedImages = images + imageCopies
        environment.applyDrawing(updated, selection.pageID)
        if !imageCopies.isEmpty { environment.setImages(updatedImages, selection.pageID, true) }
        recordPageChange(pageID: selection.pageID, before: drawing, after: updated, imagesBefore: images, imagesAfter: updatedImages, name: "Duplicate")
        self.selection = Self.selection(of: Set(copies.map(\.id)), images: Set(imageCopies.map(\.id)), in: updated, placed: updatedImages, pageID: selection.pageID)
        environment.showStatus("Duplicated")
    }

    func deleteSelection() {
        finishDrag()
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let images = environment.images(selection.pageID)
        let updated = removing(selection.strokeIDs, from: drawing)
        let updatedImages = images.filter { !selection.imageIDs.contains($0.id) }
        environment.dissolveInk(drawing.strokes.filter { selection.strokeIDs.contains($0.id) }, selection.pageID)
        environment.applyDrawing(updated, selection.pageID)
        if updatedImages.count != images.count { environment.setImages(updatedImages, selection.pageID, true) }
        recordPageChange(pageID: selection.pageID, before: drawing, after: updated, imagesBefore: images, imagesAfter: updatedImages, name: "Delete")
        withAnimation(Self.motion(.easeOut(duration: 0.14))) { self.selection = nil }
        environment.showStatus("Deleted")
    }

    // Puts a captured picture on the page, selected, so one drag takes it wherever it should go.
    func placeImage(_ image: PageImage, pageID: UUID) {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "image placed") }
        if selection != nil { endSelection() }
        let images = environment.images(pageID)
        let updated = images + [image]
        environment.setImages(updated, pageID, true)
        let drawing = environment.drawing(pageID)
        recordPageChange(pageID: pageID, before: drawing, after: drawing, imagesBefore: images, imagesAfter: updated, name: "Capture")
        withAnimation(Self.motion(Self.selectionSpring)) {
            selection = InkGestureSelection(pageID: pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
        }
        logger.info("Placed captured image \(image.filename, privacy: .public) at \(Self.describe(image.frame), privacy: .public)")
    }

    // Beside the captured area: right if it fits on the page, then left, below, above; otherwise nudged over it.
    nonisolated static func placement(for size: CGSize, beside area: CGRect, on page: CGSize, gap: CGFloat = 24) -> CGRect {
        let pageRect = CGRect(origin: .zero, size: page)
        let candidates = [
            CGRect(x: area.maxX + gap, y: area.minY, width: size.width, height: size.height),
            CGRect(x: area.minX - gap - size.width, y: area.minY, width: size.width, height: size.height),
            CGRect(x: area.minX, y: area.maxY + gap, width: size.width, height: size.height),
            CGRect(x: area.minX, y: area.minY - gap - size.height, width: size.width, height: size.height)
        ]
        if let fit = candidates.first(where: { pageRect.contains($0) }) { return fit }
        let nudged = CGRect(x: area.minX + gap * 2, y: area.minY + gap * 2, width: size.width, height: size.height)
        return CGRect(
            x: min(max(0, nudged.minX), max(0, page.width - size.width)),
            y: min(max(0, nudged.minY), max(0, page.height - size.height)),
            width: size.width,
            height: size.height
        )
    }

    // Translation is in page coordinates; call with `finished: true` once to record a single undo step.
    // Moved strokes get fresh IDs because PKCanvasView does not redraw a stroke whose transform changed under the same ID.
    func moveSelection(by translation: CGPoint, finished: Bool) {
        guard let selection else { return }
        let base = currentDrag(named: "Move", reshapes: false, for: selection)
        updateDrag(base, transform: CGAffineTransform(translationX: translation.x, y: translation.y))
        guard finished else { return }
        let placed = finishDrag()
        if translation != .zero { reach(.moved) }
        logger.info("Moved \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images by \(Self.describe(translation), privacy: .public)")
    }

    // Drags one corner by `translation` (page points); the opposite corner stays put. Line widths are kept, not scaled.
    func resizeSelection(corner: InkGestureSelection.Corner, translation: CGPoint, finished: Bool) {
        guard let selection else { return }
        let base = currentDrag(named: "Resize", reshapes: true, for: selection)
        guard base.bounds.width >= 1, base.bounds.height >= 1 else { return }
        var minX = base.bounds.minX, maxX = base.bounds.maxX, minY = base.bounds.minY, maxY = base.bounds.maxY
        switch corner {
        case .topLeft: minX += translation.x; minY += translation.y
        case .topRight: maxX += translation.x; minY += translation.y
        case .bottomLeft: minX += translation.x; maxY += translation.y
        case .bottomRight: maxX += translation.x; maxY += translation.y
        }
        let minimum: CGFloat = 12
        if maxX - minX < minimum { if corner == .topLeft || corner == .bottomLeft { minX = maxX - minimum } else { maxX = minX + minimum } }
        if maxY - minY < minimum { if corner == .topLeft || corner == .topRight { minY = maxY - minimum } else { maxY = minY + minimum } }
        let target = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let transform = CGAffineTransform(translationX: -base.bounds.minX, y: -base.bounds.minY)
            .concatenating(CGAffineTransform(scaleX: target.width / base.bounds.width, y: target.height / base.bounds.height))
            .concatenating(CGAffineTransform(translationX: target.minX, y: target.minY))
        updateDrag(base, transform: transform)
        guard finished else { return }
        let placed = finishDrag()
        reach(.resized)
        logger.info("Resized \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images to \(Self.describe(target), privacy: .public)")
    }

    // Turns the selection about its center as the handle below it is dragged; snaps to 45 degree steps when close.
    // The handle sits 42 view points under the box, so `translation` is how far it moved, in page points.
    func rotateSelection(handleTranslation translation: CGPoint, finished: Bool) {
        guard let selection, selection.imageIDs.isEmpty else { return }
        let base = currentDrag(named: "Rotate", reshapes: true, for: selection)
        let center = CGPoint(x: base.bounds.midX, y: base.bounds.midY)
        let handle = CGPoint(x: center.x, y: base.bounds.maxY + Self.rotateHandleOffset / max(environment.zoomScale(), 0.1))
        let start = atan2(handle.y - center.y, handle.x - center.x)
        let end = atan2(handle.y + translation.y - center.y, handle.x + translation.x - center.x)
        let angle = Self.snappedAngle(end - start)
        let transform = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        updateDrag(base, transform: transform)
        guard finished else { return }
        let placed = finishDrag()
        logger.info("Rotated \(placed?.strokes.count ?? 0) strokes by \(Int((angle * 180 / .pi).rounded())) degrees")
    }

    static let rotateHandleOffset: CGFloat = 42

    nonisolated static func snappedAngle(_ radians: CGFloat) -> CGFloat {
        let step = CGFloat.pi / 4
        let nearest = (radians / step).rounded() * step
        return abs(radians - nearest) < 5 * .pi / 180 ? nearest : radians
    }

    func endSelection() {
        finishDrag()
        withAnimation(Self.motion(.easeOut(duration: 0.14))) { selection = nil }
    }

    // Makes the waiting loop a real selection, as a tap on it would, so a finger drag or button acts at once.
    @discardableResult
    func adoptPendingSelection() -> Bool {
        guard selection == nil, pendingSelection != nil, let current = proposal,
              case .selection(let ids) = current.proposal.kind else { return false }
        logger.info("Finger used the looped ink directly; selecting it")
        trace.log("confirm", pageID: current.pageID, fields: ["kind": "selection", "via": "direct"])
        beginSelection(ids, from: current)
        return true
    }

    // Continues the drag already under way on this selection; anything else left open is placed and replaced.
    private func currentDrag(named name: String, reshapes: Bool, for selection: InkGestureSelection) -> SelectionDrag {
        if let drag, drag.name == name, drag.pageID == selection.pageID,
           Set(drag.originals.map(\.id)) == selection.strokeIDs, Set(drag.imageFrames.keys) == selection.imageIDs {
            return drag
        }
        finishDrag()
        let drawing = environment.drawing(selection.pageID)
        let originals = drawing.strokes.filter { selection.strokeIDs.contains($0.id) }
        let frames = Dictionary(
            environment.images(selection.pageID).filter { selection.imageIDs.contains($0.id) }.map { ($0.id, $0.frame) },
            uniquingKeysWith: { first, _ in first }
        )
        // The floating picture goes up before the strokes leave, so there's never a frame without the ink.
        environment.liftInk(originals, frames, selection.pageID)
        if !originals.isEmpty { environment.applyDrawing(removing(selection.strokeIDs, from: drawing), selection.pageID) }
        let started = SelectionDrag(
            name: name,
            pageID: selection.pageID,
            originals: originals,
            pageBefore: drawing,
            imageFrames: frames,
            bounds: selection.bounds,
            outline: selection.outline,
            reshapes: reshapes
        )
        drag = started
        return started
    }

    private func updateDrag(_ base: SelectionDrag, transform: CGAffineTransform) {
        var updated = base
        updated.transform = transform
        drag = updated
        environment.moveLiftedInk(transform)
        dragState.transform = transform
    }

    // Puts the dragged ink back on the page, transformed, as one undo step. `historyBase` is the page to measure that
    // step against when a new stroke already landed, so the stroke gets its own step.
    @discardableResult
    private func finishDrag(historyBase: PKDrawing? = nil) -> (pageID: UUID, strokes: [PKStroke])? {
        guard let drag else { return nil }
        self.drag = nil
        dragState.transform = nil
        let moved = drag.transform != .identity
        let placed = !moved ? drag.originals : drag.originals.map {
            drag.reshapes ? Self.reshaped($0, by: drag.transform) : Self.copy($0, transformedBy: drag.transform)
        }
        let current = environment.drawing(drag.pageID)
        if !placed.isEmpty { environment.applyDrawing(PKDrawing(strokes: current.strokes + placed), drag.pageID) }
        let imagesBefore = environment.images(drag.pageID)
        let imagesAfter = imagesBefore.map { image in
            guard let frame = drag.imageFrames[image.id] else { return image }
            return PageImage(id: image.id, filename: image.filename, frame: frame.applying(drag.transform))
        }
        if !drag.imageFrames.isEmpty { environment.setImages(imagesAfter, drag.pageID, true) }
        environment.dropLiftedInk()

        if let selection, selection.pageID == drag.pageID {
            var updated = Self.selection(of: Set(placed.map(\.id)), images: selection.imageIDs, in: PKDrawing(strokes: placed), placed: imagesAfter, pageID: drag.pageID) ?? selection
            updated.outline = drag.outline?.map { $0.applying(drag.transform) }
            self.selection = updated
        }
        guard moved else { return (drag.pageID, placed) }
        let base = historyBase ?? current
        let liftedIDs = Set(drag.originals.map(\.id))
        let untouched = base.strokes.map(\.id) == drag.pageBefore.strokes.map(\.id).filter { !liftedIDs.contains($0) }
        let before = untouched ? drag.pageBefore : PKDrawing(strokes: base.strokes + drag.originals)
        let after = PKDrawing(strokes: base.strokes + placed)
        let imagesOriginal = imagesBefore.map { image in
            guard let frame = drag.imageFrames[image.id] else { return image }
            return PageImage(id: image.id, filename: image.filename, frame: frame)
        }
        recordPageChange(pageID: drag.pageID, before: before, after: after, imagesBefore: imagesOriginal, imagesAfter: imagesAfter, name: drag.name)
        return (drag.pageID, placed)
    }

    private func refreshPendingSelection() {
        guard let current = proposal, !current.isReading, case .selection(let ids) = current.proposal.kind else {
            pendingSelection = nil
            return
        }
        let loop = Self.loopOutline(of: current)
        let images = environment.images(current.pageID)
        var pending = Self.selection(of: ids, images: Self.images(images, enclosedBy: loop), in: current.drawingWithGesture, placed: images, pageID: current.pageID)
        pending?.outline = loop.count >= 3 ? loop : nil
        pendingSelection = pending
    }

    private static func images(_ images: [PageImage], enclosedBy loop: [CGPoint]) -> Set<UUID> {
        guard loop.count >= 3 else { return [] }
        return Set(images.filter { polygon(loop, contains: CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map(\.id))
    }

    // One undo step for a change to ink, placed images, or both.
    @discardableResult
    private func recordPageChange(
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing,
        imagesBefore: [PageImage],
        imagesAfter: [PageImage],
        name: String
    ) -> UUID? {
        let inkChanged = before.strokes.map(\.id) != after.strokes.map(\.id)
        let imagesChanged = imagesBefore != imagesAfter
        guard inkChanged || imagesChanged else { return nil }
        return history.record(name: name) { [weak self] in
            if inkChanged { self?.environment.applyDrawing(before, pageID) }
            if imagesChanged { self?.environment.setImages(imagesBefore, pageID, true) }
        } redo: { [weak self] in
            if inkChanged { self?.environment.applyDrawing(after, pageID) }
            if imagesChanged { self?.environment.setImages(imagesAfter, pageID, true) }
        }
    }

    private static let selectionSpring = Animation.spring(response: 0.32, dampingFraction: 0.78)

    // MARK: Recognition

    private func processSingleInteraction(_ commit: NotebookStrokeCommit, records: [InkGestureStrokeRecord]) {
        if records.count == 1, let record = records.first, tools.tool != .eraser {
            let content = strokeRecords(in: commit.before, near: record.bounds)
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
            if evaluation.rejection == "no ink inside", proposeImageSelection(loop: record, commit: commit) {
                return
            }
            if let kind = deferredKind(for: record, enclosureRejection: evaluation.rejection, hasContent: !content.isEmpty) {
                deferInteraction(commit, record: record, kind: kind)
                return
            }
        }
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Write")
    }

    // A loop around pictures with no ink inside still offers to select them.
    private func proposeImageSelection(loop record: InkGestureStrokeRecord, commit: NotebookStrokeCommit) -> Bool {
        let polygon = record.points
        let enclosed = environment.images(commit.pageID).filter { Self.polygon(polygon, contains: CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        guard !enclosed.isEmpty else { return false }
        logger.info("Loop around \(enclosed.count) placed images; offering to select them")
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
            proposeControl(control, records: records, pageID: current.pageID, before: previous.before, after: current.after)
            return true
        }

        switch previous.kind {
        case .tapOrBar:
            let taps = records.map {
                InkGestureTapRecord(location: CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), timestamp: $0.endedAt)
            }
            // Two quick tip taps wait for a third: "=", ";" and dotted letters make pairs of tiny marks too.
            if records.allSatisfy(isTapMark(_:)), InkGestureClassifier.isQuickDoubleTap(taps, maximumDistance: Self.tripleTapRadius) {
                logger.debug("Two tip taps; waiting for a third to switch to the eraser")
                deferInteraction(current, record: currentRecord, kind: .tapPair, before: previous.before, earlier: [previous.record])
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
                    label: "Tap for \(tools.cycledColor(by: 1).name)",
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
        case .flatLine:
            // A line and a mark at its end is an arrow, a tick or punctuation: writing, never a command.
            return false
        case .tapPair:
            guard let first = previous.earlier.first, isTapMark(currentRecord),
                  InkGestureClassifier.isQuickDoubleTap([
                      InkGestureTapRecord(location: Self.center(of: previous.record), timestamp: previous.record.endedAt),
                      InkGestureTapRecord(location: Self.center(of: currentRecord), timestamp: currentRecord.endedAt)
                  ], maximumDistance: Self.tripleTapRadius),
                  Self.center(of: currentRecord).distance(to: Self.center(of: first)) <= Self.tripleTapRadius else {
                logger.debug("Tip tap pair was not followed by a third tap; keeping the dots")
                return false
            }
            logger.info("Pencil tip triple tap recognized from tap marks")
            environment.applyDrawing(removing(triggerIDs.union([first.id]), from: current.after), current.pageID)
            guard environment.now() - lastToggleAt > 0.6 else { return true }
            togglePenEraser()
            return true
        case .controlPart:
            return false
        case .openArc:
            let content = strokeRecords(in: previous.before, near: records.reduce(CGRect.null) { $0.union($1.bounds) })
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

    private func proposeControl(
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
        recognitionTask = Task { [weak self] in
            let readings = await recognizer.readings(
                drawing: after,
                strokeIDs: match.selectedStrokeIDs,
                vocabulary: InkGestureSemanticParser.searchVocabulary
            ) { InkGestureSemanticParser.parse($0) != nil }
            let text = InkGestureSemanticParser.choose(from: readings)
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
        #if DEBUG
        print("ETCH-PERF read \(text ?? "<nil>") in \(Int(elapsed * 1000)) ms")
        #endif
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
                glow: action == .deletePage ? .destructive : .action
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
        isReading: Bool = false,
        hidesTriggers: Bool = true
    ) {
        generation &+= 1
        lastRejection = nil
        let triggers = after.strokes.filter { triggerStrokeIDs.contains($0.id) }
        let outline = triggers.map { Self.finePoints(of: $0) }
        let widths = triggers.flatMap { Array($0.path).map(\.size.width) }.sorted()
        let outlineWidth = widths.isEmpty ? 3 : widths[widths.count / 2]
        // The overlay draws the marks as a moving dashed line until they're tapped or written past.
        if hidesTriggers { environment.applyDrawing(removing(triggerStrokeIDs, from: after), pageID) }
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
                outline: outline,
                outlineWidth: outlineWidth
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
        dissolve(removedIDs, of: proposal)
        environment.applyDrawing(cleaned, proposal.pageID)
        clearProposal()
        if case .menu = action {
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            openMenu(pageID: proposal.pageID, anchor: proposal.proposal.bounds)
            reach(.menuDrawn)
            return
        }
        reach(.command(action))
        apply(action, pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, anchor: proposal.proposal.bounds)
    }

    // Menu picks reuse the same actions and history as circled words, with no command ink to restore.
    func performMenuAction(_ action: InkGestureSemanticAction, pageID: UUID) {
        // A pick records the page as it stands; ink still waiting or lifted for a drag must land first, or undoing
        // the pick would bring back ink that was undone before it.
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu action") }
        finishDrag()
        logger.info("Menu action \(String(describing: action), privacy: .public)")
        trace.log("menu-action", pageID: pageID, fields: ["action": String(describing: action)])
        let current = environment.drawing(pageID)
        let anchor: CGRect = if let menu, menu.pageID == pageID {
            menu.anchor
        } else {
            environment.visibleRect(pageID) ?? .zero
        }
        switch action {
        case .undo, .redo, .newPage, .deletePage, .menu, .paste:
            closeMenu()
        default:
            break
        }
        apply(action, pageID: pageID, before: current, after: current, anchor: anchor)
    }

    func openMenu(pageID: UUID?, anchor: CGRect, beside: Bool = false) {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu opened") }
        if selection != nil { endSelection() }
        logger.info("Ink menu opened at \(Self.describe(anchor), privacy: .public)")
        trace.log("menu-open", pageID: pageID, fields: ["anchor": Self.describe(anchor)])
        withAnimation(Self.motion(.snappy(duration: 0.2))) { menu = InkMenuState(pageID: pageID, anchor: anchor, beside: beside) }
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
            let penLimit = DrawingToolConfiguration.penInk.validWidthRange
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
        case .deletePage:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.deletePage(pageID)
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
            withAnimation(Self.motion(Self.selectionSpring)) {
                selection = Self.selection(of: Set(copies.map(\.id)), in: updated, pageID: pageID)
            }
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
        let loop = Self.loopOutline(of: proposal)
        let images = environment.images(proposal.pageID)
        let enclosedImages = Self.images(images, enclosedBy: loop)
        withAnimation(Self.motion(Self.selectionSpring)) {
            selection = Self.selection(of: ids, images: enclosedImages, in: cleaned, placed: images, pageID: proposal.pageID)
            selection?.outline = loop.count >= 3 ? loop : nil
        }
        logger.info("Selection started with \(ids.count) strokes and \(enclosedImages.count) images")
        reach(.selected)
    }

    // The loop's own path, joined in drawing order when it took more than one stroke.
    private static func loopOutline(of proposal: InkGestureActiveProposal) -> [CGPoint] {
        proposal.drawingWithGesture.strokes
            .filter { proposal.proposal.triggerStrokeIDs.contains($0.id) }
            .sorted { $0.path.creationDate < $1.path.creationDate }
            .flatMap(finePoints(of:))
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
        // Not an undo step: undo after a quick switch should take back ink, not flip the tool.
        tools.tool = newTool
        environment.feedback()
        environment.showStatus(newTool.title)
        reach(.toolSwitched(newTool))
    }

    // Loops and marks were showing as the moving dashed line, so they leave in that color; written words leave as ink.
    private func dissolve(_ ids: Set<UUID>, of proposal: InkGestureActiveProposal) {
        let accent = UIColor(EtchTheme.accent)
        let strokes = proposal.drawingWithGesture.strokes.compactMap { stroke -> PKStroke? in
            guard ids.contains(stroke.id) else { return nil }
            guard proposal.proposal.triggerStrokeIDs.contains(stroke.id) else { return stroke }
            return PKStroke(ink: PKInk(.pen, color: accent), path: stroke.path, transform: stroke.transform, mask: stroke.mask)
        }
        environment.dissolveInk(strokes, proposal.pageID)
    }

    private func reach(_ milestone: InkGestureMilestone) {
        self.milestone = InkGestureMilestoneEvent(milestone: milestone)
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

    @discardableResult
    private func recordDrawingChange(pageID: UUID, before: PKDrawing, after: PKDrawing, name: String) -> UUID? {
        // PKDrawing equality is not by content, so rebuilt drawings with the same strokes would add a step undo can't show.
        guard before.strokes.map(\.id) != after.strokes.map(\.id) else { return nil }
        return history.record(name: name) { [weak self] in
            self?.environment.applyDrawing(before, pageID)
        } redo: { [weak self] in
            self?.environment.applyDrawing(after, pageID)
        }
    }

    // Ellipses ("...") space their dots wider than this, so they never read as three taps on one spot.
    static let tripleTapRadius: CGFloat = 10

    private static func center(of record: InkGestureStrokeRecord) -> CGPoint {
        CGPoint(x: record.bounds.midX, y: record.bounds.midY)
    }

    private func deferInteraction(
        _ commit: NotebookStrokeCommit,
        record: InkGestureStrokeRecord,
        kind: DeferredInteraction.Kind,
        before: PKDrawing? = nil,
        earlier: [InkGestureStrokeRecord] = []
    ) {
        let interaction = DeferredInteraction(
            id: UUID(),
            pageID: commit.pageID,
            before: before ?? commit.before,
            after: commit.after,
            record: record,
            kind: kind,
            earlier: earlier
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
        if InkGestureClassifier.isFlatLine(record) {
            return .flatLine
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

    // Only ink overlapping `area` can be inside a loop or under a scribble; a full page has thousands of strokes.
    private func strokeRecords(in drawing: PKDrawing, near area: CGRect) -> [InkGestureStrokeRecord] {
        guard !area.isNull else { return [] }
        let reach = area.insetBy(dx: -12, dy: -12)
        return drawing.strokes.compactMap { stroke in
            stroke.renderBounds.intersects(reach) ? cachedRecord(stroke) : nil
        }
    }

    // A stroke never changes under its ID (moves and resizes make new strokes), so its record can be kept.
    private func cachedRecord(_ stroke: PKStroke) -> InkGestureStrokeRecord {
        if let cached = recordCache[stroke.id] { return cached }
        if recordCache.count > 20_000 { recordCache.removeAll(keepingCapacity: true) }
        let record = Self.record(for: stroke)
        recordCache[stroke.id] = record
        return record
    }

    private static func bounds(of points: [CGPoint]) -> CGRect {
        points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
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
        case .deletePage: "Tap to delete this page"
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

    // Moves the points rather than transforming the stroke, so the pen keeps its width when a shape is stretched.
    private static func reshaped(_ stroke: PKStroke, by transform: CGAffineTransform) -> PKStroke {
        let points = stroke.path.map { point in
            PKStrokePoint(
                location: point.location.applying(stroke.transform).applying(transform),
                timeOffset: point.timeOffset,
                size: point.size,
                opacity: point.opacity,
                force: point.force,
                azimuth: point.azimuth,
                altitude: point.altitude
            )
        }
        return PKStroke(
            ink: stroke.ink,
            path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
            transform: .identity,
            mask: stroke.mask,
            randomSeed: stroke.randomSeed,
            id: UUID()
        )
    }

    private static func copy(_ stroke: PKStroke, translatedBy offset: CGPoint) -> PKStroke {
        copy(stroke, transformedBy: CGAffineTransform(translationX: offset.x, y: offset.y))
    }

    private static func copy(_ stroke: PKStroke, transformedBy transform: CGAffineTransform) -> PKStroke {
        PKStroke(
            ink: stroke.ink,
            path: stroke.path,
            transform: stroke.transform.concatenating(transform),
            mask: stroke.mask,
            randomSeed: stroke.randomSeed,
            id: UUID()
        )
    }

    private static func selection(
        of ids: Set<UUID>,
        images imageIDs: Set<UUID> = [],
        in drawing: PKDrawing,
        placed images: [PageImage] = [],
        pageID: UUID
    ) -> InkGestureSelection? {
        let inkBounds = drawing.strokes.filter { ids.contains($0.id) }.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let bounds = images.filter { imageIDs.contains($0.id) }.reduce(inkBounds) { $0.union($1.frame) }
        guard !bounds.isNull else { return nil }
        return InkGestureSelection(pageID: pageID, strokeIDs: ids, imageIDs: imageIDs, bounds: bounds)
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

// The live transform of a selection being dragged, watched only by the overlay that draws its frame.
@MainActor
final class SelectionDragState: ObservableObject {
    @Published var transform: CGAffineTransform?
}
