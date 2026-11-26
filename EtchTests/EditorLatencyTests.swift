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

    // The endless canvas appends each written stroke to the page it last read instead of rebuilding it. Whatever the
    // canvas goes through (writing, PencilKit-style appends, erasing, the app setting ink, quiet reads), the page read
    // must hold exactly the strokes a full shift of the canvas would, and save and load the same.
    @Test(arguments: Array(UInt64(1)...4))
    func endlessCanvasPageMatchesAFullShiftThroughAnyEdits(seed: UInt64) throws {
        var random = StoreFuzzTests.SeededRandom(state: seed &* 104_729)
        let offset = NotebookCanvasLayout.canvasInkOffset
        let surface = NotebookPageSurfaceView(pageID: UUID())
        surface.isEndless = true
        func writing(_ count: Int) -> [PKStroke] {
            let origin = CGPoint(x: CGFloat.random(in: -600...1_200, using: &random), y: CGFloat.random(in: -400...900, using: &random))
            var strokes = InkGestureSynthesizer.handwriting("notes x=4", origin: origin)
            if Bool.random(using: &random) {
                let moved = CGAffineTransform(translationX: CGFloat.random(in: -30...30, using: &random), y: 7.3)
                strokes = strokes.map { InkGestureSession.copy($0, transformedBy: moved) }
            }
            return Array(strokes.prefix(count))
        }
        func onCanvas(_ strokes: [PKStroke]) -> [PKStroke] { NotebookCanvasLayout.shiftedStrokes(strokes, by: offset) }
        func expectFullShift(_ step: String) throws {
            let page = surface.drawing
            let full = NotebookCanvasLayout.shiftedInk(surface.canvasView.drawing, by: -offset)
            try Self.expectSameStrokes(page.strokes, full.strokes, step)
            let saved = page.dataRepresentation(), savedFull = full.dataRepresentation()
            try Self.expectSameStrokes(try PKDrawing(data: saved).strokes, try PKDrawing(data: savedFull).strokes, "\(step), saved and loaded")
            #expect(saved.count <= savedFull.count + savedFull.count / 50 + 512, "\(step): appending carries no growing history into the file (\(saved.count) vs \(savedFull.count) bytes)")
            #expect(surface.drawing == page, "\(step): an unchanged canvas reads as the same drawing")
        }

        surface.setDrawing(PKDrawing(strokes: (0..<12).flatMap { _ in writing(9) }))
        try expectFullShift("start")
        for step in 0..<70 {
            let canvas = surface.canvasView.drawing
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<4:
                // Written: a stroke or two land at the end, as the test harnesses rebuild it.
                surface.canvasView.drawing = PKDrawing(strokes: canvas.strokes + onCanvas(writing(Int.random(in: 1...2, using: &random))))
            case 4..<7:
                // Written as PencilKit lands a stroke: appended to the canvas's own drawing, history and all.
                var landed = canvas
                landed.append(PKDrawing(strokes: onCanvas(writing(1))))
                surface.canvasView.drawing = landed
            case 7:
                var strokes = canvas.strokes
                if !strokes.isEmpty { strokes.remove(at: Int.random(in: 0..<strokes.count, using: &random)) }
                surface.canvasView.drawing = PKDrawing(strokes: strokes + (Bool.random(using: &random) ? onCanvas(writing(1)) : []))
            case 8:
                // The app sets the page: an undo, a gesture's change, a moved selection.
                var page = surface.drawing.strokes
                page.removeLast(min(page.count, Int.random(in: 0...3, using: &random)))
                surface.setDrawing(PKDrawing(strokes: page + writing(2)))
            default:
                break
            }
            try expectFullShift("seed \(seed) step \(step)")
        }
    }

    private static func expectSameStrokes(_ read: [PKStroke], _ full: [PKStroke], _ step: String) throws {
        try #require(read.map(\.id) == full.map(\.id), "\(step): the same strokes in the same order")
        for (a, b) in zip(read, full) {
            #expect(a.transform == b.transform, "\(step)")
            #expect(a.ink.inkType == b.ink.inkType && a.ink.color == b.ink.color, "\(step)")
            #expect(a.path.count == b.path.count && a.path.creationDate == b.path.creationDate, "\(step)")
            #expect(a.path.first?.location == b.path.first?.location && a.path.last?.size == b.path.last?.size, "\(step)")
            #expect(a.mask == nil && b.mask == nil, "\(step)")
            #expect(a.renderBounds == b.renderBounds, "\(step)")
        }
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

    private static let pen = DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)

    private func notebookCanvas(pages count: Int, mode: NotebookCanvasMode = .pages) -> (PagedNotebookCanvasContainerView, [NotebookCanvasPage]) {
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_024, height: 1_366))
        let pages = (0..<count).map { NotebookCanvasPage(page: NotePage.make(order: $0), drawing: PKDrawing(), assetURL: nil) }
        container.update(pages: pages, mode: mode, configuration: Self.pen)
        container.layoutIfNeeded()
        return (container, pages)
    }

    // The one map from page to view points must land every point where the view tree puts it.
    @Test(arguments: [NotebookCanvasMode.pages, .canvas])
    func outlinesLandWhereTheViewTreePutsThem(mode: NotebookCanvasMode) throws {
        let (container, pages) = notebookCanvas(pages: mode == .pages ? 3 : 1, mode: mode)
        container.scrollView.setZoomScale(container.scrollView.zoomScale * 1.7, animated: false)
        container.scrollView.contentOffset = CGPoint(x: container.scrollView.contentOffset.x + 40, y: container.scrollView.contentOffset.y + 900)
        let pageID = try #require(pages.last?.id)
        let surface = try #require(container.pageViews[pageID])
        let outline = [CGPoint(x: -300, y: -120), CGPoint(x: 0, y: 0), CGPoint(x: 412.5, y: 980.25), CGPoint(x: 5_000, y: 7_000)]
        let mapped = try #require(container.viewPaths(for: [outline], on: pageID).first)
        for (point, view) in zip(outline, mapped) {
            let expected = container.convert(point, from: surface)
            #expect(abs(view.x - expected.x) < 0.001 && abs(view.y - expected.y) < 0.001, "\(point): \(view) vs \(expected)")
        }
    }

    // SwiftUI hands every page back on each pass; one that changed nothing is skipped, but the editor's ink still wins
    // over a drawing the surface was given meanwhile.
    @Test func anUnchangedPageIsSkippedButTheEditorsInkStillWins() throws {
        let (container, pages) = notebookCanvas(pages: 2)
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 50, y: 50), to: CGPoint(x: 300, y: 80))])
        var shown = pages
        shown[0].drawing = ink
        container.update(pages: shown, mode: .pages, configuration: Self.pen)
        let surface = try #require(container.pageViews[pages[0].id])
        #expect(surface.drawing.strokes.map(\.id) == ink.strokes.map(\.id))

        let other = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 60, y: 400), to: CGPoint(x: 200, y: 420))])
        surface.setDrawing(other)
        container.update(pages: shown, mode: .pages, configuration: Self.pen)
        #expect(surface.drawing.strokes.map(\.id) == ink.strokes.map(\.id), "the page the editor holds goes back on")

        let eraser = DrawingToolConfiguration(kind: .eraser, color: .black, width: 4, fingerDrawing: false)
        container.update(pages: shown, mode: .pages, configuration: eraser)
        #expect(surface.canvasView.tool is PKEraserTool, "a new tool reaches every page")
    }

    // A scroll frame looks only near the screen; a page that drifts out of reach still gives back its sharp ink and
    // its picture's pixels, as it did when every page was looked at.
    @Test func aPageScrolledOutOfReachGivesBackItsDetail() throws {
        let (container, pages) = notebookCanvas(pages: 40)
        let first = try #require(container.pageViews[pages[0].id])
        #expect(container.detailRange != nil, "the layout looked at every page and noted the ones near the screen")
        let scroll = container.scrollView
        func visible() -> CGRect {
            let zoom = scroll.zoomScale
            return CGRect(x: scroll.contentOffset.x / zoom, y: scroll.contentOffset.y / zoom, width: scroll.bounds.width / zoom, height: scroll.bounds.height / zoom)
        }
        func step() { scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + scroll.bounds.height / 3) }
        // Off the screen's neighborhood but not yet far, where a page keeps what it has.
        while first.frame.intersects(visible().insetBy(dx: 0, dy: -visible().height)) { step() }
        #expect(first.frame.intersects(visible().insetBy(dx: 0, dy: -visible().height * 4)))
        first.setRenderZoom(container.targetRenderZoom + 1)
        first.paperView.pictureScale = 2
        step()
        #expect(first.requestedRenderZoom > container.targetRenderZoom + 0.5, "kept while still within a few screens")
        while scroll.contentOffset.y < scroll.contentSize.height - scroll.bounds.height { step() }
        #expect(abs(first.requestedRenderZoom - container.targetRenderZoom) < 0.02, "far pages let go of sharper ink")
        #expect(first.paperView.pictureScale < 1, "far pages keep a small stand-in")
        #expect(pages.suffix(2).map(\.id).contains { $0 == container.activePageID }, "the page on screen is still found")
    }

    @Test func pagesNearAPointAreFoundByHalving() {
        let frames = (0..<10).map { CGRect(x: 0, y: CGFloat($0) * 120, width: 80, height: 100) }
        #expect(NotebookCanvasLayout.indices(of: frames, overlappingRowsOf: CGRect(x: 0, y: 250, width: 10, height: 200)) == 2..<4)
        #expect(NotebookCanvasLayout.indices(of: frames, overlappingRowsOf: CGRect(x: 0, y: -500, width: 10, height: 100)).isEmpty)
        #expect(NotebookCanvasLayout.indices(of: frames, overlappingRowsOf: CGRect(x: 0, y: -50, width: 10, height: 5_000)) == 0..<10)
        #expect(NotebookCanvasLayout.nearest(in: frames, toMidY: 50) == 0)
        #expect(NotebookCanvasLayout.nearest(in: frames, toMidY: 110) == 0, "a tie goes to the upper page")
        #expect(NotebookCanvasLayout.nearest(in: frames, toMidY: 400) == 3)
        #expect(NotebookCanvasLayout.nearest(in: frames, toMidY: 9_000) == 9)
        #expect(NotebookCanvasLayout.nearest(in: [], toMidY: 0) == nil)
        for y in stride(from: -100, through: 1_400, by: 37) {
            let linear = frames.indices.min { abs(frames[$0].midY - CGFloat(y)) < abs(frames[$1].midY - CGFloat(y)) }
            #expect(NotebookCanvasLayout.nearest(in: frames, toMidY: CGFloat(y)) == linear, "y \(y)")
        }
    }
}
