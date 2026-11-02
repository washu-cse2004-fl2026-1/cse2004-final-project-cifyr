import CoreGraphics
import PencilKit
import UIKit
import Testing
@testable import Etch

struct PagedNotebookCanvasLayoutTests {
    @Test func stacksPagesWithStableGapsAndCenteredFrames() {
        let layout = NotebookCanvasLayout.pages(sizes: [
            CGSize(width: 1_000, height: 1_400),
            CGSize(width: 800, height: 1_100)
        ])

        #expect(layout.pageFrames.count == 2)
        #expect(layout.pageFrames[0].minY == NotebookCanvasLayout.verticalPadding)
        #expect(layout.pageFrames[1].minY == layout.pageFrames[0].maxY + NotebookCanvasLayout.pageGap)
        #expect(layout.pageFrames[0].midX == layout.pageFrames[1].midX)
        #expect(layout.contentSize.width == 1_000 + NotebookCanvasLayout.horizontalPadding * 2)
        #expect(layout.contentSize.height == layout.pageFrames[1].maxY + NotebookCanvasLayout.verticalPadding)
    }

    @Test func canvasReachesAScreenPastWhatIsShownInEveryDirection() {
        let page = CGSize(width: 1_536, height: 2_048)
        let visible = CGRect(x: -5_000, y: -3_000, width: 1_000, height: 1_300)
        let extent = NotebookCanvasLayout.canvasExtent(current: nil, visible: visible, pageSize: page)

        #expect(extent.contains(visible.insetBy(dx: -visible.width, dy: -visible.height)), "room to scroll left, up, right and down")
        #expect(extent.contains(CGRect(origin: .zero, size: page)), "the sheet stays reachable")
        #expect(extent.minX < -5_000 && extent.minY < -3_000, "reaches negative page points")
    }

    @Test func canvasReachIsKeptUntilTheScreenNearsItsEdge() {
        let page = CGSize(width: 1_536, height: 2_048)
        let first = NotebookCanvasLayout.canvasExtent(current: nil, visible: CGRect(x: 0, y: 0, width: 1_000, height: 1_000), pageSize: page)
        let nudged = NotebookCanvasLayout.canvasExtent(current: first, visible: CGRect(x: -400, y: 300, width: 1_000, height: 1_000), pageSize: page)
        #expect(nudged == first, "a small scroll doesn't regrow it")

        let far = CGRect(x: -2_600, y: 0, width: 1_000, height: 1_000)
        let grown = NotebookCanvasLayout.canvasExtent(current: first, visible: far, pageSize: page)
        #expect(grown != first)
        #expect(grown.minX <= far.minX - far.width * 2, "regrown with room to spare")
    }

    @Test func canvasReachStopsWhereShiftedInkWouldGoNegative() {
        let page = CGSize(width: 1_536, height: 2_048)
        let reach = NotebookCanvasLayout.canvasInkOffset
        let nearWall = CGRect(x: -reach + 500, y: -reach + 800, width: 20_000, height: 27_000)
        let extent = NotebookCanvasLayout.canvasExtent(current: nil, visible: nearWall, pageSize: page)
        #expect(extent.minX == -reach && extent.minY == -reach)
        #expect(extent.maxX >= nearWall.maxX + nearWall.width, "still free to the right and down")
    }

