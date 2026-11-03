import PencilKit
import Testing
import UIKit
@testable import Etch

// Drives the canvas delegate in both callback orders; on an iPad the new stroke lands after the Pencil lifts.
@MainActor
struct CanvasStrokeCommitTests {
    @Test func strokeThatArrivesAfterThePencilLiftsIsCommitted() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.isEmpty)

        fixture.addStrokeAsPencilKitWould()
        #expect(fixture.commits.count == 1)
        #expect(fixture.commits.first?.after.strokes.count == 1)

        try await Task.sleep(for: .milliseconds(250))
        #expect(fixture.commits.count == 1, "the late check must not commit the same stroke again")
    }

    @Test func strokeThatArrivesBeforeThePencilLiftsIsCommittedOnce() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.addStrokeAsPencilKitWould()
        #expect(fixture.commits.isEmpty, "nothing commits while the Pencil is still down")
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.count == 1)

        try await Task.sleep(for: .milliseconds(250))
        #expect(fixture.commits.count == 1)
    }

    @Test func nextStrokeFlushesAStrokeWhoseChangeNotificationWasMissed() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.canvas.drawing = PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 50, y: 50))])
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        #expect(fixture.commits.count == 1)
    }

    // An eraser tap on blank paper leaves its touch open; a move or delete after it must not read as the writer's.
    @Test func changeMadeAfterATouchThatChangedNothingIsNotClaimedByTheNextStroke() async throws {
        let fixture = CanvasFixture()
        let original = InkGestureSynthesizer.line(from: CGPoint(x: 400, y: 400), to: CGPoint(x: 500, y: 420))
        fixture.container.applyDrawing(PKDrawing(strokes: [original]), to: fixture.pageID)
        fixture.use(.eraser)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.use(.pen)

        let moved = PKStroke(ink: original.ink, path: original.path, transform: CGAffineTransform(translationX: 80, y: 0), mask: nil)
        fixture.container.applyDrawing(PKDrawing(strokes: [moved]), to: fixture.pageID)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        #expect(fixture.commits.isEmpty, "the move is not a stroke")
        fixture.addStrokeAsPencilKitWould()
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)

        let commit = try #require(fixture.commits.last)
        let change = NotebookStrokeCommit(pageID: fixture.pageID, before: commit.before, after: commit.after)
        #expect(change.addedStrokes.count == 1, "only the new stroke was written")
        #expect(change.removedStrokeIDs.isEmpty, "the moved stroke's old copy was not erased by the writer")
        #expect(commit.before.strokes.map(\.id) == [moved.id])
    }

    @Test func strokeErasedMidTouchSurvivesAChangeAppliedDuringTheTouch() async throws {
        let fixture = CanvasFixture()
        let erased = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 400), to: CGPoint(x: 200, y: 420))
        let kept = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 600), to: CGPoint(x: 200, y: 620))
        fixture.container.applyDrawing(PKDrawing(strokes: [erased, kept]), to: fixture.pageID)
        fixture.use(.eraser)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.canvas.drawing = PKDrawing(strokes: [kept])
        let added = InkGestureSynthesizer.tap(at: CGPoint(x: 700, y: 700))
        fixture.container.applyDrawing(PKDrawing(strokes: [kept, added]), to: fixture.pageID)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)

        let commit = try #require(fixture.commits.last)
        let change = NotebookStrokeCommit(pageID: fixture.pageID, before: commit.before, after: commit.after)
        #expect(change.removedStrokeIDs == [erased.id], "the writer's erase is still theirs")
        #expect(change.addedStrokes.isEmpty, "ink the app added mid-touch is not the writer's")
    }

    // On an iPad a dot can start before the stroke before it lands; neither may be left out of the commits.
    @Test func strokeStartedBeforeThePreviousOneLandedIsCommittedToo() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        let first = fixture.addStrokeAsPencilKitWould()
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.isEmpty, "the second stroke hasn't landed yet")
        let second = fixture.addStrokeAsPencilKitWould(at: CGPoint(x: 400, y: 400))

        let added = fixture.commits.flatMap { NotebookStrokeCommit(pageID: fixture.pageID, before: $0.before, after: $0.after).addedStrokes.map(\.id) }
        #expect(added == [first.id, second.id])
        #expect(fixture.commits.last?.after.strokes.count == 2)
    }

    @Test func touchWhoseStrokeNeverLandsDoesNotHoldBackTheNext() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        try await Task.sleep(for: .milliseconds(650))
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.addStrokeAsPencilKitWould()
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.count == 1)
    }

    // Reported as gestures going dead after a color pick: the picked touch never lands a stroke, and writing on
    // quickly batched every later stroke into one commit no single-stroke gesture reads.
    @Test func touchTheColorPickerTookDoesNotHoldBackTheNextStroke() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.dropLiveInkStroke()
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        let stroke = fixture.addStrokeAsPencilKitWould()
        let commit = try #require(fixture.commits.last)
        #expect(fixture.commits.count == 1, "the stroke commits as soon as it lands")
        #expect(NotebookStrokeCommit(pageID: fixture.pageID, before: commit.before, after: commit.after).addedStrokes.map(\.id) == [stroke.id])
    }

    // A quick slide onto an ink picks at the lift; the line the slide drew goes whichever way the stroke lands.
    @Test(arguments: [true, false])
    func quickColorPickDropsTheSlideStroke(landsAfterTheLift: Bool) async throws {
        let fixture = CanvasFixture()
        var picked: [InkNamedColor] = []
        fixture.container.onPencilColorPick = { picked.append($0) }
        let now = ProcessInfo.processInfo.systemUptime
        let tip = CGPoint(x: 500, y: 700)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.showColorPicker(at: tip, time: now - 0.3)
        fixture.container.trackColorPicker(at: CGPoint(x: 500, y: 642), time: now - 0.2)
        fixture.container.trackColorPicker(at: CGPoint(x: 501, y: 642), time: now - 0.1)
        if !landsAfterTheLift { fixture.addStrokeAsPencilKitWould(at: tip, began: Date().addingTimeInterval(-0.3)) }
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.container.finishColorPicker(at: now)
        if landsAfterTheLift { fixture.addStrokeAsPencilKitWould(at: tip, began: Date().addingTimeInterval(-0.3)) }
        #expect(picked == [.black])
        #expect(fixture.commits.isEmpty, "the slide is not writing")
        #expect(fixture.canvas.drawing.strokes.isEmpty)

        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        let next = fixture.addStrokeAsPencilKitWould(at: CGPoint(x: 200, y: 300))
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.last?.after.strokes.map(\.id) == [next.id], "the stroke after the pick stays")
    }

    @Test func strokeThroughThePickerThatLiftsMovingStays() async throws {
        let fixture = CanvasFixture()
        var picked: [InkNamedColor] = []
        fixture.container.onPencilColorPick = { picked.append($0) }
        let now = ProcessInfo.processInfo.systemUptime
        let tip = CGPoint(x: 500, y: 700)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.showColorPicker(at: tip, time: now - 0.3)
        fixture.container.trackColorPicker(at: CGPoint(x: 500, y: 740), time: now - 0.04)
        fixture.container.trackColorPicker(at: CGPoint(x: 500, y: 760), time: now - 0.02)
        fixture.container.trackColorPicker(at: CGPoint(x: 500, y: 780), time: now)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.container.finishColorPicker(at: now)
        let stroke = fixture.addStrokeAsPencilKitWould(at: tip, began: Date().addingTimeInterval(-0.3))
        #expect(picked.isEmpty)
        #expect(fixture.commits.last?.after.strokes.map(\.id) == [stroke.id])
    }

    // The next touch's stroke landing shows the first touch's never will.
    @Test func touchWhoseStrokeNeverLandsStopsHoldingBackWhileWritingOn() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        try await Task.sleep(for: .milliseconds(30))
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        let stroke = fixture.addStrokeAsPencilKitWould(began: Date().addingTimeInterval(-0.02))
        let commit = try #require(fixture.commits.last)
        #expect(fixture.commits.count == 1)
        #expect(NotebookStrokeCommit(pageID: fixture.pageID, before: commit.before, after: commit.after).addedStrokes.map(\.id) == [stroke.id], "committed on its own, so gestures read it")
    }

    // The deferred flush and a confirm wait on this so they don't swap the drawing under a stroke still on its way.
    @Test func strokeLiftedButNotLandedIsInFlight() async throws {
        let fixture = CanvasFixture()
        #expect(!fixture.container.hasInkInFlight)
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        #expect(fixture.container.hasInkInFlight)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.container.hasInkInFlight, "on an iPad the stroke lands after the lift")
        fixture.addStrokeAsPencilKitWould()
        #expect(!fixture.container.hasInkInFlight)
    }

    @Test func pageStillLoadingTakesNoInk() {
        let fixture = CanvasFixture()
        fixture.show(isLoaded: false)
        #expect(!fixture.canvas.isUserInteractionEnabled, "ink written now would be saved over the page's file")
        fixture.show(isLoaded: true)
        #expect(fixture.canvas.isUserInteractionEnabled)
    }

    @Test func appliedDrawingIsNotReportedBackAsAChange() async throws {
        let fixture = CanvasFixture()
        var reported = 0
        fixture.container.onDrawingChanged = { _, _ in reported += 1 }
        fixture.container.applyDrawing(PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 50, y: 50))]), to: fixture.pageID)
        #expect(reported == 0, "the editor saves what it applies itself, and skips that while ink is lifted for a drag")
        fixture.addStrokeAsPencilKitWould()
        #expect(reported == 1)
    }

    @Test func touchThatNeverChangesTheDrawingCommitsNothing() async throws {
        let fixture = CanvasFixture()
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        try await Task.sleep(for: .milliseconds(250))
        #expect(fixture.commits.isEmpty)
    }
}

