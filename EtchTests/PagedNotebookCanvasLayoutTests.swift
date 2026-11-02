import CoreGraphics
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

    @Test func canvasExpandsPastInkWithoutShrinkingBelowThreePages() {
        let minimumSize = CGSize(width: 1_000, height: 1_400)
        let compact = NotebookCanvasLayout.canvas(minimumSize: minimumSize, drawingBounds: .zero)
        let expanded = NotebookCanvasLayout.canvas(
            minimumSize: minimumSize,
            drawingBounds: CGRect(x: 0, y: 4_000, width: 1_800, height: 600)
        )

        #expect(compact.contentSize == CGSize(width: 1_000, height: 4_200))
        #expect(expanded.contentSize.width == 2_824)
        #expect(expanded.contentSize.height == 5_624)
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

    @Test func colorPickerSitsAboveTheTipUnlessThereIsNoRoom() {
        let area = CGRect(x: 0, y: 24, width: 1024, height: 1342)
        let count = PencilColorPickerView.inks.count
        let middle = PencilColorPickerView.frame(for: CGPoint(x: 500, y: 900), in: area, count: count)
        #expect(middle.maxY < 900, "above the tip, clear of the hand")
        #expect(abs(middle.midX - 500) < 1)
        let nearTop = PencilColorPickerView.frame(for: CGPoint(x: 500, y: 80), in: area, count: count)
        #expect(nearTop.minY > 80, "below the tip near the top")
        let nearEdge = PencilColorPickerView.frame(for: CGPoint(x: 4, y: 900), in: area, count: count)
        #expect(nearEdge.minX >= 8, "kept on screen")
    }

    @MainActor
    @Test func colorPickerFindsTheSwatchUnderTheTip() {
        let picker = PencilColorPickerView(colors: PencilColorPickerView.inks, current: .black)
        picker.frame = CGRect(x: 0, y: 0, width: PencilColorPickerView.cell + 8, height: CGFloat(PencilColorPickerView.inks.count) * PencilColorPickerView.cell + 8)
        #expect(PencilColorPickerView.inks.count == 6)
        #expect(picker.cellIndex(at: CGPoint(x: 27, y: 4 + PencilColorPickerView.cell * 1.5)) == 1)
        #expect(picker.cellIndex(at: CGPoint(x: -10, y: 30)) == 0, "a slightly off slide still counts")
        #expect(picker.cellIndex(at: CGPoint(x: 27, y: -20)) == nil)
    }
}
