import Combine
import PencilKit
import Testing
@testable import Etch

// Drives the full write -> loop -> glow -> finger tap loop with synthesized Pencil strokes and the real PencilKit recognizer.
@MainActor
struct InkGestureSessionTests {
    // Found in review (2026-11-23), the same as circled math: a circled command word couldn't be dragged, only used up.
    @Test func aCircledCommandWordCanStillBeDraggedAway() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "red", delay: .milliseconds(5)))
        let word = await harness.writeAndCircleAt("red")
        guard case .semantic = harness.session.proposal?.proposal.kind else {
            Issue.record("expected the command, got \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        #expect(harness.session.pendingSelection?.strokeIDs == Set(word.map(\.id)), "a finger can take the word")
        harness.session.grabPendingSelection()
        #expect(harness.session.adoptGrabbedSelection(draggedBy: 40))
        harness.session.moveSelection(by: CGPoint(x: 0, y: 200), finished: true)
        #expect(harness.drawing.strokes.count == word.count, "moved, not used up, and the loop is gone")
        #expect(abs(PKDrawing(strokes: harness.drawing.strokes).bounds.minY - (InkGestureSynthesizer.bounds(of: word).minY + 200)) < 4)
        #expect(harness.session.proposal == nil)
    }

    @Test(arguments: [0, 1, 2])
    func circledColorWordTurnsIntoAButtonThatSetsTheColor(styleIndex: Int) async throws {
        let harness = GestureHarness()
        let proposal = await harness.writeAndCircle("red", style: InkGestureSynthesizer.Style.all[styleIndex])

        #expect(
            proposal?.proposal.kind == .semantic(.color(.red)),
            "recognized \(proposal?.recognizedText ?? "nil"), rejection \(harness.session.lastRejection ?? "none")"
        )
        #expect(proposal?.label == "Tap for red")
        await harness.tapProposal()

        #expect(harness.tools.colorName == "Red")
        #expect(harness.drawing.strokes.isEmpty, "command ink should be removed")
        #expect(harness.session.proposal == nil)

        harness.history.undo()
        #expect(harness.tools.colorName == "Black")
        #expect(!harness.drawing.strokes.isEmpty, "undo restores the command ink")
    }

    @Test(arguments: [("12 point", 12.0), ("3.5 pt", 3.5), ("20 pt", 20.0)])
    func circledWidthSetsPenWidth(text: String, width: Double) async throws {
        let harness = GestureHarness()
        let proposal = await harness.writeAndCircle(text)
        #expect(proposal?.proposal.kind == .semantic(.width(CGFloat(width))), "recognized \(proposal?.recognizedText ?? "nil")")
        await harness.tapProposal()
        #expect(harness.tools.penWidth == width)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test(arguments: [("grid", PaperStyle.grid), ("dotted", .dotted), ("ruled", .ruled), ("blank", .blank)])
    func circledPaperWordChangesThePage(text: String, paper: PaperStyle) async throws {
        let harness = GestureHarness()
        harness.paper = paper == .grid ? .ruled : .grid
        let proposal = await harness.writeAndCircle(text)
        #expect(proposal?.proposal.kind.isSemantic == true, "recognized \(proposal?.recognizedText ?? "nil")")
        await harness.tapProposal()
        #expect(harness.paper == paper)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test(arguments: [("eraser", DrawingToolKind.eraser), ("marker", .highlighter), ("pen", .pen)])
    func circledToolWordSwitchesTool(text: String, tool: DrawingToolKind) async throws {
        let harness = GestureHarness()
        harness.tools.tool = tool == .pen ? .highlighter : .pen
        await harness.writeAndCircle(text)
        await harness.tapProposal()
        #expect(harness.tools.tool == tool)
    }

    @Test func tappingBeforeRecognitionFinishesStillRunsTheCommand() async throws {
        let harness = GestureHarness()
        let strokes = InkGestureSynthesizer.handwriting("blue", origin: CGPoint(x: 120, y: 200))
        harness.pencil(strokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        #expect(harness.session.proposal?.isReading == true)
        await harness.tapProposal()
        #expect(harness.tools.colorName == "Blue")
    }

    @Test func slowRecognitionFallsBackToSelectionLabelThenUpgrades() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "red", delay: .milliseconds(400)))
        harness.session.slowRecognitionLabelDelay = .milliseconds(100)
        let strokes = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200))
        harness.pencil(strokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        #expect(harness.session.proposal?.isReading == true)

        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.session.proposal?.isReading == false)
        #expect(harness.session.proposal?.label == "Tap to select")

        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.session.proposal?.label == "Tap for red")
    }

    @Test func tapDuringSlowReadWaitsForTheCommand() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "blue", delay: .milliseconds(300)))
        harness.session.slowRecognitionLabelDelay = .milliseconds(50)
        let strokes = InkGestureSynthesizer.handwriting("blue", origin: CGPoint(x: 120, y: 200))
        harness.pencil(strokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.session.proposal?.label == "Tap to select")
        await harness.tapProposal()
        #expect(harness.tools.colorName == "Blue")
        #expect(harness.session.selection == nil)
    }

    @Test func twoStrokeLoopIsRecognized() async throws {
        let harness = GestureHarness()
        let strokes = InkGestureSynthesizer.handwriting("blue", origin: CGPoint(x: 120, y: 200))
        harness.pencil(strokes)
        harness.session.flushDeferred()
        let box = InkGestureSynthesizer.bounds(of: strokes).insetBy(dx: -18, dy: -18)
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.minX, y: box.minY + 4),
            CGPoint(x: box.minX - 3, y: box.maxY), CGPoint(x: box.midX, y: box.maxY + 2)
        ])])
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: box.midX + 4, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY - 3),
            CGPoint(x: box.maxX + 2, y: box.minY), CGPoint(x: box.midX + 6, y: box.minY + 2)
        ], start: Date().addingTimeInterval(0.4))])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.color(.blue)))
        #expect(harness.session.proposal?.proposal.triggerStrokeIDs.count == 2)
        await harness.tapProposal()
        #expect(harness.tools.colorName == "Blue")
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func loopLeftAloneBecomesInkWhenWritingContinues() async throws {
        let harness = GestureHarness()
        let proposal = await harness.writeAndCircle("red")
        let withLoop = harness.drawing.strokes.count
        #expect(proposal != nil)

        harness.pencil(InkGestureSynthesizer.handwriting("ok", origin: CGPoint(x: 120, y: 420)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.tools.colorName == "Black")
        #expect(harness.drawing.strokes.count > withLoop, "loop and new writing both stay as ink")
    }

    @Test func tapOutsideKeepsTheLoopAsInk() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("red")
        let strokes = harness.drawing.strokes.count
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 900, y: 1400))
        #expect(harness.session.proposal == nil)
        #expect(harness.tools.colorName == "Black")
        #expect(harness.drawing.strokes.count == strokes + 1, "the hidden loop comes back as ink")
    }

    @Test func circlingOrdinaryInkOffersSelectionWithMoveDuplicateDelete() async throws {
        let harness = GestureHarness()
        let proposal = await harness.writeAndCircle("hello")
        guard case .selection(let ids) = proposal?.proposal.kind else {
            Issue.record("expected selection, got \(String(describing: proposal?.proposal.kind)) for \(proposal?.recognizedText ?? "nil")")
            return
        }
        let wordStrokes = harness.drawing.strokes.count
        #expect(ids.count == wordStrokes, "the loop is hidden while it waits, so the page holds only the word")

        await harness.tapProposal()
        let selection = try #require(harness.session.selection)
        #expect(harness.drawing.strokes.count == wordStrokes, "the loop is removed when it becomes a selection")

        harness.session.moveSelection(by: CGPoint(x: 30, y: 0), finished: false)
        harness.session.moveSelection(by: CGPoint(x: 80, y: 40), finished: true)
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 80 && $0.transform.ty == 40 })
        #expect(abs((harness.session.selection?.bounds.minX ?? 0) - (selection.bounds.minX + 80)) < 0.5)

        harness.session.duplicateSelection()
        #expect(harness.drawing.strokes.count == wordStrokes * 2)
        #expect(Set(harness.drawing.strokes.map(\.id)).count == wordStrokes * 2, "duplicates need fresh stroke IDs")

        harness.session.deleteSelection()
        #expect(harness.drawing.strokes.count == wordStrokes)

        harness.history.undo()
        harness.history.undo()
        harness.history.undo()
        #expect(harness.drawing.strokes.count == wordStrokes)
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 0 }, "undo walks back move, duplicate and delete")
    }

    // A drag the system cancels never sends its end; ink written after it must not be wiped by the old page.
    @Test func writingAfterAnInterruptedMoveKeepsTheNewInk() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let word = harness.drawing.strokes.count
        harness.session.moveSelection(by: CGPoint(x: 60, y: 0), finished: false)

        let later = InkGestureSynthesizer.handwriting("ok", origin: CGPoint(x: 120, y: 900))
        let laterIDs = Set(later.map(\.id))
        harness.pencil(later)
        harness.session.flushDeferred()
        #expect(harness.session.selection == nil)
        #expect(laterIDs.isSubset(of: Set(harness.drawing.strokes.map(\.id))), "the new writing stays")
        #expect(harness.drawing.strokes.count == word + later.count)
        #expect(harness.drawing.strokes.filter { !laterIDs.contains($0.id) }.allSatisfy { $0.transform.tx == 60 }, "the word stays where it was dragged")

        for _ in 0..<later.count where harness.drawing.strokes.contains(where: { laterIDs.contains($0.id) }) {
            harness.history.undo()
        }
        #expect(!harness.drawing.strokes.contains { laterIDs.contains($0.id) })
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 60 }, "undoing the writing leaves the move")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == word)
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 0 }, "the next undo puts the word back")
    }

    @Test func dragOnANewSelectionStartsFromThePageAsItIsNow() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let first = try #require(harness.session.selection)
        harness.session.moveSelection(by: CGPoint(x: 40, y: 0), finished: false)
        harness.session.endSelection()

        let other = InkGestureSynthesizer.handwriting("cat", origin: CGPoint(x: 120, y: 700))
        harness.pencil(other)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: other))])
        await harness.waitForRecognition()
        await harness.tapProposal()
        let second = try #require(harness.session.selection)
        #expect(second.strokeIDs.isDisjoint(with: first.strokeIDs))
        harness.session.moveSelection(by: CGPoint(x: 0, y: 50), finished: false)
        harness.session.moveSelection(by: CGPoint(x: 0, y: 90), finished: true)

        let moved = harness.drawing.strokes.filter { $0.transform.ty == 90 }
        #expect(moved.count == other.count, "only the second word moves")
        #expect(harness.drawing.strokes.filter { $0.transform.tx == 40 }.count == first.strokeIDs.count, "the first word stays where it was left")
        #expect(harness.drawing.strokes.count == first.strokeIDs.count + other.count)
    }

    @Test func resizeAfterAMoveScalesFromTheMovedPlace() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        harness.session.moveSelection(by: CGPoint(x: 100, y: 0), finished: true)
        let moved = try #require(harness.session.selection)
        let corner = CGPoint(x: moved.bounds.minX, y: moved.bounds.minY)
        harness.session.transformSelection(scale: 1.2, rotation: 0, anchor: corner, translation: .zero, finished: false)
        harness.session.transformSelection(scale: 1.5, rotation: 0, anchor: corner, translation: .zero, finished: true)
        let resized = try #require(harness.session.selection)
        #expect(abs(resized.bounds.minX - moved.bounds.minX) < 3, "the point the fingers landed on stays put")
        #expect(resized.bounds.width > moved.bounds.width * 1.4)
        #expect(harness.drawing.strokes.count == moved.strokeIDs.count)

        harness.history.undo()
        let undone = harness.drawing.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        #expect(abs(undone.width - moved.bounds.width) < 1, "one undo takes back the whole resize")
    }

    // A loop around plain ink is ready for a finger right away: no tap first, and the drag moves it in one motion.
    @Test func loopedPlainInkCanBeDraggedWithoutATap() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        let pending = try #require(harness.session.pendingSelection)
        #expect(harness.session.selection == nil)
        let word = harness.drawing.strokes.count

        #expect(harness.session.adoptPendingSelection())
        harness.session.moveSelection(by: CGPoint(x: 50, y: 20), finished: true)
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == word, "the loop leaves; the word stays")
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 50 && $0.transform.ty == 20 })
        #expect(abs((harness.session.selection?.bounds.minX ?? 0) - (pending.bounds.minX + 50)) < 0.5)
    }

    @Test func writingPastALoopKeepsItAsInk() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        #expect(harness.session.pendingSelection != nil)
        let withHiddenLoop = harness.drawing.strokes.count
        harness.pencil(InkGestureSynthesizer.handwriting("ok", origin: CGPoint(x: 120, y: 700)))
        harness.session.flushDeferred()
        #expect(harness.session.pendingSelection == nil)
        #expect(harness.session.selection == nil)
        #expect(harness.drawing.strokes.count > withHiddenLoop + 1, "the loop came back as ink beside the new writing")
    }

    // The page is rewritten once when the drag starts and once when it ends, never per frame.
    @Test func dragFramesOnlyMoveTheLiftedPicture() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        var pageWrites = 0, lifts = 0, moves = 0, drops = 0
        let apply = harness.session.environment.applyDrawing
        harness.session.environment.applyDrawing = { drawing, pageID in pageWrites += 1; apply(drawing, pageID) }
        harness.session.environment.liftInk = { _, _, _ in lifts += 1 }
        harness.session.environment.moveLiftedInk = { _ in moves += 1 }
        harness.session.environment.dropLiftedInk = { drops += 1 }

        for step in 1...20 {
            harness.session.moveSelection(by: CGPoint(x: CGFloat(step) * 4, y: 0), finished: false)
        }
        #expect(pageWrites == 1, "lifting the strokes off the page")
        #expect(lifts == 1)
        #expect(moves == 20)
        #expect(harness.session.dragState.transform?.tx == 80)
        harness.session.moveSelection(by: CGPoint(x: 84, y: 0), finished: true)
        #expect(pageWrites == 2, "placing them back once")
        #expect(drops == 1)
        #expect(harness.session.dragState.transform == nil)
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 84 })
    }

    @Test func loopedDeletePageAsksThenDeletesThisPage() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "delete page", delay: .milliseconds(10)))
        var deleted: [UUID] = []
        harness.session.environment.deletePage = { deleted.append($0) }
        let proposal = await harness.writeAndCircle("delete page")
        #expect(proposal?.proposal.kind == .semantic(.deletePage))
        #expect(proposal?.proposal.glow == .destructive, "deleting reads as destructive before the tap")
        #expect(proposal?.label == "Tap to delete this page")
        #expect(deleted.isEmpty, "nothing happens until the tap")
        await harness.tapProposal()
        #expect(deleted == [harness.pageID])
        #expect(harness.drawing.strokes.isEmpty, "the command ink leaves")
    }

    // Reported on the iPad: tapping undo right after writing did nothing while the island was still faded.
    @Test func undoRightAfterAStrokeTakesItBackWhileItsStillHeld() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        #expect(harness.session.hasPendingInk, "the line waits in case it's half of a gesture")
        #expect(!harness.history.canUndo)
        harness.session.undo()
        #expect(harness.drawing.strokes.isEmpty)
        #expect(!harness.session.hasPendingInk)
    }

    @Test func twistingTwoFingersAQuarterTurnTurnsTheInk() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let selection = try #require(harness.session.selection)
        let before = harness.drawing.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let center = CGPoint(x: selection.bounds.midX, y: selection.bounds.midY)
        harness.session.transformSelection(scale: 1, rotation: 0.6, anchor: center, translation: .zero, finished: false)
        // Slightly short of a quarter turn: it snaps.
        harness.session.transformSelection(scale: 1, rotation: .pi / 2 - 0.04, anchor: center, translation: .zero, finished: true)
        let after = harness.drawing.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        #expect(abs(after.width - before.height) < 6 && abs(after.height - before.width) < 6, "\(before) turned into \(after)")
        #expect(abs(after.midX - before.midX) < 3 && abs(after.midY - before.midY) < 3, "it turns about its center")

        harness.history.undo()
        let undone = harness.drawing.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        #expect(abs(undone.width - before.width) < 1 && abs(undone.height - before.height) < 1, "one undo takes back the turn")
    }

    @Test func pinchingMovesWithTheFingersAndKeepsAUsableSize() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let selection = try #require(harness.session.selection)
        let center = CGPoint(x: selection.bounds.midX, y: selection.bounds.midY)
        harness.session.transformSelection(scale: 1, rotation: 0, anchor: center, translation: CGPoint(x: 60, y: -30), finished: true)
        let moved = try #require(harness.session.selection)
        #expect(abs(moved.bounds.midX - center.x - 60) < 3 && abs(moved.bounds.midY - center.y + 30) < 3)
        harness.session.transformSelection(scale: 0.001, rotation: 0, anchor: center, translation: .zero, finished: true)
        let shrunk = try #require(harness.session.selection)
        #expect(max(shrunk.bounds.width, shrunk.bounds.height) >= 10, "never pinched down to nothing")
    }

    @Test func rotationSnapsToEighthTurnsOnlyWhenClose() {
        #expect(InkGestureSession.snappedAngle(.pi / 2 - 0.05) == .pi / 2)
        #expect(InkGestureSession.snappedAngle(0.3) == 0.3)
    }

    // Found in review: a Pencil color pick while a line was still held back recorded the color first, so undoing it
    // after undoing the line brought the line back.
    @Test func colorPickWhileInkIsHeldKeepsUndoInOrder() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 520, y: 760))])
        #expect(harness.session.hasPendingInk)
        harness.session.performMenuAction(.color(.red), pageID: harness.pageID)
        #expect(harness.tools.colorName == "Red")
        harness.history.undo()
        #expect(harness.tools.colorName == "Black")
        #expect(harness.drawing.strokes.count == 1)
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty, "the line goes, and nothing undone comes back")
    }

    @Test func colorPickDuringADragPlacesTheInkFirst() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let word = harness.drawing.strokes.count
        harness.session.moveSelection(by: CGPoint(x: 40, y: 0), finished: false)
        #expect(harness.session.liftedPageID == harness.pageID)
        harness.session.performMenuAction(.color(.blue), pageID: harness.pageID)
        #expect(harness.session.liftedPageID == nil)
        #expect(harness.drawing.strokes.count == word)
        harness.history.undo()
        harness.history.undo()
        #expect(harness.drawing.strokes.count == word, "undoing the color and the move never drops the word")
        #expect(harness.drawing.strokes.allSatisfy { $0.transform.tx == 0 })
    }

    // Found in review: undoing a pick replayed the page as it was at the pick. Picked before the page's ink loaded,
    // that was an empty page, and the undo wiped the stored ink.
    @Test func undoingAPickMadeBeforeThePageLoadedLeavesItsInk() async throws {
        let harness = GestureHarness()
        var loaded = false
        harness.session.environment.isLoaded = { _ in loaded }
        harness.session.performMenuAction(.color(.red), pageID: harness.pageID)
        harness.session.performMenuAction(.width(12), pageID: harness.pageID)
        loaded = true
        let stored = InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 200))
        harness.drawing = PKDrawing(strokes: stored)

        harness.history.undo()
        harness.history.undo()
        #expect(harness.tools.colorName == "Black")
        #expect(harness.tools.penWidth == DrawingToolConfiguration.defaultPenWidth)
        #expect(harness.drawing.strokes.map(\.id) == stored.map(\.id), "undoing the picks leaves the page alone")
        harness.history.redo()
        #expect(harness.drawing.strokes.map(\.id) == stored.map(\.id))
    }

    @Test func pastingOntoAPageStillLoadingIsRefused() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hi")
        await harness.tapProposal()
        harness.session.copySelection()
        harness.session.endSelection()
        let other = UUID()
        var otherDrawing = PKDrawing()
        harness.session.environment.isLoaded = { $0 != other }
        let apply = harness.session.environment.applyDrawing
        harness.session.environment.applyDrawing = { drawing, pageID in
            if pageID == other { otherDrawing = drawing } else { apply(drawing, pageID) }
        }
        let steps = harness.history.canUndo

        harness.session.performMenuAction(.paste, pageID: other)
        #expect(otherDrawing.strokes.isEmpty, "nothing lands on a page whose ink isn't in yet")
        #expect(harness.session.selection == nil)
        #expect(harness.history.canUndo == steps)

        harness.session.performMenuAction(.paste, pageID: harness.pageID)
        #expect(harness.session.selection != nil, "a loaded page still takes the paste")
    }

    // Saves go through persistableDrawing, as the editor's do. Found in review: the marks hidden while a proposal glows
    // and the strokes lifted for a drag were saved as erased.
    @Test func savesWhileAGestureHoldsInkKeepEveryStroke() async throws {
        let harness = GestureHarness()
        var saved = PKDrawing()
        harness.session.environment.applyDrawing = { [unowned harness] drawing, pageID in
            harness.drawing = drawing
            saved = harness.session.persistableDrawing(for: pageID, shown: drawing)
        }
        let word = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 120, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        let loop = InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))
        harness.pencil([loop])
        await harness.waitForRecognition()
        #expect(harness.session.pendingSelection != nil)
        #expect(!harness.drawing.strokes.contains { $0.id == loop.id }, "the canvas hides the loop while it glows")
        #expect(saved.strokes.map(\.id) == (word + [loop]).map(\.id), "the save keeps it, in its place")

        await harness.tapProposal()
        #expect(saved.strokes.map(\.id) == word.map(\.id), "a used loop is gone from the save too")

        harness.session.moveSelection(by: CGPoint(x: 40, y: 0), finished: false)
        #expect(harness.drawing.strokes.isEmpty, "the canvas shows the word lifted off the page")
        #expect(saved.strokes.map(\.id) == word.map(\.id), "the save keeps the word where it was")
        #expect(saved.strokes.allSatisfy { $0.transform.tx == 0 })
        let midDrag = harness.session.persistableDrawing(for: harness.pageID, shown: harness.drawing)
        #expect(midDrag.strokes.map(\.id) == word.map(\.id), "an autosave or flush mid-drag keeps it too")
        #expect(harness.session.persistableDrawing(for: UUID(), shown: PKDrawing()).strokes.isEmpty, "other pages are untouched")

        harness.session.moveSelection(by: CGPoint(x: 80, y: 0), finished: true)
        #expect(saved.strokes.count == word.count)
        #expect(saved.strokes.allSatisfy { $0.transform.tx == 80 })
        #expect(saved.strokes.map(\.id) == harness.drawing.strokes.map(\.id))
        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == word.map(\.id), "undo history is as before")
    }

    @Test func confirmedCommandMarksAreNotSavedBack() async throws {
        let harness = GestureHarness()
        var saved = PKDrawing()
        harness.session.environment.applyDrawing = { [unowned harness] drawing, pageID in
            harness.drawing = drawing
            saved = harness.session.persistableDrawing(for: pageID, shown: drawing)
        }
        let proposal = await harness.writeAndCircle("red")
        #expect(proposal?.proposal.kind == .semantic(.color(.red)))
        #expect(!saved.strokes.isEmpty)
        await harness.tapProposal()
        #expect(harness.tools.colorName == "Red")
        #expect(saved.strokes.isEmpty, "the circled word and its loop leave the saved page")
    }

    // Found in review: the editor's closures and undo steps kept every closed notebook in memory.
    @Test func detachingFromTheEditorLetsItGo() async throws {
        final class Editor {}
        let harness = GestureHarness()
        var editor: Editor? = Editor()
        weak let watched = editor
        harness.session.environment.showStatus = { [editor] _ in _ = editor }
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 520, y: 760))])
        harness.session.flushDeferred()
        editor = nil
        #expect(watched != nil)
        #expect(harness.history.canUndo)

        harness.session.detachFromEditor()
        #expect(watched == nil)
        #expect(!harness.history.canUndo)
    }

    @Test func copyThenCircledPastePlacesEditableInk() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hi")
        await harness.tapProposal()
        harness.session.copySelection()
        let copied = harness.drawing.strokes.count
        harness.session.endSelection()

        let pasteStrokes = InkGestureSynthesizer.handwriting("paste", origin: CGPoint(x: 120, y: 600))
        harness.pencil(pasteStrokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: pasteStrokes))])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.paste))
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == copied * 2)
        #expect(harness.session.selection?.strokeIDs.count == copied)
    }

    @Test func pencilTipTripleTapTogglesEraserAndEraserDoubleTapReturns() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 304, y: 302), start: start.addingTimeInterval(0.2))])
        #expect(harness.tools.tool == .pen, "two taps are not enough")
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 302, y: 299), start: start.addingTimeInterval(0.4))])
        #expect(harness.tools.tool == .eraser)
        #expect(harness.drawing.strokes.isEmpty, "tap dots are not left on the page")

        // In eraser mode taps leave no strokes, so the canvas reports them as inkless taps.
        harness.now += 1
        harness.session.eraserTap(at: 20, location: CGPoint(x: 300, y: 300))
        harness.session.eraserTap(at: 20.18, location: CGPoint(x: 302, y: 301))
        #expect(harness.tools.tool == .pen)
    }

    @Test func twoTipTapsStayAsDots() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 301, y: 306), start: start.addingTimeInterval(0.15))])
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.count == 2)
        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty, "the pair is one writing step")
    }

    @Test func ellipsisDotsNeverToggle() async throws {
        let harness = GestureHarness()
        let start = Date()
        for index in 0..<3 {
            harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300 + CGFloat(index) * 7, y: 300), start: start.addingTimeInterval(Double(index) * 0.15))])
        }
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.count == 3)
    }

    @Test func tipBounceIsNotADoubleTap() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 304), start: start.addingTimeInterval(0.02))])
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
    }

    @Test func writingWithDotsNeverTogglesTheEraser() async throws {
        let harness = GestureHarness()
        for (line, text) in ["hi", "hi ii", "is it in", "mini kiwi", "12.5 pt", "a = b; c", "x == y;;"].enumerated() {
            for style in InkGestureSynthesizer.Style.all {
                harness.pencil(InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 80, y: 120 + CGFloat(line) * 90), style: style))
                harness.session.flushDeferred()
                #expect(harness.tools.tool == .pen, "\(text) at xHeight \(style.xHeight) toggled the eraser")
                harness.tools.tool = .pen
            }
        }
    }

    @Test func tipTripleTapTogglesTheEraser() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 302, y: 300), start: start.addingTimeInterval(0.2))])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 301, y: 302), start: start.addingTimeInterval(0.4))])
        #expect(harness.tools.tool == .eraser)
    }

    @Test func twoEraserTapsSwitchBackToPen() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .eraser
        harness.session.eraserTap(at: 10, location: CGPoint(x: 400, y: 400))
        #expect(harness.tools.tool == .eraser)
        harness.now = 10.2
        harness.session.eraserTap(at: 10.2, location: CGPoint(x: 404, y: 398))
        #expect(harness.tools.tool == .pen)
    }

    @Test func spacedEraserTapsDoNothing() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .eraser
        harness.session.eraserTap(at: 10, location: CGPoint(x: 400, y: 400))
        harness.session.eraserTap(at: 11, location: CGPoint(x: 400, y: 400))
        harness.session.eraserTap(at: 12, location: CGPoint(x: 400, y: 400))
        #expect(harness.tools.tool == .eraser)
    }

    @Test func eraserTapsInDifferentPlacesDoNothing() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .eraser
        harness.session.eraserTap(at: 10, location: CGPoint(x: 400, y: 400))
        harness.session.eraserTap(at: 10.2, location: CGPoint(x: 460, y: 400))
        #expect(harness.tools.tool == .eraser)
    }

    @Test func slowTapsStayAsDots() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 302, y: 300), start: start.addingTimeInterval(0.9))])
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.count == 2)
    }

    @Test func ordinaryWritingNeverProposesAnything() async throws {
        let harness = GestureHarness()
        for (line, sentence) in ["the quick brown fox", "jumps over 12 lazy dogs", "red blue black grid dotted"].enumerated() {
            for style in InkGestureSynthesizer.Style.all {
                for stroke in InkGestureSynthesizer.handwriting(sentence, origin: CGPoint(x: 80, y: 120 + CGFloat(line) * 90), style: style) {
                    harness.pencil([stroke])
                    #expect(
                        harness.session.proposal == nil,
                        "\(sentence) xHeight \(style.xHeight) produced \(String(describing: harness.session.proposal?.proposal.kind)) from \(harness.session.proposal?.proposal.triggerStrokeIDs.count ?? 0) strokes"
                    )
                    if harness.session.proposal != nil { harness.session.dismissProposal(reason: "test") }
                }
            }
        }
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
        #expect(harness.tools.colorName == "Black")
    }

    // Reported on the iPad: a line then a comma near its end read as a redo arrow and hid both strokes.
    @Test(arguments: [true, false])
    func lineWithAMarkAtItsEndStaysInk(pointsLeft: Bool) async throws {
        let harness = GestureHarness()
        let y: CGFloat = 520
        let tipX: CGFloat = pointsLeft ? 380 : 540
        let start = Date()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 380, y: y), to: CGPoint(x: 540, y: y + 3), start: start)])
        let back: CGFloat = pointsLeft ? 28 : -28
        harness.pencil([InkGestureSynthesizer.polyline([
            CGPoint(x: tipX + back, y: y - 22), CGPoint(x: tipX, y: y + 1), CGPoint(x: tipX + back, y: y + 24)
        ], start: start.addingTimeInterval(0.4))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 2)
        harness.session.undo()
        #expect(harness.drawing.strokes.count == 1, "undo takes back only the mark")
    }

    @Test func underlineFollowedByWritingStaysInk() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 120, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        let wordBounds = InkGestureSynthesizer.bounds(of: word)
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: wordBounds.minX, y: 208), to: CGPoint(x: wordBounds.maxX + 20, y: 210))])
        harness.pencil(InkGestureSynthesizer.handwriting("next", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == word.count + 1 + InkGestureSynthesizer.handwriting("next", origin: .zero).count)
    }

    @Test func singleStrokeArrowStaysInk() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.arrow(from: CGPoint(x: 500, y: 500), to: CGPoint(x: 380, y: 500))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

}

