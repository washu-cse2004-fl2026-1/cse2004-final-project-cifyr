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

    // Shown just before the slides below set off at 10 s, as the still press shows it.
    private func placedPicker() -> (PencilColorPickerView, CGPoint) {
        let picker = PencilColorPickerView(colors: PencilColorPickerView.inks, current: .black)
        let tip = CGPoint(x: 500, y: 900)
        picker.place(tip: tip, in: CGRect(x: 0, y: 24, width: 1024, height: 1342))
        picker.shownAt = 9.9
        return (picker, tip)
    }

    // A pause before a tall "l": the stem runs down through two inks and lifts without stopping on either.
    @Test func letterStemThroughThePickerPicksNothing() {
        let (picker, tip) = placedPicker()
        #expect(!strokeArms(picker, from: tip, down: 120, step: 6, every: 0.008), "the stroke is never dropped")
        #expect(picker.lift(at: 10 + 21 * 0.008) == nil, "it lifts while still moving")
        #expect(picker.pickedIndex == nil, "lifting picks nothing")
    }

    // Reported: sliding onto an ink and lifting sooner than the dwell picked nothing and left the slide as a line.
    @Test(arguments: [(58.0, 2), (-58.0, 0), (106.0, 3)])
    func quickSlideAndLiftPicksTheInk(offset: Double, expected: Int) {
        let (picker, tip) = placedPicker()
        let target = CGPoint(x: tip.x, y: tip.y + CGFloat(offset))
        var time: TimeInterval = 10
        for step in 1...12 {
            time += 0.01
            let point = CGPoint(x: tip.x, y: tip.y + CGFloat(offset) * CGFloat(step) / 12)
            picker.track(index(of: point, in: picker), point: point, at: time)
        }
        picker.track(index(of: target, in: picker), point: CGPoint(x: target.x + 1, y: target.y), at: time + 0.05)
        #expect(!picker.arm(at: time + 0.07), "lifted before the dwell")
        #expect(picker.lift(at: time + 0.07) == expected)
        #expect(picker.pickedIndex == expected)
        #expect(picker.lift(at: time + 0.5) == expected, "decided once, whoever sees the lift first")
    }

    @Test func slideSetOffLongAfterThePickerShowedIsWriting() {
        let (picker, tip) = placedPicker()
        picker.shownAt = 9
        let onRed = CGPoint(x: tip.x, y: tip.y + 58)
        picker.track(index(of: onRed, in: picker), point: onRed, at: 10)
        #expect(picker.startedLate)
        #expect(!picker.arm(at: 10.5), "a line begun after a long rest and held on an ink keeps its stroke")
        #expect(picker.lift(at: 10.5) == nil)
    }

    @Test func slideThatWandersSidewaysPicksNothing() {
        let (picker, tip) = placedPicker()
        let aside = CGPoint(x: tip.x + 50, y: tip.y + 30)
        picker.track(index(of: aside, in: picker), point: aside, at: 10.05)
        let onRed = CGPoint(x: tip.x, y: tip.y + 58)
        picker.track(index(of: onRed, in: picker), point: onRed, at: 10.1)
        #expect(!picker.arm(at: 10.4))
        #expect(picker.lift(at: 10.4) == nil)
    }

    @Test func liftLongAfterThePickerShowedNeedsTheDwell() {
        let (picker, tip) = placedPicker()
        let setOff = CGPoint(x: tip.x, y: tip.y + 20)
        picker.track(index(of: setOff, in: picker), point: setOff, at: 10)
        let onRed = CGPoint(x: tip.x, y: tip.y + 58)
        picker.track(index(of: onRed, in: picker), point: onRed, at: 10.8)
        #expect(!picker.startedLate)
        #expect(picker.lift(at: 10.95) == nil, "past the quick pick's second, and never armed")
    }

    @Test func liftOnTheEdgeOfAnInkPicksNothing() {
        let (picker, tip) = placedPicker()
        let edge = CGPoint(x: tip.x, y: tip.y + 36)
        #expect(index(of: edge, in: picker) == 2, "the stroke ends on the ink's edge")
        picker.track(index(of: edge, in: picker), point: edge, at: 10.1)
        #expect(picker.lift(at: 10.3) == nil, "a short stem ending at the near edge isn't a slide to the ink")
    }

    // Reported: a box's side or a long stem drawn at diagram speed after a still start vanished mid-stroke, since
    // crossing a swatch took longer than the dwell.
    @Test(arguments: [150.0, 200.0, 300.0])
    func slowLineThroughThePickerKeepsItsStroke(speed: Double) {
        let (picker, tip) = placedPicker()
        let step = 2.0
        #expect(!strokeArms(picker, from: tip, down: 130, step: CGFloat(step), every: step / speed), "a stroke at \(speed) pt/s is never dropped")
        #expect(picker.pickedIndex == nil)
    }

    @Test func restingOnAnInkArmsThePicker() {
        let (picker, tip) = placedPicker()
        let onRed = CGPoint(x: tip.x, y: tip.y + 58)
        picker.track(index(of: onRed, in: picker), point: onRed, at: 10)
        #expect(!picker.arm(at: 10.05))
        #expect(picker.pickedIndex == nil)
        // A tip held on an ink still wobbles a little.
        let wobble = CGPoint(x: onRed.x + 2, y: onRed.y - 1.5)
        picker.track(index(of: wobble, in: picker), point: wobble, at: 10.1)
        #expect(picker.arm(at: 10 + PencilColorPickerView.dwell))
        #expect(picker.pickedIndex == 2)
        let onGreen = CGPoint(x: tip.x, y: tip.y + 106)
        picker.track(index(of: onGreen, in: picker), point: onGreen, at: 10.3)
        #expect(picker.pickedIndex == 3, "once armed, sliding on to another ink picks that one")
    }

    @Test func movingWithinAnInkRestartsItsRest() {
        let (picker, tip) = placedPicker()
        let top = CGPoint(x: tip.x, y: tip.y + 44)
        picker.track(index(of: top, in: picker), point: top, at: 10)
        let lower = CGPoint(x: tip.x, y: tip.y + 64)
        picker.track(index(of: lower, in: picker), point: lower, at: 10.12)
        #expect(index(of: top, in: picker) == index(of: lower, in: picker), "both points are on the same ink")
        #expect(!picker.arm(at: 10 + PencilColorPickerView.dwell), "the tip moved 20 pt, so it hasn't rested yet")
        #expect(picker.arm(at: 10.12 + PencilColorPickerView.dwell))
    }

    private func index(of point: CGPoint, in picker: PencilColorPickerView) -> Int? {
        picker.cellIndex(at: CGPoint(x: point.x - picker.frame.minX, y: point.y - picker.frame.minY))
    }

    // Moves the tip straight down from `tip` as the observer reports it, checking the arm at every sample.
    private func strokeArms(_ picker: PencilColorPickerView, from tip: CGPoint, down distance: CGFloat, step: CGFloat, every interval: TimeInterval) -> Bool {
        var time: TimeInterval = 10
        for dy in stride(from: CGFloat(0), through: distance, by: step) {
            time += interval
            let point = CGPoint(x: tip.x, y: tip.y + dy)
            picker.track(index(of: point, in: picker), point: point, at: time)
            if picker.arm(at: time) { return true }
        }
        return picker.stoppedInk
    }

    @Test func historyTapsRightAfterWritingAreTheHand() {
        let lift: TimeInterval = 100
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 1, pencilDown: false, lastPencilLiftAt: lift))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 1, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift), "a one-finger tap soon after writing still lands")
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 1, beganAt: lift + 5, pencilDown: true, lastPencilLiftAt: lift))
    }

    // Three fingertips right after the Pencil lifts are an undo; the side of the hand lifting reads larger.
    @Test func threeFingertipsRightAfterWritingStillUndo() {
        let lift: TimeInterval = 100
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 20.8))
        #expect(!PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 31.2), "a firm fingertip")
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.4, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 41.6))
        #expect(PagedNotebookCanvasContainerView.isPalmTap(touches: 3, beganAt: lift + 0.1, pencilDown: false, lastPencilLiftAt: lift, largestRadius: 20.8), "landing with the lift is still the hand")
    }

    // A pinch with one finger off the selection zooms the page, even when the fingers' midpoint is on it.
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
