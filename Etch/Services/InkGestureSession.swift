import OSLog
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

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
        // How many times larger a hand movement measures in page points than at the zoom the gesture sizes were
        // tuned at (see gestureScale(forZoom:)); 1 is that zoom.
        var gestureScale: () -> CGFloat = { 1 }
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
        // A stroke is being drawn or hasn't landed in its page's drawing yet; the drawing mustn't be swapped under it.
        var isInkInFlight: () -> Bool = { false }
        // False until the page's stored ink is read; until then `drawing` holds only part of the page.
        var isLoaded: (UUID) -> Bool = { _ in true }
        // The page shows a PDF page or picture, so an empty loop on it can pick out part of it.
        var hasBackground: (UUID) -> Bool = { _ in false }
        // Reads math the device can't work out from a picture of it; nil when no Anthropic key is saved, so no
        // handwriting leaves the iPad.
        var mathReader: () -> MathRemoteReader? = { nil }
        // True when reading ahead of the writer's tap costs nothing (their own Ollama), so the answer is often ready
        // by the time they ask. Claude is only asked after the tap.
        var prefetchesMath: () -> Bool = { false }
        // A second, independent reading must reach the same answer; worth it for a small local model, not for Claude.
        var mathSecondLook: () -> Bool = { false }
        // The writer's learned hand: answers are written in it, confirmed math readings and plain writing teach it.
        // Nil writes in the stock hand and learns nothing.
        var handwriting: HandwritingStore? = nil
        // Speech to text for dictation; nil when the device can't listen.
        var makeDictation: () -> DictationListening? = { nil }
        // The page's extent in page points, so dictated lines wrap before its edge and stop at its foot.
        var pageBounds: (UUID) -> CGRect? = { _ in nil }
        // Asks the writer for a photo for the area (page points); the editor answers with finishImagePick.
        var pickImage: (UUID, CGRect) -> Void = { _, _ in }
        var openPageEditor: () -> Void = {}
    }

    // A circled "image" waiting on the photo picker: the page as it was with the word, and without it.
    struct ImagePick {
        let pageID: UUID
        let area: CGRect
        let before: PKDrawing
        let after: PKDrawing
    }

    // Dictation in progress: where the next word goes, and what's being heard but not yet written.
    struct DictationState: Equatable {
        let pageID: UUID
        var cursor: HandwrittenText.Cursor
        var ghost: [[CGPoint]] = []
    }

    // Strokes of a problem and the text they were read as; they teach the hand once the writer keeps the answer.
    struct MathLesson {
        let strokeIDs: Set<UUID>
        let text: String
    }

    struct MathJob {
        let pageID: UUID
        let equals: CGRect
        let triggers: Set<UUID>
        // Sums the device reads itself, when they cover the whole problem.
        let local: InkMath.Expression?
        let region: MathRegion.Region?
        let reader: MathRemoteReader?
        let xHeight: CGFloat
        let bounds: CGRect
        var proposalID: UUID?
        var requested = false
        var localTried = false
        // A failure found ahead of the tap is tried once more when the writer asks, rather than shown stale.
        var retriedOnTap = false
        var task: Task<Void, Never>?
        var outcome: MathOutcome?
    }

    enum MathOutcome {
        // `hand` is the hand the answer was laid out in, so preview and ink match; `problemIDs` are the strokes it
        // answers, which must still be on the page when it's written.
        case answer(lines: [String], origin: CGPoint, xHeight: CGFloat, problem: String?, lesson: MathLesson? = nil,
                    hand: HandwritingHand? = nil, problemIDs: Set<UUID> = [])
        // nil: nothing worth saying (prose before an "=", a cancelled read).
        case noAnswer(status: String?)
    }

    typealias MathRemoteReader = @Sendable (Data, MathHint) async throws -> MathReading

    // Smaller loops on a PDF are circled answers and letters, not areas to capture.
    static let areaSelectionMinimum: CGFloat = 80

    static let inkPasteboardType = "com.cadenwarren.etch.ink"

    @Published private(set) var dictation: DictationState?
    private var dictationListener: DictationListening?
    private var dictationInk: (ink: PKInk, width: CGFloat)?

    @Published private(set) var proposal: InkGestureActiveProposal? {
        didSet { refreshPendingSelection() }
    }
    // A loop around plain ink already acts selected: a finger can drag it or use its buttons; the Pencil writes past it.
    private(set) var pendingSelection: InkGestureSelection?
    // Kept apart from the published state so a drag redraws only the overlay, not the whole editor, every frame.
    let dragState = SelectionDragState()
    // The clean shape whose handles the Pencil can drag, and the shape a drag would leave; only the overlay watches it.
    let shapeEdit = ShapeEditState()
    @Published private(set) var selection: InkGestureSelection? {
        didSet { if oldValue != selection { refreshSelectedShapeEdit() } }
    }
    // Kept apart from the published state: a rejected loop re-renders only the diagnostics note and tour hint watcher.
    let rejection = GestureRejectionState()
    var lastRejection: String? { rejection.message }
    // Only the tour's hints and the diagnostics overlay read rejections; publishing one per stroke otherwise would
    // re-render them for nothing.
    var reportsRejections = true {
        didSet { if !reportsRejections { setRejection(nil) } }
    }
    @Published private(set) var menu: InkMenuState?
    // The last thing the writer finished with a gesture; the guided tour listens to it.
    @Published private(set) var milestone: InkGestureMilestoneEvent?

    let tools: InkToolState
    let history: EditorHistoryController
    var environment = Environment()
    var deferWindow: Duration = .milliseconds(560)
    // How long "||" (or a tip tap) waits for one more bar or tap before it's acted on. Bars used to wait the full
    // control-pair window, so "||" took 1.3 s to show; a third bar written in a hurry comes within about 300 ms.
    var barWindow: Duration = .milliseconds(420)
    // A lone bar waits longer for its partner than "||" waits for a third: measured second bars came up to 0.6 s after
    // the first lifted, and the 420 ms bar window dropped them. Nothing shows meanwhile, so the wait costs nothing.
    var barPairWindow: Duration = .milliseconds(700)
    // A long level line in open space offers the menu this soon; a circle drawn over it afterwards still makes a dial.
    var menuLineWindow: Duration = .milliseconds(280)
    var recognitionWait: Duration = .milliseconds(1_500)
    // Room to draw the second half of a circle-and-line control; measured pairs on the iPad were up to 1 s apart.
    var controlPairWindow: Duration = .milliseconds(1_300)
    var slowRecognitionLabelDelay: Duration = .milliseconds(900)
    let trace: InkGestureTrace

    private let recognizer: any InkGestureTextRecognizing
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture")
    private var deferred: DeferredInteraction? {
        didSet { if pendingInk.isPending != (deferred != nil) { pendingInk.isPending = deferred != nil } }
    }
    // A stroke held back for a moment in case it's half of a gesture; undo can still take it back. Many plain strokes
    // are held, so only the island's Undo watches this, not the whole editor.
    let pendingInk = PendingInkState()
    var hasPendingInk: Bool { pendingInk.isPending }
    private var deferredFlushTask: Task<Void, Never>?
    private var recognitionTask: Task<Void, Never>?
    // The loop whose handwriting is being read; cleared when the read ends, however it ends.
    private var readingProposalID: UUID?
    // The waiting loop a finger came down on; it's dragged only once the finger clearly moves.
    private var grabbedProposalID: UUID?
    private var lastToggleAt: TimeInterval = -.infinity
    private var suppressTapMarksUntil: TimeInterval = -.infinity
    private var lastEraserTap: (time: TimeInterval, began: TimeInterval, location: CGPoint, page: EraserTapPage?)?
    private var recentErasures: [(time: TimeInterval, pageID: UUID, before: PKDrawing, after: PKDrawing, entry: UUID?)] = []
    private var revertErasuresUntil: TimeInterval = -.infinity
    // A long line drawn near writing doesn't show a proposal, but a finger tap on it soon after still opens the menu.
    private var recentLine: (pageID: UUID, strokeID: UUID, start: CGPoint, end: CGPoint, time: TimeInterval, entry: UUID?)?
    private var strokeSerial: UInt64 = 0
    // The "=" being offered and the work behind it; the offer itself waits for the writer to pause.
    private var mathJob: MathJob?
    private var mathOfferTask: Task<Void, Never>?
    // The problem behind the answer on offer; writing the answer confirms the reading, so it becomes handwriting
    // samples then.
    private var handwritingLesson: (proposalID: UUID, lesson: MathLesson)?
    var remoteMathPause: Duration = .milliseconds(450)
    private var drag: SelectionDrag?
    private var handleDrag: HandleDrag?
    private var shapeEditExpiry: Task<Void, Never>?
    // The page whose selected ink is off it for a drag; persistableDrawing puts that ink back for saves.
    var liftedPageID: UUID? { drag?.pageID }
    private var recordCache: [UUID: InkGestureStrokeRecord] = [:]
    private var boundsCache = StrokeBoundsCache()
    // The stroke each page was last written with, so an "=" finds the stroke before it without reading every date.
    private var lastWritten: [UUID: PKStroke] = [:]
    // Off only in tests, which run every cached path against the plain one it replaces.
    var usesStrokeCaches = true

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

    // A shape's handle under the Pencil. The stroke (and its fill) leave the page while the overlay draws the shape the
    // drag would leave; lifting lands it as one undo step.
    private struct HandleDrag {
        let target: InkShapeEditTarget
        let handle: Int
        let original: PKStroke
        let fill: (stroke: PKStroke, ink: InkNamedColor)?
        let pageBefore: PKDrawing
        var shape: InkShape
        var magnetized = false
    }

    private struct DeferredInteraction {
        // colorBars and dial are recognized gestures waiting for the writer to pause: "H", "11" and "θ" start the same
        // way and go on with another stroke.
        enum Kind: Equatable { case tapOrBar, tapPair, openArc, flatLine, controlPart, colorBars, dial(InkShapeRecognizer.CircleControl) }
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
        // Writing takes over from speaking; what was already heard stays on the page.
        if isDictating { stopDictation(reason: nil) }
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
        // A tap on a line opens the menu only while that line is the last thing written.
        recentLine = nil
        // Writing on ends the moment a snapped shape can be reshaped; a selected one stays until the selection ends.
        if let target = shapeEdit.target, !target.isSelected { endShapeEdit(reason: "new stroke") }
        if commit.addedStrokes.isEmpty, environment.now() < revertErasuresUntil {
            logger.info("Restoring \(commit.removedStrokeIDs.count) strokes erased by the taps that switched back to the pen")
            environment.applyDrawing(commit.before, commit.pageID)
            return
        }
        // Cached, so the next strokes written around this one find it ready when they look for ink nearby.
        let records = commit.addedStrokes.map(cachedRecord)
        let previouslyWritten = lastWritten[pageID]
        if let newest = commit.addedStrokes.last { lastWritten[pageID] = newest }
        strokeSerial &+= 1
        logger.debug("Stroke commit on page \(pageID.uuidString, privacy: .public): +\(records.count) -\(commit.removedStrokeIDs.count) \(records.map(Self.describe).joined(separator: " | "), privacy: .public)")
        trace.log("stroke", pageID: pageID, fields: [
            "added": "\(records.count)",
            "removed": "\(commit.removedStrokeIDs.count)",
            "zoom": String(format: "%.3f", environment.zoomScale()),
            "gestureScale": String(format: "%.2f", gestureScale),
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
                let order = current.drawingWithGesture
                commit = NotebookStrokeCommit(pageID: pageID, before: Self.merging(hidden, into: before, order: order), after: Self.merging(hidden, into: after, order: order))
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
        // Only the pen scratches out: back-and-forth highlighter passes are how text gets highlighted.
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool == .pen,
           scratchOut(stroke, held: false, commit: commit, reason: "Scratch") {
            return
        }
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool == .pen,
           checkOff(stroke, record: records[0], commit: commit) {
            return
        }
        if records.count == 1, let stroke = commit.addedStrokes.first, tools.tool != .eraser,
           max(penHold, Self.restingTime(of: stroke, within: 4 / gestureScale)) >= Self.holdThreshold,
           handleHeldStroke(stroke, commit: commit) {
            return
        }
        if tools.tool == .pen { environment.handwriting?.observe(commit.addedStrokes, pageID: pageID) }
        processSingleInteraction(commit, records: records)
        if records.count == 1, let record = records.first {
            checkForEquation(record, pageID: pageID, before: commit.before, written: previouslyWritten)
        }
    }

    // "12+7=": once the writer pauses after an "=" that follows writing, the "=" is offered with still dashes and "Tap
    // to solve". Nothing is shown working until that tap. Sums are worked out on the iPad at once, and when the reader
    // is the writer's own Ollama the picture is read ahead, so the answer is often there by the tap; Claude is asked
    // only after it. A tap shows the answer faintly in place, after "Working it out…" while it isn't back; a second tap
    // writes it. Remote answers are offered only once MathVerifier has checked them.
    private func checkForEquation(_ record: InkGestureStrokeRecord, pageID: UUID, before: PKDrawing, written: PKStroke?) {
        // Most strokes aren't a bar, so the page isn't searched for the stroke before them.
        guard tools.tool == .pen, proposal == nil, InkMath.isEqualsBar(record),
              let previousStroke = newestStroke(in: before, written: written) else { return }
        let previous = cachedRecord(previousStroke)
        guard InkMath.isEqualsSign(previous, record) else { return }
        let equals = previous.bounds.union(record.bounds)
        let line = MathRegion.lineHeight(for: equals)
        // Wide enough for a solve request's equation, which can stand several lines up and run right of the "x =".
        let around = CGRect(
            x: equals.minX - 900,
            y: equals.midY - max(200, line * 6),
            width: 900 + equals.width + line * 15,
            height: max(200, line * 6) + 200
        )
        let content = strokeRecords(in: environment.drawing(pageID), near: around).filter { $0.id != previous.id && $0.id != record.id }
        let local = InkMath.expression(leftOf: equals, in: content)
        let reader = environment.mathReader()
        let crop = MathRegion.region(leftOf: equals, equalsStrokes: [previous, record], in: content)
        let region = reader == nil ? nil : crop
        // The arithmetic reader sees one row (or a fraction) as flat text; when the problem spreads past that, or has
        // a raised mark ("2²" read as "22"), its reading would be of another problem.
        let localCoversProblem = local.map { expression in
            guard !expression.hasRaisedMarks else { return false }
            guard let crop else { return true }
            let outside = Set(crop.problem.map(\.id)).subtracting(expression.strokes.map(\.id))
            if !outside.isEmpty {
                logger.info("The flat reading leaves out \(outside.count) strokes of the \(String(describing: crop.request), privacy: .public) problem: \(crop.problem.filter { outside.contains($0.id) }.map { Self.describe($0.bounds) }.joined(separator: " "), privacy: .public)")
            }
            return crop.request == .equals && outside.isEmpty
        } ?? false
        guard localCoversProblem || region != nil else {
            logger.debug("An = was drawn with nothing written before it\(reader == nil ? " the device can read" : "")")
            return
        }
        flushDeferred()
        let job = MathJob(
            pageID: pageID,
            equals: equals,
            triggers: [previous.id, record.id],
            local: localCoversProblem ? local : nil,
            region: region,
            reader: reader,
            xHeight: local.map { max(8, $0.answerLine.height / 1.4) }
                ?? region.map { MathRegion.answerXHeight(problem: $0.problem, equals: equals) } ?? 12,
            bounds: equals.union(region?.bounds ?? local?.bounds ?? equals)
        )
        let serial = strokeSerial
        mathOfferTask?.cancel()
        mathOfferTask = Task { [weak self] in
            // "2x+3=" is often the start of "2x+3=7": the offer waits for a pause, so a writer still going sees nothing.
            try? await Task.sleep(for: self?.remoteMathPause ?? .zero)
            guard let self, !Task.isCancelled else { return }
            guard self.strokeSerial == serial, self.proposal == nil, self.selection == nil else {
                self.logger.debug("Writing went on after the =; not offering to solve it")
                return
            }
            self.offerMath(job)
        }
    }

    // The offered "=" has its answer (or its failure) back, whether or not anyone has asked yet.
    var hasMathOutcome: Bool { mathJob?.outcome != nil }

    private func offerMath(_ job: MathJob) {
        let current = environment.drawing(job.pageID)
        setProposal(
            kind: .writeAnswer([], origin: CGPoint(x: job.equals.maxX + job.xHeight * 0.45, y: job.equals.midY), xHeight: job.xHeight),
            label: "Tap to solve",
            bounds: job.bounds,
            triggerStrokeIDs: job.triggers,
            selectedStrokeIDs: [],
            pageID: job.pageID,
            before: current,
            after: current,
            hidesTriggers: false
        )
        guard let proposalID = proposal?.proposal.id else { return }
        proposal?.mathStage = .offered
        var job = job
        job.proposalID = proposalID
        mathJob = job
        let remoteAhead = environment.prefetchesMath()
        let ahead = job.local != nil || remoteAhead
        logger.info("Offering to solve the = at \(Self.describe(job.equals), privacy: .public)\(ahead ? "; working it out ahead of the tap" : "")")
        if ahead { startMath(allowRemote: remoteAhead) }
    }

    // The tap on an offered "=": show the answer if it's back, otherwise say it's being worked on (and start, for a
    // reader that waits to be asked).
    private func requestMath(_ current: InkGestureActiveProposal) {
        guard var job = mathJob, job.proposalID == current.proposal.id else { return }
        job.requested = true
        mathJob = job
        trace.log("math-request", pageID: current.pageID, fields: ["ready": job.outcome == nil ? "no" : "yes"])
        if let outcome = job.outcome {
            if case .noAnswer(let status) = outcome, status != nil, !job.retriedOnTap {
                // The tunnel may have been down a moment, or the first look shaky: the tap gets a fresh try.
                logger.info("The read ahead of the tap failed (\(status ?? "", privacy: .public)); trying again now it's asked")
                job.outcome = nil
                job.task = nil
                job.retriedOnTap = true
                mathJob = job
            } else {
                present(outcome)
                return
            }
        }
        var working = current
        working.mathStage = .working
        working.isReading = true
        working.label = "Working it out…"
        proposal = working
        environment.feedback()
        if job.task == nil { startMath(allowRemote: true) }
    }

    // `allowRemote` false works out only what the device can, so nothing leaves the iPad before the writer asks.
    private func startMath(allowRemote: Bool) {
        guard var job = mathJob, job.task == nil else { return }
        let started = environment.now()
        job.task = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.solve(job, allowRemote: allowRemote)
            guard !Task.isCancelled, var finished = self.mathJob, finished.proposalID == job.proposalID else { return }
            if outcome == nil {
                // The sum wasn't the device's to do; the reader waits for the tap (or runs now if it already came).
                finished.task = nil
                finished.localTried = true
                self.mathJob = finished
                self.logger.info("The device couldn't do it alone; the reader waits for the tap")
                if finished.requested { self.startMath(allowRemote: true) }
                return
            }
            guard let outcome else { return }
            finished.outcome = outcome
            self.mathJob = finished
            let elapsed = Int((self.environment.now() - started) * 1000)
            self.logger.info("Math worked out in \(elapsed) ms\(finished.requested ? "" : " ahead of a tap")")
            if finished.requested {
                self.present(outcome)
            } else if case .noAnswer(let status) = outcome, self.proposal?.proposal.id == job.proposalID {
                if status == nil {
                    // Not math at all (prose before an "="): the "=" steps back before anyone asks.
                    self.logger.info("Nothing to offer for the =; withdrawing it quietly")
                    self.clearProposal()
                } else {
                    // Withdrawing here made "Tap to solve" flash and vanish before it could be tapped (reported on
                    // the iPad when Ollama was out of reach). It stays; the tap tries again or says why.
                    self.logger.info("The read ahead of the tap found no answer (\(status ?? "", privacy: .public)); keeping the offer")
                }
            }
        }
        mathJob = job
    }

    private func present(_ outcome: MathOutcome) {
        guard var current = proposal, let job = mathJob, current.proposal.id == job.proposalID else { return }
        current.isReading = false
        switch outcome {
        case .answer(let lines, let origin, let xHeight, let problem, let lesson, let hand, let problemIDs):
            if let lesson { handwritingLesson = (current.proposal.id, lesson) }
            current.mathHand = hand
            current.mathProblemIDs = problemIDs
            current.proposal = InkGestureProposal(
                id: current.proposal.id,
                kind: .writeAnswer(lines, origin: origin, xHeight: xHeight),
                bounds: current.proposal.bounds,
                triggerStrokeIDs: current.proposal.triggerStrokeIDs
            )
            current.mathStage = .ready
            current.ghost = MathAnswerWriter.paths(lines: lines, origin: origin, xHeight: xHeight, hand: hand)
            current.label = Self.answerLabel(lines, problem: problem)
            proposal = current
            reach(.answerShown)
        case .noAnswer(let status):
            let reason = status ?? "Not math I can read"
            current.mathStage = .failed(reason)
            current.label = reason
            proposal = current
            let proposalID = current.proposal.id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, self.proposal?.proposal.id == proposalID, case .failed = self.proposal?.mathStage else { return }
                self.clearProposal()
            }
        }
        environment.feedback()
    }

    // Sums on the device first; otherwise the picture goes to the reader and the answer has to pass MathVerifier.
    // nil when the device couldn't do it and the reader isn't allowed yet.
    private func solve(_ job: MathJob, allowRemote: Bool) async -> MathOutcome? {
        if let local = job.local, !job.localTried {
            let drawing = environment.drawing(job.pageID)
            let reading = await InkMath.read(local, in: drawing, with: recognizer)
            if let solution = reading.solution {
                logger.info("Read \(reading.raw, privacy: .public) as \(solution.expression, privacy: .public) = \(solution.answer, privacy: .public)")
                trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "answer": solution.answer])
                let origin = CGPoint(x: job.equals.maxX + job.xHeight * 0.45, y: local.answerLine.maxY)
                let lesson = local.bar == nil ? MathLesson(strokeIDs: Set(local.numerator.map(\.id)), text: reading.raw) : nil
                return .answer(lines: [solution.answer], origin: origin, xHeight: job.xHeight, problem: nil, lesson: lesson,
                               hand: environment.handwriting?.hand, problemIDs: Set(local.strokes.map(\.id)))
            }
            logger.info("Read \(reading.raw, privacy: .public) before the =; no arithmetic answer: \(reading.outcome, privacy: .public)")
            trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "outcome": reading.outcome])
        }
        // Nothing could ever read it: no status, so the "=" steps back quietly instead of waiting to be tapped.
        guard let region = job.region, let reader = job.reader else { return .noAnswer(status: nil) }
        guard allowRemote else { return nil }
        let drawing = environment.drawing(job.pageID)
        let ids = Set(region.strokes.map(\.id))
        let strokes = drawing.strokes.filter { ids.contains($0.id) }
        let trace = trace
        let pageID = job.pageID
        let result = await MathSolver.solve(
            strokes: strokes,
            region: region,
            reader: reader,
            secondLook: environment.mathSecondLook(),
            transcribe: { [recognizer] strokes in
                await recognizer.recognizedText(drawing: PKDrawing(strokes: strokes), strokeIDs: Set(strokes.map(\.id)))
            },
            note: { event, fields in trace.log(event, pageID: pageID, fields: fields) }
        )
        switch result {
        case .answer(let lines, let reading):
            let hand = environment.handwriting?.hand
            let frame = MathAnswerWriter.frame(lines: lines, origin: .zero, xHeight: job.xHeight, hand: hand)
            // The answer block starts just right of the "=" and centres on it, so a matrix stands level with the problem.
            let origin = CGPoint(x: job.equals.maxX + job.xHeight * 0.45 - frame.minX, y: job.equals.midY - frame.midY)
            // Only kinds whose plain text is exactly what's written: "∫", "d/dx" and limits add marks the page doesn't have,
            // and after "x =" the problem's strokes are the letter, not the equation the text spells.
            let lessonText = region.request == .equals && [.arithmetic, .evaluate, .simplify].contains(reading.kind) ? reading.plainProblem : nil
            let lesson = lessonText.map { MathLesson(strokeIDs: Set(region.problem.map(\.id)), text: $0) }
            return .answer(lines: lines, origin: origin, xHeight: job.xHeight, problem: reading.plainProblem, lesson: lesson,
                           hand: hand, problemIDs: Set(region.strokes.map(\.id)).subtracting(job.triggers))
        case .noAnswer(let status, _):
            return .noAnswer(status: status)
        }
    }

    // Names the problem as it was read, so a misreading shows before the tap writes anything; the answer itself is
    // already showing faintly on the page.
    static func answerLabel(_ lines: [String], problem: String?) -> String {
        guard var problem, !problem.isEmpty else { return "Tap to write" }
        if problem.count > 30 { problem = String(problem.prefix(28)).trimmingCharacters(in: .whitespaces) + "…" }
        return "Read \(problem) · tap to write"
    }


    // A stroke drawn onto a waiting proposal can turn it into a bigger gesture: a line through a circled word makes the
    // circle a tool dial, and a third bar after "||" steps back through the colors instead of forward.
    private func extendProposal(_ current: InkGestureActiveProposal, hidden: [PKStroke], with record: InkGestureStrokeRecord, after: PKDrawing) -> Bool {
        let triggers = current.drawingWithGesture.strokes.filter { current.proposal.triggerStrokeIDs.contains($0.id) }
        let combined = Self.merging(hidden, into: after, order: current.drawingWithGesture)
        if triggers.count == 1, let loop = triggers.first,
           let control = InkShapeRecognizer.circleControl(loop: handScaled(Self.finePoints(of: loop)), line: handScaled(record.points)) {
            logger.info("Line drawn through a waiting loop makes it a tool dial: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: [Self.record(for: loop), record], pageID: current.pageID, before: current.beforeGesture, after: combined)
            return true
        }
        // The menu line offers itself quickly, so a dial drawn line first gets its circle while the menu waits.
        if current.proposal.kind == .semantic(.menu), triggers.count == 1, let line = triggers.first,
           let control = InkShapeRecognizer.circleControl(loop: handScaled(record.points), line: handScaled(Self.record(for: line).points)) {
            logger.info("Circle drawn over the waiting menu line makes it a tool dial: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: [Self.record(for: line), record], pageID: current.pageID, before: current.beforeGesture, after: combined)
            return true
        }
        if current.proposal.kind == .cycleColor,
           let lastBar = triggers.map(Self.record(for:)).max(by: { $0.bounds.midX < $1.bounds.midX }),
           // The proposal shows only after a pause, so the third bar is judged by its shape alone.
           InkGestureClassifier.isColorCycleMark([handScaled(lastBar), handScaled(record)], maximumGap: .infinity, scale: gestureScale),
           record.bounds.midX > lastBar.bounds.midX {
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
        let hand = handScaled(points)
        if tools.tool == .pen, scratchOut(stroke, held: true, commit: commit, reason: "Held scribble") { return true }
        if InkShapeRecognizer.isScribble(hand) {
            // A cursive word that ends in a pause scribbles too, so only a tight scratch over empty paper erases itself.
            guard tools.tool == .pen, InkShapeRecognizer.isSelfErasingScratch(hand) else {
                logger.debug("Held scribble at \(Self.describe(stroke.renderBounds), privacy: .public) covers no ink; keeping it as writing")
                return false
            }
            guard !InkShapeRecognizer.isShading(points, content: strokeRecords(in: commit.before, near: points.bounds)) else {
                logger.debug("Held scribble at \(Self.describe(stroke.renderBounds), privacy: .public) shades a drawn outline; keeping it")
                return false
            }
            let cleaned = removing([stroke.id], from: commit.after)
            environment.applyDrawing(cleaned, commit.pageID)
            logger.info("Held scratch over empty paper removed itself")
            trace.log("scratch-out", pageID: commit.pageID, fields: ["erased": "0"])
            environment.feedback()
            return true
        }
        if Self.isWritingSized(stroke.renderBounds, beside: commit.before) {
            logger.debug("Held stroke at \(Self.describe(stroke.renderBounds), privacy: .public) is the size of the writing beside it; keeping it as a letter")
            return false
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
        let snapped = NotebookStrokeCommit(pageID: commit.pageID, before: commit.before, after: after)
        if Self.isSettledByHold(shape) {
            recordDrawingChange(pageID: commit.pageID, before: commit.before, after: after, name: "Write")
        } else {
            // A clean closed shape still counts as a loop, so circling words with it works the same.
            processSingleInteraction(snapped, records: [Self.record(for: clean)])
        }
        offerShapeEdit(clean, shape: shape, pageID: commit.pageID)
        return true
    }

    // A held line or arrow was asked to be a line or arrow: not the menu bar or the start of a two-stroke command a bare
    // line could be.
    static func isSettledByHold(_ shape: InkShape) -> Bool {
        switch shape {
        case .line, .arrow, .polyline, .arc, .curve: true
        case .polygon, .ellipse: false
        }
    }

    // The canvas snapped a held stroke while the Pencil was down and committed the clean shape as the stroke written.
    func shapePlaced(_ name: String, pageID: UUID) {
        logger.info("Held stroke landed as a \(name, privacy: .public)")
        reach(.shapeCleaned)
        trace.log("shape", pageID: pageID, fields: ["shape": name, "live": "1"])
        // The commit went through as ordinary ink; it's the page's newest stroke unless a proposal took it off the page.
        guard let stroke = environment.drawing(pageID).strokes.last, let shape = Self.cleanShape(of: stroke) else {
            logger.debug("The placed \(name, privacy: .public) isn't on the page as a clean shape; nothing to reshape")
            return
        }
        if Self.isSettledByHold(shape), let waiting = deferred, waiting.record.id == stroke.id {
            logger.info("Held \(shape.name, privacy: .public) settles as ink instead of waiting to be a command")
            deferredFlushTask?.cancel()
            deferred = nil
            recordDrawingChange(pageID: waiting.pageID, before: waiting.before, after: waiting.after, name: "Write")
        }
        offerShapeEdit(stroke, shape: shape, pageID: pageID)
    }

    // Asked for on the iPad: a tick in a small drawn box crosses out the line written beside it. A straight line goes
    // through that writing in its own ink and width; the tick stays, and both are one undo step. Writing already struck
    // through isn't struck again.
    private func checkOff(_ tick: PKStroke, record: InkGestureStrokeRecord, commit: NotebookStrokeCommit) -> Bool {
        guard InkShapeRecognizer.isCheckMark(record.points, scale: gestureScale) else { return false }
        let near = strokeRecords(in: commit.before, near: record.bounds)
        guard let box = near.first(where: { InkShapeRecognizer.isCheckBox($0, holding: record.points, scale: gestureScale) }) else {
            logger.debug("Tick at \(Self.describe(record.bounds), privacy: .public) isn't in a drawn box; keeping it as writing")
            return false
        }
        let line = checklistLine(beside: box, in: commit.before)
        guard !line.isEmpty else {
            logger.debug("Ticked box at \(Self.describe(box.bounds), privacy: .public) has no writing beside it; the tick stays")
            return false
        }
        let text = line.reduce(CGRect.null) { $0.union(cachedRecord($1).bounds) }
        let middles = line.map { cachedRecord($0).bounds.midY }.sorted()
        let y = middles[middles.count / 2]
        if !strikes(in: line).isEmpty {
            logger.info("Ticked box at \(Self.describe(box.bounds), privacy: .public): its line is already struck through")
            return false
        }
        let written = line.first { $0.ink.inkType != .marker } ?? line[0]
        let widths = line.map(Self.typicalWidth(of:)).sorted()
        let strike = Self.stroke(
            for: .line(CGPoint(x: text.minX - 4, y: y), CGPoint(x: text.maxX + 4, y: y)),
            ink: PKInk(written.ink.inkType == .marker ? .pen : written.ink.inkType, color: written.ink.color),
            width: widths[widths.count / 2]
        )
        let after = PKDrawing(strokes: commit.after.strokes + [strike])
        environment.applyDrawing(after, commit.pageID)
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: after, name: "Check off")
        logger.info("Tick in the box at \(Self.describe(box.bounds), privacy: .public) struck through \(line.count) strokes across \(Self.describe(text), privacy: .public)")
        trace.log("check-off", pageID: commit.pageID, fields: ["box": Self.describe(box.bounds), "struck": "\(line.count)"])
        environment.feedback()
        return true
    }

    // Lines struck through a checklist line: straight, about level, and spanning most of the writing.
    private func strikes(in line: [PKStroke]) -> [PKStroke] {
        let text = line.reduce(CGRect.null) { $0.union(cachedRecord($1).bounds) }
        guard !text.isNull else { return [] }
        return line.filter { stroke in
            guard let strike = InkShapeRecognizer.straightLine(cachedRecord(stroke).points, minimumLength: text.width * 0.7) else { return false }
            let angle = InkShapeRecognizer.angle(from: strike.start, to: strike.end)
            return angle <= 12 || angle >= 168
        }
    }

    // Unticking, asked for on the iPad: the ticks in `box` and the strike through its line, as stroke ids to remove.
    private func uncheckedIDs(box: InkGestureStrokeRecord, ticks: [InkGestureStrokeRecord], in drawing: PKDrawing) -> Set<UUID> {
        let tickIDs = Set(ticks.map(\.id))
        let line = checklistLine(beside: box, in: PKDrawing(strokes: drawing.strokes.filter { !tickIDs.contains($0.id) }))
        return tickIDs.union(strikes(in: line).map(\.id))
    }

    // A finger tap on a ticked box takes the tick back: the tick and the strike through its line leave, one undo step.
    // On the iPad the tap often lands on the tick's upstroke, above the box, so a tap on the tick counts as well.
    private func uncheck(at point: CGPoint, pageID: UUID, padding: CGFloat) -> Bool {
        let drawing = environment.drawing(pageID)
        let near = strokeRecords(in: drawing, near: CGRect(origin: point, size: .zero).insetBy(dx: -200, dy: -200))
        let marks = near.filter { InkShapeRecognizer.isCheckMark($0.points, scale: gestureScale) }
        guard !marks.isEmpty else { return false }
        for box in near {
            let ticks = marks.filter { $0.id != box.id && InkShapeRecognizer.isCheckBox(box, holding: $0.points, scale: gestureScale) }
            let onBox = box.bounds.insetBy(dx: -padding * 0.5, dy: -padding * 0.5).contains(point)
            let onTick = ticks.contains { tick in
                zip(tick.points, tick.points.dropFirst()).contains { point.distance(toSegment: $0.0, $0.1) <= padding }
            }
            guard !ticks.isEmpty, onBox || onTick else { continue }
            let removed = uncheckedIDs(box: box, ticks: ticks, in: drawing)
            let after = removing(removed, from: drawing)
            environment.dissolveInk(drawing.strokes.filter { removed.contains($0.id) }, pageID)
            environment.applyDrawing(after, pageID)
            recordDrawingChange(pageID: pageID, before: drawing, after: after, name: "Uncheck")
            logger.info("Finger tap unticked the box at \(Self.describe(box.bounds), privacy: .public): removed \(removed.count) strokes")
            trace.log("uncheck", pageID: pageID, fields: ["box": Self.describe(box.bounds), "removed": "\(removed.count)"])
            environment.feedback()
            return true
        }
        return false
    }

    // The writing on a checkbox's line: ink right of the box whose middle sits level with it, word after word until a
    // gap wider than a few letters or the next box.
    private func checklistLine(beside box: InkGestureStrokeRecord, in drawing: PKDrawing) -> [PKStroke] {
        let band = box.bounds
        let height = max(band.height, 12)
        // Records only for ink that can pass the test below: right of the box, its points no further above or below
        // than a centered stroke 3.5 boxes tall reaches (render bounds hold the points, padded for safety).
        let rows = band.midY - height * 2.65 - 8
        let reachable = CGRect(x: band.maxX - 10, y: rows, width: .greatestFiniteMagnitude / 4, height: height * 5.3 + 16)
        let nearby = usesStrokeCaches ? drawing.strokes.filter { renderBounds(of: $0).intersects(reachable) } : drawing.strokes
        let candidates = nearby.compactMap { stroke -> (stroke: PKStroke, bounds: CGRect)? in
            guard stroke.id != box.id, !ShapeFill.isFill(stroke) else { return nil }
            let bounds = cachedRecord(stroke).bounds
            guard bounds.minX >= band.maxX - 2, abs(bounds.midY - band.midY) <= height * 0.9, bounds.height <= height * 3.5 else { return nil }
            return (stroke, bounds)
        }.sorted { $0.bounds.minX < $1.bounds.minX }
        var line: [PKStroke] = []
        var reach = band.maxX + max(band.width * 3, 60)
        for candidate in candidates {
            guard candidate.bounds.minX <= reach else { break }
            if line.count > 0, InkShapeRecognizer.isCheckBox(cachedRecord(candidate.stroke), holding: [CGPoint(x: candidate.bounds.midX, y: candidate.bounds.midY)], scale: gestureScale) { break }
            line.append(candidate.stroke)
            reach = max(reach, candidate.bounds.maxX + max(height * 2.5, 50))
        }
        return line
    }

    // Erases the ink a scribble or a pile of loops crosses out (see InkShapeRecognizer.scratchOut).
    private func scratchOut(_ stroke: PKStroke, held: Bool, commit: NotebookStrokeCommit, reason: String) -> Bool {
        let points = Self.finePoints(of: stroke, spacing: scratchSpacing)
        let hand = handScaled(points)
        let loops = InkShapeRecognizer.isLoopScratch(hand)
        let duration = stroke.path.last?.timeOffset ?? 0
        let quick = !held && InkShapeRecognizer.isQuickWiggle(hand, duration: duration)
        // Most strokes are writing; only a scratch-shaped one is worth comparing against the ink under it.
        guard loops || quick || InkShapeRecognizer.isDenseScribble(hand) || (held && InkShapeRecognizer.isScribble(hand)) else { return false }
        let covered = InkShapeRecognizer.scratchOut(points, hand: hand, held: held, quick: quick, content: scratchRecords(in: commit.before, near: points.bounds))
        guard !covered.isEmpty else {
            logger.debug("\(reason, privacy: .public) (\(loops ? "loops" : quick ? "quick wiggle" : "zigzag", privacy: .public), held: \(held), \(Int(duration * 1000)) ms) at \(Self.describe(stroke.renderBounds), privacy: .public) doesn't cross out the ink under it; keeping it as ink")
            return false
        }
        var erasing = covered
        // A tick scratched out takes back the strike it made through its line.
        let near = strokeRecords(in: commit.before, near: points.bounds.insetBy(dx: -40, dy: -40))
        for tick in near where covered.contains(tick.id) && InkShapeRecognizer.isCheckMark(tick.points, scale: gestureScale) {
            guard let box = near.first(where: { $0.id != tick.id && InkShapeRecognizer.isCheckBox($0, holding: tick.points, scale: gestureScale) }) else { continue }
            erasing.formUnion(uncheckedIDs(box: box, ticks: [tick], in: commit.before))
        }
        let cleaned = removing(erasing.union([stroke.id]), from: commit.after)
        environment.dissolveInk(commit.before.strokes.filter { erasing.contains($0.id) }, commit.pageID)
        environment.applyDrawing(cleaned, commit.pageID)
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: cleaned, name: "Scratch out")
        logger.info("\(reason, privacy: .public) (\(loops ? "loops" : quick ? "quick wiggle" : "zigzag", privacy: .public), held: \(held), \(Int(duration * 1000)) ms) erased \(covered.count) strokes")
        trace.log("scratch-out", pageID: commit.pageID, fields: [
            "erased": "\(covered.count)", "reason": reason, "shape": loops ? "loops" : quick ? "wiggle" : "zigzag", "held": held ? "1" : "0"
        ])
        environment.feedback()
        environment.showStatus("Erased")
        reach(.scratchedOut)
        return true
    }

    // An eraser tap that removed ink may be the start of the taps back to the pen; keep it so it can be put back.
    private func recordErasure(_ commit: NotebookStrokeCommit) {
        let entry = recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Erase",
                                        changed: commit.changesStrokes)
        guard tools.tool == .eraser else { return }
        let now = environment.now()
        recentErasures.removeAll { now - $0.time > 1.2 }
        recentErasures.append((now, commit.pageID, commit.before, commit.after, entry))
    }

    // Where an eraser tap landed on the page, so only ink under the taps is put back.
    struct EraserTapPage: Equatable {
        let pageID: UUID
        let point: CGPoint
    }

    // A short Pencil touch in eraser mode, in view points. Eraser taps can't be confused with writing,
    // so they get looser limits than pen taps, and ink the two taps themselves erased comes back.
    func eraserTap(at time: TimeInterval, began: TimeInterval? = nil, location: CGPoint, page: EraserTapPage? = nil) {
        guard tools.tool == .eraser else { return }
        guard let previous = lastEraserTap,
              InkGestureClassifier.isQuickDoubleTap([
                  InkGestureTapRecord(location: previous.location, timestamp: previous.time),
                  InkGestureTapRecord(location: location, timestamp: time)
              ], maximumInterval: 0.5, maximumDistance: 32) else {
            lastEraserTap = (time, began ?? time - 0.3, location, page)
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
        restoreErasures(near: [previous.page, page].compactMap { $0 }, since: previous.began)
        togglePenEraser(fromTaps: true)
    }

    // Puts back strokes the taps erased. Erasing finished before the first tap began stays erased, even under the taps.
    private func restoreErasures(near taps: [EraserTapPage], since firstTapBegan: TimeInterval) {
        let now = environment.now()
        revertErasuresUntil = now + 0.4
        let erasures = recentErasures.filter { now - $0.time <= 1.2 && $0.time >= firstTapBegan - 0.02 }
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
        let marks = deferred.earlier + [deferred.record]
        switch deferred.kind {
        case .colorBars:
            // A third bar after "||" steps back through the colors instead of forward.
            let step = marks.count >= 3 ? -1 : 1
            logger.info("\(marks.count) color bars and a pause; offering the \(step > 0 ? "next" : "previous", privacy: .public) color")
            setProposal(
                kind: step > 0 ? .cycleColor : .previousColor,
                label: "Tap for \(tools.cycledColor(by: step).name)",
                bounds: marks.reduce(into: CGRect.null) { $0 = $0.union($1.bounds) },
                triggerStrokeIDs: Set(marks.map(\.id)),
                selectedStrokeIDs: [],
                pageID: deferred.pageID,
                before: deferred.before,
                after: deferred.after
            )
            return
        case .dial(let control):
            logger.info("Circle-and-line control and a pause: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: marks, pageID: deferred.pageID, before: deferred.before, after: deferred.after)
            return
        default:
            break
        }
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
        if isMenuLength(deferred.record), let start = deferred.record.points.first, let end = deferred.record.points.last {
            recentLine = (deferred.pageID, deferred.record.id, start, end, environment.now(), entry)
        }
    }

    // MARK: Finger input

    func fingerTap(pageID: UUID?, point: CGPoint) async {
        if isDictating {
            stopDictation(reason: "Stopped listening")
            return
        }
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
            if let pageID, uncheck(at: point, pageID: pageID, padding: padding) { return }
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
        guard point.distance(toSegment: line.start, line.end) <= padding + 8 else { return false }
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
            let onLine = zip(points, points.dropFirst()).contains { point.distance(toSegment: $0.0, $0.1) <= tolerance }
            let gap = points.first.flatMap { first in points.last.map { first.distance(to: $0) } } ?? .infinity
            let closed = points.count > 8 && gap <= max(24, min(bounds.width, bounds.height) * 0.3)
            guard onLine || (closed && Self.polygon(points, contains: point)) else { return nil }
            return (stroke, bounds.width * bounds.height)
        }
        guard let hit = hits.min(by: { $0.area < $1.area }) else {
            // Ink sits above pictures, so a tap only reaches a picture when it missed the ink.
            guard let image = environment.images(pageID).last(where: { $0.frame.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }) else { return }
            logger.info("Finger tap selected a placed image at \(Self.describe(image.frame), privacy: .public)")
            selection = InkGestureSelection(pageID: pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
            environment.feedback()
            reach(.selected)
            return
        }
        logger.info("Finger tap selected a drawn object at \(Self.describe(hit.stroke.renderBounds), privacy: .public)")
        trace.log("tap-select", pageID: pageID, fields: ["bounds": Self.describe(hit.stroke.renderBounds)])
        selection = Self.selection(of: [hit.stroke.id], in: drawing, pageID: pageID)
        environment.feedback()
        reach(.selected)
    }

    func confirmProposal() async {
        guard var current = proposal else { return }
        if case .writeAnswer = current.proposal.kind, let stage = current.mathStage, stage != .ready {
            switch stage {
            case .offered:
                logger.info("Tap asks for the answer to the =")
                requestMath(current)
            case .working:
                logger.debug("Tap on an = still being worked out; nothing to write yet")
            case .failed:
                dismissProposal(reason: "failed math tapped")
            case .ready:
                break
            }
            return
        }
        if current.recognizedText == nil, case .selection = current.proposal.kind, readingProposalID == current.proposal.id {
            logger.debug("Tap arrived while handwriting was still being read; waiting up to \(self.recognitionWait, privacy: .public) for it")
            // Polled: awaiting the read itself can't be cut short, and a stuck read must not hold the tap.
            let deadline = ContinuousClock.now + recognitionWait
            while readingProposalID == current.proposal.id, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let refreshed = proposal, refreshed.proposal.id == current.proposal.id else { return }
            if readingProposalID == current.proposal.id {
                logger.info("Handwriting still unread after \(self.recognitionWait, privacy: .public); the tap selects the ink")
            }
            current = refreshed
        }
        // Confirming takes the gesture's ink off the page; doing that under a stroke still being drawn can drop the
        // stroke. Its commit usually replaces the proposal, which drops this tap.
        if environment.isInkInFlight() {
            logger.debug("Tap confirmed a proposal while a stroke is in flight; waiting for it to land")
            // Capped so a canvas that never reports the landing can't hold the tap forever.
            for _ in 0..<40 where environment.isInkInFlight() {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !environment.isInkInFlight(), let refreshed = proposal, refreshed.proposal.id == current.proposal.id else {
                logger.info("The stroke written meanwhile replaced the proposal; the tap confirms nothing")
                return
            }
            current = refreshed
        }

        logger.info("Confirmed proposal \(String(describing: current.proposal.kind), privacy: .public)")
        trace.log("confirm", pageID: current.pageID, fields: ["kind": String(describing: current.proposal.kind)])
        // Cleared before the page changes: the marks are used up, and a save while the proposal stood would put them back.
        clearProposal()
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
            environment.showStatus(tools.colorName)
            reach(.colorCycled)
        case .writeAnswer(let lines, let origin, let xHeight):
            let drawing = environment.drawing(current.pageID)
            // The answer is for the problem as it was read; erased or edited since, it answers nothing on the page.
            let present = Set(drawing.strokes.map(\.id))
            guard current.mathProblemIDs.isSubset(of: present), current.proposal.triggerStrokeIDs.isSubset(of: present) else {
                logger.notice("The problem behind the answer changed before it was written; not writing it")
                environment.showStatus("The problem changed")
                return
            }
            // Written in the ink and width of the "=", so the answer matches the writer's hand.
            let equals = drawing.strokes.first { current.proposal.triggerStrokeIDs.contains($0.id) }
            let widths = equals.map { Array($0.path).map(\.size.width).sorted() } ?? []
            let ink = equals?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color)
            let width = widths.isEmpty ? CGFloat(tools.penWidth) : widths[widths.count / 2]
            // The hand the preview was drawn in, so the ink lands exactly where and how it was shown.
            let hand = current.mathStage == nil ? environment.handwriting?.hand : current.mathHand
            let strokes = MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: xHeight, ink: ink, width: width, hand: hand)
            let updated = PKDrawing(strokes: drawing.strokes + strokes)
            environment.applyDrawing(updated, current.pageID)
            recordDrawingChange(pageID: current.pageID, before: drawing, after: updated, name: "Write answer")
            logger.info("Wrote the answer \(lines.joined(separator: " | "), privacy: .public) as \(strokes.count) strokes")
            if let taught = handwritingLesson, taught.proposalID == current.proposal.id, let store = environment.handwriting {
                store.teach(strokes: drawing.strokes.filter { taught.lesson.strokeIDs.contains($0.id) }, text: taught.lesson.text, source: .verifiedMath)
            }
            handwritingLesson = nil
            reach(.answerWritten)
        case .undo, .redo:
            dissolve(current.proposal.triggerStrokeIDs, of: current)
            environment.applyDrawing(current.beforeGesture, current.pageID)
            if case .undo = current.proposal.kind { history.undo() } else { history.redo() }
            reach(current.proposal.kind == .undo ? .undone : .redone)
            environment.showStatus(current.proposal.kind == .undo ? "Undone" : "Redone")
        case .togglePenEraser:
            dissolve(current.proposal.triggerStrokeIDs, of: current)
            environment.applyDrawing(current.beforeGesture, current.pageID)
            togglePenEraser()
        }
    }

    func dismissProposal(reason: String) {
        guard let current = proposal else { return }
        logger.info("Proposal \(String(describing: current.proposal.kind), privacy: .public) kept as ink: \(reason, privacy: .public)")
        trace.log("dismiss", pageID: current.pageID, fields: ["reason": reason, "kind": String(describing: current.proposal.kind)])
        let hidden = hiddenStrokes(of: current)
        if !hidden.isEmpty {
            environment.applyDrawing(Self.merging(hidden, into: environment.drawing(current.pageID), order: current.drawingWithGesture), current.pageID)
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
        recentLine = nil
        // The "=" being read may be what this undo takes away.
        if mathJob != nil || mathOfferTask != nil { logger.debug("Undo or redo stops the math being worked out") }
        mathOfferTask?.cancel()
        mathOfferTask = nil
        if proposal != nil { dismissProposal(reason: "undo or redo") }
        if selection != nil { endSelection() }
        endShapeEdit(reason: "undo or redo")
        closeMenu()
    }

    // MARK: Selection

    func copySelection() {
        finishDrag()
        guard let selection else { return }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        // The editor copies a picture of the area instead; this copies ink.
        guard !strokes.isEmpty else {
            environment.showStatus("Pictures can't be copied yet")
            return
        }
        let drawing = PKDrawing(strokes: strokes)
        var item: [String: Any] = [Self.inkPasteboardType: drawing.dataRepresentation()]
        if let png = drawing.lightImage(from: drawing.bounds.insetBy(dx: -12, dy: -12), scale: 2).pngData() { item[UTType.png.identifier] = png }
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
        self.selection = nil
        environment.showStatus("Deleted")
    }

    // The one closed shape selected, which the bar offers to fill, and the ink it's filled with now.
    var fillableSelection: (outline: UUID, ink: InkNamedColor?)? {
        guard let selection, selection.imageIDs.isEmpty, !selection.strokeIDs.isEmpty else { return nil }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        let outlines = strokes.filter { !ShapeFill.isFill($0) }
        guard outlines.count == 1, let outline = outlines.first, ShapeFill.outline(of: outline) != nil else { return nil }
        return (outline.id, ShapeFill.fill(of: outline, among: strokes).flatMap(ShapeFill.ink(of:)))
    }

    // Fills the selected shape with a tint of `ink`; the ink it's already filled with takes the fill away.
    func fillSelection(with ink: InkNamedColor) {
        finishDrag()
        guard let selection, let target = fillableSelection else { return }
        let drawing = environment.drawing(selection.pageID)
        var strokes = drawing.strokes
        guard let outline = strokes.first(where: { $0.id == target.outline }), let shape = ShapeFill.outline(of: outline) else { return }
        if let existing = ShapeFill.fill(of: outline, among: strokes) { strokes.removeAll { $0.id == existing.id } }
        var ids: Set<UUID> = [outline.id]
        if target.ink != ink {
            let fill = ShapeFill.stroke(inside: shape, ink: ink)
            // Under the outline and under anything already written inside it, so the tint never covers ink.
            let area = shape.bounds
            let index = strokes.firstIndex { $0.id == outline.id || $0.renderBounds.intersects(area) } ?? strokes.count
            strokes.insert(fill, at: index)
            ids.insert(fill.id)
        }
        let updated = PKDrawing(strokes: strokes)
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: target.ink == ink ? "Clear fill" : "Fill")
        logger.info("\(target.ink == ink ? "Cleared the fill of" : "Filled \(ink.name) into", privacy: .public) the selected shape at \(Self.describe(shape.bounds), privacy: .public)")
        trace.log("fill", pageID: selection.pageID, fields: ["ink": target.ink == ink ? "none" : ink.key])
        self.selection = Self.selection(of: ids, in: updated, pageID: selection.pageID) ?? selection
        environment.feedback()
    }

    // Pen widths the selection steps through, as the ink menu offers them.
    static let restyleWidths: [CGFloat] = InkMenuView.widths

    // The palette ink and the width the selected ink shares, for the bar to mark; nil for a mix, or with no ink selected.
    // A loop still waiting counts: its bar shows at once.
    var selectionStyle: (ink: InkNamedColor?, width: CGFloat?)? {
        guard let selection = selection ?? pendingSelection, !selection.strokeIDs.isEmpty else { return nil }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard !strokes.isEmpty else { return nil }
        let inks = Set(strokes.map { Self.paletteInk(of: $0)?.key ?? "" })
        let ink = inks.count == 1 ? Self.paletteInk(of: strokes[0]) : nil
        let widths = strokes.map(Self.typicalWidth(of:))
        let width = widths.allSatisfy({ abs($0 - widths[0]) < 0.25 }) ? widths[0] : nil
        return (ink, width)
    }

    // Recolors the selected ink, keeping each stroke's pen and its see-through highlighter; one undo step. Fills keep
    // their tint (the fill dots change those).
    func recolorSelection(to ink: InkNamedColor) {
        finishDrag()
        guard let selection, !selection.strokeIDs.isEmpty else { return }
        let drawing = environment.drawing(selection.pageID)
        var renamed: [UUID: UUID] = [:]
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard selection.strokeIDs.contains(stroke.id), !ShapeFill.isFill(stroke), Self.paletteInk(of: stroke) != ink else { return stroke }
            var alpha: CGFloat = 1
            stroke.ink.color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
            // A fresh ID: PencilKit doesn't redraw a stroke changed under the same one.
            let recolored = PKStroke(ink: PKInk(stroke.ink.inkType, color: ink.uiColor.withAlphaComponent(alpha)), path: stroke.path,
                                     transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID())
            renamed[stroke.id] = recolored.id
            return recolored
        }
        guard !renamed.isEmpty else {
            logger.debug("Selected ink is already \(ink.name, privacy: .public); nothing to recolor")
            environment.showStatus(ink.title)
            return
        }
        applyRestyle(PKDrawing(strokes: strokes), renamed: renamed, selection: selection, before: drawing, name: "Recolor")
        logger.info("Recolored \(renamed.count) selected strokes \(ink.name, privacy: .public)")
        trace.log("recolor", pageID: selection.pageID, fields: ["ink": ink.key, "strokes": "\(renamed.count)"])
        environment.showStatus(ink.title)
    }

    // Steps the selected ink one pen width thinner (-1) or thicker (+1) along the ink menu's widths. Every point's width
    // scales alike, so pressure still shows; one undo step.
    func reweightSelection(by step: Int) {
        finishDrag()
        guard let selection, !selection.strokeIDs.isEmpty, step != 0 else { return }
        let drawing = environment.drawing(selection.pageID)
        let targets = drawing.strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard !targets.isEmpty else { return }
        let widths = targets.map(Self.typicalWidth(of:)).sorted()
        let current = widths[widths.count / 2]
        let steps = Self.restyleWidths
        // Past the current width by more than rounding, so a step always shows.
        let next = step > 0 ? steps.first { $0 > current * 1.05 } : steps.last { $0 < current / 1.05 }
        guard let next, current > 0 else {
            logger.debug("Selected ink at \(current) pt has no width step \(step > 0 ? "above" : "below", privacy: .public) it")
            environment.showStatus(step > 0 ? "Already the thickest" : "Already the thinnest")
            return
        }
        let factor = next / current
        var renamed: [UUID: UUID] = [:]
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard selection.strokeIDs.contains(stroke.id), !ShapeFill.isFill(stroke) else { return stroke }
            let points = stroke.path.map { point in
                PKStrokePoint(location: point.location, timeOffset: point.timeOffset,
                              size: CGSize(width: point.size.width * factor, height: point.size.height * factor),
                              opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude)
            }
            let reweighted = PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
                                      transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID())
            renamed[stroke.id] = reweighted.id
            return reweighted
        }
        applyRestyle(PKDrawing(strokes: strokes), renamed: renamed, selection: selection, before: drawing, name: step > 0 ? "Thicker" : "Thinner")
        logger.info("Reweighted \(renamed.count) selected strokes from \(current) to \(next) pt")
        trace.log("reweight", pageID: selection.pageID, fields: ["from": String(format: "%.2f", current), "to": String(format: "%.2f", next)])
        environment.showStatus("\(inkWidthLabel(next)) point")
    }

    // The restyled page goes in as one undo step and the selection follows the strokes to their new IDs.
    private func applyRestyle(_ updated: PKDrawing, renamed: [UUID: UUID], selection: InkGestureSelection, before drawing: PKDrawing, name: String) {
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: name)
        var moved = selection
        moved.strokeIDs = Set(selection.strokeIDs.map { renamed[$0] ?? $0 })
        moved.bounds = Self.selection(of: moved.strokeIDs, images: selection.imageIDs, in: updated,
                                      placed: environment.images(selection.pageID), pageID: selection.pageID)?.bounds ?? selection.bounds
        self.selection = moved
        environment.feedback()
    }

    // The palette ink a stroke is written in, whatever its transparency.
    static func paletteInk(of stroke: PKStroke) -> InkNamedColor? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return (IslandInkFan.inks + InkNamedColor.palette).first {
            abs($0.red - red) < 0.02 && abs($0.green - green) < 0.02 && abs($0.blue - blue) < 0.02
        }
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
        selection = InkGestureSelection(pageID: pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
        logger.info("Placed captured image \(image.filename, privacy: .public) at \(Self.describe(image.frame), privacy: .public)")
    }

    // Translation is in page coordinates; call with `finished: true` once to record a single undo step.
    // Moved strokes get fresh IDs because PKCanvasView does not redraw a stroke whose transform changed under the same ID.
    func moveSelection(by translation: CGPoint, finished: Bool) {
        guard let selection, !selection.isArea else { return }
        let base = currentDrag(named: "Move", reshapes: false, for: selection)
        updateDrag(base, transform: CGAffineTransform(translationX: translation.x, y: translation.y))
        guard finished else { return }
        let placed = finishDrag()
        if translation != .zero { reach(.moved) }
        logger.info("Moved \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images by \(Self.describe(translation), privacy: .public)")
    }

    // Two fingers on a selection scale and turn it about where they first landed (`anchor`) and carry it by
    // `translation`, all in page points. Turns snap to 45 degree steps when close; placed images only scale and move.
    func transformSelection(scale: CGFloat, rotation: CGFloat, anchor: CGPoint, translation: CGPoint, finished: Bool) {
        guard let selection, !selection.isArea else { return }
        let base = currentDrag(named: "Resize", reshapes: true, for: selection)
        guard base.bounds.width >= 1 || base.bounds.height >= 1 else { return }
        // Never smaller than 12 points across, so the ink can still be grabbed.
        let smallest = 12 / max(base.bounds.width, base.bounds.height, 12)
        let factor = min(max(scale, smallest), 20)
        let angle = selection.imageIDs.isEmpty ? Self.snappedAngle(rotation) : 0
        let transform = CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
            .concatenating(CGAffineTransform(scaleX: factor, y: factor))
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: anchor.x + translation.x, y: anchor.y + translation.y))
        updateDrag(base, transform: transform)
        guard finished else { return }
        let placed = finishDrag()
        reach(.resized)
        logger.info("Pinched \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images: scale \(factor), \(Int((angle * 180 / .pi).rounded())) degrees, moved \(Self.describe(translation), privacy: .public)")
    }

    func endSelection() {
        finishDrag()
        if selection != nil { selection = nil }
    }

    // A finger has to move this far, in view points, before it drags looped ink that's still waiting: a tap jitters a
    // few points, and that tap must still confirm what the loop offers ("red" read inside it).
    static let pendingDragDistance: CGFloat = 10

    // A finger came down on looped ink that's still waiting. It isn't taken yet (see adoptGrabbedSelection).
    func grabPendingSelection() {
        grabbedProposalID = pendingSelection != nil ? proposal?.proposal.id : nil
    }

    // The grabbing finger has moved `distance` view points: past the tap's slop it takes the loop it came down on as
    // a selection. A loop drawn while the finger was already moving isn't the one it grabbed.
    func adoptGrabbedSelection(draggedBy distance: CGFloat) -> Bool {
        guard let grabbed = grabbedProposalID, grabbed == proposal?.proposal.id, distance >= Self.pendingDragDistance else { return false }
        grabbedProposalID = nil
        return adoptPendingSelection()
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
        // Set before the strokes leave, so a save of the stripped page already counts them (persistableDrawing).
        drag = started
        // The floating picture goes up before the strokes leave, so there's never a frame without the ink.
        environment.liftInk(originals, frames, selection.pageID)
        if !originals.isEmpty { environment.applyDrawing(removing(selection.strokeIDs, from: drawing), selection.pageID) }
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
        // A fill is one dab clipped to its shape's outline; moving its points would leave the clip behind, so a pinch
        // or twist carries it whole, clip and all, like a move does.
        let placed = !moved ? drag.originals : drag.originals.map {
            drag.reshapes && !ShapeFill.isFill($0) ? Self.reshaped($0, by: drag.transform) : Self.copy($0, transformedBy: drag.transform)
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

    // Ready while the handwriting is still being read, so a finger can grab the loop the moment it's drawn.
    private func refreshPendingSelection() {
        guard let current = proposal, case .selection(let ids) = current.proposal.kind else {
            pendingSelection = nil
            return
        }
        let loop = Self.loopOutline(of: current)
        let images = environment.images(current.pageID)
        var pending = Self.selection(of: ids, images: Self.images(images, enclosedBy: loop), in: current.drawingWithGesture, placed: images, pageID: current.pageID)
        pending?.outline = loop.count >= 3 ? loop : nil
        pendingSelection = pending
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
        let inkChanged = !before.hasSameStrokes(as: after)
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

    // MARK: Shape editing

    // How long a freshly snapped shape keeps its handles; once anything else is written they go at once.
    var shapeEditWindow: Duration = .seconds(5)

    // The shape's handles, unless a proposal has taken the shape off the page to show it as dashes.
    var editableShape: InkShapeEditTarget? {
        guard let target = shapeEdit.target else { return nil }
        if let current = proposal, current.pageID == target.pageID, current.proposal.triggerStrokeIDs.contains(target.strokeID) { return nil }
        return target
    }

    // The clean shape a stroke traces, if Etch drew it; handwriting and fills have none.
    static func cleanShape(of stroke: PKStroke) -> InkShape? {
        guard !ShapeFill.isFill(stroke), stroke.path.count >= 4 else { return nil }
        return InkShape.recovered(from: stroke.path.map { $0.location.applying(stroke.transform) })
    }

    // The stroke's width as the pen drew most of it.
    static func typicalWidth(of stroke: PKStroke) -> CGFloat {
        let sizes = stroke.path.map(\.size.width).sorted()
        return sizes.isEmpty ? 0 : sizes[sizes.count / 2]
    }

    // A shape that just snapped keeps handles for a moment, so the Pencil can drag an end or corner right after.
    private func offerShapeEdit(_ stroke: PKStroke, shape: InkShape, pageID: UUID) {
        guard selection == nil else { return }
        logger.debug("Offering handles on the snapped \(shape.name, privacy: .public) for \(self.shapeEditWindow, privacy: .public)")
        shapeEdit.target = InkShapeEditTarget(pageID: pageID, strokeID: stroke.id, shape: shape, isSelected: false)
        scheduleShapeEditExpiry()
    }

    private func scheduleShapeEditExpiry() {
        shapeEditExpiry?.cancel()
        let window = shapeEditWindow
        shapeEditExpiry = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled, let self else { return }
            // A drag under way keeps its handles until the Pencil lifts.
            guard self.handleDrag == nil, self.shapeEdit.target?.isSelected == false else { return }
            self.endShapeEdit(reason: "window passed")
        }
    }

    private func endShapeEdit(reason: String) {
        shapeEditExpiry?.cancel()
        shapeEditExpiry = nil
        if handleDrag != nil { endShapeHandleDrag() }
        guard shapeEdit.target != nil else { return }
        logger.debug("Shape handles gone: \(reason, privacy: .public)")
        shapeEdit.target = nil
    }

    // One shape selected on its own shows its handles for as long as it stays selected.
    private func refreshSelectedShapeEdit() {
        guard handleDrag == nil else { return }
        guard let selection, selection.imageIDs.isEmpty, (1...2).contains(selection.strokeIDs.count) else {
            if shapeEdit.target?.isSelected == true { endShapeEdit(reason: "selection changed") }
            return
        }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard strokes.count == 1, let stroke = strokes.first, let shape = Self.cleanShape(of: stroke) else {
            if shapeEdit.target?.isSelected == true { endShapeEdit(reason: "selection isn't one shape") }
            return
        }
        shapeEditExpiry?.cancel()
        let target = InkShapeEditTarget(pageID: selection.pageID, strokeID: stroke.id, shape: shape, isSelected: true)
        if shapeEdit.target != target { shapeEdit.target = target }
    }

    // The handle within `radius` page points of where the Pencil came down, if a shape is offering handles there.
    func shapeHandle(at point: CGPoint, pageID: UUID, radius: CGFloat) -> Int? {
        guard tools.tool != .eraser, let target = editableShape, target.pageID == pageID else { return nil }
        let handles = target.shape.handles
        guard let nearest = handles.indices.min(by: { handles[$0].distance(to: point) < handles[$1].distance(to: point) }),
              handles[nearest].distance(to: point) <= radius else { return nil }
        return nearest
    }

    // The Pencil came down at `point`: on a handle it takes the touch from the page and starts reshaping. False leaves
    // the touch to write as usual.
    func beginShapeHandleDrag(pageID: UUID, at point: CGPoint, radius: CGFloat) -> Bool {
        guard handleDrag == nil, let handle = shapeHandle(at: point, pageID: pageID, radius: radius), let target = shapeEdit.target else { return false }
        // Whatever waits on the page settles first; a proposal showing the shape as dashes puts it back as ink.
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "shape handle grabbed") }
        if menu != nil { closeMenu() }
        finishDrag()
        let drawing = environment.drawing(pageID)
        guard let original = drawing.strokes.first(where: { $0.id == target.strokeID }) else {
            logger.notice("The \(target.shape.name, privacy: .public) offering handles is no longer on the page")
            endShapeEdit(reason: "shape gone")
            return false
        }
        let fill = ShapeFill.fill(of: original, among: drawing.strokes).flatMap { fill in ShapeFill.ink(of: fill).map { (stroke: fill, ink: $0) } }
        handleDrag = HandleDrag(target: target, handle: handle, original: original, fill: fill, pageBefore: drawing, shape: target.shape)
        shapeEditExpiry?.cancel()
        environment.applyDrawing(removing(Set([original.id, fill?.stroke.id].compactMap { $0 }), from: drawing), pageID)
        shapeEdit.preview = InkShapeEditPreview(pageID: pageID, shape: target.shape, color: original.ink.color,
                                                width: Self.typicalWidth(of: original), handle: handle)
        logger.info("Pencil took handle \(handle) of the \(target.shape.name, privacy: .public) at \(Self.describe(point), privacy: .public)")
        trace.log("shape-handle", pageID: pageID, fields: ["shape": target.shape.name, "handle": "\(handle)", "phase": "began"])
        return true
    }

    // `point` is in page points.
    func moveShapeHandle(to point: CGPoint) {
        guard var drag = handleDrag else { return }
        let (shape, magnetized) = drag.target.shape.movingHandle(drag.handle, to: point)
        if magnetized, !drag.magnetized { environment.feedback() }
        drag.shape = shape
        drag.magnetized = magnetized
        handleDrag = drag
        if let preview = shapeEdit.preview {
            shapeEdit.preview = InkShapeEditPreview(pageID: preview.pageID, shape: shape, color: preview.color, width: preview.width, handle: preview.handle)
        }
    }

    // Lands the reshaped stroke where the original sat, in its ink and width, as one undo step. Cancelled, or never
    // moved, the original goes back as it was.
    func endShapeHandleDrag(cancelled: Bool = false) {
        guard let drag = handleDrag else { return }
        handleDrag = nil
        shapeEdit.preview = nil
        let pageID = drag.target.pageID
        let current = environment.drawing(pageID)
        let originals = [drag.original] + (drag.fill.map { [$0.stroke] } ?? [])
        let restored = Self.merging(originals, into: current, order: drag.pageBefore)
        guard !cancelled, drag.shape != drag.target.shape else {
            environment.applyDrawing(restored, pageID)
            logger.info("Shape handle let go \(cancelled ? "cancelled" : "where it started", privacy: .public); the \(drag.target.shape.name, privacy: .public) is unchanged")
            if drag.target.isSelected { refreshSelectedShapeEdit() } else { scheduleShapeEditExpiry() }
            return
        }
        let reshaped = Self.stroke(for: drag.shape, like: drag.original)
        var placed = [reshaped]
        var order = drag.pageBefore.strokes.map { $0.id == drag.original.id ? reshaped : $0 }
        if let fill = drag.fill, let outline = ShapeFill.outline(of: reshaped) {
            let refilled = ShapeFill.stroke(inside: outline, ink: fill.ink)
            placed.append(refilled)
            order = order.map { $0.id == fill.stroke.id ? refilled : $0 }
        }
        let after = Self.merging(placed, into: current, order: PKDrawing(strokes: order))
        environment.applyDrawing(after, pageID)
        recordDrawingChange(pageID: pageID, before: restored, after: after, name: "Reshape")
        logger.info("Reshaped the \(drag.target.shape.name, privacy: .public) into a \(drag.shape.name, privacy: .public) by handle \(drag.handle)")
        trace.log("shape-handle", pageID: pageID, fields: ["shape": drag.shape.name, "handle": "\(drag.handle)", "phase": "ended"])
        shapeEdit.target = InkShapeEditTarget(pageID: pageID, strokeID: reshaped.id, shape: drag.shape, isSelected: drag.target.isSelected)
        if drag.target.isSelected, let selection {
            self.selection = Self.selection(of: Set(placed.map(\.id)), in: after, pageID: pageID) ?? selection
        } else {
            scheduleShapeEditExpiry()
        }
        reach(.shapeCleaned)
    }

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
            if evaluation.rejection == "no ink inside", proposeAreaSelection(loop: record, commit: commit) {
                return
            }
            if let kind = deferredKind(for: record, enclosureRejection: evaluation.rejection, hasContent: !content.isEmpty) {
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
        let enclosed = environment.images(commit.pageID).filter { Self.polygon(polygon, contains: CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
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

    private func recognizeTwoStrokeGesture(previous: DeferredInteraction, current: NotebookStrokeCommit) -> Bool {
        guard previous.pageID == current.pageID,
              current.addedStrokes.count == 1,
              let currentStroke = current.addedStrokes.first else { return false }
        let currentRecord = Self.record(for: currentStroke)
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
        switch outcome {
        case .action(let action, let normalized):
            logger.info("Handwriting \(text ?? "", privacy: .public) -> \(normalized, privacy: .public) -> \(String(describing: action), privacy: .public) in \(Int(elapsed * 1000)) ms")
            current.proposal = InkGestureProposal(
                id: proposalID,
                kind: .semantic(action),
                bounds: current.proposal.bounds,
                triggerStrokeIDs: current.proposal.triggerStrokeIDs,
                glow: action == .deletePage ? .destructive : .action
            )
            current.label = Self.label(for: action)
            setRejection(nil)
        case .rejected(let normalized, let reason):
            logger.info("Handwriting \(text ?? "<nil>", privacy: .public) -> \(normalized, privacy: .public) is not a command (\(reason, privacy: .public)); offering selection")
            current.label = "Tap to select"
            setRejection("Read \"\(text ?? "")\": \(reason)")
        }
        proposal = current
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
        // A new proposal replaces any "=" still being worked out; its job would only finish for a proposal that's gone.
        if let job = mathJob {
            job.task?.cancel()
            mathJob = nil
        }
        setRejection(nil)
        let triggers = after.strokes.filter { triggerStrokeIDs.contains($0.id) }
        let outline = triggers.map { Self.finePoints(of: $0) }
        let widths = triggers.flatMap { Array($0.path).map(\.size.width) }.sorted()
        let outlineWidth = widths.isEmpty ? 3 : widths[widths.count / 2]
        let glow: InkGestureGlow = if case .selection = kind { .selection } else { .action }
        logger.info("Proposal \(String(describing: kind), privacy: .public) at \(Self.describe(bounds), privacy: .public)")
        trace.log("propose", pageID: pageID, fields: ["kind": String(describing: kind), "bounds": Self.describe(bounds)])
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
            outlineWidth: outlineWidth
        )
        // The overlay draws the marks as a moving dashed line until they're tapped or written past. Hidden only once the
        // proposal is set, so a save of the page already counts them (persistableDrawing).
        if hidesTriggers { environment.applyDrawing(removing(triggerStrokeIDs, from: after), pageID) }
        environment.feedback()
    }

    private func clearProposal() {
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

    // MARK: Actions

    private func confirmSemantic(_ action: InkGestureSemanticAction, proposal: InkGestureActiveProposal) {
        learnConfirmedWriting(proposal)
        if case .convert(let conversion) = action {
            confirmConversion(conversion, proposal: proposal)
            return
        }
        if case .dictate = action {
            // Measured before the word leaves: dictation starts where it was written, at its size and in its ink.
            let words = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
            let placement = ConversionPlacement(words: words.map { (bounds: $0.renderBounds, widths: Array($0.path).map(\.size.width)) })
            let area = words.reduce(CGRect.null) { $0.union($1.renderBounds) }
            let ink = words.first?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color)
            let width = placement.penWidth ?? CGFloat(tools.penWidth)
            clearProposal()
            let removedIDs = proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs)
            let cleaned = removing(removedIDs, from: proposal.drawingWithGesture)
            dissolve(removedIDs, of: proposal)
            environment.applyDrawing(cleaned, proposal.pageID)
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            reach(.command(.dictate))
            startDictation(pageID: proposal.pageID, at: area.isNull ? proposal.proposal.bounds : area,
                           xHeight: placement.xHeight, ink: ink, width: width)
            return
        }
        clearProposal()
        let removedIDs = proposal.proposal.triggerStrokeIDs.union(proposal.selectedStrokeIDs)
        let cleaned = removing(removedIDs, from: proposal.drawingWithGesture)
        dissolve(removedIDs, of: proposal)
        environment.applyDrawing(cleaned, proposal.pageID)
        if case .menu = action {
            recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Write")
            openMenu(pageID: proposal.pageID, anchor: proposal.proposal.bounds)
            reach(.menuDrawn)
            return
        }
        reach(.command(action))
        apply(action, pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, anchor: proposal.proposal.bounds)
    }

    // Tapping what a circled reading proposed confirms the reading, so the words become samples of the writer's hand
    // with no lesson: over time every command and conversion they circle teaches its letters, digits and symbols.
    private func learnConfirmedWriting(_ proposal: InkGestureActiveProposal) {
        guard let store = environment.handwriting, let text = proposal.recognizedText,
              InkGestureSemanticParser.isLiteral(text) else { return }
        let words = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        guard !words.isEmpty else { return }
        logger.info("Learning the writer's hand from \(words.count) confirmed strokes")
        store.teach(strokes: words, text: text, source: .confirmed)
    }

    // The circled words stay as they were written; only the circle goes, and the result follows them on their line in
    // their ink, width and the writer's learned hand.
    private func confirmConversion(_ conversion: UnitConversion, proposal: InkGestureActiveProposal) {
        clearProposal()
        let triggers = proposal.proposal.triggerStrokeIDs
        let cleaned = removing(triggers, from: proposal.drawingWithGesture)
        dissolve(triggers, of: proposal)
        let words = proposal.drawingWithGesture.strokes.filter { proposal.selectedStrokeIDs.contains($0.id) }
        let placement = ConversionPlacement(words: words.map { (bounds: $0.renderBounds, widths: Array($0.path).map(\.size.width)) })
        let ink = words.first?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color)
        let width = placement.penWidth ?? CGFloat(tools.penWidth)
        let strokes = MathAnswerWriter.strokes(lines: [conversion.answer], origin: placement.origin, xHeight: placement.xHeight,
                                               ink: ink, width: width, hand: environment.handwriting?.hand)
        let updated = PKDrawing(strokes: cleaned.strokes + strokes)
        environment.applyDrawing(updated, proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: updated, name: "Convert")
        logger.info("Wrote the conversion \(conversion.summary, privacy: .public) as \(strokes.count) strokes at \(Self.describe(CGRect(origin: placement.origin, size: .zero)), privacy: .public)")
        reach(.command(.convert(conversion)))
        reach(.answerWritten)
    }

    // MARK: Dictation

    // Listens until a tap or the Pencil stops it. Each phrase is written as ink when the speaker pauses, continuing
    // the line and wrapping at the page's edge; what's still being heard shows faintly where it will go.
    func startDictation(pageID: UUID, at area: CGRect, xHeight: CGFloat, ink: PKInk, width: CGFloat) {
        stopDictation(reason: nil)
        guard let listener = environment.makeDictation() else {
            logger.notice("Dictation asked for, but this device can't listen")
            environment.showStatus("Dictation isn't available here")
            return
        }
        let page = environment.pageBounds(pageID) ?? environment.visibleRect(pageID)
        let margin = max(24, xHeight * 2)
        let right = page.map { $0.maxX - margin } ?? area.minX + 640
        let bottom = page.map { $0.maxY - margin } ?? area.maxY + 2000
        let cursor = HandwrittenText.Cursor(left: area.minX, x: area.minX, baseline: area.maxY, right: max(right, area.minX + xHeight * 8),
                                            bottom: bottom, xHeight: xHeight)
        logger.info("Dictation starts at \(Self.describe(area), privacy: .public), x-height \(xHeight), wrapping at \(cursor.right)")
        trace.log("dictate-start", pageID: pageID, fields: ["at": Self.describe(area)])
        dictation = DictationState(pageID: pageID, cursor: cursor)
        dictationListener = listener
        dictationInk = (ink, width)
        environment.showStatus("Listening · tap the page to stop")
        environment.feedback()
        Task { [weak self] in
            await listener.start { [weak self] event in self?.heard(event, from: listener) }
        }
    }

    func stopDictation(reason: String?) {
        guard let listener = dictationListener else { return }
        logger.info("Dictation stopping\(reason.map { ": \($0)" } ?? "", privacy: .public)")
        dictationListener = nil
        listener.stop()
        dictation = nil
        dictationInk = nil
        if let reason { environment.showStatus(reason) }
    }

    var isDictating: Bool { dictation != nil }

    private func heard(_ event: DictationEvent, from listener: DictationListening) {
        guard listener === dictationListener, var state = dictation else { return }
        switch event {
        case .partial(let text):
            state.ghost = HandwrittenText.paths(HandwrittenText.lay(text, from: state.cursor, hand: environment.handwriting?.hand))
            dictation = state
        case .phrase(let text):
            write(phrase: text, state: state)
        case .stopped(let reason):
            dictationListener = nil
            dictation = nil
            dictationInk = nil
            if let reason { environment.showStatus(reason) }
        }
    }

    private func write(phrase: String, state: DictationState) {
        guard environment.isLoaded(state.pageID), let style = dictationInk else {
            stopDictation(reason: "The page changed")
            return
        }
        let hand = environment.handwriting?.hand
        let laid = HandwrittenText.lay(phrase, from: state.cursor, hand: hand)
        let strokes = HandwrittenText.strokes(laid, ink: style.ink, width: style.width, hand: hand)
        let drawing = environment.drawing(state.pageID)
        let updated = PKDrawing(strokes: drawing.strokes + strokes)
        environment.applyDrawing(updated, state.pageID)
        recordDrawingChange(pageID: state.pageID, before: drawing, after: updated, name: "Dictate")
        logger.info("Dictated \(phrase.split(separator: " ").count) words as \(strokes.count) strokes")
        var next = state
        next.cursor = laid.cursor
        next.ghost = []
        dictation = next
        if !laid.leftOver.isEmpty { stopDictation(reason: "Reached the bottom of the page") }
    }

    // Menu picks reuse the same actions and history as circled words, with no command ink to restore.
    func performMenuAction(_ action: InkGestureSemanticAction, pageID: UUID) {
        // A pick records the page as it stands; ink still waiting or lifted for a drag must land first, or undoing
        // the pick would bring back ink that was undone before it.
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "menu action") }
        finishDrag()
        // An unloaded page's `drawing` is only part of it: pasting onto it, or a step that later puts it back, would
        // replace the stored ink. Picks that only change tools record no ink (recordStateChange).
        if case .paste = action, !environment.isLoaded(pageID) {
            logger.info("Paste refused: page \(pageID.uuidString, privacy: .public) is still loading its ink")
            closeMenu()
            environment.showStatus("This page is still opening")
            return
        }
        logger.info("Menu action \(String(describing: action), privacy: .public)")
        trace.log("menu-action", pageID: pageID, fields: ["action": String(describing: action)])
        let current = environment.drawing(pageID)
        let anchor: CGRect = if let menu, menu.pageID == pageID {
            menu.anchor
        } else {
            environment.visibleRect(pageID) ?? .zero
        }
        switch action {
        case .undo, .redo, .newPage, .deletePage, .menu, .paste, .image, .pages:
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
        withAnimation(Self.motion(GraphiteMotion.sketch)) { menu = InkMenuState(pageID: pageID, anchor: anchor, beside: beside) }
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
            // A tool switch is never an undo step; only the circled word's ink leaving the page is.
            if before.strokes.map(\.id) != cleaned.strokes.map(\.id) {
                recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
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
                environment.showStatus("\(inkWidthLabel(width)) point, pen draws \(inkWidthLabel((shown * 10).rounded() / 10))")
            } else {
                environment.showStatus("\(inkWidthLabel(width)) point")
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
            if environment.isLoaded(pageID) { environment.applyDrawing(before, pageID) }
            history.undo()
            environment.showStatus("Undone")
        case .redo:
            if environment.isLoaded(pageID) { environment.applyDrawing(before, pageID) }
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
        case .convert:
            // Only a circle around written words asks for one (confirmConversion); the menu has no conversions.
            logger.notice("A conversion reached apply(); nothing to do without the circled words")
        case .dictate:
            startDictation(pageID: pageID, at: anchor, xHeight: 14, ink: PKInk(DrawingToolConfiguration.penInk, color: tools.color),
                           width: CGFloat(tools.penWidth))
        case .image:
            // Recorded once the photo is placed or the picker is closed, so the word and the photo are one undo step.
            pendingImagePick = ImagePick(pageID: pageID, area: anchor, before: before, after: cleaned)
            logger.info("Asking for a photo for \(Self.describe(anchor), privacy: .public)")
            environment.pickImage(pageID, anchor)
        case .pages:
            recordDrawingChange(pageID: pageID, before: before, after: cleaned, name: "Write")
            environment.openPageEditor()
        }
    }

    private(set) var pendingImagePick: ImagePick?

    // The photo picked for a circled "image", placed and selected; nil when the picker closed without one. Either way
    // the word is gone, and one undo brings it back (and takes the photo away).
    func finishImagePick(_ image: PageImage?) {
        guard let pick = pendingImagePick else {
            logger.notice("A picked image arrived with no circled image waiting for it")
            return
        }
        pendingImagePick = nil
        guard let image else {
            logger.info("Photo picker closed without a photo")
            recordDrawingChange(pageID: pick.pageID, before: pick.before, after: pick.after, name: "Write")
            return
        }
        flushDeferred()
        if selection != nil { endSelection() }
        let images = environment.images(pick.pageID)
        let updated = images + [image]
        environment.setImages(updated, pick.pageID, true)
        recordPageChange(pageID: pick.pageID, before: pick.before, after: pick.after, imagesBefore: images, imagesAfter: updated, name: "Place image")
        selection = InkGestureSelection(pageID: pick.pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
        logger.info("Placed picked image \(image.filename, privacy: .public) at \(Self.describe(image.frame), privacy: .public)")
        environment.showStatus("Image placed")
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
        clearProposal()
        let cleaned = removing(proposal.proposal.triggerStrokeIDs, from: proposal.drawingWithGesture)
        environment.applyDrawing(cleaned, proposal.pageID)
        recordDrawingChange(pageID: proposal.pageID, before: proposal.beforeGesture, after: cleaned, name: "Select ink")
        let loop = Self.loopOutline(of: proposal)
        let images = environment.images(proposal.pageID)
        let enclosedImages = Self.images(images, enclosedBy: loop)
        selection = Self.selection(of: ids, images: enclosedImages, in: cleaned, placed: images, pageID: proposal.pageID)
            ?? Self.areaSelection(outline: loop, pageID: proposal.pageID)
        selection?.outline = loop.count >= 3 ? loop : nil
        logger.info("Selection started with \(ids.count) strokes and \(enclosedImages.count) images")
        reach(.selected)
    }

    // `fromTaps` is true for taps on the page; the barrel's double tap leaves no mark, so a dot written right after it
    // (an "i") must stay.
    func togglePenEraser(fromTaps: Bool = false) {
        lastToggleAt = environment.now()
        // A third tap right after a double tap should not leave a dot or start another toggle.
        if fromTaps { suppressTapMarksUntil = lastToggleAt + 0.5 }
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
        // Most state changes leave the ink as it was; putting back a snapshot then would drop ink written since, or
        // empty a page whose ink hadn't loaded when the snapshot was taken.
        let inkChanged = !before.hasSameStrokes(as: after)
        history.record(name: name) { [weak self] in
            apply(true)
            if inkChanged { self?.environment.applyDrawing(before, pageID) }
        } redo: { [weak self] in
            apply(false)
            if inkChanged { self?.environment.applyDrawing(after, pageID) }
        }
    }

    @discardableResult
    private func recordDrawingChange(pageID: UUID, before: PKDrawing, after: PKDrawing, name: String, changed: Bool = false) -> UUID? {
        // PKDrawing equality is not by content, so rebuilt drawings with the same strokes would add a step undo can't show.
        // A commit that added or removed strokes has already shown the change, and reading both pages' strokes isn't free.
        guard (changed && usesStrokeCaches) || !before.hasSameStrokes(as: after) else { return nil }
        return history.record(name: name) { [weak self] in
            self?.environment.applyDrawing(before, pageID)
        } redo: { [weak self] in
            self?.environment.applyDrawing(after, pageID)
        }
    }

    // The zoom the hand-gesture sizes (taps, bars, lines, dials, scribbles, the resting tip) were tuned at: a whole page
    // on an iPad Air in portrait.
    static let tunedZoom: CGFloat = 0.5

    // Zoomed in, the same movement of the hand covers fewer page points; this scales them back to the tuned zoom.
    static func gestureScale(forZoom zoom: CGFloat) -> CGFloat {
        min(max(zoom / tunedZoom, 0.1), 8)
    }

    private var gestureScale: CGFloat {
        let scale = environment.gestureScale()
        return scale.isFinite && scale > 0 ? scale : 1
    }

    // The stroke as it would measure at the tuned zoom, for classifiers that judge the hand's movement. Ink around it
    // (what a loop encloses, what a scribble covers) stays in page points.
    private func handScaled(_ points: [CGPoint]) -> [CGPoint] {
        let scale = gestureScale
        return scale == 1 ? points : points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
    }

    private func handScaled(_ record: InkGestureStrokeRecord) -> InkGestureStrokeRecord {
        gestureScale == 1 ? record : InkGestureStrokeRecord(id: record.id, points: handScaled(record.points), beganAt: record.beganAt, endedAt: record.endedAt)
    }

    // Ellipses ("...") space their dots wider than this, so they never read as three taps on one spot. Measured on
    // screen: zoomed in, ten page points would take in dots written a normal distance apart.
    static let tripleTapRadius: CGFloat = 10

    private var tripleTapRadius: CGFloat {
        min(Self.tripleTapRadius, 8 / max(environment.zoomScale(), 0.1))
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
        let window: Duration = switch kind {
        case .tapOrBar where !isTapMark(record): barPairWindow
        case .tapOrBar, .tapPair, .colorBars: barWindow
        case .flatLine where isMenuLine(record, existing: interaction.before): menuLineWindow
        default: Self.couldBeControlPart(handScaled(record)) ? max(deferWindow, controlPairWindow) : deferWindow
        }
        logger.debug("Holding \(String(describing: kind), privacy: .public) at \(Self.describe(record.bounds), privacy: .public) for \(window, privacy: .public)")
        deferredFlushTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            // A proposal takes its marks off the page; doing that under a stroke still being drawn, or one lifted but
            // not yet landed, can drop the stroke. That stroke's commit settles this one instead, or the flush runs
            // once nothing is in flight.
            while !Task.isCancelled, self?.environment.isInkInFlight() == true {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self, self.deferred?.id == interaction.id else { return }
            self.flushDeferred()
        }
    }

    private func deferredKind(for record: InkGestureStrokeRecord, enclosureRejection: String?, hasContent: Bool) -> DeferredInteraction.Kind? {
        let hand = handScaled(record)
        if isTapMark(record) || InkGestureClassifier.isBarShaped(hand) || (
            hand.bounds.height >= 28 &&
            hand.bounds.width <= max(10, hand.bounds.height * 0.28) &&
            hand.pathLength <= hand.bounds.height * 1.35
        ) {
            return .tapOrBar
        }
        if InkGestureClassifier.isFlatLine(hand) {
            return .flatLine
        }
        let bounds = record.bounds
        // A large curved stroke that failed only for being open may be the first half of a two-stroke loop. A straight
        // one never is: a slanted line beside a word is long enough for its box, and the next stroke "closed" it.
        if hasContent, enclosureRejection?.hasPrefix("loop open") == true || enclosureRejection?.hasPrefix("does not wrap") == true,
           min(bounds.width, bounds.height) >= 30,
           record.pathLength >= (bounds.width + bounds.height) * 0.7,
           InkShapeRecognizer.straightLine(record.points, minimumLength: 30) == nil {
            return .openArc
        }
        if Self.couldBeControlPart(hand) {
            return .controlPart
        }
        return nil
    }

    // A Pencil tip tap is nearly a point; anything larger is a short handwriting stroke such as the stem of an "r".
    // A drawn menu bar: closed, empty, and clearly wider than tall, unlike circles drawn in diagrams.
    // Measured on an iPad Air: deliberate tip taps are 0-7 pt marks lasting under 0.1 s.
    private func isTapMark(_ record: InkGestureStrokeRecord) -> Bool {
        let scale = gestureScale
        return max(record.bounds.width, record.bounds.height) * scale <= 7 &&
            record.pathLength * scale <= 9 &&
            record.endedAt - record.beganAt <= 0.15
    }

    // Every menu line in the iPad's trace measured 145 page points or more, at any zoom. Zoomed in, level strokes of
    // writing 24 to 96 page points long (dashes, a blank after "in", a table rule) passed the 160 on screen and offered it.
    static let menuLinePageMinimum: CGFloat = 100

    private func isMenuLength(_ record: InkGestureStrokeRecord) -> Bool {
        guard let segment = Self.menuLineSegment(handScaled(record)) else { return false }
        return segment.start.distance(to: segment.end) / gestureScale >= Self.menuLinePageMinimum
    }

    // A level line well clear of other ink offers the menu right away; underlines sit too close to their words.
    private func isMenuLine(_ record: InkGestureStrokeRecord, existing: PKDrawing) -> Bool {
        guard isMenuLength(record) else { return false }
        let clearance = record.bounds.insetBy(dx: -8, dy: -32)
        return !hasInk(in: existing, intersecting: clearance)
    }

    private func setRejection(_ rejection: String?) {
        guard rejection == nil || reportsRejections, lastRejection != rejection else { return }
        self.rejection.message = rejection
    }

    private func traceEnclosure(_ evaluation: InkGestureEnclosureEvaluation, pageID: UUID, strokeCount: Int) {
        if let rejection = evaluation.rejection {
            logger.debug("Enclosure (\(strokeCount) stroke) rejected: \(rejection, privacy: .public) gap=\(Int(evaluation.closureGap)) permitted=\(Int(evaluation.permittedGap)) area=\(evaluation.areaRatio)")
            if evaluation.bounds.width >= 30 || evaluation.bounds.height >= 30 {
                setRejection("Loop: \(rejection)")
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

    // MARK: Saving

    // The page as it belongs on disk: `shown` plus the proposal marks hidden while they glow and the strokes lifted for
    // a drag, in their places before the drag. The canvas and undo history keep `shown`; only saves use this.
    func persistableDrawing(for pageID: UUID, shown: PKDrawing) -> PKDrawing {
        var drawing = shown
        if let current = proposal, current.pageID == pageID {
            let hidden = Self.hiddenStrokes(of: current, visible: drawing)
            if !hidden.isEmpty { drawing = Self.merging(hidden, into: drawing, order: current.drawingWithGesture) }
        }
        if let drag, drag.pageID == pageID, !drag.originals.isEmpty {
            drawing = Self.merging(drag.originals, into: drawing, order: drag.pageBefore)
        }
        return drawing
    }

    // Lets go of everything the closing editor handed in, so the editor (its pages, ink and undo steps) can be freed.
    func detachFromEditor() {
        logger.info("Session detached from its editor")
        environment = Environment()
        history.removeAll()
    }

    // MARK: Helpers

    private func hiddenStrokes(of current: InkGestureActiveProposal) -> [PKStroke] {
        Self.hiddenStrokes(of: current, visible: environment.drawing(current.pageID))
    }

    private static func hiddenStrokes(of current: InkGestureActiveProposal, visible drawing: PKDrawing) -> [PKStroke] {
        let visible = Set(drawing.strokes.map(\.id))
        return current.drawingWithGesture.strokes.filter {
            current.proposal.triggerStrokeIDs.contains($0.id) && !visible.contains($0.id)
        }
    }

    // Only ink overlapping `area` can be inside a loop or under a scribble; a full page has thousands of strokes.
    private func strokeRecords(in drawing: PKDrawing, near area: CGRect) -> [InkGestureStrokeRecord] {
        guard !area.isNull else { return [] }
        let reach = area.insetBy(dx: -12, dy: -12)
        return drawing.strokes.compactMap { stroke in
            renderBounds(of: stroke).intersects(reach) ? cachedRecord(stroke) : nil
        }
    }

    // A scratch-out judges how near each pass comes to the ink, so zoomed in it and the ink under it are sampled as
    // finely, for the hand, as at the fit zoom (3 and 8 points); in page points a small letter is a step or two across.
    private var scratchSpacing: CGFloat { 3 / max(gestureScale, 1) }

    // Page points between samples of the ink under a scratch; the canvas's live erase preview uses it too.
    static func scratchInkSpacing(scale: CGFloat) -> CGFloat { scale > 1 ? 8 / scale : 8 }

    private func scratchRecords(in drawing: PKDrawing, near area: CGRect) -> [InkGestureStrokeRecord] {
        let scale = gestureScale
        guard scale > 1, !area.isNull else { return strokeRecords(in: drawing, near: area) }
        let reach = area.insetBy(dx: -12, dy: -12)
        let spacing = Self.scratchInkSpacing(scale: scale)
        return drawing.strokes.compactMap { stroke in
            renderBounds(of: stroke).intersects(reach) ? Self.record(for: stroke, spacing: spacing) : nil
        }
    }

    // Writing appends, so the stroke last written on the page is normally its last; when ink was added, removed or put
    // back since, every stroke's date is read.
    private func newestStroke(in drawing: PKDrawing, written: PKStroke?) -> PKStroke? {
        let strokes = drawing.strokes
        if usesStrokeCaches, let written, strokes.last?.id == written.id { return written }
        return strokes.max { $0.path.creationDate < $1.path.creationDate }
    }

    private func renderBounds(of stroke: PKStroke) -> CGRect {
        usesStrokeCaches ? boundsCache.bounds(of: stroke) : stroke.renderBounds
    }

    private func hasInk(in drawing: PKDrawing, intersecting area: CGRect) -> Bool {
        usesStrokeCaches
            ? boundsCache.containsStroke(in: drawing, intersecting: area)
            : drawing.strokes.contains { $0.renderBounds.intersects(area) }
    }

    // A stroke never changes under its ID (moves and resizes make new strokes), so its record can be kept.
    private func cachedRecord(_ stroke: PKStroke) -> InkGestureStrokeRecord {
        if let cached = recordCache[stroke.id] { return cached }
        if recordCache.count > 20_000 { recordCache.removeAll(keepingCapacity: true) }
        let record = Self.record(for: stroke)
        recordCache[stroke.id] = record
        return record
    }

    private func removing(_ ids: Set<UUID>, from drawing: PKDrawing) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.filter { !ids.contains($0.id) })
    }

}
