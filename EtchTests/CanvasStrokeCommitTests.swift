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
struct LiveShapeTests {
    private func lift(_ fixture: CanvasFixture, at point: CGPoint) {
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        fixture.container.pencilTouchEnded(PencilTouchObserver.Touch(location: point, duration: 1, travel: 300, endedAt: ProcessInfo.processInfo.systemUptime, restingTime: 0.3))
    }

    // Draw a rough line, hold, then keep moving: the far end follows the tip and lifting lands one clean line.
    @Test func aHeldLineFollowsTheTipAndLandsClean() throws {
        let fixture = CanvasFixture()
        var placed: [String] = []
        fixture.container.onShapePlaced = { _, name in placed.append(name) }
        let surface = try #require(fixture.canvas.superview)
        let rough = (0...60).map { CGPoint(x: 100 + CGFloat($0) * 4, y: 300 + sin(CGFloat($0) * 0.4) * 2) }
        let inView = rough.map { surface.convert($0, to: fixture.container) }
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.pencilHeld(inView)
        #expect(fixture.container.liveShape?.shape.name == "line")
        #expect(fixture.container.moveLiveShape(to: surface.convert(CGPoint(x: 420, y: 460), to: fixture.container)))
        lift(fixture, at: .zero)

        #expect(fixture.commits.count == 1)
        let added = try #require(fixture.commits.first?.after.strokes.last)
        let points = InkGestureSession.finePoints(of: added)
        #expect(points.first.map { $0.distance(to: CGPoint(x: 100, y: 300)) < 1 } == true, "it starts where the line began")
        #expect(points.last.map { $0.distance(to: CGPoint(x: 420, y: 460)) < 1 } == true, "and ends where the tip lifted: \(String(describing: points.last))")
        #expect(fixture.container.liveShape == nil)
        #expect(placed == ["line"])
    }

    // The editor holds each page's ink as the canvas reports it, saves that, and hands it back on every update. A
    // placed shape left out of the report was never saved and the next update took it off the page (iPad, 2026-11-18).
    @Test func aPlacedLineReachesTheEditorAndSurvivesItsNextUpdate() throws {
        let fixture = CanvasFixture()
        var editorDrawing = PKDrawing()
        var editorAtCommit: [UUID] = []
        var editorAtPlaced: [UUID] = []
        fixture.container.onDrawingChanged = { _, drawing in editorDrawing = drawing }
        fixture.container.onStrokeCommitted = { _, _, _, _ in editorAtCommit = editorDrawing.strokes.map(\.id) }
        fixture.container.onShapePlaced = { _, _ in editorAtPlaced = editorDrawing.strokes.map(\.id) }
        let surface = try #require(fixture.canvas.superview)
        let rough = (0...50).map { surface.convert(CGPoint(x: 390 + CGFloat($0) * 4, y: 860 - CGFloat($0) * 2.8), to: fixture.container) }
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.pencilHeld(rough)
        #expect(fixture.container.liveShape?.shape.name == "line")
        lift(fixture, at: .zero)

        let placed = try #require(fixture.canvas.drawing.strokes.last)
        #expect(editorDrawing.strokes.map(\.id) == [placed.id], "the editor saves the line")
        #expect(editorAtCommit == [placed.id], "the gesture session reads the page with the line in it")
        #expect(editorAtPlaced == [placed.id], "so it finds the line to offer its handles")

        fixture.show(editorDrawing)
        #expect(fixture.canvas.drawing.strokes.map(\.id) == [placed.id], "the editor's next update keeps the line on the page")
    }

    @Test func writingAfterAShapeCommitsOnItsOwn() throws {
        let fixture = CanvasFixture()
        let surface = try #require(fixture.canvas.superview)
        let rough = (0...60).map { surface.convert(CGPoint(x: 100 + CGFloat($0) * 4, y: 300), to: fixture.container) }
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.pencilHeld(rough)
        lift(fixture, at: .zero)
        #expect(fixture.commits.count == 1)

        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        let next = fixture.addStrokeAsPencilKitWould(at: CGPoint(x: 100, y: 600))
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)
        #expect(fixture.commits.count == 2)
        let second = try #require(fixture.commits.last)
        #expect(Set(second.after.strokes.map(\.id)).subtracting(second.before.strokes.map(\.id)) == [next.id], "only the new writing, the shape already landed")
    }

    @Test func aScribbleNeverSnapsToAShape() throws {
        let fixture = CanvasFixture()
        let surface = try #require(fixture.canvas.superview)
        let zigzag = (0...40).map { surface.convert(CGPoint(x: 100 + CGFloat($0) * 6, y: $0 % 2 == 0 ? 300 : 360), to: fixture.container) }
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.pencilHeld(zigzag)
        #expect(fixture.container.liveShape == nil)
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

    // What SwiftUI does on every editor update: the editor's copy of the page goes back to the canvas.
    func show(_ drawing: PKDrawing) {
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: drawing, assetURL: nil)],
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
