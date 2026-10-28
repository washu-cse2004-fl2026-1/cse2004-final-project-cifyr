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

    @Test func minimumZoomNeverAllowsHorizontalEmptyShell() {
        #expect(NotebookCanvasLayout.minimumZoomScale(viewportWidth: 834, contentWidth: 1_668) == 0.5)
        #expect(NotebookCanvasLayout.minimumZoomScale(viewportWidth: 1_668, contentWidth: 834) == 1)
    }

    @Test func pageCreationThresholdOnlyTripsNearLastPage() {
        #expect(!NotebookCanvasLayout.shouldRequestNextPage(
            visibleBottom: 1_600,
            lastPageBottom: 2_000,
            threshold: 240
        ))
        #expect(NotebookCanvasLayout.shouldRequestNextPage(
            visibleBottom: 1_760,
            lastPageBottom: 2_000,
            threshold: 240
        ))
    }
}
