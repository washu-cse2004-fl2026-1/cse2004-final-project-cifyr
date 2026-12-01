import PencilKit
import SwiftUI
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
    private static let wideExtent = CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)

    @Test func canvasWindowIsTheScreenWithAQuarterToSpareInWholePoints() {
        let visible = CGRect(x: 100.4, y: 200.6, width: 800, height: 600)
        let window = NotebookCanvasLayout.canvasWindow(current: nil, visible: visible, within: Self.wideExtent, maximumGrowth: 2.5)
        #expect(window.contains(visible))
        #expect(window == CGRect(x: -100, y: 50, width: 1201, height: 901))
    }

    @Test func canvasWindowStaysPutWhileTheScreenPansInsideIt() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
        let window = NotebookCanvasLayout.canvasWindow(current: nil, visible: visible, within: Self.wideExtent, maximumGrowth: 2.5)
        for step in 1...9 {
            let panned = visible.offsetBy(dx: CGFloat(step) * 20, dy: -CGFloat(step) * 15)
            #expect(NotebookCanvasLayout.canvasWindow(current: window, visible: panned, within: Self.wideExtent, maximumGrowth: 2.5) == window)
        }
        let past = visible.offsetBy(dx: 260, dy: 0)
        let moved = NotebookCanvasLayout.canvasWindow(current: window, visible: past, within: Self.wideExtent, maximumGrowth: 2.5)
        #expect(moved != window)
        #expect(moved.contains(past))
    }

    // A pinch in keeps the window (and PencilKit's texture) until it's far bigger than the screen; at rest it fits again.
    @Test func canvasWindowFollowsAZoomOnlyEveryFewSteps() {
        let start = CGRect(x: 0, y: 0, width: 800, height: 600)
        var window = NotebookCanvasLayout.canvasWindow(current: nil, visible: start, within: Self.wideExtent, maximumGrowth: 2.5)
        var moves = 0
        for step in 1...40 {
            let scale = pow(1.02, CGFloat(step))
            let visible = CGRect(x: start.midX - start.width / scale / 2, y: start.midY - start.height / scale / 2, width: start.width / scale, height: start.height / scale)
            let next = NotebookCanvasLayout.canvasWindow(current: window, visible: visible, within: Self.wideExtent, maximumGrowth: NotebookCanvasLayout.canvasWindowGrowthWhileMoving)
            if next != window { moves += 1 }
            window = next
            #expect(window.contains(visible))
        }
        #expect(moves <= 2, "a 2.2x pinch in moved the window \(moves) times")

        let settled = CGRect(x: 300, y: 250, width: 200, height: 150)
        let atRest = NotebookCanvasLayout.canvasWindow(current: window, visible: settled, within: Self.wideExtent, maximumGrowth: NotebookCanvasLayout.canvasWindowGrowthAtRest)
        #expect(atRest == NotebookCanvasLayout.canvasWindow(current: nil, visible: settled, within: Self.wideExtent, maximumGrowth: 2.5))
        #expect(NotebookCanvasLayout.canvasWindow(current: atRest, visible: settled, within: Self.wideExtent, maximumGrowth: NotebookCanvasLayout.canvasWindowGrowthAtRest) == atRest, "a fitted window is kept at rest")
    }

    // At rest the window must never be big enough for the texture cap to lower the render zoom (softer ink).
    @Test(arguments: [0.05, 0.4, 1.0, 2.5, 4.0] as [CGFloat])
    func canvasWindowAtRestRendersAtFullSharpness(zoom: CGFloat) {
        let screen = CGSize(width: 1366, height: 1024)
        let visible = CGRect(x: 5_000, y: -3_000, width: screen.width / zoom, height: screen.height / zoom)
        let window = NotebookCanvasLayout.canvasWindow(current: nil, visible: visible, within: Self.wideExtent.insetBy(dx: -1e7, dy: -1e7), maximumGrowth: NotebookCanvasLayout.canvasWindowGrowthAtRest)
        #expect(NotebookCanvasLayout.cappedRenderZoom(zoom, pageSize: window.size, screenScale: 2, textureLimit: 8_192 - 64) == zoom)
    }

    @Test func canvasWindowStaysInsideTheReach() {
        let extent = CGRect(x: -262_144, y: -262_144, width: 300_000, height: 300_000)
        let visible = CGRect(x: -262_144, y: -262_144, width: 800, height: 600)
        let window = NotebookCanvasLayout.canvasWindow(current: nil, visible: visible, within: extent, maximumGrowth: 2.5)
        #expect(window.minX >= extent.minX && window.minY >= extent.minY, "PencilKit drops ink at negative coordinates")
        #expect(window.contains(visible))
    }

    @Test func pagesTakeANewRenderZoomOnlyNearTheScreen() {
        let visible = CGRect(x: 0, y: 2_000, width: 1_600, height: 1_200)
        let onScreen = CGRect(x: 56, y: 2_100, width: 1_536, height: 1_988)
        let next = CGRect(x: 56, y: 3_400, width: 1_536, height: 1_988)
        let far = CGRect(x: 56, y: 20_000, width: 1_536, height: 1_988)
        #expect(NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: onScreen, visible: visible, current: 0.5, target: 0.8))
        #expect(NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: next, visible: visible, current: 0.5, target: 0.8), "the next page is ready before it scrolls in")
        #expect(!NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: far, visible: visible, current: 0.5, target: 0.8), "far pages wait until they come near")
        #expect(NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: far, visible: visible, current: 2, target: 0.8), "a far page lets go of sharper ink than it needs")
        #expect(!NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: onScreen, visible: visible, current: 0.8, target: 0.805), "already at the zoom")
    }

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
        let ink = CGRect(x: -2_000, y: 500, width: 3_000, height: 800)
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

    // The iPad's canvas: a night's notes near the sheet, then a few strokes 61,000 points up after the view jumped.
    @Test func recenterGoesToMostOfTheInkWhenItCantAllFit() {
        let page = CGSize(width: 1_536, height: 2_048), screen = CGSize(width: 820, height: 1_180)
        var strokes = (0..<200).map { index in CGRect(x: 3_800 + CGFloat(index % 20) * 40, y: 9_000 + CGFloat(index / 20) * 60, width: 30, height: 40) }
        strokes += (0..<12).map { index in CGRect(x: 3_900 + CGFloat(index) * 30, y: -50_600, width: 25, height: 40) }
        let target = NotebookCanvasLayout.recenterTarget(strokeBounds: strokes, pageSize: page, viewportSize: screen, homeZoom: 0.5)
        let notes = strokes.prefix(200).reduce(CGRect.null) { $0.union($1) }
        #expect(abs(target.center.x - notes.midX) < 1 && abs(target.center.y - notes.midY) < 1, "centered on \(target.center), not the notes at \(notes)")
        #expect(target.zoom >= NotebookCanvasLayout.canvasMinimumZoom)
    }

    // The crash: deleting a 14,410 x 10,660 point stroke rendered it at screen scale for the dissolve, past the GPU's
    // texture limit (the simulator aborts there too).
    @Test func aStrokeDrawnFarZoomedOutRendersInsideTheTextureLimit() {
        let points = [CGPoint(x: -4_594, y: -19_858), CGPoint(x: 9_816, y: -9_198)].map {
            PKStrokePoint(location: $0, timeOffset: 0, size: CGSize(width: 40, height: 40), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        let area = drawing.bounds.insetBy(dx: -6, dy: -6)
        let image = drawing.lightImage(from: area, scale: 2)
        let pixels = max(image.size.width, image.size.height) * image.scale
        #expect(pixels > 0 && pixels <= PKDrawing.maximumImagePixels + 1, "rendered \(pixels) px")
        #expect(PKDrawing.safeImageScale(for: CGRect(x: 0, y: 0, width: 300, height: 200), wanted: 2) == 2, "ordinary ink keeps its scale")
    }

    @Test func recenterOnInkThatFitsShowsAllOfIt() {
        let page = CGSize(width: 1_536, height: 2_048), screen = CGSize(width: 820, height: 1_180)
        let strokes = [CGRect(x: 100, y: 100, width: 50, height: 50), CGRect(x: 1_200, y: 1_800, width: 50, height: 50)]
        let byStroke = NotebookCanvasLayout.recenterTarget(strokeBounds: strokes, pageSize: page, viewportSize: screen, homeZoom: 0.5)
        let whole = NotebookCanvasLayout.recenterTarget(inkBounds: strokes[0].union(strokes[1]), pageSize: page, viewportSize: screen, homeZoom: 0.5)
        #expect(byStroke.center == whole.center && byStroke.zoom == whole.zoom)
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

        // The limiting side, less the fit margin on both ends: (834 - 28) / 1536 and (834 - 28) / 2048.
        #expect(abs(portrait - 0.5247395833) < 0.0001)
        #expect(abs(landscape - 0.3935546875) < 0.0001)
    }

    @Test func minimumZoomFitsTheLargestMixedPage() {
        let scale = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: CGSize(width: 834, height: 1_194),
            pageSizes: [
                CGSize(width: 1_536, height: 2_048),
                CGSize(width: 2_048, height: 1_536)
            ]
        )

        #expect(abs(scale - 0.3935546875) < 0.0001)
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
            contentOffsetY: 1_036,
            viewportHeight: 1_000,
            scaledContentHeight: 2_000,
            topInset: 0,
            bottomInset: 0
        )
        let armed = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: 1_072,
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
            contentOffsetY: -84,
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
        #expect(NotebookCanvasLayout.settledPageZoom(0.46, fit: fit) == fit, "a little past the fit springs back")
        #expect(NotebookCanvasLayout.settledPageZoom(0.45, fit: fit) == fit, "0.9 of the fit is the edge of the band")
        #expect(NotebookCanvasLayout.settledPageZoom(0.53, fit: fit) == fit, "1.06 of the fit is the other edge")
        #expect(NotebookCanvasLayout.settledPageZoom(0.42, fit: fit) == 0.42, "a deliberate zoom out stays")
        #expect(NotebookCanvasLayout.settledPageZoom(0.54, fit: fit) == 0.54, "a deliberate zoom in stays")
        #expect(NotebookCanvasLayout.settledPageZoom(0.25, fit: fit) == 0.25, "far out stays out")
        #expect(NotebookCanvasLayout.settledPageZoom(1.2, fit: fit) == 1.2, "zoomed in stays in")
    }

    // Wobble came from content a few points wider than the screen at the fit.
    @Test(arguments: [
        CGSize(width: 834, height: 1_194), CGSize(width: 1_194, height: 834),
        CGSize(width: 1_032, height: 1_376), CGSize(width: 1_376, height: 1_032),
        CGSize(width: 1_366, height: 1_024), CGSize(width: 2_400, height: 1_600)
    ])
    func pagesAtTheFitHaveNoSidewaysSlack(viewport: CGSize) {
        for sizes in [[CGSize(width: 1_536, height: 2_048)], [CGSize(width: 1_536, height: 1_988), CGSize(width: 2_048, height: 1_536)], [CGSize(width: 600, height: 800)]] {
            let layout = NotebookCanvasLayout.pages(sizes: sizes)
            let fit = NotebookCanvasLayout.minimumZoomScale(viewportSize: viewport, pageSizes: sizes)
            #expect(layout.contentSize.width * fit <= viewport.width + 0.001, "\(sizes) on \(viewport): \(layout.contentSize.width * fit) wide")
        }
    }

    @MainActor
    @Test func pagesZoomNoCloserThanInkRenders() throws {
        #expect(NotebookCanvasLayout.pageMaximumZoom == 3)
        let page = NotePage.make(order: 0)
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_032, height: 1_376))
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        #expect(container.scrollView.maximumZoomScale == NotebookCanvasLayout.pageMaximumZoom)
        let surface = try #require(container.pageViews[page.id])
        surface.setRenderZoom(container.scrollView.maximumZoomScale + 1)
        #expect(surface.renderZoom == container.scrollView.maximumZoomScale, "ink renders as sharp as the closest zoom")
        #expect(container.scrollView.isDirectionalLockEnabled)
        #expect(PagedNotebookCanvasContainerView.decelerationRate == UIScrollView.DecelerationRate.normal.rawValue, "the normal glide, as before")
    }

    // The sideways scroll-indicator inset would float the bar beside a zoomed-out column of pages.
    @MainActor
    @Test func scrollIndicatorKeepsToTheScreenEdge() {
        let page = NotePage.make(order: 0)
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_032, height: 1_376))
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        container.scrollView.setZoomScale(container.scrollView.minimumZoomScale, animated: false)
        container.centerZoomedContent()
        #expect(container.scrollView.contentInset.left > 100, "the zoomed-out column is centered")
        #expect(container.scrollView.verticalScrollIndicatorInsets.left == 0 && container.scrollView.verticalScrollIndicatorInsets.right == 0)
        #expect(container.scrollView.verticalScrollIndicatorInsets.top == container.scrollView.contentInset.top)
        #expect(container.scrollView.showsVerticalScrollIndicator)

        container.pencilTouchBegan()
        #expect(!container.scrollView.showsVerticalScrollIndicator, "hidden under the writing hand")
        #expect(container.scrollView.panGestureRecognizer.isEnabled, "the pan stays enabled; it just won't begin")
        container.willMove(toWindow: nil)
    }

    // Found in review: adding, deleting or moving pages kept the content's center, so a different page came on screen.
    @MainActor
    @Test func thePageOnScreenStaysWhenPagesChangeAroundIt() throws {
        let pages = (0..<6).map { NotePage.make(order: $0) }
        let configuration = DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        func items(_ list: [NotePage]) -> [NotebookCanvasPage] { list.map { NotebookCanvasPage(page: $0, drawing: PKDrawing(), assetURL: nil) } }
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_032, height: 1_376))
        container.update(pages: items(pages), mode: .pages, configuration: configuration)
        container.layoutIfNeeded()
        container.scrollToPage(id: pages[4].id, animated: false)
        container.updateActivePage()
        #expect(container.activePageID == pages[4].id)

        container.update(pages: items(Array(pages.dropFirst())), mode: .pages, configuration: configuration)
        container.layoutIfNeeded()
        #expect(container.activePageID == pages[4].id, "deleting page 1 keeps page 5 on screen")

        let added = NotePage.make(order: 0)
        container.update(pages: items([added] + Array(pages.dropFirst())), mode: .pages, configuration: configuration)
        container.layoutIfNeeded()
        #expect(container.activePageID == pages[4].id, "adding a page above keeps it too")

        container.update(pages: items([pages[4], added] + pages.dropFirst().filter { $0.id != pages[4].id }), mode: .pages, configuration: configuration)
        container.layoutIfNeeded()
        #expect(container.activePageID == pages[4].id, "and moving it to the front follows it")
        container.willMove(toWindow: nil)
    }

    // A rotation while zoomed in keeps the same spot in the middle of the screen.
    @MainActor
    @Test func resizingWhileZoomedKeepsTheCenterInView() {
        let page = NotePage.make(order: 0)
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_032, height: 1_376))
        container.update(
            pages: [NotebookCanvasPage(page: page, drawing: PKDrawing(), assetURL: nil)],
            mode: .pages,
            configuration: DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)
        )
        container.layoutIfNeeded()
        let zoom = container.pageFitZoom * 2
        container.scrollView.setZoomScale(zoom, animated: false)
        container.centerZoomedContent()
        container.scrollView.contentOffset = CGPoint(x: 300, y: 900)
        let before = CGPoint(x: (300 + 1_032 / 2) / zoom, y: (900 + 1_376 / 2) / zoom)

        container.frame = CGRect(x: 0, y: 0, width: 1_376, height: 1_032)
        container.layoutIfNeeded()
        let after = container.visibleContentCenter(zoomScale: container.scrollView.zoomScale)
        #expect(container.scrollView.zoomScale == zoom)
        #expect(abs((after?.x ?? 0) - before.x) < 1 && abs((after?.y ?? 0) - before.y) < 1, "center moved from \(before) to \(String(describing: after))")
    }

    @Test func pullArmsAtTheThresholdWithoutAHold() {
        var pull = PageCreationPull()
        let partway = pull.update(progress: 0.5)
        #expect(!partway && !pull.isArmed)
        let reached = pull.update(progress: 1)
        #expect(reached, "arms the moment it reaches the threshold")
        #expect(pull.isArmed)
        let again = pull.update(progress: 1)
        #expect(!again, "arms once")
        #expect(pull.addsPage(releaseVelocity: 0))
    }

    @Test func armedPullAddsWhenLetGoAboveSixtyPercent() {
        var pull = PageCreationPull()
        _ = pull.update(progress: 1)
        _ = pull.update(progress: 0.65)
        #expect(pull.isArmed)
        #expect(pull.addsPage(releaseVelocity: 0.2), "eased back a little, still adds")
        _ = pull.update(progress: 0.55)
        #expect(!pull.isArmed, "eased back below 60% disarms")
        #expect(!pull.addsPage(releaseVelocity: 0))
        _ = pull.update(progress: 0.9)
        #expect(!pull.addsPage(releaseVelocity: 0), "pulling partway again doesn't re-arm")

        var short = PageCreationPull()
        _ = short.update(progress: 0.95)
        #expect(!short.addsPage(releaseVelocity: 0), "never armed")
    }

    @Test func aFlickIntoTheEndDoesNotAddAPage() {
        var pull = PageCreationPull()
        _ = pull.update(progress: 1)
        #expect(!pull.addsPage(releaseVelocity: 2.5))
        #expect(!pull.addsPage(releaseVelocity: PageCreationPull.flickVelocity))
        #expect(pull.addsPage(releaseVelocity: -0.5), "moving back toward the page at release still adds")
    }

    // UIKit only runs 0.998 or 0.99, so a throw is aimed where 0.994 would stop it: a third as far as UIKit's normal.
    @Test func throwsStopWhereTheChosenRateWould() throws {
        let minimum = CGPoint(x: -14, y: -40), maximum = CGPoint(x: -14, y: 20_000)
        let target = try #require(NotebookCanvasLayout.projectedScrollTarget(offset: CGPoint(x: -14, y: 5_000), velocity: CGPoint(x: 0, y: 3), rate: 0.994, minimum: minimum, maximum: maximum))
        #expect(abs(target.y - (5_000 + 3 * 0.994 / 0.006)) < 0.01)
        #expect(target.x == -14)
        let normal = try #require(NotebookCanvasLayout.projectedScrollTarget(offset: CGPoint(x: -14, y: 5_000), velocity: CGPoint(x: 0, y: 3), rate: 0.998, minimum: minimum, maximum: maximum))
        #expect(abs((normal.y - 5_000) / (target.y - 5_000) - 3.01) < 0.01, "about a third of UIKit's normal throw")
        let up = try #require(NotebookCanvasLayout.projectedScrollTarget(offset: CGPoint(x: -14, y: 300), velocity: CGPoint(x: 0, y: -8), rate: 0.994, minimum: minimum, maximum: maximum))
        #expect(up.y == -40, "held at the top")
        #expect(NotebookCanvasLayout.projectedScrollTarget(offset: CGPoint(x: -14, y: 20_090), velocity: CGPoint(x: 0, y: 1), rate: 0.994, minimum: minimum, maximum: maximum) == nil, "pulled past the end bounces as UIKit does")
    }

    @Test func farPagesKeepAStandInPicture() {
        let visible = CGRect(x: 0, y: 2_000, width: 1_600, height: 1_200)
        let onScreen = CGRect(x: 14, y: 2_100, width: 1_536, height: 1_988)
        let fewScreensOff = CGRect(x: 14, y: 6_000, width: 1_536, height: 1_988)
        let far = CGRect(x: 14, y: 40_000, width: 1_536, height: 1_988)
        #expect(NotebookCanvasLayout.pictureScale(pageFrame: onScreen, visible: visible, zoom: 0.6, screenScale: 2) == 1)
        #expect(NotebookCanvasLayout.pictureScale(pageFrame: onScreen, visible: visible, zoom: 1.5, screenScale: 2) == 2)
        #expect(NotebookCanvasLayout.pictureScale(pageFrame: fewScreensOff, visible: visible, zoom: 1.5, screenScale: 2) == 1)
        let standIn = NotebookCanvasLayout.pictureScale(pageFrame: far, visible: visible, zoom: 1.5, screenScale: 2)
        #expect(standIn > 0, "never blank")
        #expect(abs(far.height * standIn - NotebookCanvasLayout.pictureStandInPixels) < 0.5)
    }

    @Test func inkFanOpensTowardThePageAndPicksTheSliceTheFingerIsIn() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1300)
        let fan = IslandInkFan(center: CGPoint(x: 40, y: 650), area: area)
        #expect(fan.angles.count == IslandInkFan.inks.count + 2, "four inks and two tools")
        #expect(fan.radius == IslandInkFan.radius, "beside the middle of an edge the fan needs no turning or reaching")
        for index in fan.angles.indices {
            let swatch = fan.position(of: index)
            #expect(swatch.x > fan.center.x, "a fan from the left edge opens to the right")
            #expect(fan.index(at: swatch) == index)
            let past = CGPoint(x: fan.center.x + (swatch.x - fan.center.x) * 2, y: fan.center.y + (swatch.y - fan.center.y) * 2)
            #expect(fan.index(at: past) == index, "sliding past a swatch still picks it")
        }
        #expect(fan.index(at: CGPoint(x: 60, y: 660)) == nil, "letting go near the button picks nothing")
        #expect(fan.index(at: CGPoint(x: -60, y: 650)) == nil, "nothing behind the button")
    }

    @Test func inkFanOffersTheTwoToolsNotInHandAfterTheInks() {
        let inks = IslandInkFan.inks.map(IslandInkFan.Slot.ink)
        let expected: [DrawingToolKind: [DrawingToolKind]] = [
            .pen: [.highlighter, .eraser],
            .highlighter: [.pen, .eraser],
            .eraser: [.pen, .highlighter],
            .lasso: [.pen, .eraser]
        ]
        for (active, offered) in expected {
            let fan = IslandInkFan(center: CGPoint(x: 960, y: 600), area: CGRect(x: 0, y: 0, width: 1000, height: 1300), activeTool: active)
            #expect(fan.slots == inks + offered.map(IslandInkFan.Slot.tool), "with the \(active.rawValue) in hand")
            #expect(!fan.slots.contains(.tool(active)), "the tool in hand isn't offered")
        }
    }

    @Test func inkFanLeavesAGapBetweenInksAndTools() {
        let fan = IslandInkFan(center: CGPoint(x: 960, y: 600), area: CGRect(x: 0, y: 0, width: 1000, height: 1300))
        let steps = zip(fan.angles, fan.angles.dropFirst()).map { $1 - $0 }
        let inkCount = IslandInkFan.inks.count
        for (index, step) in steps.enumerated() where index != inkCount - 1 {
            #expect(abs(step - fan.spacing) < 1e-9, "swatches within a group sit evenly")
        }
        #expect(abs(steps[inkCount - 1] - (fan.spacing + IslandInkFan.groupGap)) < 1e-9, "the tools sit apart from the inks")
        let neighbors = hypot(fan.position(of: 1).x - fan.position(of: 0).x, fan.position(of: 1).y - fan.position(of: 0).y)
        let across = hypot(fan.position(of: inkCount).x - fan.position(of: inkCount - 1).x,
                           fan.position(of: inkCount).y - fan.position(of: inkCount - 1).y)
        #expect(neighbors > IslandInkFan.swatch, "swatches don't overlap")
        #expect(across - IslandInkFan.swatch > 4 * (neighbors - IslandInkFan.swatch), "the gap reads clearly wider: \(across) vs \(neighbors)")
        // Halfway across the gap is neither the last ink nor the first tool.
        let middle = (fan.angles[inkCount - 1] + fan.angles[inkCount]) / 2
        let inGap = CGPoint(x: fan.center.x + fan.radius * cos(middle), y: fan.center.y + fan.radius * sin(middle))
        #expect(fan.index(at: inGap) == nil, "letting go in the gap picks nothing")
    }

    @Test func inkFanFromACornerStaysOnScreen() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1300)
        for corner in [CGPoint(x: 40, y: 40), CGPoint(x: 960, y: 1260), CGPoint(x: 500, y: 1270), CGPoint(x: 30, y: 110)] {
            let fan = IslandInkFan(center: corner, area: area)
            for index in fan.angles.indices {
                let swatch = fan.position(of: index)
                #expect(area.insetBy(dx: IslandInkFan.swatch / 2, dy: IslandInkFan.swatch / 2).contains(swatch), "\(swatch) from \(corner)")
                #expect(fan.index(at: swatch) == index, "every swatch is still pickable from \(corner)")
            }
            let first = fan.position(of: 0), second = fan.position(of: 1)
            #expect(hypot(second.x - first.x, second.y - first.y) > IslandInkFan.swatch, "turned or reached, swatches still don't overlap")
        }
    }

    @MainActor @Test func switchingToolsRemembersTheOneLeft() throws {
        let defaults = try #require(UserDefaults(suiteName: "switchingToolsRemembersTheOneLeft"))
        defaults.removePersistentDomain(forName: "switchingToolsRemembersTheOneLeft")
        let tools = InkToolState(defaults: defaults)
        tools.switchTool(to: .highlighter)
        #expect(tools.tool == .highlighter)
        #expect(tools.previousTool == .pen)
        tools.switchTool(to: .highlighter)
        #expect(tools.previousTool == .pen, "picking the tool in hand changes nothing")
        tools.switchTool(to: .eraser)
        #expect(tools.tool == .eraser)
        #expect(tools.previousTool == .highlighter)
    }
}

