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

    // True means the pages hold different strokes. False can still be a reordering of the same strokes.
    var changesStrokes: Bool { !addedStrokes.isEmpty || !removedStrokeIDs.isEmpty }

    init(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        self.pageID = pageID
        self.before = before
        self.after = after
        let beforeStrokes = before.strokes, afterStrokes = after.strokes
        // Writing appends: when the page before is a prefix of the page after, the new strokes are the rest, found
        // without hashing every stroke on the page.
        if afterStrokes.count >= beforeStrokes.count, zip(beforeStrokes, afterStrokes).allSatisfy({ $0.id == $1.id }) {
            addedStrokes = Array(afterStrokes[beforeStrokes.count...])
            removedStrokeIDs = []
            return
        }
        let beforeIDs = Set(beforeStrokes.map(\.id))
        let afterIDs = Set(afterStrokes.map(\.id))
        addedStrokes = afterStrokes.filter { !beforeIDs.contains($0.id) }
        removedStrokeIDs = beforeStrokes.map(\.id).filter { !afterIDs.contains($0) }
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

    // No wider than the fit margin: at the fit (never above 1) the padded content is then no wider than the screen, so
    // a vertical drag can't slide the page sideways.
    static let horizontalPadding: CGFloat = pageFitMargin
    static let verticalPadding: CGFloat = 36
    static let pageGap: CGFloat = 20
    static let pageFitMargin: CGFloat = 14
    static let pageCreationPullThreshold: CGFloat = 72
    // Page ink renders no sharper than this zoom (NotebookPageSurfaceView.setRenderZoom), so pages zoom no closer.
    static let pageMaximumZoom: CGFloat = 3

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

    // The run of frames that reach into `area`'s rows, for frames laid out top to bottom without overlapping.
    static func indices(of frames: [CGRect], overlappingRowsOf area: CGRect) -> Range<Int> {
        let first = firstIndex(in: frames) { $0.maxY >= area.minY }
        return first..<max(first, firstIndex(in: frames) { $0.minY > area.maxY })
    }

    // The frame whose middle is nearest `y`, the upper one on a tie, for frames laid out top to bottom.
    static func nearest(in frames: [CGRect], toMidY y: CGFloat) -> Int? {
        guard !frames.isEmpty else { return nil }
        let below = firstIndex(in: frames) { $0.midY >= y }
        guard below > 0 else { return 0 }
        guard below < frames.count else { return frames.count - 1 }
        return abs(frames[below - 1].midY - y) <= abs(frames[below].midY - y) ? below - 1 : below
    }

    // Binary search for the first frame passing a test that fails, then passes, going down the frames.
    private static func firstIndex(in frames: [CGRect], where passes: (CGRect) -> Bool) -> Int {
        var low = 0, high = frames.count
        while low < high {
            let middle = (low + high) / 2
            if passes(frames[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    // At 0.05 the writer lost their notes on the iPad: ink shrank to specks, one pen stroke spanned 14,000 points, and
    // deleting it crashed. A quarter still shows a few sheets at once with the writing legible as lines.
    static let canvasMinimumZoom: CGFloat = 0.25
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

    // The part of the endless canvas PencilKit covers: the screen with a quarter screen to spare on every side, rounded
    // out to whole points. It's kept while the screen stays inside it and it isn't more than `maximumGrowth` times the
    // screen, so a pan or a pinch doesn't move or resize PencilKit's canvas (and its Metal texture) on every frame. At
    // rest the editor asks again with the growth a fresh window has, so ink renders at the same size as ever.
    static let canvasWindowMargin: CGFloat = 0.25
    static let canvasWindowGrowthWhileMoving: CGFloat = 2.5
    static var canvasWindowGrowthAtRest: CGFloat { 1 + canvasWindowMargin * 2 }

    static func canvasWindow(current: CGRect?, visible: CGRect, within extent: CGRect, maximumGrowth: CGFloat) -> CGRect {
        guard visible.width > 0, visible.height > 0 else { return current ?? visible }
        // A hair over the limit for the rounding to whole points.
        if let current, current.contains(visible),
           current.width <= visible.width * maximumGrowth + 2, current.height <= visible.height * maximumGrowth + 2 {
            return current
        }
        let padded = visible.insetBy(dx: -visible.width * canvasWindowMargin, dy: -visible.height * canvasWindowMargin)
        let rounded = CGRect(
            x: padded.minX.rounded(.down),
            y: padded.minY.rounded(.down),
            width: padded.maxX.rounded(.up) - padded.minX.rounded(.down),
            height: padded.maxY.rounded(.up) - padded.minY.rounded(.down)
        )
        let clipped = rounded.intersection(extent)
        return clipped.isNull || clipped.isEmpty ? rounded : clipped
    }

    // Pages re-render their ink for a new zoom when it's on or near the screen; far ones wait until they come near, so a
    // settled pinch on a long notebook doesn't re-render every page at once. A far page holding sharper ink than the
    // zoom needs lets it go, since its texture is bigger.
    static func pageTakesRenderZoom(pageFrame: CGRect, visible: CGRect, current: CGFloat, target: CGFloat) -> Bool {
        guard abs(current - target) > 0.01 else { return false }
        let near = visible.insetBy(dx: -visible.width, dy: -visible.height)
        if pageFrame.intersects(near) { return true }
        let kept = visible.insetBy(dx: 0, dy: -visible.height * 4)
        return current > target && !pageFrame.intersects(kept)
    }

    // Moves every stroke by changing its transform only, which keeps stroke IDs, so history and gestures still match.
    static func shiftedInk(_ drawing: PKDrawing, by offset: CGFloat) -> PKDrawing {
        guard offset != 0 else { return drawing }
        return PKDrawing(strokes: shiftedStrokes(drawing.strokes, by: offset))
    }

    // The strokes shiftedInk would hold, without building a drawing of them (PKDrawing(strokes:) costs a few ms on a
    // full page) for a caller that builds its own.
    static func shiftedStrokes(_ strokes: [PKStroke], by offset: CGFloat) -> [PKStroke] {
        guard offset != 0 else { return strokes }
        let shift = CGAffineTransform(translationX: offset, y: offset)
        return strokes.map { stroke in
            var moved = stroke
            moved.transform = stroke.transform.concatenating(shift)
            return moved
        }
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

    // When the ink can't all fit at the furthest zoom, the screenful with the most strokes: on the iPad a jump left a
    // few strokes 61,000 points from the rest, and fitting both showed only the empty canvas between them.
    static func recenterTarget(strokeBounds: [CGRect], pageSize: CGSize, viewportSize: CGSize, homeZoom: CGFloat) -> (center: CGPoint, zoom: CGFloat) {
        // An empty stroke's bounds are null (an infinite middle), and Int() traps on that when counting cells below.
        let strokeBounds = strokeBounds.filter { !$0.isNull && abs($0.midX) < 1e9 && abs($0.midY) < 1e9 }
        let all = strokeBounds.reduce(CGRect.null) { $0.union($1) }
        let whole = recenterTarget(inkBounds: all, pageSize: pageSize, viewportSize: viewportSize, homeZoom: homeZoom)
        guard !all.isNull, viewportSize.width > 0, viewportSize.height > 0 else { return whole }
        let reach = CGSize(width: max(1, viewportSize.width - recenterMargin * 2) / canvasMinimumZoom,
                           height: max(1, viewportSize.height - recenterMargin * 2) / canvasMinimumZoom)
        guard all.width > reach.width || all.height > reach.height else { return whole }
        // Strokes counted in cells half a screenful across; the best screenful is the 2x2 block of cells with the most.
        struct Cell: Hashable { let x: Int, y: Int }
        let cell = CGSize(width: reach.width / 2, height: reach.height / 2)
        func cellOf(_ point: CGPoint) -> Cell { Cell(x: Int((point.x / cell.width).rounded(.down)), y: Int((point.y / cell.height).rounded(.down))) }
        var counts: [Cell: Int] = [:]
        for bounds in strokeBounds { counts[cellOf(CGPoint(x: bounds.midX, y: bounds.midY)), default: 0] += 1 }
        var best = (count: 0, corner: Cell(x: 0, y: 0))
        for key in counts.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            for corner in [Cell(x: key.x - 1, y: key.y - 1), Cell(x: key.x, y: key.y - 1), Cell(x: key.x - 1, y: key.y), key] {
                let count = [Cell(x: corner.x, y: corner.y), Cell(x: corner.x + 1, y: corner.y),
                             Cell(x: corner.x, y: corner.y + 1), Cell(x: corner.x + 1, y: corner.y + 1)].reduce(0) { $0 + counts[$1, default: 0] }
                if count > best.count { best = (count, corner) }
            }
        }
        let window = CGRect(x: CGFloat(best.corner.x) * cell.width, y: CGFloat(best.corner.y) * cell.height, width: reach.width, height: reach.height)
        let inside = strokeBounds.filter { window.contains(CGPoint(x: $0.midX, y: $0.midY)) }.reduce(CGRect.null) { $0.union($1) }
        return recenterTarget(inkBounds: inside.intersection(window), pageSize: pageSize, viewportSize: viewportSize, homeZoom: homeZoom)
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

    // A pinch let go just off the fit settles on it, so the page wants to sit full screen; a deliberate zoom stays put.
    static func settledPageZoom(_ scale: CGFloat, fit: CGFloat) -> CGFloat {
        guard fit > 0 else { return scale }
        return scale >= fit * 0.9 && scale <= fit * 1.06 ? fit : scale
    }

    // Where a throw at `velocity` (points per millisecond) comes to rest at `rate`, held inside the content; nil when
    // the page is already past an edge, which UIKit bounces back from on its own.
    static func projectedScrollTarget(offset: CGPoint, velocity: CGPoint, rate: CGFloat, minimum: CGPoint, maximum: CGPoint) -> CGPoint? {
        guard rate > 0, rate < 1,
              offset.x >= minimum.x - 0.5, offset.x <= maximum.x + 0.5,
              offset.y >= minimum.y - 0.5, offset.y <= maximum.y + 0.5 else { return nil }
        let reach = rate / (1 - rate)
        return CGPoint(
            x: min(maximum.x, max(minimum.x, offset.x + velocity.x * reach)),
            y: min(maximum.y, max(minimum.y, offset.y + velocity.y * reach))
        )
    }

    // Picture pixels per page point. Pages on or near the screen get enough for the zoom; ones a few screens off keep 1;
    // far ones a stand-in about 256 px on its long side, so a fast scroll shows a blurred page instead of a blank one.
    static let pictureStandInPixels: CGFloat = 256

    static func pictureScale(pageFrame: CGRect, visible: CGRect, zoom: CGFloat, screenScale: CGFloat) -> CGFloat {
        if pageFrame.intersects(visible.insetBy(dx: 0, dy: -visible.height)) { return zoom * screenScale > 1.25 ? 2 : 1 }
        if pageFrame.intersects(visible.insetBy(dx: 0, dy: -visible.height * 4)) { return 1 }
        let longest = max(pageFrame.width, pageFrame.height)
        return longest > 0 ? min(1, pictureStandInPixels / longest) : 1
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

// Pulling past the last page adds one. Reaching the threshold arms it at once; easing back below 60% disarms it. Let
// go armed and not flicking, and the page is added.
struct PageCreationPull: Equatable {
    static let keepsArmedFrom: CGFloat = 0.6
    // Points per millisecond toward the pull; a release this fast is a flick that ran into the end, not a pull.
    static let flickVelocity: CGFloat = 1

    private(set) var progress: CGFloat = 0
    private(set) var isArmed = false

    // True when this step armed it.
    mutating func update(progress: CGFloat) -> Bool {
        self.progress = progress
        if !isArmed, progress >= 1 {
            isArmed = true
            return true
        }
        if isArmed, progress < Self.keepsArmedFrom { isArmed = false }
        return false
    }

    func addsPage(releaseVelocity: CGFloat) -> Bool {
        isArmed && progress >= Self.keepsArmedFrom && releaseVelocity < Self.flickVelocity
    }
}