    // Stroke IDs tie the canvas to history and gestures, so the shift into PencilKit's space must keep them.
    @Test func shiftedInkKeepsStrokeIDsAndComesBackToTheSamePlace() {
        let points = [CGPoint(x: -3_000.25, y: -40.5), CGPoint(x: -2_900, y: 12.75), CGPoint(x: -2_850.5, y: 60)].enumerated().map { index, location in
            PKStrokePoint(location: location, timeOffset: Double(index) * 0.02, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        var moved = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        moved.transform = CGAffineTransform(translationX: 12.3, y: -4.7)
        let page = PKDrawing(strokes: [moved, PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        let offset = NotebookCanvasLayout.canvasInkOffset

        let canvas = NotebookCanvasLayout.shiftedInk(page, by: offset)
        #expect(canvas.strokes.map(\.id) == page.strokes.map(\.id))
        #expect(canvas.bounds.minX > 0 && canvas.bounds.minY > 0, "PencilKit only takes ink at positive coordinates")
        #expect(abs(canvas.bounds.minX - (page.bounds.minX + offset)) < 0.001)

        let back = NotebookCanvasLayout.shiftedInk(canvas, by: -offset)
        #expect(back.strokes.map(\.id) == page.strokes.map(\.id))
        for (original, restored) in zip(page.strokes, back.strokes) {
            #expect(abs(original.renderBounds.minX - restored.renderBounds.minX) < 0.0001)
            #expect(abs(original.renderBounds.minY - restored.renderBounds.minY) < 0.0001)
        }
        #expect(NotebookCanvasLayout.shiftedInk(page, by: 0) == page, "paper pages hand PencilKit their drawing unchanged")
    }

    @Test func canvasInsetsMapTheReachAroundTheSheetAtTheZoom() {
        let page = CGSize(width: 1_000, height: 1_400)
        let extent = CGRect(x: -3_000, y: -2_000, width: 10_000, height: 8_000)
        let insets = NotebookCanvasLayout.canvasInsets(extent: extent, pageSize: page, zoom: 0.5)

        #expect(insets.left == 1_500)
        #expect(insets.top == 1_000)
        #expect(insets.right == (7_000 - 1_000) * 0.5)
        #expect(insets.bottom == (6_000 - 1_400) * 0.5)
    }

    @Test func recenterFitsAllTheInkWithAMargin() {
        let viewport = CGSize(width: 1_032, height: 1_376)
        let ink = CGRect(x: -8_000, y: 500, width: 12_000, height: 3_000)
        let target = NotebookCanvasLayout.recenterTarget(inkBounds: ink, pageSize: CGSize(width: 1_536, height: 2_048), viewportSize: viewport, homeZoom: 0.63)

        #expect(target.center == CGPoint(x: ink.midX, y: ink.midY))
        let shown = CGSize(width: viewport.width / target.zoom, height: viewport.height / target.zoom)
        #expect(shown.width >= ink.width && shown.height >= ink.height, "all of it on screen")
        let margin = NotebookCanvasLayout.recenterMargin
        #expect(abs(ink.width * target.zoom - (viewport.width - margin * 2)) < 0.01, "as close as the margin allows")
    }

    @Test func recenterDoesNotMagnifyALittleInk() {
        let target = NotebookCanvasLayout.recenterTarget(
            inkBounds: CGRect(x: 100, y: 100, width: 20, height: 10),
            pageSize: CGSize(width: 1_536, height: 2_048),
            viewportSize: CGSize(width: 1_032, height: 1_376),
            homeZoom: 0.63
        )
        #expect(target.zoom == 1)
    }

    @Test func recenterWithoutInkReturnsToTheOpeningSheet() {
        let page = CGSize(width: 1_536, height: 2_048)
        let target = NotebookCanvasLayout.recenterTarget(inkBounds: .zero, pageSize: page, viewportSize: CGSize(width: 1_032, height: 1_376), homeZoom: 0.63)
        #expect(target.center == CGPoint(x: 768, y: 1_024))
        #expect(target.zoom == 0.63)

        let nullInk = NotebookCanvasLayout.recenterTarget(inkBounds: .null, pageSize: page, viewportSize: CGSize(width: 1_032, height: 1_376), homeZoom: 0.63)
        #expect(nullInk.zoom == 0.63)
    }

    @Test func recenterOnAVastDrawingStopsAtTheMinimumZoom() {
        let target = NotebookCanvasLayout.recenterTarget(
            inkBounds: CGRect(x: 0, y: 0, width: 400_000, height: 1_000),
            pageSize: CGSize(width: 1_536, height: 2_048),
            viewportSize: CGSize(width: 1_032, height: 1_376),
            homeZoom: 0.63
        )
        #expect(target.zoom == NotebookCanvasLayout.canvasMinimumZoom)
    }

    @Test func canvasPaperCoversTheScreenOnThePatternGrid() {
        let spacing: CGFloat = 54
        let visible = CGRect(x: -1_234.5, y: 777.25, width: 900, height: 1_200)
        let frame = NotebookCanvasLayout.paperFrame(current: .zero, covering: visible, spacing: spacing)

        #expect(frame.contains(visible))
        #expect(frame.minX.truncatingRemainder(dividingBy: spacing) == 0, "lines stay at the same page points")
        #expect(frame.minY.truncatingRemainder(dividingBy: spacing) == 0)
        #expect(frame.width.truncatingRemainder(dividingBy: spacing) == 0)

        let scrolled = visible.offsetBy(dx: 60, dy: -40)
        #expect(NotebookCanvasLayout.paperFrame(current: frame, covering: scrolled, spacing: spacing) == frame, "kept while it still covers")
        let away = visible.offsetBy(dx: 5_000, dy: 0)
        let moved = NotebookCanvasLayout.paperFrame(current: frame, covering: away, spacing: spacing)
        #expect(moved.contains(away))
        #expect(moved.size == frame.size, "same size at the same zoom, so the pattern isn't rebuilt")
    }

    @Test func canvasPaperIsRemadeWhenZoomedFarIn() {
        let spacing: CGFloat = 54
        let wide = NotebookCanvasLayout.paperFrame(current: .zero, covering: CGRect(x: 0, y: 0, width: 4_000, height: 5_000), spacing: spacing)
        let close = CGRect(x: 1_000, y: 1_000, width: 250, height: 330)
        let remade = NotebookCanvasLayout.paperFrame(current: wide, covering: close, spacing: spacing)
        #expect(remade != wide)
        #expect(remade.contains(close))
        #expect(remade.width <= close.width * 3)
    }

    @Test func canvasPaperPatternFadesWhenZoomedFarOut() {
        #expect(NotebookCanvasLayout.paperPatternOpacity(zoom: 0.63, spacing: 54) == 1)
        #expect(NotebookCanvasLayout.paperPatternOpacity(zoom: 0.05, spacing: 54) == 0)
        let between = NotebookCanvasLayout.paperPatternOpacity(zoom: 0.2, spacing: 54)
        #expect(between > 0 && between < 1)
    }

    @Test func minimumZoomFitsTheWholePageInsideTheViewport() {
        let portrait = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: CGSize(width: 834, height: 1_194),
            pageSize: CGSize(width: 1_536, height: 2_048)
        )
        let landscape = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: CGSize(width: 1_194, height: 834),
            pageSize: CGSize(width: 1_536, height: 2_048)
        )

        #expect(abs(portrait - 0.5065104167) < 0.0001)
        #expect(abs(landscape - 0.3798828125) < 0.0001)
    }

    @Test func minimumZoomFitsTheLargestMixedPage() {
        let scale = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: CGSize(width: 834, height: 1_194),
            pageSizes: [
                CGSize(width: 1_536, height: 2_048),
                CGSize(width: 2_048, height: 1_536)
            ]
        )

        #expect(abs(scale - 0.3798828125) < 0.0001)
    }

    @Test func pageCreationRequiresDeliberateOverscroll() {
        let atBottom = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: 1_000,
            viewportHeight: 1_000,
            scaledContentHeight: 2_000,
            topInset: 0,
            bottomInset: 0
        )
        let halfway = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: 1_048,
            viewportHeight: 1_000,
            scaledContentHeight: 2_000,
            topInset: 0,
            bottomInset: 0
        )
        let armed = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: 1_110,
            viewportHeight: 1_000,
            scaledContentHeight: 2_000,
            topInset: 0,
            bottomInset: 0
        )

        #expect(atBottom == 0)
        #expect(halfway == 0.5)
        #expect(armed == 1)
    }

    @Test func pageCreationUsesTopInsetForShortCenteredContent() {
        let resting = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: -120,
            viewportHeight: 1_000,
            scaledContentHeight: 760,
            topInset: 120,
            bottomInset: 120
        )
        let pulled = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: -72,
            viewportHeight: 1_000,
            scaledContentHeight: 760,
            topInset: 120,
            bottomInset: 120
        )

        #expect(resting == 0)
        #expect(pulled == 0.5)
    }

    // A grown canvas page at 2x zoom on a 2x screen asked PencilKit for a texture past the GPU limit.
    @Test func renderZoomKeepsTheCanvasTextureUnderTheGPULimit() {
        let tall = CGSize(width: 1536, height: 6144)
        let capped = NotebookCanvasLayout.cappedRenderZoom(2, pageSize: tall, screenScale: 2, textureLimit: 8_192)
        #expect(tall.height * 2 * capped <= 8_192)
        #expect(NotebookCanvasLayout.cappedRenderZoom(1.5, pageSize: CGSize(width: 768, height: 1024), screenScale: 2, textureLimit: 16_384) == 1.5, "a normal page keeps its zoom")
    }

    @MainActor
    @Test func pagesZoomOutPastTheFitButSettleOnItWhenClose() {
        let fit: CGFloat = 0.5
        #expect(NotebookCanvasLayout.pageOverviewZoom < 0.5, "several pages fit on screen zoomed out")
        #expect(NotebookCanvasLayout.settledPageZoom(0.42, fit: fit) == fit, "a little past the fit springs back")
        #expect(NotebookCanvasLayout.settledPageZoom(0.53, fit: fit) == fit)
        #expect(NotebookCanvasLayout.settledPageZoom(0.25, fit: fit) == 0.25, "far out stays out")
        #expect(NotebookCanvasLayout.settledPageZoom(1.2, fit: fit) == 1.2, "zoomed in stays in")
    }

    @MainActor
    @Test func colorPickerPutsTwoInksAboveTheTipAndTwoBelow() {
        let area = CGRect(x: 0, y: 24, width: 1024, height: 1342)
        let tip = CGPoint(x: 500, y: 900)
        let offsets = PencilColorPickerView.offsets(for: tip, in: area)
        #expect(offsets.count == PencilColorPickerView.inks.count)
        #expect(offsets.filter { $0 < 0 }.count == 2 && offsets.filter { $0 > 0 }.count == 2)
        #expect(offsets.allSatisfy { abs($0) >= PencilColorPickerView.cell }, "no slot sits on the tip")
        let frame = PencilColorPickerView.frame(for: tip, in: area)
        #expect(frame.minY < 900 && frame.maxY > 900 && abs(frame.midX - 500) < 1)
        #expect(PencilColorPickerView.offsets(for: CGPoint(x: 500, y: 60), in: area).allSatisfy { $0 > 0 }, "all below near the top")
        #expect(PencilColorPickerView.offsets(for: CGPoint(x: 500, y: 1340), in: area).allSatisfy { $0 < 0 }, "all above near the bottom")
        #expect(PencilColorPickerView.frame(for: CGPoint(x: 4, y: 900), in: area).minX >= 8, "kept on screen")
    }

    @MainActor
    @Test func colorPickerFindsTheInkASlideReaches() {
        let area = CGRect(x: 0, y: 24, width: 1024, height: 1342)
        let tip = CGPoint(x: 500, y: 900)
        let picker = PencilColorPickerView(colors: PencilColorPickerView.inks, current: .black)
        picker.place(tip: tip, in: area)
        func index(_ dx: CGFloat, _ dy: CGFloat) -> Int? {
            picker.cellIndex(at: CGPoint(x: tip.x + dx - picker.frame.minX, y: tip.y + dy - picker.frame.minY))
        }
        #expect(index(0, 0) == nil, "lifting without sliding picks nothing")
        #expect(index(0, 18) == nil)
        #expect(index(0, -58) == 0)
        #expect(index(0, -106) == 1)
        #expect(index(14, 60) == 2, "a slightly off slide still counts")
        #expect(index(0, 106) == 3)
        #expect(index(0, 200) == nil)
        #expect(index(48, 60) == nil, "a stroke drifting sideways is writing, not a pick")
    }
}
