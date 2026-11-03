import PencilKit
import UIKit

enum NotebookCanvasMode: Equatable {
    case pages
    case canvas
}

struct NotebookCanvasPage: Identifiable, Equatable {
    let page: NotePage
    var drawing: PKDrawing
    var assetURL: URL?
    var imageURLs: [String: URL] = [:]
    // Frames shown while an image is being dragged, before the move is saved to the page.
    var liveImages: [PageImage]?
    // False until the page's stored ink has loaded; until then it takes no ink, which would be saved over the file.
    var isLoaded = true

    var id: UUID { page.id }
}

struct NotebookStrokeCommit {
    let pageID: UUID
    let before: PKDrawing
    let after: PKDrawing
    let addedStrokes: [PKStroke]
    let removedStrokeIDs: [UUID]

    init(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        self.pageID = pageID
        self.before = before
        self.after = after
        let beforeIDs = Set(before.strokes.map(\.id))
        let afterIDs = Set(after.strokes.map(\.id))
        addedStrokes = after.strokes.filter { !beforeIDs.contains($0.id) }
        removedStrokeIDs = before.strokes.map(\.id).filter { !afterIDs.contains($0) }
    }
}

struct NotebookCanvasLayout: Equatable {
    let pageFrames: [CGRect]
    let contentSize: CGSize

    // PencilKit backs the whole canvas with one Metal texture. Past the GPU's size limit live ink lands in the wrong
    // place (the simulator aborts), which a tall, grown canvas page reaches at modest zoom; ink just renders softer.
    static func cappedRenderZoom(_ zoom: CGFloat, pageSize: CGSize, screenScale: CGFloat, textureLimit: CGFloat = textureLimit) -> CGFloat {
        let longest = max(pageSize.width, pageSize.height) * max(screenScale, 1)
        guard longest > 0 else { return zoom }
        return min(zoom, textureLimit / longest)
    }

    #if targetEnvironment(simulator)
    static let textureLimit: CGFloat = 8_192 - 64
    #else
    static let textureLimit: CGFloat = 16_384 - 64
    #endif

    static let horizontalPadding: CGFloat = 56
    static let verticalPadding: CGFloat = 56
    static let pageGap: CGFloat = 44
    static let pageFitMargin: CGFloat = 28
    static let pageCreationPullThreshold: CGFloat = 96

    static func pages(sizes: [CGSize]) -> NotebookCanvasLayout {
        guard !sizes.isEmpty else { return NotebookCanvasLayout(pageFrames: [], contentSize: .zero) }
        let widestPage = sizes.map(\.width).max() ?? 0
        let contentWidth = widestPage + horizontalPadding * 2
        var nextY = verticalPadding
        var frames: [CGRect] = []

        for size in sizes {
            frames.append(CGRect(
                x: (contentWidth - size.width) / 2,
                y: nextY,
                width: size.width,
                height: size.height
            ))
            nextY += size.height + pageGap
        }

        let height = nextY - pageGap + verticalPadding
        return NotebookCanvasLayout(
            pageFrames: frames,
            contentSize: CGSize(width: contentWidth, height: height)
        )
    }

    static let canvasMinimumZoom: CGFloat = 0.05
    static let canvasMaximumZoom: CGFloat = 4
    static let recenterMargin: CGFloat = 64
    // PencilKit drops strokes at negative drawing coordinates, so the endless canvas's PKCanvasView holds its ink this
    // far right and down; page coordinates everywhere else are unchanged. PencilKit keeps doubles (ink renders and
    // saves identically this far out); the cap is Core Animation's float compositing of the canvas offset at 4x zoom.
    static let canvasInkOffset: CGFloat = 262_144

    // The area an endless canvas can scroll over, in page points. It always reaches a screen past what's shown, so
    // the edge moves away as you go; it's regrown with room to spare so a fling doesn't move it every frame. Left and
    // up it stops where shifted ink would reach PencilKit's origin.
    static func canvasExtent(current: CGRect?, visible: CGRect, pageSize: CGSize, reach: CGFloat = canvasInkOffset) -> CGRect {
        let page = CGRect(origin: .zero, size: pageSize)
        func walled(_ rect: CGRect) -> CGRect {
            let minX = max(rect.minX, -reach), minY = max(rect.minY, -reach)
            return CGRect(x: minX, y: minY, width: max(rect.maxX - minX, 0), height: max(rect.maxY - minY, 0))
        }
        let needed = walled(visible.insetBy(dx: -visible.width, dy: -visible.height).union(page))
        if let current, current.contains(needed) { return current }
        return walled(visible.insetBy(dx: -visible.width * 2, dy: -visible.height * 2).union(page))
    }