// Touches that look like taps or picks while the writing hand is busy.
@MainActor
struct WritingHandTests {
    // Writing keeps restarting the rest, so the hold never comes due mid-stroke; a still tip makes it due once.
    @Test func pencilRestNeedsTheTipToStayPut() {
        var rest = PencilRest(anchor: .zero, startedAt: 0)
        for step in 1...250 {
            let time = Double(step) * 0.004
            let restarted = rest.moved(to: CGPoint(x: CGFloat(step) * 5, y: 0), at: time)
            #expect(restarted)
            #expect(rest.remaining(until: 0.25, at: time) > 0)
        }
        let restedAt = 250 * 0.004
        let wobbled = rest.moved(to: CGPoint(x: 1252, y: 2), at: restedAt + 0.1)
        #expect(!wobbled, "a wobble within 4 pt is still resting")
        #expect(rest.remaining(until: 0.25, at: restedAt + 0.2) > 0)
        #expect(rest.remaining(until: 0.25, at: restedAt + 0.26) <= 0)
    }

    @Test func historyTapsRightAfterWritingAreTheHand() {
        let lift: TimeInterval = 100
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 1, pencilDown: false, lastPencilLiftAt: lift))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 1, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift), "a one-finger tap soon after writing still lands")
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 1, beganAt: lift + 5, pencilDown: true, lastPencilLiftAt: lift))
    }

    // Asked for on 2026-11-23: two fingers undo and three redo, as in other ink apps. A pinch held still also lifts as a
    // two-finger tap, so only a quick one counts.
    @Test func aQuickTwoFingerTapUndoesAndThreeRedo() {
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.12) == .undo)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.8) == nil, "a pinch that rested without moving")
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 3, held: 0.5) == .redo)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 4, held: 0.1) == nil)
    }

    // From the iPad (2026-11-29, 16:01:22): a quick pinch out, fingers down at 17309.05 s and up 0.248 s later, undid a
    // delete; the page's zoom began at 17309.08. Two empty undos on 2026-11-30 came the same way.
    @Test func aQuickPinchIsntATwoFingerTap() {
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.248, fingersDownAt: 17309.05, pinchBeganAt: 17309.08) == nil)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.297, fingersDownAt: 9.09, pinchBeganAt: 9.15) == nil)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 3, held: 0.2, fingersDownAt: 9.09, pinchBeganAt: 9.15) == nil)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.15, fingersDownAt: 20, pinchBeganAt: 17309.08 - 17300) == .undo,
                "a pinch that ended before the fingers came down doesn't stop a later tap")
    }

    @MainActor @Test func aPageZoomMarksWhenThePinchBegan() {
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        let before = ProcessInfo.processInfo.systemUptime
        container.scrollViewWillBeginZooming(container.scrollView, with: nil)
        #expect(container.lastPinchBeganAt >= before)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.2, fingersDownAt: before, pinchBeganAt: container.lastPinchBeganAt) == nil)
    }

    // From the iPad (2026-11-30 20:30:23, 40EDE844): fingers down at 22.838, the page began scrolling at 22.855 and
    // they lifted at 23.002; the tap undid a delete the user then made again by hand. 15:48:00 and 16:08:27 were redone.
    @MainActor @Test func aQuickScrollIsntATwoFingerTap() {
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 820, height: 1180))
        let fingersDown = ProcessInfo.processInfo.systemUptime
        container.scrollViewWillBeginDragging(container.scrollView)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.164, fingersDownAt: fingersDown, pinchBeganAt: container.lastPinchBeganAt) == nil)
        #expect(PagedNotebookCanvasContainerView.historyTap(fingers: 2, held: 0.1, fingersDownAt: container.lastPinchBeganAt + 0.5, pinchBeganAt: container.lastPinchBeganAt) == .undo,
                "a scroll that began before the fingers came down doesn't stop the tap")
    }

    @Test func aPalmBesideAFingerJustAfterWritingIsntAnUndo() {
        let lift: TimeInterval = 100
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 2, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 41.6))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 2, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 20.8))
    }

    // Three fingertips right after the Pencil lifts are a history tap; the side of the hand lifting reads larger.
    @Test func threeFingertipsRightAfterWritingStillUndo() {
        let lift: TimeInterval = 100
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 20.8))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 31.2), "a firm fingertip")
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 41.6))
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.1, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 20.8), "landing with the lift is still the hand")
    }

    // A pinch with one finger off the selection zooms the page, even when the fingers' midpoint is on it.
    // Within a second of writing a resting palm holds the page, unless a fingertip (the other hand) is down too.
    @Test func restingPalmHoldsThePageOnlyWhileWritingAndAlone() {
        let lift: TimeInterval = 100
        func palm(_ fingertip: Bool = false, pencil: Bool = false, at now: TimeInterval) -> Bool {
            PagedNotebookCanvasContainerView.panBelongsToPalm(palmDown: true, fingertipDown: fingertip, pencilDown: pencil, now: now, lastPencilLiftAt: lift)
        }
        #expect(palm(pencil: true, at: lift + 30))
        #expect(palm(at: lift + 0.5))
        #expect(!palm(at: lift + 1.1), "a second after the lift the page scrolls again")
        #expect(!palm(true, at: lift + 0.5), "the other hand's fingertip scrolls while the palm rests")
        #expect(!palm(true, pencil: true, at: lift + 0.5))
        #expect(!PagedNotebookCanvasContainerView.panBelongsToPalm(palmDown: false, fingertipDown: false, pencilDown: true, now: lift, lastPencilLiftAt: lift))
        #expect(PagedNotebookCanvasContainerView.palmWindow == 1)
    }

    @Test func edgeSwipeOpensTheListOnlyWhenThePageCannotScrollLeft() {
        #expect(PagedNotebookCanvasContainerView.edgeSwipeOpensList(mode: .pages, contentOffsetX: -14, leftInset: 14), "at the fit")
        #expect(PagedNotebookCanvasContainerView.edgeSwipeOpensList(mode: .pages, contentOffsetX: 0, leftInset: 0), "zoomed in, at the left edge")
        #expect(!PagedNotebookCanvasContainerView.edgeSwipeOpensList(mode: .pages, contentOffsetX: 220, leftInset: 0), "zoomed in, scrolled right")
        #expect(PagedNotebookCanvasContainerView.edgeSwipeOpensList(mode: .canvas, contentOffsetX: 220, leftInset: 5_000))
    }

    @Test func pinchBegunOffTheSelectionZoomsThePage() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 200)
        let on = CGPoint(x: 150, y: 150), off = CGPoint(x: 330, y: 150)
        #expect(selection.contains(CGPoint(x: (on.x + off.x) / 2, y: (on.y + off.y) / 2)), "the midpoint is on the selection")
        #expect(!PagedNotebookCanvasContainerView.pinchBelongsToSelection(touches: [off, on], holdingSelection: false, contains: selection.contains))
        #expect(PagedNotebookCanvasContainerView.pinchBelongsToSelection(touches: [on, CGPoint(x: 250, y: 250)], holdingSelection: false, contains: selection.contains))
        #expect(PagedNotebookCanvasContainerView.pinchBelongsToSelection(touches: [on, off], holdingSelection: true, contains: selection.contains), "the first finger already holds it")
        #expect(!PagedNotebookCanvasContainerView.pinchBelongsToSelection(touches: [], holdingSelection: false, contains: selection.contains))
    }

    @Test func islandIgnoresTheWritingHand() {
        let lift: TimeInterval = 100
        #expect(PencilActivity.isWritingHand(radius: 20, at: lift - 1, pencilDown: true, lastLiftAt: lift - 2), "nothing lands while the Pencil writes")
        #expect(PencilActivity.isWritingHand(radius: 52, at: lift + 1, pencilDown: false, lastLiftAt: lift), "a palm soon after writing")
        #expect(!PencilActivity.isWritingHand(radius: 20, at: lift + 0.3, pencilDown: false, lastLiftAt: lift), "a fingertip right after writing still undoes")
        #expect(!PencilActivity.isWritingHand(radius: 52, at: lift + 4, pencilDown: false, lastLiftAt: lift), "UI tests' wide taps long after any Pencil use")
    }

    // Reported: the faded island needed a tap to wake it before a second tap acted.
    @Test func islandAnswersAFingerPadRightAfterWriting() {
        #expect(!PencilActivity.isHandOnIsland(radius: 52, pencilDown: false), "a flat finger pad just after writing taps")
        #expect(!PencilActivity.isHandOnIsland(radius: 20, pencilDown: false))
        #expect(PencilActivity.isHandOnIsland(radius: 20, pencilDown: true), "nothing lands while the Pencil writes")
        #expect(PencilActivity.isHandOnIsland(radius: 80, pencilDown: false), "a palm on it does nothing")
    }

    // Asked for on the iPad: the Pencil can work every island button, not only a finger.
    @Test func islandButtonsTakeThePencil() throws {
        let host = UIHostingController(rootView: FingerOnlyButton(action: {}, name: "Redo") { Text("R") })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        let press = try #require(Self.views(in: host.view).flatMap { $0.gestureRecognizers ?? [] }
            .first { type(of: $0) == UILongPressGestureRecognizer.self })
        let types = press.allowedTouchTypes.map(\.intValue)
        #expect(types.contains(UITouch.TouchType.pencil.rawValue), "\(types)")
        #expect(types.contains(UITouch.TouchType.direct.rawValue))
        let area = try #require(press.view)
        #expect(!String(describing: type(of: area)).contains("PencilPassthrough"), "the Pencil lands on the button, not the page")
        window.isHidden = true
    }

    private static func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }
}