@MainActor
struct InkMenuGestureTests {
    // Only a single line asks for the menu; a box drawn around something (or nothing) is just a box.
    @Test func drawingAnEmptyBoxDoesNotOfferTheMenu() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 200, y: 300, width: 220, height: 24), padding: 12)])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind != .semantic(.menu))
        #expect(harness.drawing.strokes.count == 1, "the box stays as ink")
    }

    @Test func menuPicksApplyAndUndo() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.label == "Tap for menu")

        await harness.tapProposal()
        let menu = try #require(harness.session.menu)
        #expect(menu.pageID == harness.pageID)
        #expect(harness.drawing.strokes.isEmpty, "the drawn line is command ink")

        harness.session.performMenuAction(.color(.red), pageID: harness.pageID)
        harness.session.performMenuAction(.width(12), pageID: harness.pageID)
        harness.session.performMenuAction(.paper(.grid), pageID: harness.pageID)
        #expect(harness.tools.colorName == "Red")
        #expect(harness.tools.penWidth == 12)
        #expect(harness.paper == .grid)
        #expect(harness.session.menu != nil, "picks keep the menu open for the next change")

        harness.history.undo()
        harness.history.undo()
        harness.history.undo()
        #expect(harness.tools.colorName == "Black")
        #expect(harness.tools.penWidth == DrawingToolConfiguration.defaultPenWidth)
        #expect(harness.paper == .blank)

        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 700, y: 900))
        #expect(harness.session.menu == nil)
    }

    @Test func longLineInOpenSpaceOffersTheMenu() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 200)))
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        #expect(harness.session.proposal == nil, "waits in case a circle follows for the tool dial")
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))

        await harness.tapProposal()
        #expect(harness.session.menu != nil)
        #expect(harness.drawing.strokes.count == before, "the line is command ink")
    }

    @Test func tappingTheLineRightAwayOpensTheMenu() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 702))])
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 706))
        #expect(harness.session.menu != nil)
    }

    @Test(arguments: [180.0, 330.0])
    func linesNearWritingStayInk(y: Double) async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 200)))
        harness.session.flushDeferred()
        harness.pencil(InkGestureSynthesizer.handwriting("more", origin: CGPoint(x: 120, y: 360)))
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 110, y: y + 40), to: CGPoint(x: 420, y: y + 42))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
    }

    @Test func shortLineStaysInk() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 420, y: 701))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

    @Test func emptyRoundCircleStaysInk() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 200, y: 300, width: 80, height: 80), padding: 10)])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

    @Test func circledConversionWritesTheResultAfterTheWordsAndKeepsThem() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "30 mph to km/h", delay: .milliseconds(10)))
        let proposal = await harness.writeAndCircle("30 mph to km/h")
        guard case .semantic(.convert(let conversion)) = proposal?.proposal.kind else {
            Issue.record("not a conversion: \(String(describing: proposal?.proposal.kind))"); return
        }
        #expect(proposal?.label == "30 mph = 48.28 km/h · tap to write")
        let words = try #require(proposal).selectedStrokeIDs
        let wordsRight = harness.drawing.strokes.filter { words.contains($0.id) }.map(\.renderBounds.maxX).max() ?? 0
        await harness.tapProposal()
        let ids = Set(harness.drawing.strokes.map(\.id))
        #expect(words.isSubset(of: ids), "the circled words stay")
        #expect(try #require(proposal).proposal.triggerStrokeIDs.isDisjoint(with: ids), "the circle goes")
        let written = harness.drawing.strokes.filter { !words.contains($0.id) }
        #expect(!written.isEmpty, "\(conversion.answer) is written")
        #expect(written.allSatisfy { $0.renderBounds.minX > wordsRight }, "after the words")
        harness.session.undo()
        #expect(Set(harness.drawing.strokes.map(\.id)) == words, "one undo goes back to the words before the circle, like any circled command")
    }

    @Test func aConfirmedCircledReadingTeachesTheHandWithoutALesson() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "30 mph to km/h", delay: .milliseconds(10)))
        let store = HandwritingStore(url: nil)
        harness.session.environment.handwriting = store
        _ = await harness.writeAndCircle("30 mph to km/h")
        await harness.tapProposal()
        for _ in 0..<200 where store.profile.sampleCount == 0 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(store.profile.glyphs["3"]?.contains { $0.source == .confirmed } == true, "digits come from confirmed readings")
        #expect(store.profile.glyphs["k"] != nil)
    }

    @Test func aFuzzyMatchTeachesNothing() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "graen", delay: .milliseconds(10)))
        let store = HandwritingStore(url: nil)
        harness.session.environment.handwriting = store
        let proposal = await harness.writeAndCircle("green")
        #expect(proposal?.proposal.kind == .semantic(.color(InkColorCatalog.color(named: "green")!)))
        await harness.tapProposal()
        try? await Task.sleep(for: .milliseconds(500))
        #expect(store.profile.sampleCount == 0, "graen was read as green, so its letters aren't known")
    }

    @Test func circledDictateListensAndWritesEachPhraseInTheHand() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "dictate", delay: .milliseconds(10)))
        let listener = FakeDictation()
        harness.session.environment.makeDictation = { listener }
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 1536, height: 2048) }
        let proposal = await harness.writeAndCircle("dictate")
        #expect(proposal?.proposal.kind == .semantic(.dictate))
        #expect(proposal?.label == "Tap to dictate")
        await harness.tapProposal()
        for _ in 0..<40 where listener.onEvent == nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(harness.session.isDictating)
        #expect(harness.drawing.strokes.isEmpty, "the word and its circle leave")
        listener.send(.partial("hello"))
        #expect(harness.session.dictation?.ghost.isEmpty == false, "what's heard shows faintly first")
        #expect(harness.drawing.strokes.isEmpty, "nothing is ink until the phrase ends")
        listener.send(.phrase("Hello world."))
        let written = harness.drawing.strokes.count
        #expect(written > 0)
        #expect(harness.session.dictation?.ghost.isEmpty == true)
        listener.send(.phrase("And more."))
        #expect(harness.drawing.strokes.count > written, "the next phrase adds to the line")
        harness.session.undo()
        #expect(harness.drawing.strokes.count == written, "each phrase is one undo")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 900, y: 900))
        #expect(!harness.session.isDictating, "a tap stops listening")
        #expect(listener.stopped)
    }

    @Test func circledTextAsksForTypingAndWritesItInTheHand() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "text", delay: .milliseconds(10)))
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 1536, height: 2048) }
        let proposal = await harness.writeAndCircle("text")
        #expect(proposal?.proposal.kind == .semantic(.typeText))
        #expect(proposal?.label == "Tap to type")
        await harness.tapProposal()
        let request = try #require(harness.session.typing, "the keyboard is asked for")
        #expect(harness.drawing.strokes.isEmpty, "the word and its circle leave")
        #expect(request.xHeight > 4, "at the word's size")

        harness.session.finishTyping("  Hello there  ")
        #expect(harness.session.typing == nil)
        let written = harness.drawing.strokes
        #expect(!written.isEmpty)
        let bounds = written.reduce(CGRect.null) { $0.union($1.renderBounds) }
        #expect(abs(bounds.minX - request.area.minX) < request.xHeight * 2, "starting where the word was: \(bounds) vs \(request.area)")
        harness.session.undo()
        #expect(harness.drawing.strokes.isEmpty, "the typed words are one undo")
    }

    @Test func closingTheTypingFieldWritesNothing() async throws {
        let harness = GestureHarness()
        harness.session.askForTyping(pageID: harness.pageID, at: CGRect(x: 100, y: 100, width: 60, height: 20), xHeight: 14,
                                     ink: PKInk(.pen, color: .black), width: 3)
        #expect(harness.session.typing != nil)
        harness.session.finishTyping("   ")
        #expect(harness.session.typing == nil)
        #expect(harness.drawing.strokes.isEmpty)
        harness.session.finishTyping("late")
        #expect(harness.drawing.strokes.isEmpty, "with no field open, nothing is written")
    }

    @Test func writingWithThePencilStopsDictation() async throws {
        let harness = GestureHarness()
        let listener = FakeDictation()
        harness.session.environment.makeDictation = { listener }
        harness.session.startDictation(pageID: harness.pageID, at: CGRect(x: 100, y: 100, width: 50, height: 20), xHeight: 14,
                                       ink: PKInk(.pen, color: .black), width: 3)
        #expect(harness.session.isDictating)
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 310, y: 760))])
        #expect(!harness.session.isDictating)
    }

    // "buy milk", then a tap within the pause: the phrase was dropped as listening stopped.
    @Test func stoppingWritesThePhraseStillBeingSaid() async throws {
        let harness = GestureHarness()
        let listener = FakeDictation()
        harness.session.environment.makeDictation = { listener }
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 1536, height: 2048) }
        harness.session.startDictation(pageID: harness.pageID, at: CGRect(x: 100, y: 100, width: 50, height: 20), xHeight: 14,
                                       ink: PKInk(.pen, color: .black), width: 3)
        for _ in 0..<40 where listener.onEvent == nil { try? await Task.sleep(for: .milliseconds(10)) }
        listener.speaking = "buy milk"
        harness.session.stopDictation(reason: nil)
        #expect(!harness.session.isDictating)
        #expect(!harness.drawing.strokes.isEmpty, "the last phrase is written")
    }

    // Found in review: the pen stroke that stopped dictation was committed from the page as it was before the last
    // phrase was written, so undoing the stroke (or a scratch-out it made) took the phrase with it.
    @Test func thePhraseAPenStrokeCutsOffSurvivesTheStroke() async throws {
        let harness = GestureHarness()
        let listener = FakeDictation()
        harness.session.environment.makeDictation = { listener }
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 1536, height: 2048) }
        harness.session.startDictation(pageID: harness.pageID, at: CGRect(x: 100, y: 100, width: 50, height: 20), xHeight: 14,
                                       ink: PKInk(.pen, color: .black), width: 3)
        for _ in 0..<40 where listener.onEvent == nil { try? await Task.sleep(for: .milliseconds(10)) }
        listener.speaking = "buy milk"
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 310, y: 760))
        harness.pencil([line])
        harness.session.flushDeferred()
        let phrase = harness.drawing.strokes.filter { $0.id != line.id }
        #expect(!phrase.isEmpty, "the phrase is written")
        #expect(harness.drawing.strokes.contains { $0.id == line.id })
        harness.history.undo()
        #expect(!harness.drawing.strokes.contains { $0.id == line.id }, "undo takes back the stroke")
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(phrase.map(\.id)), "and leaves the phrase")
    }

    @Test func dictationWithoutAListenerSaysSo() async throws {
        let harness = GestureHarness()
        var status: [String] = []
        harness.session.environment.showStatus = { status.append($0) }
        harness.session.startDictation(pageID: harness.pageID, at: .zero, xHeight: 14, ink: PKInk(.pen, color: .black), width: 3)
        #expect(!harness.session.isDictating)
        #expect(status == ["Dictation isn't available here"])
    }

    @Test func circledMenuWordOpensTheMenu() async throws {
        let harness = GestureHarness()
        let proposal = await harness.writeAndCircle("menu")
        #expect(proposal?.proposal.kind == .semantic(.menu), "recognized \(proposal?.recognizedText ?? "nil")")
        await harness.tapProposal()
        #expect(harness.session.menu != nil)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func writingClosesTheMenu() async throws {
        let harness = GestureHarness()
        harness.session.openMenu(pageID: nil, anchor: CGRect(x: 900, y: 30, width: 60, height: 50))
        #expect(harness.session.menu != nil)
        harness.pencil(InkGestureSynthesizer.handwriting("a", origin: CGPoint(x: 100, y: 100)))
        #expect(harness.session.menu == nil)
    }

    // The writer's rule: switching tools is never an undo step, from the menu or a circled word.
    @Test func menuToolPickSwitchesAndIsNeverUndone() async throws {
        let harness = GestureHarness()
        harness.session.openMenu(pageID: nil, anchor: .zero)
        harness.session.performMenuAction(.tool(.eraser), pageID: harness.pageID)
        #expect(harness.tools.tool == .eraser)
        harness.session.performMenuAction(.tool(.marker), pageID: harness.pageID)
        #expect(harness.tools.tool == .highlighter)
        #expect(!harness.history.canUndo)
    }

    @Test func undoingACircledToolWordBringsBackTheWordNotTheOldTool() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .pen
        await harness.writeAndCircle("eraser")
        await harness.tapProposal()
        #expect(harness.tools.tool == .eraser)
        harness.session.undo()
        #expect(harness.tools.tool == .eraser)
        #expect(!harness.drawing.strokes.isEmpty, "the word comes back")
    }
}

