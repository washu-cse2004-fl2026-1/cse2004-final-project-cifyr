import OSLog
import PencilKit
import SwiftUI

// Owns the write -> gesture -> glow -> tap loop so it can run without UIKit and be driven by synthetic strokes in tests.
@MainActor
final class InkGestureSession: ObservableObject {
    struct Environment {
        var drawing: (UUID) -> PKDrawing = { _ in PKDrawing() }
        var applyDrawing: (PKDrawing, UUID) -> Void = { _, _ in }
        // Undo and redo: back to `target` from `source`. A shared page puts back only that step's change, keeping
        // strokes the others wrote since; nil applies the target whole.
        var replayDrawing: ((PKDrawing, PKDrawing, UUID) -> Void)?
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
        // The page under a point of another page and where it falls there, so a drag can carry ink across pages.
        var pageUnder: (_ point: CGPoint, _ pageID: UUID) -> (pageID: UUID, point: CGPoint)? = { _, _ in nil }
        // The page shows a PDF page or picture, so an empty loop on it can pick out part of it.
        var hasBackground: (UUID) -> Bool = { _ in false }
        // Reads math the device can't work out from a picture of it; nil when no Anthropic key is saved, so no
        // handwriting leaves the iPad.
        var mathReader: () -> MathRemoteReader? = { nil }
        // The same reader asked for worked steps, for Explain; nil uses `mathReader`.
        var explainingMathReader: () -> MathRemoteReader? = { nil }
        // True when reading ahead of the writer's tap costs nothing (their own Ollama), so the answer is often ready
        // by the time they ask. Claude is only asked after the tap.
        var prefetchesMath: () -> Bool = { false }
        // A second, independent reading must reach the same answer; worth it for a small local model, not for Claude.
        var mathSecondLook: () -> Bool = { false }
        // Called as the writer writes, so a reader on the writer's own Mac can load ahead of the first "=".
        var warmMath: () -> Void = {}
        // The writer's learned hand: answers are written in it, confirmed math readings and plain writing teach it.
        // Nil writes in the stock hand and learns nothing.
        var handwriting: HandwritingStore? = nil
        // What the iPad learns about the writer from their problems and the worked steps they keep or erase; nil
        // learns nothing.
        var learner: LearnerStore? = nil
        // Speech to text for dictation; nil when the device can't listen.
        var makeDictation: () -> DictationListening? = { nil }
        // The page's extent in page points, so dictated lines wrap before its edge and stop at its foot.
        var pageBounds: (UUID) -> CGRect? = { _ in nil }
        // The sheet's edges, which written steps stay inside; nil on an endless canvas.
        var sheetBounds: (UUID) -> CGRect? = { _ in nil }
        // Asks the writer for a photo for the area (page points); the editor answers with finishImagePick.
        var pickImage: (UUID, CGRect) -> Void = { _, _ in }
        var openPageEditor: () -> Void = {}
        // A circled "help": the list of every command and gesture (InkCommandGuide).
        var showCommands: () -> Void = {}
        // A circled "rename": nil asks for the new name, a name renames the notebook to it.
        var renameNotebook: (String?) -> Void = { _ in }
        // The open notebook's name, so a rename can be undone.
        var notebookName: () -> String? = { nil }
        // A circled "new notebook": makes one and opens it.
        var newNotebook: () -> Void = {}
    }

    // A circled "image" waiting on the photo picker: the page as it was with the word, and without it.
    struct ImagePick {
        let pageID: UUID
        let area: CGRect
        let before: PKDrawing
        let after: PKDrawing
    }

    // A circled "text" waiting on the keyboard: where the typed words go, at the word's size and in its ink.
    struct TypingRequest {
        let pageID: UUID
        let area: CGRect
        let xHeight: CGFloat
        let ink: PKInk
        let width: CGFloat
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
        let id = UUID()
        let pageID: UUID
        let equals: CGRect
        let triggers: Set<UUID>
        // Sums the device reads itself, when they cover the whole problem.
        let local: InkMath.Expression?
        let region: MathRegion.Region?
        var reader: MathRemoteReader?
        let xHeight: CGFloat
        let bounds: CGRect
        var proposalID: UUID?
        var requested = false
        var localTried = false
        // A failure found ahead of the tap is tried once more when the writer asks, rather than shown stale.
        var retriedOnTap = false
        var task: Task<Void, Never>?
        var outcome: MathOutcome?
        // Asked with Explain: the reader is asked for the steps too, and they're shown and written with the answer.
        var explains = false
        // Whether the outcome came from a read asked for steps, so an Explain after a plain read asks again.
        var solvedExplaining = false
    }

    enum MathOutcome {
        // `hand` is the hand the answer was laid out in, so preview and ink match; `problemIDs` are the strokes it
        // answers, which must still be on the page when it's written.
        // `work` is the worked steps shown and written with it, for a writer still learning what the problem takes.
        case answer(lines: [String], origin: CGPoint, xHeight: CGFloat, problem: String?, lesson: MathLesson? = nil,
                    hand: HandwritingHand? = nil, problemIDs: Set<UUID> = [], work: MathWorkLayout? = nil)
        // nil: nothing worth saying (prose before an "=", a cancelled read).
        case noAnswer(status: String?)
    }

