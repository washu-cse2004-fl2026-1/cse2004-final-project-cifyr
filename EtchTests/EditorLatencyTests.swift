import PencilKit
import Testing
import UIKit
@testable import Etch

// What keeps writing and scrolling from re-rendering or redoing work they don't need.
@MainActor
struct EditorLatencyTests {
    @Test func workspaceValueNamesThePageAndCountsStrokesOnlyWhenAsked() {
        let pages = [UUID(), UUID(), UUID()]
        #expect(WorkspaceAccessibilityValue.value(activePageID: pages[1], pageIDs: pages, strokeCount: 5) == "Page 2 of 3, 5 strokes")
        #expect(WorkspaceAccessibilityValue.value(activePageID: nil, pageIDs: pages, strokeCount: nil) == "Page 1 of 3")
        #expect(WorkspaceAccessibilityValue.value(activePageID: nil, pageIDs: [], strokeCount: 0) == "Page 1 of 1, 0 strokes")
    }

    @Test func overlayIsToldAboutScrollingOnlyWhileItPinsSomethingToThePage() {
        let viewport = NotebookCanvasViewport()
        var showing = false
        viewport.isWatched = { showing }
        viewport.changed()
        #expect(viewport.revision == 0)
        showing = true
        viewport.changed()
        viewport.changed()
        #expect(viewport.revision == 2)
    }

    @Test func marchingDashesRunOnCoreAnimationUnlessMotionIsReduced() throws {
        let view = MarchingInkView()
        let path = CGPath(rect: CGRect(x: 10, y: 10, width: 100, height: 40), transform: nil)
        view.update(path: path, color: .red, lineWidth: 3, moves: true)
        let shape = try #require(view.layer as? CAShapeLayer)
        let march = try #require(shape.animation(forKey: "march") as? CABasicAnimation)
        #expect(march.keyPath == "lineDashPhase")
        #expect(shape.lineDashPattern == [9, 7.2].map { NSNumber(value: $0) })
        #expect(shape.path == path)

        // A scroll frame moves the path but leaves the running dashes alone.
        view.update(path: CGPath(rect: CGRect(x: 30, y: 10, width: 100, height: 40), transform: nil), color: .red, lineWidth: 3, moves: true)
        #expect(shape.animation(forKey: "march") === march)

        view.update(path: path, color: .red, lineWidth: 3, moves: false)
        #expect(shape.animation(forKey: "march") == nil)
    }