// Gestures that start like ordinary writing wait for the writer to pause, and never take ink away mid-word.
@MainActor
struct GestureFalseStartTests {
    // A loop left open is reported only when the tour or diagnostics show it; otherwise every stroke would re-render
    // the editor for a message nobody sees.
    @Test func rejectionsStayQuietUnlessSomethingShowsThem() {
        func openArc(around center: CGPoint) -> PKStroke {
            let points = stride(from: 0.0, through: 1.5 * Double.pi, by: Double.pi / 24).map {
                CGPoint(x: center.x + 60 * cos($0), y: center.y + 60 * sin($0))
            }
            return InkGestureSynthesizer.polyline(points)
        }
        let harness = GestureHarness()
        harness.session.reportsRejections = false
        var changes = 0
        let watch = harness.session.objectWillChange.sink { changes += 1 }
        harness.pencil([openArc(around: CGPoint(x: 300, y: 300))])
        #expect(harness.session.lastRejection == nil)
        #expect(changes == 0, "plain ink publishes nothing")

        harness.session.reportsRejections = true
        harness.pencil([openArc(around: CGPoint(x: 600, y: 300))])
        #expect(harness.session.lastRejection?.hasPrefix("Loop:") == true, "\(harness.session.lastRejection ?? "none")")
        withExtendedLifetime(watch) {}
    }