    typealias MathRemoteReader = @Sendable (Data, MathHint) async throws -> MathReading

    // Smaller loops on a PDF are circled answers and letters, not areas to capture.
    static let areaSelectionMinimum: CGFloat = 80

    static let inkPasteboardType = "com.cadenwarren.etch.ink"

    @Published var dictation: DictationState?
    @Published var typing: TypingRequest?
    var dictationListener: DictationListening?
    var dictationInk: (ink: PKInk, width: CGFloat)?
    // The iPhone: finger ink is only ink (no glyphs read), and a tap on writing picks up its line to drag.
    var plainInk = false
    var selectsWritingOnTap = false
    // The iPhone: one finger writes and taps, so a tap also leaves a dot of ink. Where it's taken as a tap (an offer,
    // the menu or a selection waiting, or a tap just handled) the dot is removed instead of kept as writing.
    var fingerIsPen = false
    var lastFingerTap: (pageID: UUID?, point: CGPoint, at: TimeInterval)?
    // Text typed on this page while it's open, as written, so a tap on any of it picks up the whole block.
    var typedBlocks: [UUID: [TypedBlock]] = [:] {
        didSet { if selection != nil { refreshSelectionBar() } }
    }

    @Published var proposal: InkGestureActiveProposal? {
        didSet {
            refreshPendingSelection()
            Self.logProposal(proposal, was: oldValue)
        }
    }
    // A loop around plain ink already acts selected: a finger can drag it or use its buttons; the Pencil writes past it.
    var pendingSelection: InkGestureSelection? {
        didSet { refreshSelectionBar() }
    }
    var pendingSelectionKey: PendingSelectionKey?
    var selectionBar = SelectionBar()
    // Kept apart from the published state so a drag redraws only the overlay, not the whole editor, every frame.
    let dragState = SelectionDragState()
    // The clean shape whose handles the Pencil can drag, and the shape a drag would leave; only the overlay watches it.
    let shapeEdit = ShapeEditState()
    @Published var selection: InkGestureSelection? {
        didSet {
            if oldValue != selection {
                refreshSelectedShapeEdit()
                Self.logSelection(selection, was: oldValue)
            }
            refreshSelectionBar()
        }
    }
    // Kept apart from the published state: a rejected loop re-renders only the diagnostics note and tour hint watcher.
    let rejection = GestureRejectionState()
    var lastRejection: String? { rejection.message }
    // Only the tour's hints and the diagnostics overlay read rejections; publishing one per stroke otherwise would
    // re-render them for nothing.
    var reportsRejections = true {
        didSet { if !reportsRejections { setRejection(nil) } }
    }
    @Published var menu: InkMenuState? {
        didSet {
            if (oldValue == nil) != (menu == nil) {
                EventLog.shared.record("ui.menu", ["open": menu != nil, "anchor": menu.map { EventLog.rect($0.anchor) } ?? [], "beside": menu?.beside ?? false])
            }
        }
    }

    // What the dashed offer said and when it changed: a new one, a new label ("Reading…" to "Tap for red"), a stage
    // ("Working it out…", the answer shown), or gone.
    static func logProposal(_ now: InkGestureActiveProposal?, was: InkGestureActiveProposal?) {
        guard EventLog.shared.isEnabled else { return }
        guard let now else {
            if let was { EventLog.shared.record("ui.proposal.gone", ["id": was.proposal.id.uuidString, "label": was.label]) }
            return
        }
        let isNew = now.proposal.id != was?.proposal.id
        guard isNew || now.label != was?.label || now.mathStage != was?.mathStage || now.isReading != was?.isReading
            || now.showsMathAsk != was?.showsMathAsk else { return }
        var event: [String: Any] = [
            "id": now.proposal.id.uuidString, "kind": now.proposal.kind.logName.prefix(300).description, "label": now.label,
            "stage": now.mathStage.map { String(describing: $0) } ?? "", "reading": now.isReading, "page": now.pageID.uuidString,
            "bounds": EventLog.rect(now.proposal.bounds), "text": now.recognizedText ?? "", "ghost": !now.ghost.isEmpty,
            "asks": now.showsMathAsk,
        ]
        // The strokes don't change under a proposal's id; its later updates name only what did.
        if isNew {
            event["triggers"] = now.proposal.triggerStrokeIDs.map(\.uuidString)
            event["selected"] = now.selectedStrokeIDs.map(\.uuidString)
        }
        EventLog.shared.record("ui.proposal", event)
    }