@MainActor
struct PageDrawingLoadTests {
    // Ink written on a page before its file finished loading stays, on top of the stored ink.
    @Test func inkWrittenWhileThePageLoadedIsKept() {
        let stored = [InkGestureSynthesizer.tap(at: CGPoint(x: 10, y: 10)), InkGestureSynthesizer.tap(at: CGPoint(x: 20, y: 20))]
        let written = InkGestureSynthesizer.tap(at: CGPoint(x: 30, y: 30))
        let merged = PageDrawingLoad.merge(loaded: PKDrawing(strokes: stored), live: PKDrawing(strokes: [written]))
        #expect(merged.strokes.map(\.id) == (stored + [written]).map(\.id))
        #expect(PageDrawingLoad.merge(loaded: PKDrawing(strokes: stored), live: nil).strokes.map(\.id) == stored.map(\.id))
        #expect(PageDrawingLoad.merge(loaded: PKDrawing(strokes: stored), live: PKDrawing(strokes: stored)).strokes.count == 2, "no stroke twice")
    }

    // Reported as ink vanishing: a page written on before the loader reached it had its stored ink replaced.
    @Test func inkPutOnAPageBeforeItLoadedIsMergedWithItsStoredInk() throws {
        let drawings = PageDrawings()
        let pageID = UUID()
        let stored = [InkGestureSynthesizer.tap(at: CGPoint(x: 10, y: 10)), InkGestureSynthesizer.tap(at: CGPoint(x: 20, y: 20))]
        let written = InkGestureSynthesizer.tap(at: CGPoint(x: 30, y: 30))
        drawings[pageID] = PKDrawing(strokes: [written])
        #expect(!drawings.isLoaded(pageID), "ink on the page doesn't make it loaded")
        let loaded = try #require(drawings.finishLoading(pageID, stored: PKDrawing(strokes: stored)))
        #expect(loaded.drawing.strokes.map(\.id) == (stored + [written]).map(\.id))
        #expect(loaded.keptLive == 1, "the merge is saved")
        #expect(drawings.isLoaded(pageID))
        #expect(drawings.finishLoading(pageID, stored: PKDrawing()) == nil, "a restarted load doesn't replace the page")
        #expect(drawings[pageID]?.strokes.map(\.id) == (stored + [written]).map(\.id))
    }