    // The editor holds the session as a @StateObject, so a rejection published there re-rendered the whole editor; it now
    // changes only the state the diagnostics note and the tour's hint watch.
    @Test func aRejectionChangesOnlyTheRejectionState() {
        let harness = GestureHarness()
        harness.session.reportsRejections = true
        var sessionChanges = 0
        var rejectionChanges: [String?] = []
        let watchers = [
            harness.session.objectWillChange.sink { sessionChanges += 1 },
            harness.session.rejection.$message.dropFirst().sink { rejectionChanges.append($0) }
        ]
        let arc = stride(from: 0.0, through: 1.5 * Double.pi, by: Double.pi / 24).map {
            CGPoint(x: 300 + 60 * cos($0), y: 300 + 60 * sin($0))
        }
        harness.pencil([InkGestureSynthesizer.polyline(arc)])
        #expect(harness.session.lastRejection?.hasPrefix("Loop:") == true, "\(harness.session.lastRejection ?? "none")")
        #expect(rejectionChanges == [harness.session.lastRejection])
        #expect(sessionChanges == 0, "the editor observes the session")

        harness.session.reportsRejections = false
        #expect(harness.session.lastRejection == nil, "turning reports off clears the note")
        #expect(rejectionChanges.last == .some(nil))
        #expect(sessionChanges == 0)
        withExtendedLifetime(watchers) {}
    }