    static func logSelection(_ now: InkGestureSelection?, was: InkGestureSelection?) {
        guard EventLog.shared.isEnabled else { return }
        guard let now else { return EventLog.shared.record("ui.selection", ["cleared": true]) }
        var event: [String: Any] = [
            "page": now.pageID.uuidString, "count": now.strokeIDs.count, "images": now.imageIDs.map(\.uuidString),
            "bounds": EventLog.rect(now.bounds), "text": now.recognizedText ?? "",
        ]
        // The ids go only when they changed; a new outline, frame or reading keeps them.
        if now.strokeIDs != was?.strokeIDs { event["strokes"] = now.strokeIDs.map(\.uuidString) }
        EventLog.shared.record("ui.selection", event)
    }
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
    // Short, since the writer waits on it, and the next stroke withdraws a mistaken offer.
    var menuLineWindow: Duration = .milliseconds(180)
    var recognitionWait: Duration = .milliseconds(1_500)
    // Room to draw the second half of a circle-and-line control; measured pairs on the iPad were up to 1 s apart.
    var controlPairWindow: Duration = .milliseconds(1_300)
    var slowRecognitionLabelDelay: Duration = .milliseconds(900)
    let trace: InkGestureTrace

    let recognizer: any InkGestureTextRecognizing
    let logger = Logger(subsystem: "com.cadenwarren.etch", category: "gesture")
    private var deferred: DeferredInteraction? {
        didSet { if pendingInk.isPending != (deferred != nil) { pendingInk.isPending = deferred != nil } }
    }
    // A stroke held back for a moment in case it's half of a gesture; undo can still take it back. Many plain strokes
    // are held, so only the island's Undo watches this, not the whole editor.
    let pendingInk = PendingInkState()
    var hasPendingInk: Bool { pendingInk.isPending }
    private var deferredFlushTask: Task<Void, Never>?
    var recognitionTask: Task<Void, Never>?
    // The loop whose handwriting is being read; cleared when the read ends, however it ends.
    var readingProposalID: UUID?
    // The waiting loop a finger came down on; it's dragged only once the finger clearly moves.
    var grabbedProposalID: UUID?
    var lastToggleAt: TimeInterval = -.infinity
    private var suppressTapMarksUntil: TimeInterval = -.infinity
    var lastEraserTap: (time: TimeInterval, began: TimeInterval, location: CGPoint, page: EraserTapPage?)?
    var recentErasures: [(time: TimeInterval, pageID: UUID, before: PKDrawing, after: PKDrawing, entry: UUID?)] = []
    var revertErasuresUntil: TimeInterval = -.infinity
    // A long line drawn near writing doesn't show a proposal, but a finger tap on it soon after still opens the menu.
    private var recentLine: (pageID: UUID, strokeID: UUID, start: CGPoint, end: CGPoint, time: TimeInterval, entry: UUID?)?
    var strokeSerial: UInt64 = 0
    struct WritingRun {
        var pageID: UUID?
        var strokeIDs: [UUID] = []
        var lastAt: TimeInterval = -.infinity
    }
    var writingRun = WritingRun()
    var readAheadTask: Task<Void, Never>?
    // The "=" being offered and the work behind it; the offer itself waits for the writer to pause.
    var mathJob: MathJob?
    var mathOfferTask: Task<Void, Never>?
    // The "=" whose offer waits on mathOfferTask, so a tap on it during the pause offers it at once.
    var pendingEquals: MathJob?
    // The "=" found in the last selection asked about, by stroke IDs: the overlay asks on every redraw.
    var circledEqualsMemo: (ids: Set<UUID>, bars: (InkGestureStrokeRecord, InkGestureStrokeRecord)?)?
    // The problem behind the answer on offer; writing the answer confirms the reading, so it becomes handwriting
    // samples then.
    var handwritingLesson: (proposalID: UUID, lesson: MathLesson)?
    // Worked steps written lately, watched to learn whether the writer keeps or erases them (reviewLearnerWork).
    var learnerWatch: [LearnerWatchEntry] = []
    var committingStroke = false
    var scratchMemo: (id: UUID, spacing: CGFloat, scale: CGFloat, points: [CGPoint], shape: InkShapeRecognizer.Scratch?)?
    // How long the "=" waits for a pause before offering to solve; writing on withdraws the offer, so it's kept short.
    var remoteMathPause: Duration = .milliseconds(300)
    // The longest "Working it out…" lasts: a first read, rereads and second looks each wait on the reader, and a slow
    // local model could otherwise keep it going for many minutes.
    var mathSolveDeadline: Duration = .seconds(120)
    var drag: SelectionDrag?
    var handleDrag: HandleDrag?
    var shapeEditExpiry: Task<Void, Never>?
    // How long a freshly snapped shape keeps its handles; once anything else is written they go at once.
    var shapeEditWindow: Duration = .seconds(5)
    private var recordCache: [UUID: InkGestureStrokeRecord] = [:]
    private var boundsCache = StrokeBoundsCache()
    // The stroke each page was last written with, so an "=" finds the stroke before it without reading every date.
    private var lastWritten: [UUID: PKStroke] = [:]

