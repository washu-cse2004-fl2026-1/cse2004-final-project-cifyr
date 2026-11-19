import UIKit

// Where a notebook was being looked at: the page, the point of it at the middle of the screen (page points), and the
// zoom against the page's fit (pages) or the canvas's opening zoom, so it reads the same after a rotation or on
// another screen size. Kept per iPad in UserDefaults; it's never synced.
struct NotebookViewport: Codable, Equatable, Sendable {
    var pageID: UUID
    var center: CGPoint
    var zoom: CGFloat
    var isCanvas: Bool

    // A zoom within this of the fit is the fit, so a page left whole reopens whole.
    static let fitTolerance: CGFloat = 0.02

    var isAtFit: Bool { abs(zoom - 1) < Self.fitTolerance }

    // Contains `center` inside the page so a page that shrank (a new background) still opens on itself.
    func clamped(to pageSize: CGSize) -> NotebookViewport {
        guard !isCanvas else { return self }
        var copy = self
        copy.center = CGPoint(x: min(max(center.x, 0), pageSize.width), y: min(max(center.y, 0), pageSize.height))
        return copy
    }
}

// Reads and moves the canvas's scroll view from outside Etch/Views/Editor/Canvas, through what it already exposes.
extension PagedNotebookCanvasContainerView {
    // Laid out with real bounds, its zoom limits set and the page placed: a restore now lands where it should.
    func isReadyForViewport(pageID: UUID) -> Bool {
        currentLayout != nil && appliedMinimumZoom != nil && bounds.width > 0 && bounds.height > 0 && pageViews[pageID] != nil
    }

    func currentViewport() -> NotebookViewport? {
        let zoom = scrollView.zoomScale
        guard currentLayout != nil, zoom > 0, bounds.width > 0 else { return nil }
        let visibleCenter = CGPoint(
            x: (scrollView.contentOffset.x + bounds.width / 2) / zoom,
            y: (scrollView.contentOffset.y + bounds.height / 2) / zoom
        )
        if mode == .canvas {
            guard let pageID = orderedPageIDs.first, canvasHomeZoom > 0 else { return nil }
            return NotebookViewport(pageID: pageID, center: visibleCenter, zoom: zoom / canvasHomeZoom, isCanvas: true)
        }
        guard let pageID = activePageID ?? orderedPageIDs.first, let surface = pageViews[pageID], pageFitZoom > 0 else { return nil }
        let center = CGPoint(x: visibleCenter.x - surface.frame.minX, y: visibleCenter.y - surface.frame.minY)
        return NotebookViewport(pageID: pageID, center: center, zoom: zoom / pageFitZoom, isCanvas: false)
    }

    // False when the page or the mode no longer matches; the caller falls back to scrolling to the page.
    @discardableResult
    func restore(_ viewport: NotebookViewport) -> Bool {
        guard viewport.isCanvas == (mode == .canvas), let surface = pageViews[viewport.pageID] else { return false }
        cancelCanvasFlight()
        if mode == .canvas {
            guard viewport.center.x.isFinite, viewport.center.y.isFinite, viewport.zoom.isFinite, viewport.zoom > 0 else {
                logger.error("Not restoring an unusable canvas viewport: center \(viewport.center.debugDescription, privacy: .public), zoom \(viewport.zoom)")
                return false
            }
            let zoom = min(max(canvasHomeZoom * viewport.zoom, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
            if scrollView.zoomScale != zoom { scrollView.setZoomScale(zoom, animated: false) }
            scrollView.contentOffset = CGPoint(x: viewport.center.x * zoom - bounds.width / 2, y: viewport.center.y * zoom - bounds.height / 2)
        } else {
            let viewport = viewport.clamped(to: surface.bounds.size)
            let wanted = viewport.isAtFit ? pageFitZoom : pageFitZoom * viewport.zoom
            let zoom = min(max(wanted, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
            if scrollView.zoomScale != zoom { scrollView.setZoomScale(zoom, animated: false) }
            centerZoomedContent()
            let point = CGPoint(x: surface.frame.minX + viewport.center.x, y: surface.frame.minY + viewport.center.y)
            let inset = scrollView.contentInset
            let minimum = CGPoint(x: -inset.left, y: -inset.top)
            let maximum = CGPoint(
                x: max(minimum.x, scrollView.contentSize.width - bounds.width + inset.right),
                y: max(minimum.y, scrollView.contentSize.height - bounds.height + inset.bottom)
            )
            let offset = CGPoint(
                x: min(max(point.x * zoom - bounds.width / 2, minimum.x), maximum.x),
                y: min(max(point.y * zoom - bounds.height / 2, minimum.y), maximum.y)
            )
            scrollView.setContentOffset(offset, animated: false)
        }
        centerZoomedContent()
        updateRenderScale()
        updateActivePage()
        onViewportChanged()
        logger.info("Restored the view of page \(viewport.pageID.uuidString, privacy: .public) at \(viewport.center.debugDescription, privacy: .public), zoom \(self.scrollView.zoomScale)")
        return true
    }
}

extension NotebookCanvasController {
    var currentViewport: NotebookViewport? { containerView?.currentViewport() }

    func isReadyForViewport(pageID: UUID) -> Bool { containerView?.isReadyForViewport(pageID: pageID) ?? false }

    @discardableResult
    func restore(_ viewport: NotebookViewport) -> Bool { containerView?.restore(viewport) ?? false }
}