    // The bars as the iPad's trace recorded them at 6x zoom (page points), 13 apart: turned away before, as 78 screen points.
    @Test func barsWrittenZoomedFarInStillSwitchTheColor() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { 6 }
        let start = Date()
        let left = InkGestureSynthesizer.polyline([(633.8, 164.3), (634.8, 178.6), (635.6, 194.6), (638.6, 208.4)].map { CGPoint(x: $0.0, y: $0.1) },
                                                  start: start, pointsPerSecond: 240)
        let right = InkGestureSynthesizer.polyline([(648.2, 160.8), (650.2, 172.2), (650.3, 188.3), (651.5, 210.5)].map { CGPoint(x: $0.0, y: $0.1) },
                                                   start: start.addingTimeInterval(0.35), pointsPerSecond: 330)
        harness.pencil([left, right])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
    }

    // The live erase preview and the lift sample the ink under a scratch the same way; zoomed in, more finely.
    @Test func scratchInkIsSampledFinerZoomedIn() {
        #expect(InkGestureSession.scratchInkSpacing(scale: 1) == 8)
        #expect(InkGestureSession.scratchInkSpacing(scale: 0.5) == 8, "zoomed out keeps the cached records' spacing")
        #expect(InkGestureSession.scratchInkSpacing(scale: 4) == 2)
    }

    // "|| pause |": the proposal shows only after the pause, so the third bar still steps back.
    @Test func thirdBarWhileTheColorWaitsStepsBack() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([bar(x: 400, at: start), bar(x: 424, at: start.addingTimeInterval(0.3))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
        let previous = harness.tools.cycledColor(by: -1)
        harness.pencil([bar(x: 448, at: start.addingTimeInterval(2.5))])
        #expect(harness.session.proposal?.proposal.kind == .previousColor)
        await harness.tapProposal()
        #expect(harness.tools.inkColor == previous)
        #expect(harness.drawing.strokes.isEmpty)
    }

    // "ll" ending a word written with wide letter spacing cleared the old fixed 10 pt gap to the letter before it.
    @Test func doubleLEndingAWordIsNotColorBars() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("will", origin: CGPoint(x: 100, y: 400), style: InkGestureSynthesizer.Style(letterSpacing: 0.7))
        for stroke in word {
            harness.pencil([stroke])
            #expect(harness.session.proposal == nil)
        }
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.map(\.id) == word.map(\.id))
    }

    private func bar(x: CGFloat, at start: Date) -> PKStroke {
        InkGestureSynthesizer.line(from: CGPoint(x: x, y: 600), to: CGPoint(x: x + 1, y: 660), start: start)
    }

    @Test func capitalHIsWritingNotColorBars() async throws {
        let harness = GestureHarness()
        let start = Date()
        let strokes = [
            bar(x: 400, at: start),
            bar(x: 424, at: start.addingTimeInterval(0.3)),
            InkGestureSynthesizer.line(from: CGPoint(x: 400, y: 630), to: CGPoint(x: 424, y: 631), start: start.addingTimeInterval(0.6))
        ]
        for stroke in strokes {
            harness.pencil([stroke])
            #expect(harness.session.proposal == nil, "no stroke of the H is hidden while it's written")
            #expect(harness.drawing.strokes.count == strokes.prefix { $0.id != stroke.id }.count + 1)
        }
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.map(\.id) == strokes.map(\.id))
    }

    @Test func twoBarsAndAPauseStillOfferTheNextColor() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([bar(x: 400, at: start), bar(x: 424, at: start.addingTimeInterval(0.3))])
        #expect(harness.drawing.strokes.count == 2)
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
        let next = harness.tools.cycledColor(by: 1)
        await harness.tapProposal()
        #expect(harness.tools.inkColor == next)
        #expect(harness.drawing.strokes.isEmpty)
    }

    // Reported on the iPad: "||" took too long to offer the next pen; it waited the 1.3 s meant for circle controls.
    @Test func twoBarsOfferTheNextColorQuickly() async throws {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([bar(x: 400, at: start), bar(x: 424, at: start.addingTimeInterval(0.2))])
        let asked = ContinuousClock.now
        for _ in 0..<60 where harness.session.proposal?.proposal.kind != .cycleColor { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(harness.session.proposal?.proposal.kind == .cycleColor)
        #expect(ContinuousClock.now - asked < .milliseconds(700), "offered within \(ContinuousClock.now - asked)")
    }

    @Test func thetaBesideWritingIsNotADial() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("sin", origin: CGPoint(x: 100, y: 700))
        harness.pencil(word)
        harness.session.flushDeferred()
        let center = CGPoint(x: InkGestureSynthesizer.bounds(of: word).maxX + 30, y: 688)
        let circle = InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 22, gapFraction: 0.02)
        let line = InkGestureSynthesizer.line(from: CGPoint(x: center.x - 24, y: center.y), to: CGPoint(x: center.x + 24, y: center.y + 1), start: Date().addingTimeInterval(0.5))
        harness.pencil([circle, line])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == word.count + 2)
    }

    @Test func dialFollowedByMoreWritingStaysInk() async throws {
        let harness = GestureHarness()
        let center = CGPoint(x: 500, y: 700)
        let circle = InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 42, gapFraction: 0.02)
        let line = InkGestureSynthesizer.line(from: CGPoint(x: center.x - 46, y: center.y), to: CGPoint(x: center.x + 46, y: center.y), start: Date().addingTimeInterval(0.6))
        harness.pencil([circle, line])
        #expect(harness.session.proposal == nil, "the dial waits for a pause")
        harness.pencil(InkGestureSynthesizer.handwriting("x", origin: CGPoint(x: 600, y: 720)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 2 + InkGestureSynthesizer.handwriting("x", origin: .zero).count)
    }

    // Zoomed in, the dots of "..." are only a few page points apart, so the triple-tap radius is measured on screen.
    @Test func ellipsisWrittenZoomedInIsNotATripleTap() async throws {
        let harness = GestureHarness()
        harness.session.environment.zoomScale = { 2 }
        let start = Date()
        let dots = (0..<3).map { InkGestureSynthesizer.tap(at: CGPoint(x: 400 + CGFloat($0) * 6, y: 500), start: start.addingTimeInterval(Double($0) * 0.15)) }
        for dot in dots {
            harness.now = InkGestureSession.record(for: dot).endedAt
            harness.pencil([dot])
        }
        harness.session.flushDeferred()
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.count == 3)
    }

    @Test func tripleTapOnOneSpotStillSwitchesWhenZoomedIn() async throws {
        let harness = GestureHarness()
        harness.session.environment.zoomScale = { 2 }
        let start = Date()
        let taps = (0..<3).map { InkGestureSynthesizer.tap(at: CGPoint(x: 400 + CGFloat($0) * 0.8, y: 500), start: start.addingTimeInterval(Double($0) * 0.15)) }
        for tap in taps {
            harness.now = InkGestureSession.record(for: tap).endedAt
            harness.pencil([tap])
        }
        #expect(harness.tools.tool == .eraser)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func menuLineWaitsForThePencilToLift() async throws {
        let harness = GestureHarness()
        harness.session.deferWindow = .milliseconds(10)
        harness.session.controlPairWindow = .milliseconds(10)
        var pencilDown = false
        harness.session.environment.isInkInFlight = { pencilDown }
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 900), to: CGPoint(x: 620, y: 902))
        harness.pencil([line])
        pencilDown = true
        try await Task.sleep(for: .milliseconds(150))
        #expect(harness.session.proposal == nil, "nothing is taken off the page while the next stroke is drawn")
        #expect(harness.drawing.strokes.map(\.id) == [line.id])
        pencilDown = false
        try await Task.sleep(for: .milliseconds(250))
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
    }

    // A tap waiting on handwriting recognition could confirm, and take ink off the page, under the next stroke.
    @Test func confirmWaitsForAStrokeInFlight() async throws {
        let harness = GestureHarness()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 900), to: CGPoint(x: 620, y: 902))
        harness.pencil([line])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
        let shown = harness.drawing.strokes.map(\.id)
        var inFlight = true
        harness.session.environment.isInkInFlight = { inFlight }
        let tap = Task { await harness.tapProposal() }
        try await Task.sleep(for: .milliseconds(150))
        #expect(harness.session.menu == nil, "nothing is confirmed while a stroke is on its way")
        #expect(harness.drawing.strokes.map(\.id) == shown)
        inFlight = false
        await tap.value
        #expect(harness.session.menu != nil)
    }

    // Many plain strokes are held back a moment; each hold must not re-render the whole editor.
    @Test func heldStrokeChangesOnlyTheUndoButtonsState() async throws {
        let harness = GestureHarness()
        harness.session.reportsRejections = false
        var sessionChanges = 0
        var pendingChanges = 0
        let watchers = [
            harness.session.objectWillChange.sink { sessionChanges += 1 },
            harness.session.pendingInk.objectWillChange.sink { pendingChanges += 1 }
        ]
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 704))])
        #expect(harness.session.hasPendingInk)
        #expect(pendingChanges == 1)
        #expect(sessionChanges == 0, "the editor observes the session")
        withExtendedLifetime(watchers) {}
    }

    @Test func dismissedLoopReturnsToItsPlaceInTheStack() {
        let a = InkGestureSynthesizer.tap(at: CGPoint(x: 10, y: 10))
        let loop = InkGestureSynthesizer.tap(at: CGPoint(x: 20, y: 20))
        let b = InkGestureSynthesizer.tap(at: CGPoint(x: 30, y: 30))
        let later = InkGestureSynthesizer.tap(at: CGPoint(x: 40, y: 40))
        let merged = InkGestureSession.merging([loop], into: PKDrawing(strokes: [a, b, later]), order: PKDrawing(strokes: [a, loop, b]))
        #expect(merged.strokes.map(\.id) == [a, loop, b, later].map(\.id))
        let atFront = InkGestureSession.merging([a], into: PKDrawing(strokes: [loop, b]), order: PKDrawing(strokes: [a, loop, b]))
        #expect(atFront.strokes.map(\.id) == [a, loop, b].map(\.id))
    }
}