    // The point width the writer's pen ink actually comes out at. PencilKit records a stroke thinner than the tool's
    // width (about 3.3 points with the pen set to 6), so ink Etch writes at the setting looked twice as heavy as theirs
    // (reported 2026-11-24). This page's last pen stroke first, then any page's; nil before anything is written.
    func writtenWidth(on pageID: UUID) -> CGFloat? {
        let pen = DrawingToolConfiguration.penInk
        let stroke = lastWritten[pageID].flatMap { $0.ink.inkType == pen ? $0 : nil }
            ?? lastWritten.values.first { $0.ink.inkType == pen }
        return stroke.flatMap { Self.typicalWidth(of: [$0]) }
    }
    // Off only in tests, which run every cached path against the plain one it replaces.
    var usesStrokeCaches = true
    var pendingImagePick: ImagePick?

    // A move or resize in progress. The selected strokes leave the page while a picture of them follows the finger;
    // they come back once, transformed, against the page as it is then, so ink written mid-drag survives and a drag the
    // system cancels (no end event) can't later put back an old page.
    struct SelectionDrag {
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
    struct HandleDrag {
        let target: InkShapeEditTarget
        let handle: Int
        let original: PKStroke
        let fill: (stroke: PKStroke, ink: InkNamedColor)?
        let pageBefore: PKDrawing
        var shape: InkShape
        var magnetized = false
    }

    struct DeferredInteraction {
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
        strokeCommitted(NotebookStrokeCommit(pageID: pageID, before: before, after: after), penHold: penHold)
    }

    // The editor works out the commit once and hands the same one to the event log.
    func strokeCommitted(_ written: NotebookStrokeCommit, penHold: TimeInterval = 0) {
        var commit = written
        let pageID = commit.pageID
        // Writing takes over from speaking; what was already heard stays on the page. Stopping writes the phrase still
        // being said, which this commit's drawings then carry, or undoing the stroke would take the phrase with it.
        if isDictating {
            stopDictation(reason: nil)
            let known = Set(commit.after.strokes.map(\.id))
            let phrase = environment.drawing(pageID).strokes.filter { !known.contains($0.id) }
            if !phrase.isEmpty {
                commit = NotebookStrokeCommit(pageID: pageID, before: PKDrawing(strokes: commit.before.strokes + phrase),
                                              after: PKDrawing(strokes: commit.after.strokes + phrase))
            }
        }
        let (before, after) = (commit.before, commit.after)
        captureUnderlineNote(commit)
        guard !history.isReplaying else { return }
        #if DEBUG
        let commitStarted = ContinuousClock.now
        defer {
            let took = ContinuousClock.now - commitStarted
            if took > .milliseconds(8) { print("ETCH-PERF slow commit on \(before.strokes.count) strokes took \(took)") }
        }
        #endif
        guard commit.changesStrokes else { return }
        if !plainInk { noteWritingRun(commit) }
        // Once, after whatever this stroke does to the page; undo steps recorded meanwhile leave it to this.
        committingStroke = true
        defer {
            committingStroke = false
            reviewLearnerWork()
        }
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
        let (zoom, scale) = (environment.zoomScale(), gestureScale)
        trace.log("stroke", pageID: pageID, fields: [
            "added": "\(records.count)",
            "removed": "\(commit.removedStrokeIDs.count)",
            "tool": tools.tool.rawValue
        ], strokes: records, later: { ["zoom": String(format: "%.3f", zoom), "gestureScale": String(format: "%.2f", scale)] })
        if !records.isEmpty { environment.warmMath() }

        if fingerIsPen, records.count == 1, let record = records.first, isTapMark(record), fingerTapOwns(record, pageID: pageID) {
            logger.debug("A finger tap's dot at \(Self.describe(record.bounds), privacy: .public) is the tap, not ink")
            environment.applyDrawing(removing([record.id], from: after), pageID)
            return
        }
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
            dismissProposal(reason: "new stroke", hidden: hidden)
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
        if plainInk {
            logger.debug("Plain ink on page \(pageID.uuidString, privacy: .public): +\(commit.addedStrokes.count) -\(commit.removedStrokeIDs.count), no gestures read")
            if commit.addedStrokes.isEmpty {
                recordErasure(commit)
            } else {
                recordDrawingChange(pageID: pageID, before: commit.before, after: commit.after, name: "Write", changed: true)
            }
            return
        }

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
        // A fingertip's letters aren't the writer's hand; the iPad's Pencil samples teach every device's.
        if tools.tool == .pen, !fingerIsPen { environment.handwriting?.observe(commit.addedStrokes, pageID: pageID) }
        processSingleInteraction(commit, records: records)
        if records.count == 1, let record = records.first {
            checkForEquation(record, pageID: pageID, before: commit.before, written: previouslyWritten)
        }
    }