    @Test func aCanvasLeavingTheWindowMidTouchLetsGoOfThePencil() {
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 800, height: 1000))
        var reported: [Bool] = []
        container.onPencilActivity = { reported.append($0) }
        container.pencilTouchBegan()
        #expect(PencilActivity.isDown)

        container.willMove(toWindow: nil)
        #expect(!container.isPencilDown)
        #expect(!PencilActivity.isDown, "taps on controls after this are not the writing hand")
        #expect(reported == [true, false])
    }

    @Test func strokesComparedByIDInOrder() {
        let a = InkGestureSynthesizer.tap(at: CGPoint(x: 5, y: 5))
        let b = InkGestureSynthesizer.tap(at: CGPoint(x: 50, y: 5))
        #expect(PKDrawing(strokes: [a, b]).hasSameStrokes(as: PKDrawing(strokes: [a, b])))
        #expect(!PKDrawing(strokes: [a, b]).hasSameStrokes(as: PKDrawing(strokes: [b, a])))
        #expect(!PKDrawing(strokes: [a]).hasSameStrokes(as: PKDrawing(strokes: [a, b])))
    }

    // The quick path for a written stroke must say exactly what the full comparison says.
    @Test func strokeCommitFindsTheSameChangesEitherWay() {
        let strokes = (0..<5).map { InkGestureSynthesizer.tap(at: CGPoint(x: CGFloat($0) * 30, y: 10)) }
        let appended = NotebookStrokeCommit(pageID: UUID(), before: PKDrawing(strokes: Array(strokes[0..<3])), after: PKDrawing(strokes: strokes))
        #expect(appended.addedStrokes.map(\.id) == strokes[3...].map(\.id))
        #expect(appended.removedStrokeIDs.isEmpty)

        let erasedAndWritten = NotebookStrokeCommit(pageID: UUID(), before: PKDrawing(strokes: Array(strokes[0..<4])), after: PKDrawing(strokes: [strokes[0], strokes[2], strokes[3], strokes[4]]))
        #expect(erasedAndWritten.addedStrokes.map(\.id) == [strokes[4].id])
        #expect(erasedAndWritten.removedStrokeIDs == [strokes[1].id])

        let erased = NotebookStrokeCommit(pageID: UUID(), before: PKDrawing(strokes: strokes), after: PKDrawing(strokes: Array(strokes[0..<4])))
        #expect(erased.addedStrokes.isEmpty)
        #expect(erased.removedStrokeIDs == [strokes[4].id])
    }

    // The endless canvas holds its ink shifted; a stroke PencilKit appends is shifted back alone, landing where the
    // full shift would put it.
    @Test func endlessCanvasShiftsOnlyTheNewStrokeBack() throws {
        let surface = NotebookPageSurfaceView(pageID: UUID())
        surface.isEndless = true
        let written = (0..<3).map { InkGestureSynthesizer.line(from: CGPoint(x: -400 + CGFloat($0) * 50, y: 30), to: CGPoint(x: -300, y: 90)) }
        surface.setDrawing(PKDrawing(strokes: written))
        #expect(surface.drawing.strokes.map(\.id) == written.map(\.id))

        let offset = NotebookCanvasLayout.canvasInkOffset
        let added = InkGestureSynthesizer.line(from: CGPoint(x: offset - 900, y: offset + 12), to: CGPoint(x: offset - 700, y: offset + 40))
        surface.canvasView.drawing = PKDrawing(strokes: surface.canvasView.drawing.strokes + [added])

        let page = surface.drawing
        let expected = NotebookCanvasLayout.shiftedInk(surface.canvasView.drawing, by: -offset)
        #expect(page.strokes.map(\.id) == expected.strokes.map(\.id))
        for (incremental, full) in zip(page.strokes, expected.strokes) {
            #expect(abs(incremental.renderBounds.minX - full.renderBounds.minX) < 0.0001)
            #expect(abs(incremental.renderBounds.minY - full.renderBounds.minY) < 0.0001)
        }
        let last = try #require(page.strokes.last)
        #expect(abs(last.renderBounds.midX - (-800)) < 30, "the new stroke is back in page points")
        #expect(surface.drawing == page, "an unchanged canvas reads as the same drawing")
    }

    @Test func canvasWindowMovesThePencilKitCanvasOnlyWhenItChanges() {
        let surface = NotebookPageSurfaceView(pageID: UUID())
        surface.isEndless = true
        surface.bounds = CGRect(x: -2_000, y: -2_000, width: 6_000, height: 6_000)
        let window = CGRect(x: -100, y: -50, width: 1_200, height: 900)
        surface.setCanvasWindow(window, paperCovering: CGRect(x: 100, y: 100, width: 800, height: 600))
        surface.layoutIfNeeded()
        let center = surface.canvasView.center
        let offset = surface.canvasView.contentOffset
        #expect(abs(center.x - window.midX) < 0.001 && abs(center.y - window.midY) < 0.001)

        surface.setCanvasWindow(window, paperCovering: CGRect(x: 150, y: 120, width: 800, height: 600))
        #expect(surface.canvasView.center == center)
        #expect(surface.canvasView.contentOffset == offset)
        #expect(surface.paperView.frame.contains(CGRect(x: 150, y: 120, width: 800, height: 600)), "the paper still covers the screen")
    }

    // The editor's cached notebook and page order must match a fresh search and sort after any library change.
    @Test func cachedPageOrderFollowsEveryLibraryChange() {
        var library = LibrarySnapshot()
        var open = Notebook.make(name: "Open")
        open.pages = [NotePage.make(order: 2), .make(order: 0), .make(order: 1)]
        library.notebooks = [.make(name: "Other"), open]
        let cache = OrderedPagesCache()
        func expectFresh(_ id: UUID, _ comment: Comment) {
            let fresh = library.notebooks.first { $0.id == id }
            let cached = cache.lookup(id, in: library)
            #expect(cached.notebook == fresh, comment)
            #expect(cached.pages.map(\.id) == (fresh?.pages.sorted { $0.order < $1.order } ?? []).map(\.id), comment)
        }

        expectFresh(open.id, "first read")
        #expect(cache.lookup(open.id, in: library).pages.map(\.order) == [0, 1, 2])
        library.notebooks[0].name = "Renamed"
        expectFresh(open.id, "another notebook changed")
        library.notebooks[1].pages[0].order = -1
        expectFresh(open.id, "a page moved to the front")
        library.notebooks[1].pages.append(.make(order: 3))
        expectFresh(open.id, "a page added")
        library.notebooks[1].name = "Open, renamed"
        expectFresh(open.id, "the notebook itself renamed")
        expectFresh(library.notebooks[0].id, "a different notebook asked for")
        library.notebooks.remove(at: 1)
        expectFresh(open.id, "the open notebook deleted")
        expectFresh(UUID(), "a notebook that never existed")
    }
}