// Findings from a gesture review: taps, waits and leftovers that turned into the wrong action.
@MainActor
struct GestureReviewTests {
    private func writeAndLoop(_ text: String, harness: GestureHarness, at origin: CGPoint = CGPoint(x: 120, y: 200)) {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: origin)
        harness.pencil(strokes)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
    }

    // A finger tap jitters a few points; on a loop still being read it must confirm the command, not drag the loop.
    @Test func tapJitterOnALoopBeingReadStillRunsTheCommand() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "red", delay: .milliseconds(300)))
        writeAndLoop("red", harness: harness)
        #expect(harness.session.proposal?.isReading == true)
        #expect(harness.session.pendingSelection != nil)
        harness.session.grabPendingSelection()
        #expect(!harness.session.adoptGrabbedSelection(draggedBy: 4), "a tap's jitter doesn't take the loop")
        #expect(harness.session.selection == nil)
        await harness.tapProposal()
        #expect(harness.tools.colorName == "Red")
        #expect(harness.session.selection == nil)
    }

    @Test func clearDragOnAWaitingLoopTakesItAtOnce() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "hello", delay: .milliseconds(300)))
        writeAndLoop("hello", harness: harness)
        harness.session.grabPendingSelection()
        #expect(harness.session.adoptGrabbedSelection(draggedBy: InkGestureSession.pendingDragDistance + 4))
        #expect(harness.session.selection != nil)
        #expect(harness.session.proposal == nil)
    }

    @Test func dragTakesOnlyTheLoopItCameDownOn() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "hello", delay: .milliseconds(10)))
        writeAndLoop("hello", harness: harness)
        await harness.waitForRecognition()
        harness.session.grabPendingSelection()
        writeAndLoop("world", harness: harness, at: CGPoint(x: 120, y: 500))
        await harness.waitForRecognition()
        #expect(harness.session.pendingSelection != nil)
        #expect(!harness.session.adoptGrabbedSelection(draggedBy: 40), "a loop drawn mid-drag isn't the one grabbed")
        #expect(harness.session.selection == nil)
    }

    // The cap on waiting for a read used to wait out the whole read anyway.
    @Test func tapDuringAStuckReadIsCapped() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "red", delay: .seconds(3)))
        harness.session.recognitionWait = .milliseconds(100)
        writeAndLoop("red", harness: harness)
        #expect(harness.session.proposal?.isReading == true)
        let started = ContinuousClock.now
        await harness.tapProposal()
        let took = ContinuousClock.now - started
        #expect(took < .milliseconds(500), "took \(took)")
        #expect(harness.session.selection != nil, "an unread loop selects its ink")
        #expect(harness.tools.colorName == "Black")
    }

    // A tap near an underline opened the menu (and erased the line) for 5 s, even after more writing.
    @Test func tapNearAnOlderLineAfterMoreWritingKeepsIt() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 330), to: CGPoint(x: 420, y: 336))
        harness.pencil([line])
        harness.session.flushDeferred()
        harness.pencil(InkGestureSynthesizer.handwriting("more", origin: CGPoint(x: 120, y: 420)))
        harness.session.flushDeferred()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 260, y: 340))
        #expect(harness.session.menu == nil)
        #expect(harness.drawing.strokes.contains { $0.id == line.id })
    }

    // Undo is a change too: the line is no longer the last thing done.
    @Test func tapNearALineAfterAnUndoOpensNothing() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 330), to: CGPoint(x: 420, y: 336))
        harness.pencil([line])
        harness.session.flushDeferred()
        harness.session.performMenuAction(.paper(.grid), pageID: harness.pageID)
        harness.session.undo()
        #expect(harness.paper == .blank)
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 260, y: 340))
        #expect(harness.session.menu == nil)
        #expect(harness.drawing.strokes.contains { $0.id == line.id })
    }

    // The barrel's double tap leaves no mark, so the dot of an "i" written right after it is ink.
    @Test func dotWrittenRightAfterTheBarrelDoubleTapStays() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .eraser
        harness.tools.previousTool = .pen
        harness.session.togglePenEraser(fromTaps: false)
        #expect(harness.tools.tool == .pen)
        let dot = InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300))
        harness.pencil([dot])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.map(\.id) == [dot.id])
    }

    // Gesture sizes were tuned at the page-fit zoom of 0.5; zoomed in, the same hand movement covers fewer page points.
    @Test func lineDrawnZoomedInOffersTheMenuByItsLengthOnScreen() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: 2) }
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 420, y: 702))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu), "120 page points, under the 160 a fit-zoom line needs")
    }

    // Seen on the iPad at 6x: a 73-point blank written after "in" offered the menu, and at 2x an 82-point line did; both
    // were written past. Every menu line the writer meant was 145 page points or longer.
    @Test(arguments: [(scale: 6.0, writesFirst: true, length: 73.0), (scale: 2.02, writesFirst: false, length: 82.0)])
    func shortLevelLineZoomedInStaysWriting(_ zoom: (scale: CGFloat, writesFirst: Bool, length: CGFloat)) async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { zoom.scale }
        if zoom.writesFirst {
            harness.pencil(InkGestureSynthesizer.handwriting("in", origin: CGPoint(x: 310, y: 563), style: InkGestureSynthesizer.Style(xHeight: 7)))
            harness.session.flushDeferred()
        }
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 333, y: 559), to: CGPoint(x: 333 + zoom.length, y: 561))
        harness.pencil([line])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.contains { $0.id == line.id }, "the line stays as ink")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 333 + zoom.length / 2, y: 560))
        #expect(harness.session.menu == nil, "a tap on it doesn't open the menu either")
    }

    @Test func lineDrawnZoomedOutMustBeLongerOnThePage() async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: 0.25) }
        let short = InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 500, y: 702))
        harness.pencil([short])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil, "200 page points is half that on screen")
        #expect(harness.drawing.strokes.map(\.id) == [short.id])
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 1200), to: CGPoint(x: 700, y: 1204))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
    }

    @Test func smallScratchZoomedInErasesTheSmallWordUnderIt() async throws {
        let small = InkGestureSynthesizer.Style(xHeight: 6)
        let hatch = (0...14).map { CGPoint(x: 99 + CGFloat($0) * 1.07, y: $0 % 2 == 0 ? 591 : 602) }
        let unscaled = GestureHarness()
        unscaled.pencil(InkGestureSynthesizer.handwriting("no", origin: CGPoint(x: 100, y: 600), style: small))
        unscaled.session.flushDeferred()
        let scratch = InkGestureSynthesizer.polyline(hatch)
        unscaled.pencil([scratch])
        unscaled.session.flushDeferred()
        #expect(unscaled.drawing.strokes.contains { $0.id == scratch.id }, "at the fit zoom an 11 pt zigzag is writing")

        let zoomed = GestureHarness()
        zoomed.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: 2) }
        zoomed.pencil(InkGestureSynthesizer.handwriting("no", origin: CGPoint(x: 100, y: 600), style: small))
        zoomed.session.flushDeferred()
        zoomed.pencil([InkGestureSynthesizer.polyline(hatch)])
        #expect(zoomed.drawing.strokes.isEmpty, "zoomed in 4x it is a hard scratch-out on screen")
    }

    // Seen on the iPad at 4.69x: loops scratched over one small letter took 4 to 6 strokes, the letters beside it too.
    // The same letters and loops at the fit zoom, written 4.69 times larger on the page, already erased only the "b".
    @Test(arguments: [(scale: 4.69, xHeight: 8.0), (scale: 1, xHeight: 37.5)])
    func smallLoopsZoomedInEraseOnlyTheLetterUnderThem(_ zoom: (scale: CGFloat, xHeight: CGFloat)) async throws {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { zoom.scale }
        let word = InkGestureSynthesizer.handwriting("abc", origin: CGPoint(x: 400, y: 600), style: InkGestureSynthesizer.Style(xHeight: zoom.xHeight))
        harness.pencil(word)
        harness.session.flushDeferred()
        let letter = InkGestureSynthesizer.bounds(of: [word[1], word[2]])
        let loops = (0...120).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            return CGPoint(x: letter.midX + CGFloat(index) * 0.01 * zoom.xHeight / 8 + cos(angle) * letter.width * 0.5,
                           y: letter.midY + sin(angle) * letter.height * 0.5)
        }
        harness.pencil([InkGestureSynthesizer.polyline(loops, pointsPerSecond: 15 * zoom.xHeight)])
        let remaining = Set(harness.drawing.strokes.map(\.id))
        #expect(!remaining.contains(word[1].id) && !remaining.contains(word[2].id), "the b is scratched out")
        #expect(remaining.contains(word[0].id), "the a beside it stays")
        #expect(remaining.contains(word[3].id), "the c beside it stays")
    }

    @Test func smallDialZoomedInIsADial() async throws {
        let center = CGPoint(x: 500, y: 700)
        func strokes() -> [PKStroke] {
            let circle = InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 11, gapFraction: 0.02)
            let line = InkGestureSynthesizer.line(from: CGPoint(x: center.x - 12, y: center.y), to: CGPoint(x: center.x + 12, y: center.y), start: Date().addingTimeInterval(0.6))
            return [circle, line]
        }
        let unscaled = GestureHarness()
        unscaled.pencil(strokes())
        unscaled.session.flushDeferred()
        #expect(unscaled.session.proposal == nil, "a 22 pt circle at the fit zoom is a theta")

        let zoomed = GestureHarness()
        zoomed.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: 2) }
        zoomed.pencil(strokes())
        zoomed.session.flushDeferred()
        #expect(zoomed.session.proposal?.proposal.kind == .semantic(.tool(.pen)))
    }

    @Test func gestureScaleFollowsTheZoomFromThePageFit() {
        #expect(InkGestureSession.gestureScale(forZoom: 0.5) == 1)
        #expect(InkGestureSession.gestureScale(forZoom: 2) == 4)
        #expect(InkGestureSession.gestureScale(forZoom: 0.25) == 0.5)
        #expect(InkGestureSession.gestureScale(forZoom: 0.001) == 0.1, "kept within reason at extreme zooms")
    }
}