    // A stroke drawn onto a waiting proposal can turn it into a bigger gesture: a line through a circled word makes the
    // circle a tool dial, and a third bar after "||" steps back through the colors instead of forward.
    private func extendProposal(_ current: InkGestureActiveProposal, hidden: [PKStroke], with record: InkGestureStrokeRecord, after: PKDrawing) -> Bool {
        let triggers = current.drawingWithGesture.strokes.filter { current.proposal.triggerStrokeIDs.contains($0.id) }
        // Only a stroke that extends the proposal needs the page with its marks back in it.
        var combined: PKDrawing { Self.merging(hidden, into: after, order: current.drawingWithGesture) }
        if triggers.count == 1, let loop = triggers.first,
           let control = InkShapeRecognizer.circleControl(loop: handScaled(Self.finePoints(of: loop)), line: handScaled(record.points)) {
            logger.info("Line drawn through a waiting loop makes it a tool dial: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: [cachedRecord(loop), record], pageID: current.pageID, before: current.beforeGesture, after: combined)
            return true
        }
        // The menu line offers itself quickly, so a dial drawn line first gets its circle while the menu waits.
        if current.proposal.kind == .semantic(.menu), triggers.count == 1, let line = triggers.first,
           let control = InkShapeRecognizer.circleControl(loop: handScaled(record.points), line: handScaled(cachedRecord(line).points)) {
            logger.info("Circle drawn over the waiting menu line makes it a tool dial: \(String(describing: control), privacy: .public)")
            proposeControl(control, records: [cachedRecord(line), record], pageID: current.pageID, before: current.beforeGesture, after: combined)
            return true
        }
        if current.proposal.kind == .cycleColor,
           let lastBar = triggers.map(cachedRecord).max(by: { $0.bounds.midX < $1.bounds.midX }),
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
        if tools.tool == .pen, scratchOut(stroke, held: true, commit: commit, reason: "Held scribble") { return true }
        // Zoomed out or at the tuned zoom these are the scratch check's own samples, already classified.
        let (points, scratch) = scratchCheck(of: stroke, spacing: 3)
        if scratch?.scribble == true {
            // A cursive word that ends in a pause scribbles too, so only a tight scratch over empty paper erases itself.
            guard tools.tool == .pen, scratch?.isSelfErasing == true else {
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
        if Self.isWritingSized(renderBounds(of: stroke), beside: commit.before, bounds: renderBounds(of:)) {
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
        // The commit went through as ordinary ink: the stroke last written, unless a proposal took it off the page (then
        // the page's newest stroke is an older shape that must not get handles).
        guard let written = lastWritten[pageID], let stroke = environment.drawing(pageID).strokes.last(where: { $0.id == written.id }),
              let shape = Self.cleanShape(of: stroke) else {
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

    // Whether a finger's tap mark is the tap, either about to be handled (something waits for a tap) or just handled.
    func fingerTapOwns(_ record: InkGestureStrokeRecord, pageID: UUID) -> Bool {
        if proposal != nil || menu != nil || selection != nil { return true }
        // A tap on an "=" still in its pause is that tap whichever lands first, the tap or its dot.
        if pendingEquals(at: CGPoint(x: record.bounds.midX, y: record.bounds.midY), pageID: pageID) != nil { return true }
        guard let last = lastFingerTap, environment.now() - last.at < 0.6, last.pageID == pageID else { return false }
        let reach = 30 / max(environment.zoomScale(), 0.1)
        return hypot(record.bounds.midX - last.point.x, record.bounds.midY - last.point.y) <= reach
    }

    func fingerTap(pageID: UUID?, point: CGPoint) async {
        if fingerIsPen {
            // The tap is also a dot of ink. With nothing waiting for a tap it's only a dot: an i's dot, a period, the
            // second dot of a colon. Remembered as a tap, the dot was taken off the page (and could untick a box or
            // pick up a drawn shape nearby), so writing on the phone lost its dots (found in review, 2026-11-23).
            guard isDictating || menu != nil || selection != nil || proposal != nil
                    || pendingEquals(at: point, pageID: pageID) != nil else { return }
            lastFingerTap = (pageID, point, environment.now())
        }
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
            if let job = pendingEquals(at: point, pageID: pageID) {
                offerEqualsNow(job)
                return
            }
            if let pageID, uncheck(at: point, pageID: pageID, padding: padding) { return }
            if openMenuFromRecentLine(pageID: pageID, point: point, padding: padding) { return }
            if selectsWritingOnTap, let pageID, selectWriting(at: point, pageID: pageID, tolerance: padding * 0.6) { return }
            if let pageID { selectObject(at: point, pageID: pageID, tolerance: padding * 0.6) }
            return
        }
        // The faint answer stands right of the "=", outside the problem's bounds: tapping it writes it (on the iPad a
        // tap there dismissed "78" and the writer asked again).
        let answerArea = current.ghost.joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        guard pageID == current.pageID,
              current.proposal.acceptsFingerTap(at: point, padding: padding)
                || (!answerArea.isNull && answerArea.insetBy(dx: -padding, dy: -padding).contains(point)) else {
            logger.info("Finger tap at \(Self.describe(point), privacy: .public) missed proposal \(Self.describe(current.proposal.bounds), privacy: .public); keeping marks as ink")
            dismissProposal(reason: "tap outside")
            return
        }
        if current.mathStage == .offered, !current.showsMathAsk {
            showMathAsk()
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
            let bounds = renderBounds(of: stroke)
            guard max(bounds.width, bounds.height) >= Self.objectSize,
                  bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return nil }
            let points = Self.finePoints(of: stroke)
            let onLine = zip(points, points.dropFirst()).contains { point.distance(toSegment: $0.0, $0.1) <= tolerance }
            let gap = points.first.flatMap { first in points.last.map { first.distance(to: $0) } } ?? .infinity
            let closed = points.count > 8 && gap <= max(24, min(bounds.width, bounds.height) * 0.3)
            guard onLine || (closed && points.encloses(point)) else { return nil }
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
        selection = Self.selection(of: [hit.stroke.id], in: drawing, pageID: pageID, bounds: renderBounds(of:))
        environment.feedback()
        reach(.selected)
    }

    // `explains` is the offer's slide up onto Explain: the answer comes with its steps.
    func confirmProposal(explains: Bool = false) async {
        guard var current = proposal else { return }
        if case .writeAnswer = current.proposal.kind, let stage = current.mathStage, stage != .ready {
            switch stage {
            case .offered:
                logger.info("Tap asks for the answer to the =")
                requestMath(current, explains: explains)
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
        trace.log("confirm", pageID: current.pageID, fields: ["kind": current.proposal.kind.logName])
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
            let ink = equals?.ink ?? PKInk(DrawingToolConfiguration.penInk, color: tools.color)
            let width = equals.flatMap { Self.typicalWidth(of: [$0]) } ?? writtenWidth(on: current.pageID) ?? CGFloat(tools.penWidth)
            // The hand the preview was drawn in, so the ink lands exactly where and how it was shown.
            let hand = current.mathStage == nil ? environment.handwriting?.hand : current.mathHand
            let strokes = MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: xHeight, ink: ink, width: width, hand: hand)
            // The rule names in the same ink, lighter, so the steps read first.
            let noteInk = PKInk(ink.inkType, color: ink.color.withAlphaComponent(0.55))
            let work = current.mathWork?.strokes(ink: ink, noteInk: noteInk, width: width, hand: hand) ?? []
            let updated = PKDrawing(strokes: drawing.strokes + strokes + work.flatMap(\.strokes))
            environment.applyDrawing(updated, current.pageID)
            recordDrawingChange(pageID: current.pageID, before: drawing, after: updated, name: "Write answer")
            logger.info("Wrote the answer \(lines.joined(separator: " | "), privacy: .public) as \(strokes.count) strokes\(work.isEmpty ? "" : " with \(work.count) steps", privacy: .public)")
            if let layout = current.mathWork, !work.isEmpty { watchWork(work, layout: layout, answer: strokes, pageID: current.pageID) }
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

    // `hidden` is the proposal's marks off the page, when the caller has already looked them up.
    func dismissProposal(reason: String, hidden known: [PKStroke]? = nil) {
        guard let current = proposal else { return }
        logger.info("Proposal \(String(describing: current.proposal.kind), privacy: .public) kept as ink: \(reason, privacy: .public)")
        trace.log("dismiss", pageID: current.pageID, fields: ["reason": reason, "kind": current.proposal.kind.logName])
        let hidden = known ?? hiddenStrokes(of: current)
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

    // MARK: Shared plumbing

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
    func dissolve(_ ids: Set<UUID>, of proposal: InkGestureActiveProposal) {
        let accent = UIColor(EtchTheme.accent)
        let strokes = proposal.drawingWithGesture.strokes.compactMap { stroke -> PKStroke? in
            guard ids.contains(stroke.id) else { return nil }
            guard proposal.proposal.triggerStrokeIDs.contains(stroke.id) else { return stroke }
            return PKStroke(ink: PKInk(.pen, color: accent), path: stroke.path, transform: stroke.transform, mask: stroke.mask)
        }
        environment.dissolveInk(strokes, proposal.pageID)
    }

    func reach(_ milestone: InkGestureMilestone) {
        self.milestone = InkGestureMilestoneEvent(milestone: milestone)
    }

    // MARK: Reading ahead

    // Strokes written in one go on one page; a pause of over a second starts a new run.
    static let writingRunGap: TimeInterval = 1.2
    static let readAheadPause: Duration = .milliseconds(220)
    static let readAheadStrokeLimit = 12

    func noteWritingRun(_ commit: NotebookStrokeCommit) {
        let now = environment.now()
        if writingRun.pageID != commit.pageID || now - writingRun.lastAt > Self.writingRunGap { writingRun = WritingRun(pageID: commit.pageID) }
        writingRun.lastAt = now
        let removed = Set(commit.removedStrokeIDs)
        writingRun.strokeIDs.removeAll { removed.contains($0) }
        writingRun.strokeIDs += commit.addedStrokes.map(\.id)
        readAheadTask?.cancel()
        let run = writingRun
        guard (1...Self.readAheadStrokeLimit).contains(run.strokeIDs.count) else { return }
        let recognizer = recognizer
        readAheadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.readAheadPause)
            guard let self, !Task.isCancelled else { return }
            // The last stroke was a gesture: the run ends with it, so the next words read on their own.
            if self.proposal != nil || self.selection != nil {
                self.writingRun = WritingRun()
                return
            }
            guard !self.environment.isInkInFlight(), self.writingRun.strokeIDs == run.strokeIDs else { return }
            guard let pageID = run.pageID else { return }
            let drawing = self.environment.drawing(pageID)
            let ids = Set(run.strokeIDs)
            guard drawing.strokes.contains(where: { ids.contains($0.id) }) else { return }
            await recognizer.readAhead(drawing: drawing, strokeIDs: ids, vocabulary: InkGestureSemanticParser.searchVocabulary) {
                InkGestureSemanticParser.parse($0) != nil
            }
        }
    }

    func recordStateChange(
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
            if inkChanged { self?.replay(to: before, from: after, on: pageID) }
        } redo: { [weak self] in
            apply(false)
            if inkChanged { self?.replay(to: after, from: before, on: pageID) }
        }
    }

    @discardableResult
    func recordDrawingChange(pageID: UUID, before: PKDrawing, after: PKDrawing, name: String, changed: Bool = false) -> UUID? {
        // PKDrawing equality is not by content, so rebuilt drawings with the same strokes would add a step undo can't show.
        // A commit that added or removed strokes has already shown the change, and reading both pages' strokes isn't free.
        guard (changed && usesStrokeCaches) || !before.hasSameStrokes(as: after) else { return nil }
        defer { if !committingStroke { reviewLearnerWork() } }
        return history.record(name: name) { [weak self] in
            self?.replay(to: before, from: after, on: pageID)
        } redo: { [weak self] in
            self?.replay(to: after, from: before, on: pageID)
        }
    }

    func replay(to target: PKDrawing, from source: PKDrawing, on pageID: UUID) {
        if let replayDrawing = environment.replayDrawing {
            replayDrawing(target, source, pageID)
        } else {
            environment.applyDrawing(target, pageID)
        }
    }

    // The zoom the hand-gesture sizes (taps, bars, lines, dials, scribbles, the resting tip) were tuned at: a whole page
    // on an iPad Air in portrait.
    static let tunedZoom: CGFloat = 0.5

    // Zoomed in, the same movement of the hand covers fewer page points; this scales them back to the tuned zoom.
    static func gestureScale(forZoom zoom: CGFloat) -> CGFloat {
        min(max(zoom / tunedZoom, 0.1), 8)
    }

    var gestureScale: CGFloat {
        let scale = environment.gestureScale()
        return scale.isFinite && scale > 0 ? scale : 1
    }

    // The stroke as it would measure at the tuned zoom, for classifiers that judge the hand's movement. Ink around it
    // (what a loop encloses, what a scribble covers) stays in page points.
    func handScaled(_ points: [CGPoint]) -> [CGPoint] {
        let scale = gestureScale
        return scale == 1 ? points : points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
    }

    func handScaled(_ record: InkGestureStrokeRecord) -> InkGestureStrokeRecord {
        gestureScale == 1 ? record : InkGestureStrokeRecord(id: record.id, points: handScaled(record.points), beganAt: record.beganAt, endedAt: record.endedAt)
    }

    // Ellipses ("...") space their dots wider than this, so they never read as three taps on one spot. Measured on
    // screen: zoomed in, ten page points would take in dots written a normal distance apart.
    static let tripleTapRadius: CGFloat = 10

    var tripleTapRadius: CGFloat {
        min(Self.tripleTapRadius, 8 / max(environment.zoomScale(), 0.1))
    }

    func deferInteraction(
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
            // Checked often: every check's wait is added to the gesture's.
            while !Task.isCancelled, self?.environment.isInkInFlight() == true {
                try? await Task.sleep(for: .milliseconds(25))
            }
            guard !Task.isCancelled, let self, self.deferred?.id == interaction.id else { return }
            self.flushDeferred()
        }
    }

    // `hasContent`: ink near the stroke, looked for only when an open arc depends on it.
    func deferredKind(for record: InkGestureStrokeRecord, enclosureRejection: String?, hasContent: @autoclosure () -> Bool) -> DeferredInteraction.Kind? {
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
        if enclosureRejection?.hasPrefix("loop open") == true || enclosureRejection?.hasPrefix("does not wrap") == true,
           min(bounds.width, bounds.height) >= 30,
           record.pathLength >= (bounds.width + bounds.height) * 0.7,
           InkShapeRecognizer.straightLine(record.points, minimumLength: 30) == nil, hasContent() {
            return .openArc
        }
        if Self.couldBeControlPart(hand) {
            return .controlPart
        }
        return nil
    }

    // A Pencil tip tap is nearly a point; anything larger is a short handwriting stroke such as the stem of an "r".
    // Measured on an iPad Air: deliberate tip taps are 0-7 pt marks lasting under 0.1 s.
    func isTapMark(_ record: InkGestureStrokeRecord) -> Bool {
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

    func setRejection(_ rejection: String?) {
        guard rejection == nil || reportsRejections, lastRejection != rejection else { return }
        self.rejection.message = rejection
    }

    func traceEnclosure(_ evaluation: InkGestureEnclosureEvaluation, pageID: UUID, strokeCount: Int) {
        if let rejection = evaluation.rejection {
            logger.debug("Enclosure (\(strokeCount) stroke) rejected: \(rejection, privacy: .public) gap=\(Int(evaluation.closureGap)) permitted=\(Int(evaluation.permittedGap)) area=\(evaluation.areaRatio)")
            if evaluation.bounds.width >= 30 || evaluation.bounds.height >= 30 {
                setRejection("Loop: \(rejection)")
            }
        } else {
            logger.info("Enclosure (\(strokeCount) stroke) matched \(evaluation.match?.selectedStrokeIDs.count ?? 0) strokes, gap=\(Int(evaluation.closureGap))")
        }
        trace.log("enclosure", pageID: pageID, later: {
            // The ink most inside the loop is what decides it; a loop over a dense page has a ratio per stroke near it.
            let ratios = evaluation.containedRatios.values.sorted(by: >)
            return [
                "strokes": "\(strokeCount)",
                "rejection": evaluation.rejection ?? "",
                "gap": "\(Int(evaluation.closureGap))",
                "permittedGap": "\(Int(evaluation.permittedGap))",
                "areaRatio": String(format: "%.2f", evaluation.areaRatio),
                "selected": "\(evaluation.match?.selectedStrokeIDs.count ?? 0)",
                "ratios": ratios.prefix(Self.tracedRatioLimit).reversed().map { String(format: "%.2f", $0) }.joined(separator: ","),
                "ratioCount": "\(ratios.count)",
            ]
        })
    }

    nonisolated static let tracedRatioLimit = 24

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
        // A shape being reshaped is off the page until the Pencil lifts; a save meanwhile keeps it as it was.
        if let handleDrag, handleDrag.target.pageID == pageID {
            let originals = [handleDrag.original] + (handleDrag.fill.map { [$0.stroke] } ?? [])
            drawing = Self.merging(originals, into: drawing, order: handleDrag.pageBefore)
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
        guard current.hidesTriggers else { return [] }
        let visible = Set(drawing.strokes.map(\.id))
        return current.drawingWithGesture.strokes.filter {
            current.proposal.triggerStrokeIDs.contains($0.id) && !visible.contains($0.id)
        }
    }

    // Only ink overlapping `area` can be inside a loop or under a scribble; a full page has thousands of strokes.
    func strokeRecords(in drawing: PKDrawing, near area: CGRect) -> [InkGestureStrokeRecord] {
        guard !area.isNull else { return [] }
        let reach = area.insetBy(dx: -12, dy: -12)
        return drawing.strokes.compactMap { stroke in
            renderBounds(of: stroke).intersects(reach) ? cachedRecord(stroke) : nil
        }
    }

    // Whether strokeRecords(in:near:) would find any ink, without building a record of it.
    func hasStrokes(in drawing: PKDrawing, near area: CGRect) -> Bool {
        !area.isNull && hasInk(in: drawing, intersecting: area.insetBy(dx: -12, dy: -12))
    }

    // A scratch-out judges how near each pass comes to the ink, so zoomed in it and the ink under it are sampled as
    // finely, for the hand, as at the fit zoom (3 and 8 points); in page points a small letter is a step or two across.
    var scratchSpacing: CGFloat { 3 / max(gestureScale, 1) }

    // Page points between samples of the ink under a scratch; the canvas's live erase preview uses it too.
    static func scratchInkSpacing(scale: CGFloat) -> CGFloat { scale > 1 ? 8 / scale : 8 }

    func scratchRecords(in drawing: PKDrawing, near area: CGRect) -> [InkGestureStrokeRecord] {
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
    func newestStroke(in drawing: PKDrawing, written: PKStroke?) -> PKStroke? {
        let strokes = drawing.strokes
        if usesStrokeCaches, let written, strokes.last?.id == written.id { return written }
        return strokes.max { $0.path.creationDate < $1.path.creationDate }
    }

    func renderBounds(of stroke: PKStroke) -> CGRect {
        usesStrokeCaches ? boundsCache.bounds(of: stroke) : stroke.renderBounds
    }

    func renderBounds(of strokes: some Sequence<PKStroke>) -> CGRect {
        strokes.reduce(CGRect.null) { $0.union(renderBounds(of: $1)) }
    }

    func hasInk(in drawing: PKDrawing, intersecting area: CGRect) -> Bool {
        usesStrokeCaches
            ? boundsCache.containsStroke(in: drawing, intersecting: area)
            : drawing.strokes.contains { $0.renderBounds.intersects(area) }
    }

    // A stroke never changes under its ID (moves and resizes make new strokes), so its record can be kept.
    func cachedRecord(_ stroke: PKStroke) -> InkGestureStrokeRecord {
        if let cached = recordCache[stroke.id] { return cached }
        if recordCache.count > 20_000 { recordCache.removeAll(keepingCapacity: true) }
        let record = Self.record(for: stroke)
        recordCache[stroke.id] = record
        return record
    }

    func removing(_ ids: Set<UUID>, from drawing: PKDrawing) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.filter { !ids.contains($0.id) })
    }
}