    // Moves every stroke by changing its transform only, which keeps stroke IDs, so history and gestures still match.
    static func shiftedInk(_ drawing: PKDrawing, by offset: CGFloat) -> PKDrawing {
        guard offset != 0 else { return drawing }
        let shift = CGAffineTransform(translationX: offset, y: offset)
        return PKDrawing(strokes: drawing.strokes.map { stroke in
            var moved = stroke
            moved.transform = stroke.transform.concatenating(shift)
            return moved
        })
    }

    // The content view holds just the page; everything else the canvas reaches is scroll inset around it.
    static func canvasInsets(extent: CGRect, pageSize: CGSize, zoom: CGFloat) -> UIEdgeInsets {
        UIEdgeInsets(
            top: max(0, -extent.minY) * zoom,
            left: max(0, -extent.minX) * zoom,
            bottom: max(0, extent.maxY - pageSize.height) * zoom,
            right: max(0, extent.maxX - pageSize.width) * zoom
        )
    }

    // Recentering shows all the ink with a margin, never closer than actual size; with no ink, the page as it opens.
    static func recenterTarget(inkBounds: CGRect, pageSize: CGSize, viewportSize: CGSize, homeZoom: CGFloat) -> (center: CGPoint, zoom: CGFloat) {
        let home = (center: CGPoint(x: pageSize.width / 2, y: pageSize.height / 2), zoom: homeZoom)
        guard !inkBounds.isNull, !inkBounds.isInfinite, inkBounds.width > 0 || inkBounds.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else { return home }
        let available = CGSize(
            width: max(1, viewportSize.width - recenterMargin * 2),
            height: max(1, viewportSize.height - recenterMargin * 2)
        )
        let fit = min(available.width / max(inkBounds.width, 1), available.height / max(inkBounds.height, 1))
        let zoom = min(max(fit, canvasMinimumZoom), max(1, homeZoom))
        return (CGPoint(x: inkBounds.midX, y: inkBounds.midY), zoom)
    }

    // Where the canvas paper sits: over the screen with a margin, snapped to the pattern so lines don't drift as it
    // moves. Kept while it still covers the screen and isn't far bigger, since every line or dot is a layer.
    static func paperFrame(current: CGRect, covering visible: CGRect, spacing: CGFloat) -> CGRect {
        guard visible.width > 0, visible.height > 0, spacing > 0 else { return current }
        if current.contains(visible), current.width <= visible.width * 3, current.height <= visible.height * 3 { return current }
        let width = ((visible.width * 1.5 + spacing * 2) / spacing).rounded(.up) * spacing
        let height = ((visible.height * 1.5 + spacing * 2) / spacing).rounded(.up) * spacing
        return CGRect(
            x: ((visible.midX - width / 2) / spacing).rounded(.down) * spacing,
            y: ((visible.midY - height / 2) / spacing).rounded(.down) * spacing,
            width: width,
            height: height
        )
    }

    // Zoomed far out, lines a few points apart read as gray haze, so the pattern fades out between 14 and 8 points apart.
    static func paperPatternOpacity(zoom: CGFloat, spacing: CGFloat) -> Float {
        Float(min(1, max(0, (spacing * zoom - 8) / 6)))
    }

    static func minimumZoomScale(viewportSize: CGSize, pageSize: CGSize) -> CGFloat {
        guard viewportSize.width > 0,
              viewportSize.height > 0,
              pageSize.width > 0,
              pageSize.height > 0 else { return 1 }
        let availableWidth = max(1, viewportSize.width - pageFitMargin * 2)
        let availableHeight = max(1, viewportSize.height - pageFitMargin * 2)
        return min(1, min(availableWidth / pageSize.width, availableHeight / pageSize.height))
    }

    static func minimumZoomScale(viewportSize: CGSize, pageSizes: [CGSize]) -> CGFloat {
        pageSizes.map { minimumZoomScale(viewportSize: viewportSize, pageSize: $0) }.min() ?? 1
    }

    // Pages zoom out past the fit to see several at once, down to this share of it.
    static let pageOverviewZoom: CGFloat = 0.3

    // A pinch let go near the fit settles on it, so the page wants to sit full screen; further out it stays put.
    static func settledPageZoom(_ scale: CGFloat, fit: CGFloat) -> CGFloat {
        guard fit > 0 else { return scale }
        return scale >= fit * 0.75 && scale <= fit * 1.08 ? fit : scale
    }

    static func pageCreationPullProgress(
        contentOffsetY: CGFloat,
        viewportHeight: CGFloat,
        scaledContentHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        threshold: CGFloat = pageCreationPullThreshold
    ) -> CGFloat {
        guard threshold > 0 else { return 0 }
        let maximumOffsetY = max(
            -topInset,
            scaledContentHeight - viewportHeight + bottomInset
        )
        let distance = max(0, contentOffsetY - maximumOffsetY)
        return min(1, distance / threshold)
    }
}