// A loop with nothing inside picks out part of a PDF or picture page to capture.
@MainActor
struct AreaSelectionTests {
    @Test func emptyLoopOnABackgroundPageSelectsTheArea() async throws {
        let harness = GestureHarness()
        harness.session.environment.hasBackground = { _ in true }
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 300, y: 400, width: 260, height: 180))])
        #expect(harness.session.proposal?.label == "Tap to select")
        #expect(harness.session.proposal?.proposal.kind == .selection([]))

        await harness.tapProposal()
        let selection = try #require(harness.session.selection)
        #expect(selection.isArea)
        #expect((selection.outline?.count ?? 0) >= 3, "kept in the loop's shape for the capture")
        #expect(selection.bounds.contains(CGRect(x: 300, y: 400, width: 260, height: 180)))
        #expect(harness.drawing.strokes.isEmpty, "the loop is used up")

        harness.session.moveSelection(by: CGPoint(x: 80, y: 0), finished: true)
        #expect(harness.session.selection?.bounds == selection.bounds, "an area has nothing to move")
    }

    @Test func emptyLoopOnPlainPaperStaysInk() {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 300, y: 400, width: 260, height: 180))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

    // A circled answer or a drawn "O" on a worksheet is writing.
    @Test func smallEmptyLoopOnABackgroundPageStaysInk() {
        let harness = GestureHarness()
        harness.session.environment.hasBackground = { _ in true }
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 300, y: 400, width: 40, height: 30))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

    @Test func ignoredAreaOfferLeavesTheLoopAsInk() {
        let harness = GestureHarness()
        harness.session.environment.hasBackground = { _ in true }
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: 300, y: 400, width: 260, height: 180))])
        #expect(harness.session.proposal != nil)
        harness.pencil(InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 700, y: 900)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.session.selection == nil)
        #expect(harness.drawing.strokes.count >= 2, "the loop stays with the writing after it")
    }
}

