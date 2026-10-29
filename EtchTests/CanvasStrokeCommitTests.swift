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
        #expect(fixture.inklessTaps == 0)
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
    var commits: [(before: PKDrawing, after: PKDrawing)] = []
    var inklessTaps = 0

    init() {
        let page = NotePage.make(order: 0)
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        canvas = try! #require(Self.canvases(in: container).first)
        container.onStrokeCommitted = { [unowned self] _, before, after in commits.append((before, after)) }
        container.onInklessPencilTap = { [unowned self] _, _ in inklessTaps += 1 }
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