@MainActor
private final class CanvasFixture {
    let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
    let canvas: PKCanvasView
    let pageID: UUID
    let page: NotePage
    var commits: [(before: PKDrawing, after: PKDrawing)] = []

    init() {
        page = NotePage.make(order: 0)
        pageID = page.id
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PageDrawingLoad.empty, assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        canvas = try! #require(Self.canvases(in: container).first)
        container.onStrokeCommitted = { [unowned self] _, before, after, _ in commits.append((before, after)) }
    }

    // Assigning `drawing` makes PKCanvasView call canvasViewDrawingDidChange, as it does for a finished stroke.
    @discardableResult
    func addStrokeAsPencilKitWould(at point: CGPoint = CGPoint(x: 100, y: 100), began: Date? = nil) -> PKStroke {
        let stroke = InkGestureSynthesizer.line(from: point, to: CGPoint(x: point.x + 200, y: point.y + 20), start: began ?? Date())
        canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes + [stroke])
        return stroke
    }

    func show(isLoaded: Bool) {
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PageDrawingLoad.empty, assetURL: nil, isLoaded: isLoaded)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
    }

    // Passes the canvas's own strokes back, as the editor would, so only the tool changes.
    func use(_ kind: DrawingToolKind) {
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(strokes: canvas.drawing.strokes), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: kind, color: .black, width: 4, fingerDrawing: false)
        )
    }

    private static func canvases(in view: UIView) -> [PKCanvasView] {
        view.subviews.flatMap { subview -> [PKCanvasView] in
            if let canvas = subview as? PKCanvasView { return [canvas] }
            return canvases(in: subview)
        }
    }
}
