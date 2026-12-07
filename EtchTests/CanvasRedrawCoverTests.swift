import PencilKit
import Testing
import UIKit
@testable import Etch

// From the iPad (2026-11-19): "after moving, sometimes when I write, everything flashes as if being rerendered". A zoom
// that settles re-renders the page's ink (deferred to the lift when the Pencil is down), blank until PencilKit is done.
@MainActor
struct CanvasRedrawCoverTests {
    // Shown and drawn once, as a page on screen is; a view the render server hasn't drawn has no still to take.
    private func shownPage() async throws -> (window: UIWindow, container: PagedNotebookCanvasContainerView, surface: NotebookPageSurfaceView) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let container = PagedNotebookCanvasContainerView(frame: window.bounds)
        window.addSubview(container)
        window.isHidden = false
        let page = NotePage.make(order: 0)
        let ink = PKDrawing(strokes: (0..<12).map { row in
            InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 100 + CGFloat(row) * 40), to: CGPoint(x: 600, y: 120 + CGFloat(row) * 40))
        })
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: ink, assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        let surface = try #require(container.pageViews[page.id])
        surface.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        return (window, container, surface)
    }

    @Test func aRezoomIsCoveredUntilPencilKitHasRedrawn() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        #expect(surface.redrawCover == nil)

        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover, "the ink on screen is held under the canvas while it redraws")
        let index = try #require(surface.subviews.firstIndex(of: cover))
        #expect(surface.subviews.firstIndex(of: surface.canvasView) == index + 1, "under the canvas, so new ink draws over it")
        #expect(abs(cover.frame.minX - surface.canvasView.frame.minX) < 1 && abs(cover.frame.minY - surface.canvasView.frame.minY) < 1,
                "\(cover.frame) vs \(surface.canvasView.frame)")

        try await Task.sleep(for: .milliseconds(50))
        #expect(surface.redrawCover != nil, "still covering while PencilKit redraws")
        for _ in 0..<40 where surface.redrawCover != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(surface.redrawCover == nil, "uncovered once the tiles are drawn, at most a few seconds on")
        try await Task.sleep(for: .milliseconds(300))
        #expect(cover.superview == nil, "faded out and gone")
    }

    // Reported again 2026-11-23: a fixed 600 ms hold faded the still while a zoomed-in page was still blank.
    @Test func theStillStaysUntilEveryInkedTileIsDrawn() {
        #expect(!NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(100), blankTiles: 0), "never before the minimum hold")
        #expect(!NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(900), blankTiles: 2), "not while a tile under ink is blank")
        #expect(NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(200), blankTiles: 0))
        #expect(NotebookPageSurfaceView.redrawFinished(elapsed: .seconds(3), blankTiles: 2), "but not forever")
    }

    // From the iPad (2026-11-26): "after I zoom/scroll then write it blinks all text". Its tiles had pictures before
    // PencilKit drew them, so the still faded at 150 ms over a blank page; what the canvas shows decides now.
    @Test func theStillStaysUntilTheCanvasShowsTheInkAgain() {
        #expect(!NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(400), blankTiles: 0, inkShown: 20, inkBefore: 900),
                "tiles that look drawn but show almost no ink aren't done")
        #expect(NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(400), blankTiles: 0, inkShown: 850, inkBefore: 900),
                "ink back to within the thinning a new zoom gives is done")
        #expect(NotebookPageSurfaceView.redrawFinished(elapsed: .milliseconds(400), blankTiles: 0, inkShown: nil, inkBefore: nil),
                "with nothing to measure, the tiles decide as before")
        #expect(NotebookPageSurfaceView.redrawFinished(elapsed: .seconds(3), blankTiles: 0, inkShown: 0, inkBefore: 900), "never forever")
    }

    @Test func theInkOnScreenIsMeasuredFromTheCanvasAlone() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        let shown = try #require(surface.inkShownOnScreen())
        #expect(shown > 50, "the twelve lines show as inked pixels: \(shown)")
        surface.setDrawing(PKDrawing())
        try await Task.sleep(for: .milliseconds(300))
        #expect((surface.inkShownOnScreen() ?? 0) < shown / 4, "an empty canvas shows next to none")
    }

    @Test func inkErasedWhileCoveredUncovers() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        #expect(surface.redrawCover != nil)
        surface.noteCanvasDrawing(PKDrawing(strokes: Array(surface.drawing.strokes.dropFirst())))
        #expect(surface.redrawCover == nil, "a stroke the eraser took must not show through from the still")
    }

    @Test func inkAddedWhileCoveredKeepsTheStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover)
        let more = InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 700), to: CGPoint(x: 500, y: 720))
        surface.setDrawing(PKDrawing(strokes: surface.drawing.strokes + [more]))
        #expect(surface.redrawCover === cover, "a stroke added draws over the still; taking the still away flashed the page")
    }

    @Test func aSecondRezoomWhileCoveredKeepsTheFirstStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let first = try #require(surface.redrawCover)
        surface.setRenderZoom(surface.renderZoom / 1.5)
        surface.layoutIfNeeded()
        #expect(surface.redrawCover === first, "a still of a half-drawn canvas would show the blank")
        #expect(surface.subviews.filter { $0 !== surface.canvasView && $0 !== surface.paperView && $0 !== surface.imagesView }.count == 1)
    }

    @Test func replacedInkIsntCoveredByTheOldInk() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        #expect(surface.redrawCover != nil)
        surface.setDrawing(PKDrawing())
        #expect(surface.redrawCover == nil, "an erased stroke must not show through from the still")
    }

    // From the iPad (2026-11-30): a washed, blurred copy of the notebook index stayed over a canvas notebook opened from
    // it. The still must hold the page's own ink, never something drawn over the page when it was taken.
    @Test func theStillHoldsNothingDrawnOverThePage() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        let sheet = UIView(frame: CGRect(x: 60, y: 60, width: 640, height: 260))
        sheet.backgroundColor = UIColor(red: 1, green: 0, blue: 0, alpha: 1)
        window.addSubview(sheet)
        try await Task.sleep(for: .milliseconds(300))

        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover)
        sheet.removeFromSuperview()
        surface.canvasView.isHidden = true
        defer { surface.canvasView.isHidden = false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(cover.superview === surface)
        let cg = try #require(picture.cgImage)
        var red = 0, ink = 0
        for y in stride(from: 70, to: 310, by: 4) {
            for x in stride(from: 70, to: 690, by: 4) where Self.isRed(Self.pixel(of: cg, x: x, y: y)) { red += 1 }
        }
        for y in stride(from: 330, to: 600, by: 2) {
            for x in stride(from: 100, to: 600, by: 4) where Self.pixel(of: cg, x: x, y: y)[0] < 90 { ink += 1 }
        }
        #expect(ink > 20, "the still shows the page's ink below the sheet: \(ink) dark samples")
        #expect(red == 0, "the still holds the sheet that was over the page: \(red) red samples")
    }

    @Test func aCancelledWatchStillLiftsTheStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover)
        surface.redrawCoverTimeout?.cancel()
        for _ in 0..<10 where surface.redrawCover != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(surface.redrawCover == nil, "nothing else would ever lift it")
        try await Task.sleep(for: .milliseconds(300))
        #expect(cover.superview == nil)
    }

    // A page removed, or its notebook closed, mid-redraw.
    @Test func aPageLeavingTheScreenDropsItsStillAtOnce() async throws {
        let (window, container, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover)
        container.removeFromSuperview()
        #expect(surface.redrawCover == nil)
        #expect(cover.superview == nil, "gone, not fading over a page no one sees")
        #expect(surface.redrawCoverTimeout == nil)
    }

    private static func isRed(_ pixel: [UInt8]) -> Bool { pixel[0] > 200 && pixel[1] < 80 && pixel[2] < 80 }

    private static func pixel(of image: CGImage, x: Int, y: Int) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return pixel
    }

    // From the iPad (2026-11-30): "This book seems to lag as I scroll", an endless canvas whose window moved every
    // 0.3-2 s, each move and each 100 ms poll rendering the canvas on the main thread to count its ink.
    @Test func scrollingAnEndlessCanvasRendersNothingToCount() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        defer { window.isHidden = true }
        let container = PagedNotebookCanvasContainerView(frame: window.bounds)
        window.addSubview(container)
        window.isHidden = false
        let page = NotePage.make(order: 0)
        let ink = PKDrawing(strokes: (0..<400).map { i in
            let x = CGFloat(i % 20) * 60 + 40, y = CGFloat(i / 20) * 120 + 40
            return InkGestureSynthesizer.line(from: CGPoint(x: x, y: y), to: CGPoint(x: x + 40, y: y + 20))
        })
        container.update(pages: [NotebookCanvasPage(page: page, drawing: ink, assetURL: nil)], mode: .canvas,
                         configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false))
        container.layoutIfNeeded()
        let surface = try #require(container.pageViews[page.id])
        try await Task.sleep(for: .milliseconds(400))
        let measured = surface.inkMeasurements
        var covered = false
        for _ in 0..<40 {
            container.scrollView.contentOffset.y += 30
            container.layoutIfNeeded()
            covered = covered || surface.redrawCover != nil
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(covered, "the window moved under a still at least once")
        #expect(surface.inkMeasurements == measured, "no ink counted while scrolling")
        for _ in 0..<30 where surface.redrawCover != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(surface.redrawCover == nil, "lifted once the page stood still and its tiles were drawn")
        #expect(surface.inkMeasurements == measured, "a window move keeps its zoom, so its tiles decide")
    }

    // "Some text strobed as I wrote" (2026-11-30, 16:21): on the new build two stills lifted at the lift of a stroke
    // begun under them, the moment PencilKit redraws.
    @Test func theStillStaysWhileInkIsWrittenAndAMomentAfter() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setRenderZoom(surface.renderZoom * 1.8)
        surface.layoutIfNeeded()
        let cover = try #require(surface.redrawCover)
        surface.isUsingTool = true
        try await Task.sleep(for: .milliseconds(800))
        #expect(surface.redrawCover === cover, "kept while the Pencil writes")
        let measured = surface.inkMeasurements
        surface.isUsingTool = false
        try await Task.sleep(for: .milliseconds(80))
        #expect(surface.redrawCover === cover, "and a moment after the lift")
        #expect(surface.inkMeasurements == measured, "nothing counted while writing")
        for _ in 0..<40 where surface.redrawCover != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(surface.redrawCover == nil)
    }

    @Test func layoutThatChangesNothingTakesNoStill() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        surface.setNeedsLayout()
        surface.layoutIfNeeded()
        #expect(surface.redrawCover == nil)
    }

    // A snapped square drawn half: PencilKit left the tile above y 1024 without a picture (UI tests, 2026-11-20).
    @Test func aTileLeftBlankUnderInkIsFound() {
        let root = CALayer()
        let attachment = FakeCanvasAttachmentView(frame: CGRect(x: 0, y: 0, width: 1536, height: 2048))
        root.addSublayer(attachment.layer)
        let grid = CALayer()
        attachment.layer.addSublayer(grid)
        func tile(_ x: CGFloat, _ y: CGFloat, picture: Bool) {
            let layer = CALayer()
            layer.frame = CGRect(x: x, y: y, width: 512, height: 512)
            if picture { layer.contents = UIImage(systemName: "circle")?.cgImage }
            grid.addSublayer(layer)
        }
        tile(512, 512, picture: false)
        tile(512, 1024, picture: true)
        tile(0, 0, picture: false)
        let square = [CGRect(x: 648, y: 904, width: 240, height: 240)]
        #expect(NotebookPageSurfaceView.blankInkedTiles(in: root, ink: square, window: nil) == [CGRect(x: 512, y: 512, width: 512, height: 512)],
                "only the blank tile the ink crosses; the empty corner tile has no ink to show")
        #expect(NotebookPageSurfaceView.blankInkedTiles(in: grid, ink: square, window: nil).isEmpty, "only inside PencilKit's attachment view")
    }

    @Test func pencilKitsOwnTilesAreFoundAndDrawn() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        let tiles = NotebookPageSurfaceView.tiles(in: surface.canvasView.layer, window: window.layer)
        #expect(!tiles.isEmpty, "PencilKit's tile layers are found; if this fails, its layout changed and the check is blind")
        #expect(tiles.contains { $0.hasPicture }, "the inked tiles have their pictures")
        #expect(surface.checkTiles().isEmpty, "a page drawn as it should be isn't redrawn")
    }

    @Test func aRetileRedrawsEveryTileUnderTheCover() async throws {
        let (window, _, surface) = try await shownPage()
        defer { window.isHidden = true }
        let before = surface.canvasView.zoomScale
        surface.retile()
        #expect(abs(surface.canvasView.zoomScale - before * 0.999) < 1e-6, "a hair's re-zoom makes PencilKit redraw every tile")
        #expect(surface.redrawCover != nil, "and the still covers it")
        surface.retile()
        #expect(abs(surface.canvasView.zoomScale - before) < 1e-6, "the next one goes back")
    }
}

private final class FakeCanvasAttachmentView: UIView {}