    @Test func pageWithNothingStoredKeepsTheDrawingItShows() throws {
        let drawings = PageDrawings()
        let blank = UUID()
        let loaded = try #require(drawings.finishLoading(blank, stored: PKDrawing()))
        #expect(loaded.drawing == PageDrawingLoad.empty, "the canvas showing the shared empty drawing isn't reset")
        #expect(loaded.keptLive == 0)
        let written = UUID()
        let live = PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 30, y: 30))])
        drawings[written] = live
        let kept = try #require(drawings.finishLoading(written, stored: PKDrawing()))
        #expect(kept.drawing == live, "the page keeps showing its own ink")
        #expect(kept.keptLive == 1, "saves waited for the load, so the ink is saved now")
    }

    @Test func unloadedPagesShareOneEmptyDrawing() {
        #expect(PageDrawingLoad.empty == PageDrawingLoad.empty)
        // Records the premise: if fresh empty drawings ever compare equal, the shared one is no longer needed.
        let freshAreEqual = PKDrawing() == PKDrawing()
        print("PKDrawing() == PKDrawing(): \(freshAreEqual)")
    }
}

// Found in review: reopening on page 4 left a remember of page 1, from the canvas's first layout, to write over it.
@MainActor
struct ActivePageRestoreTests {
    @Test func aRestoredPageIsntOverwrittenByTheFirstLayoutsPage() async throws {
        let state = ActivePageState()
        var written: [String] = []
        state.id = UUID()
        state.remember(after: .milliseconds(50)) { written.append("page 1") }
        let restored = UUID()
        state.restored(restored)
        try await Task.sleep(for: .milliseconds(200))
        #expect(written.isEmpty)
        #expect(state.id == restored)
        state.remember(after: .milliseconds(10)) { written.append("page 5") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(written == ["page 5"], "later scrolling is remembered as before")
    }
}
