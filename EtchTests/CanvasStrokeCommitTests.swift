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
        fixture.container.canvasViewDidBeginUsingTool(fixture.canvas)
        fixture.container.canvasViewDidEndUsingTool(fixture.canvas)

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
    var commits: [(before: PKDrawing, after: PKDrawing)] = []

    init() {
        let page = NotePage.make(order: 0)
        pageID = page.id
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        canvas = try! #require(Self.canvases(in: container).first)
        container.onStrokeCommitted = { [unowned self] _, before, after, _ in commits.append((before, after)) }
    }

    // Assigning `drawing` makes PKCanvasView call canvasViewDrawingDidChange, as it does for a finished stroke.
    func addStrokeAsPencilKitWould() {
        let stroke = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 120))
        canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes + [stroke])
    }

    private static func canvases(in view: UIView) -> [PKCanvasView] {
        view.subviews.flatMap { subview -> [PKCanvasView] in
            if let canvas = subview as? PKCanvasView { return [canvas] }
            return canvases(in: subview)
        }
    }
}