@MainActor
final class GestureHarness {
    let tools: InkToolState
    let history = EditorHistoryController()
    let session: InkGestureSession
    let pageID = UUID()
    var drawing = PKDrawing()
    var paper = PaperStyle.blank
    var now: TimeInterval = 1_000

    init(recognizer: any InkGestureTextRecognizing = InkGestureTextRecognizer()) {
        let suite = "EtchTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: InkGestureTrace.enabledKey)
        tools = InkToolState(defaults: defaults)
        session = InkGestureSession(
            tools: tools,
            history: history,
            recognizer: recognizer,
            trace: InkGestureTrace(
                defaults: defaults,
                fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).jsonl")
            )
        )
        session.environment = InkGestureSession.Environment(
            drawing: { [unowned self] _ in drawing },
            applyDrawing: { [unowned self] updated, _ in drawing = updated },
            paper: { [unowned self] _ in paper },
            setPaper: { [unowned self] updated, _ in paper = updated },
            now: { [unowned self] in now }
        )
        session.remoteMathPause = .zero
    }

    func pencil(_ strokes: [PKStroke]) {
        for stroke in strokes {
            let before = drawing
            let after = PKDrawing(strokes: before.strokes + [stroke])
            drawing = after
            session.strokeCommitted(pageID: pageID, before: before, after: after)
        }
    }

    @discardableResult
    func writeAndCircleAt(_ text: String) async -> [PKStroke] {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 120, y: 200))
        pencil(strokes)
        session.flushDeferred()
        pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        await waitForRecognition()
        return strokes
    }

    func writeAndCircle(_ text: String, style: InkGestureSynthesizer.Style = .neat) async -> InkGestureActiveProposal? {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 120, y: 200), style: style)
        pencil(strokes)
        session.flushDeferred()
        pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: strokes))])
        await waitForRecognition()
        return session.proposal
    }

    func waitForRecognition() async {
        for _ in 0..<200 where session.proposal?.isReading == true {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    // Waits for an "=" to be offered, taps it, and waits for its answer or failure to show; returns at once if nothing
    // is offered in time.
    // `explains` slides up onto Explain instead of tapping.
    func askForAnswer(polls: Int = 160, explains: Bool = false) async {
        for _ in 0..<polls where session.proposal?.mathStage != .offered { try? await Task.sleep(for: .milliseconds(25)) }
        guard session.proposal?.mathStage == .offered else { return }
        if explains { await session.confirmProposal(explains: true) } else { await tapProposal() }
        for _ in 0..<polls where session.proposal?.mathStage == .working { try? await Task.sleep(for: .milliseconds(25)) }
    }

    func tapProposal() async {
        guard let bounds = session.proposal?.proposal.bounds else {
            Issue.record("no proposal to tap")
            return
        }
        await session.fingerTap(pageID: pageID, point: CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

private extension InkGestureProposalKind {
    var isSemantic: Bool {
        if case .semantic = self { return true }
        return false
    }
}

// Stands in for a slow PencilKit read so the timing paths can be tested deterministically.
struct DelayedRecognizer: InkGestureTextRecognizing {
    let text: String
    let delay: Duration

    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        try? await Task.sleep(for: delay)
        return text
    }
}


@MainActor
final class FakeDictation: DictationListening {
    var onEvent: (@MainActor (DictationEvent) -> Void)?
    var stopped = false
    // What was being said when it was stopped: handed over as SpeechDictation does, then the stop.
    var speaking: String?

    func start(_ onEvent: @escaping @MainActor (DictationEvent) -> Void) async { self.onEvent = onEvent }
    func stop() {
        stopped = true
        if let speaking { onEvent?(.phrase(speaking)) }
        onEvent?(.stopped(reason: nil))
        onEvent = nil
    }
    func send(_ event: DictationEvent) { onEvent?(event) }
}

// A loop around a word used to wait while PencilKit read it. The words are usually written just before, so they're
// read while the writer pauses and a loop around exactly them takes that reading at once.
@MainActor
struct ReadAheadTests {
    actor CountingRecognizer: InkGestureTextRecognizing {
        private(set) var readAheads: [Set<UUID>] = []
        func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? { "red" }
        func readAhead(drawing: PKDrawing, strokeIDs: Set<UUID>, vocabulary: [String], accepts: @Sendable (String) -> Bool) async {
            readAheads.append(strokeIDs)
        }
    }

    @Test func aLoopAroundWordsJustReadTakesThatReading() async {
        let recognizer = InkGestureTextRecognizer(searchBudget: .seconds(5))
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200))
        let other = InkGestureSynthesizer.handwriting("blue", origin: CGPoint(x: 120, y: 400))
        let drawing = PKDrawing(strokes: word + other)
        let ids = Set(word.map(\.id))
        let accepts: @Sendable (String) -> Bool = { InkGestureSemanticParser.parse($0) != nil }
        await recognizer.readAhead(drawing: drawing, strokeIDs: ids, vocabulary: InkGestureSemanticParser.searchVocabulary, accepts: accepts)
        #expect(await recognizer.searchCount == 1)
        let looped = await recognizer.readings(drawing: drawing, strokeIDs: ids, vocabulary: InkGestureSemanticParser.searchVocabulary, accepts: accepts)
        #expect(await recognizer.searchCount == 1, "taken from the read-ahead")
        #expect(InkGestureSemanticParser.choose(from: looped) == "red")
        _ = await recognizer.readings(drawing: drawing, strokeIDs: Set(other.map(\.id)), vocabulary: InkGestureSemanticParser.searchVocabulary, accepts: accepts)
        #expect(await recognizer.searchCount == 2, "other strokes are read as usual")
    }

    @Test func aPauseAfterWritingReadsTheWordsAndAGestureEndsTheRun() async throws {
        let recognizer = CountingRecognizer()
        let harness = GestureHarness(recognizer: recognizer)
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200))
        harness.pencil(word)
        for _ in 0..<40 where await recognizer.readAheads.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
        #expect(await recognizer.readAheads == [Set(word.map(\.id))])

        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        try await Task.sleep(for: .milliseconds(400))
        #expect(await recognizer.readAheads.count == 1, "the loop isn't read as writing")
        #expect(harness.session.writingRun.strokeIDs.isEmpty, "the next words start a run of their own")
    }

    @Test func aLongRunIsntReadAhead() async throws {
        let recognizer = CountingRecognizer()
        let harness = GestureHarness(recognizer: recognizer)
        harness.pencil(InkGestureSynthesizer.handwriting("a long line of notes here", origin: CGPoint(x: 120, y: 200)))
        try await Task.sleep(for: .milliseconds(400))
        #expect(await recognizer.readAheads.isEmpty, "notes aren't read on every pause")
    }
}
