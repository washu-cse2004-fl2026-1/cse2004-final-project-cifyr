import OSLog
import UIKit

extension PagedNotebookCanvasContainerView {
    func scrollToPage(id: UUID, animated: Bool) {
        guard let surface = pageViews[id] else { return }
        cancelCanvasFlight()
        let scale = scrollView.zoomScale
        // The endless canvas surface spans everywhere reachable; its page is the sheet it opens on.
        let frame = mode == .canvas ? CGRect(origin: .zero, size: pageSizes.first ?? .zero) : surface.frame
        // A page that fits is centered; a zoomed page shows its top. Clamping keeps x on the centering inset at minimum zoom.
        let y = frame.height * scale <= bounds.height
            ? frame.midY * scale - bounds.height / 2
            : frame.minY * scale - 24
        // Content includes side padding and can be a little wider than the screen, so center on the page itself.
        let x = frame.width * scale <= bounds.width
            ? frame.midX * scale - bounds.width / 2
            : scrollView.contentOffset.x
        let target = clampedContentOffset(CGPoint(x: x, y: y))
        logger.info("Scrolling to page \(id.uuidString, privacy: .public) at offset \(target.y)")
        if animated, target != scrollView.contentOffset { animatesScroll = true }
        scrollView.setContentOffset(target, animated: animated)
    }

    func layoutPageSurfaces(items: [NotebookCanvasPage]) {
        let layout: NotebookCanvasLayout
        switch mode {
        case .pages:
            layout = NotebookCanvasLayout.pages(sizes: items.map { $0.page.size.cgSize })
        case .canvas:
            // The content view holds the opening sheet; the canvas reaches past it on every side through insets.
            let pageSize = items.first?.page.size.cgSize ?? .zero
            layout = NotebookCanvasLayout(pageFrames: [CGRect(origin: .zero, size: pageSize)], contentSize: pageSize)
            guard layout != currentLayout else { return }
            configureCanvasContent(layout)
            setNeedsLayout()
            return
        }

        // The page on screen stays on screen when pages are added, deleted or moved around it; the content's own
        // center would land on whichever page now sits there.
        let anchor = currentLayout == nil ? nil : activePageID.flatMap { id -> (id: UUID, origin: CGPoint, center: CGPoint)? in
            guard let frame = pageViews[id]?.frame, frame != .zero,
                  let center = visibleContentCenter(zoomScale: scrollView.zoomScale) else { return nil }
            return (id, frame.origin, center)
        }
        for (index, item) in items.enumerated() {
            pageViews[item.id]?.frame = index < layout.pageFrames.count ? layout.pageFrames[index] : .zero
        }
        if layout != currentLayout {
            resizeContent(to: layout)
            setNeedsLayout()
        }
        if let anchor, let frame = pageViews[anchor.id]?.frame, frame != .zero, frame.origin != anchor.origin {
            logger.info("Keeping page \(anchor.id.uuidString, privacy: .public) in view: it moved from \(anchor.origin.y) to \(frame.minY)")
            restoreVisibleCenter(CGPoint(x: anchor.center.x - anchor.origin.x + frame.minX, y: anchor.center.y - anchor.origin.y + frame.minY),
                                 zoomScale: scrollView.zoomScale)
        }
    }

    private func configureCanvasContent(_ layout: NotebookCanvasLayout) {
        logger.info("Endless canvas set up around a \(layout.contentSize.width)x\(layout.contentSize.height) sheet")
        cancelCanvasFlight()
        scrollView.setZoomScale(1, animated: false)
        contentView.transform = .identity
        contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        currentLayout = layout
        canvasExtent = nil
        appliedMinimumZoom = nil
        // Goes to the opening view once the viewport has a size; layoutSubviews does it otherwise.
        applyZoomLimitsIfNeeded()
    }

    private var canvasSurface: NotebookPageSurfaceView? {
        guard mode == .canvas, let id = orderedPageIDs.first else { return nil }
        return pageViews[id]
    }

    // Grows the reachable area around the screen and moves the canvas window and its paper to what's on screen. At
    // rest the window is fitted back to the screen, so ink renders at the zoom's full sharpness.
    private func updateCanvasExtent(atRest: Bool = false) {
        let zoom = scrollView.zoomScale
        guard let surface = canvasSurface, let pageSize = pageSizes.first, bounds.width > 0, bounds.height > 0, zoom > 0 else { return }
        let visible = CGRect(
            x: scrollView.contentOffset.x / zoom,
            y: scrollView.contentOffset.y / zoom,
            width: bounds.width / zoom,
            height: bounds.height / zoom
        )
        let extent = NotebookCanvasLayout.canvasExtent(current: canvasExtent, visible: visible, pageSize: pageSize)
        if extent != canvasExtent || surface.bounds != extent {
            canvasExtent = extent
            // Bounds and frame match, so the surface keeps page coordinates while reaching left of and above the sheet.
            surface.bounds = extent
            surface.center = CGPoint(x: extent.midX, y: extent.midY)
            logger.debug("Canvas reach grew to \(extent.debugDescription, privacy: .public) around \(visible.debugDescription, privacy: .public)")
        }
        let insets = NotebookCanvasLayout.canvasInsets(extent: extent, pageSize: pageSize, zoom: zoom)
        if scrollView.contentInset != insets {
            scrollView.contentInset = insets
            scrollView.scrollIndicatorInsets = insets
        }
        surface.paperView.patternOpacity = NotebookCanvasLayout.paperPatternOpacity(zoom: zoom, spacing: PaperBackgroundView.spacing)
        let window = NotebookCanvasLayout.canvasWindow(
            current: surface.canvasWindow,
            visible: visible,
            within: extent,
            maximumGrowth: atRest ? NotebookCanvasLayout.canvasWindowGrowthAtRest : NotebookCanvasLayout.canvasWindowGrowthWhileMoving
        )
        if window != surface.canvasWindow {
            logger.debug("Canvas window moved to \(window.debugDescription, privacy: .public) around \(visible.debugDescription, privacy: .public)")
        }
        surface.setCanvasWindow(window, paperCovering: visible)
    }

    // Fits the ink on screen (or where most of it is, when it can't all fit), or the opening sheet when there's none.
    func recenter() {
        guard let surface = canvasSurface, let pageSize = pageSizes.first, bounds.width > 0, bounds.height > 0 else { return }
        let strokes = surface.drawing.strokes.map(\.renderBounds)
        let target = NotebookCanvasLayout.recenterTarget(strokeBounds: strokes, pageSize: pageSize, viewportSize: bounds.size, homeZoom: canvasHomeZoom)
        logger.info("Recentering on \(strokes.count) strokes within \(surface.drawing.bounds.debugDescription, privacy: .public): center \(target.center.debugDescription, privacy: .public) zoom \(target.zoom)")
        fly(to: target.center, zoom: target.zoom)
    }

    private var visibleCanvasCenter: CGPoint {
        let zoom = max(scrollView.zoomScale, 0.0001)
        return CGPoint(x: (scrollView.contentOffset.x + bounds.width / 2) / zoom, y: (scrollView.contentOffset.y + bounds.height / 2) / zoom)
    }

    private func showCanvas(center: CGPoint, zoom: CGFloat) {
        let zoom = min(max(zoom, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        if scrollView.zoomScale != zoom { scrollView.setZoomScale(zoom, animated: false) }
        scrollView.contentOffset = CGPoint(x: center.x * zoom - bounds.width / 2, y: center.y * zoom - bounds.height / 2)
        updateCanvasExtent()
        onViewportChanged()
    }

    // Moves in page points with zoom eased in log space, so a long trip out and back in reads as one motion. UIKit's
    // animated zoom moves the canvas window to the end at once and would leave ink blank on the way.
    private func fly(to center: CGPoint, zoom: CGFloat) {
        cancelCanvasFlight()
        guard !Self.reducesMotion, window != nil else {
            showCanvas(center: center, zoom: zoom)
            updateRenderScale()
            return
        }
        let flight = CanvasFlight(from: (visibleCanvasCenter, scrollView.zoomScale), to: (center, zoom)) { [weak self] center, zoom, done in
            guard let self else { return }
            self.showCanvas(center: center, zoom: zoom)
            if done {
                self.canvasFlight = nil
                self.updateRenderScale()
            }
        }
        canvasFlight = flight
        flight.start()
    }

    func cancelCanvasFlight() {
        guard let flight = canvasFlight else { return }
        canvasFlight = nil
        flight.stop()
        updateRenderScale()
    }

    private func resizeContent(to layout: NotebookCanvasLayout) {
        let hadLayout = currentLayout != nil
        let previousZoom = scrollView.zoomScale
        let previousCenter = visibleContentCenter(zoomScale: previousZoom)

        scrollView.setZoomScale(1, animated: false)
        contentView.transform = .identity
        contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        currentLayout = layout
        appliedMinimumZoom = nil
        applyZoomLimitsIfNeeded()

        let restoredZoom = !hadLayout
            ? pageFitZoom
            : min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, previousZoom))
        scrollView.setZoomScale(restoredZoom, animated: false)
        if hadLayout {
            restoreVisibleCenter(previousCenter, zoomScale: restoredZoom)
        }
        centerZoomedContent()
        // Growing the canvas passed through the minimum zoom; ink must render at the zoom it came back to.
        updateRenderScale()
        if !hadLayout {
            scrollView.setContentOffset(
                CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top),
                animated: false
            )
        }
    }

    func applyZoomLimitsIfNeeded() {
        guard bounds.width > 0, bounds.height > 0, !pageSizes.isEmpty else { return }
        if mode == .canvas {
            applyCanvasZoomLimitsIfNeeded()
            return
        }
        let minimum = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: bounds.size,
            pageSizes: pageSizes
        )
        guard appliedMinimumZoom != minimum else { return }

        let wasAtFit = appliedMinimumZoom.map { abs(scrollView.zoomScale - $0) < 0.01 } ?? true
        scrollView.minimumZoomScale = minimum * NotebookCanvasLayout.pageOverviewZoom
        scrollView.maximumZoomScale = max(NotebookCanvasLayout.pageMaximumZoom, minimum)
        if wasAtFit || scrollView.zoomScale < scrollView.minimumZoomScale {
            scrollView.zoomScale = minimum
        }
        appliedMinimumZoom = minimum
        centerZoomedContent()
        updateRenderScale()
    }

    // The canvas zooms far past the sheet both ways; it opens with the sheet fit to the screen, as a page does.
    private func applyCanvasZoomLimitsIfNeeded() {
        guard let pageSize = pageSizes.first else { return }
        let home = NotebookCanvasLayout.minimumZoomScale(viewportSize: bounds.size, pageSize: pageSize)
        guard appliedMinimumZoom != home else { return }
        let opening = appliedMinimumZoom == nil
        canvasHomeZoom = home
        scrollView.minimumZoomScale = min(NotebookCanvasLayout.canvasMinimumZoom, home)
        scrollView.maximumZoomScale = max(NotebookCanvasLayout.canvasMaximumZoom, home)
        appliedMinimumZoom = home
        if opening {
            logger.info("Opening the canvas at zoom \(home) on a \(self.bounds.width)x\(self.bounds.height) screen")
            showCanvas(center: CGPoint(x: pageSize.width / 2, y: pageSize.height / 2), zoom: home)
        }
        updateRenderScale()
    }

    // Pages are far larger than the screen and shown scaled down; PencilKit renders ink for its own zoom, so each
    // canvas is told the outer zoom. Otherwise 2x tiles get downsampled (grainy) or upsampled (soft).
    func updateRenderScale() {
        guard !isPencilDown else {
            renderScaleWaitsForLift = true
            logger.debug("Pencil is down; re-rendering ink at zoom \(self.scrollView.zoomScale) after it lifts")
            return
        }
        renderScaleWaitsForLift = false
        let zoom = scrollView.zoomScale
        targetRenderZoom = zoom
        if let surface = canvasSurface {
            updateCanvasExtent(atRest: true)
            surface.setRenderZoom(zoom)
        }
        updatePictureDetail()
    }

    // Picture backgrounds near the screen get pixels for the current zoom; far ones keep a small stand-in. Page ink near
    // the screen takes the settled zoom (NotebookCanvasLayout.pageTakesRenderZoom). A scroll frame looks only at pages
    // within `detailReach` screens and the ones that just left; past that reach both rules give the same answer at any
    // distance, which each page got as it left. A zoom or a new layout looks at every page.
    func updatePictureDetail(scrolling: Bool = false) {
        let zoom = scrollView.zoomScale
        guard zoom > 0 else { return }
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        let visible = CGRect(
            x: scrollView.contentOffset.x / zoom,
            y: scrollView.contentOffset.y / zoom,
            width: scrollView.bounds.width / zoom,
            height: scrollView.bounds.height / zoom
        )
        // Re-zooming PencilKit's canvas under a live stroke drops ink; pages catch up after the lift.
        let rendersInk = mode == .pages && !isPencilDown
        let reach = visible.insetBy(dx: 0, dy: -visible.height * Self.detailReach)
        let reached = pageFramesInOrder.map { NotebookCanvasLayout.indices(of: $0, overlappingRowsOf: reach) }
        let surfaces: [NotebookPageSurfaceView]
        if scrolling, let reached, let last = detailRange {
            let looked = (min(reached.lowerBound, last.lowerBound)..<max(reached.upperBound, last.upperBound))
                .clamped(to: orderedPageIDs.indices)
            surfaces = looked.compactMap { pageViews[orderedPageIDs[$0]] }
            // Pages that left while the Pencil was down are still owed their render zoom.
            detailRange = rendersInk ? reached : looked
        } else {
            surfaces = Array(pageViews.values)
            detailRange = rendersInk ? reached : nil
        }
        for surface in surfaces {
            surface.paperView.pictureScale = NotebookCanvasLayout.pictureScale(pageFrame: surface.frame, visible: visible, zoom: zoom, screenScale: screenScale)
            if rendersInk, NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: surface.frame, visible: visible, current: surface.requestedRenderZoom, target: targetRenderZoom) {
                surface.setRenderZoom(targetRenderZoom)
            }
        }
    }

    // How many screens above and below the visible area pictureScale and pageTakesRenderZoom tell pages apart.
    static let detailReach: CGFloat = 4

    // The pages' frames in order, top to bottom, when the layout matches the pages shown; nil for an endless canvas.
    var pageFramesInOrder: [CGRect]? {
        guard mode == .pages, let frames = currentLayout?.pageFrames, frames.count == orderedPageIDs.count else { return nil }
        return frames
    }

    func updatePageCreationPull() {
        guard mode == .pages,
              scrollView.isDragging,
              orderedPageIDs.last != nil else {
            resetPageCreationPull()
            return
        }

        let progress = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: scrollView.contentOffset.y,
            viewportHeight: scrollView.bounds.height,
            scaledContentHeight: scrollView.contentSize.height,
            topInset: scrollView.contentInset.top,
            bottomInset: scrollView.contentInset.bottom
        )
        let wasArmed = pageCreationPull.isArmed
        let armed = pageCreationPull.update(progress: progress)
        if armed {
            logger.debug("Page pull armed at offsetY=\(self.scrollView.contentOffset.y) contentH=\(self.scrollView.contentSize.height) viewportH=\(self.scrollView.bounds.height) insetTop=\(self.scrollView.contentInset.top) insetBottom=\(self.scrollView.contentInset.bottom)")
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } else if wasArmed, !pageCreationPull.isArmed {
            logger.debug("Page pull disarmed: eased back to \(progress)")
        }
        pageCreationIndicator.update(progress: progress, armed: pageCreationPull.isArmed)
    }

    private func finishPageCreationPull() {
        defer { resetPageCreationPull() }
        let pull = pageCreationPull
        let adds = pull.addsPage(releaseVelocity: pageCreationReleaseVelocity)
        logger.info("Page pull released: armed=\(pull.isArmed) progress=\(pull.progress) velocity=\(self.pageCreationReleaseVelocity) pt/ms offsetY=\(self.scrollView.contentOffset.y) adds=\(adds)")
        guard mode == .pages,
              adds,
              let terminalID = orderedPageIDs.last,
              lastRequestedTerminalPageID != terminalID else { return }
        lastRequestedTerminalPageID = terminalID
        onRequestNextPage(terminalID)
    }

    private func resetPageCreationPull() {
        pageCreationPull = PageCreationPull()
        pageCreationIndicator.update(progress: 0, armed: false)
    }

    func centerZoomedContent() {
        if mode == .canvas {
            updateCanvasExtent()
            return
        }
        let horizontal = max(0, (bounds.width - scrollView.contentSize.width) / 2)
        let vertical = max(0, (bounds.height - scrollView.contentSize.height) / 2)
        let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        guard scrollView.contentInset != insets else { return }
        scrollView.contentInset = insets
        // Sideways insets would float the indicator beside a narrow, zoomed-out column; it belongs at the screen edge.
        scrollView.scrollIndicatorInsets = UIEdgeInsets(top: vertical, left: 0, bottom: vertical, right: 0)
    }

    // Measured on the scroll view, which keeps the old size until layout resizes it, so a rotation anchors on what was
    // on screen before it.
    func visibleContentCenter(zoomScale: CGFloat) -> CGPoint? {
        guard currentLayout != nil, zoomScale > 0 else { return nil }
        return CGPoint(x: scrollView.bounds.midX / zoomScale, y: scrollView.bounds.midY / zoomScale)
    }

    func restoreVisibleCenter(_ center: CGPoint?, zoomScale: CGFloat) {
        guard let center else { return }
        let target = CGPoint(
            x: center.x * zoomScale - bounds.midX,
            y: center.y * zoomScale - bounds.midY
        )
        scrollView.setContentOffset(clampedContentOffset(target), animated: false)
    }

    private func clampedContentOffset(_ proposed: CGPoint) -> CGPoint {
        // The canvas's reach grows to wherever it's sent.
        if mode == .canvas { return proposed }
        let minimumX = -scrollView.contentInset.left
        let minimumY = -scrollView.contentInset.top
        let maximumX = max(minimumX, scrollView.contentSize.width - bounds.width + scrollView.contentInset.right)
        let maximumY = max(minimumY, scrollView.contentSize.height - bounds.height + scrollView.contentInset.bottom)
        return CGPoint(
            x: min(maximumX, max(minimumX, proposed.x)),
            y: min(maximumY, max(minimumY, proposed.y))
        )
    }

    // Where the view is: enough to redraw what was on screen at any moment. Scrolls are sampled at most 8 times a
    // second; their start and end are always kept.
    func logViewport(_ kind: String, throttled: Bool = false, extra: [String: Any] = [:]) {
        guard EventLog.shared.isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if throttled {
            guard now - lastViewportLog >= 0.125 else { return }
        }
        lastViewportLog = now
        var event = extra
        event["offset"] = EventLog.point(scrollView.contentOffset)
        event["zoom"] = (Double(scrollView.zoomScale) * 1000).rounded() / 1000
        event["viewport"] = EventLog.point(CGPoint(x: bounds.width, y: bounds.height))
        if let page = activePageID { event["page"] = page.uuidString }
        EventLog.shared.record(kind, event)
    }

    // A pinch can carry the offset past the content's edge, which UIKit then jumps back from; a drag rubber-bands.
    private func clampZoomOverscroll() {
        let minimumX = -scrollView.contentInset.left
        let maximumX = max(
            minimumX,
            scrollView.contentSize.width - bounds.width + scrollView.contentInset.right
        )
        let minimumY = -scrollView.contentInset.top
        let corrected = CGPoint(
            x: min(maximumX, max(minimumX, scrollView.contentOffset.x)),
            y: max(minimumY, scrollView.contentOffset.y)
        )
        guard corrected != scrollView.contentOffset else { return }
        scrollView.contentOffset = corrected
    }

    func updateActivePage() {
        guard !orderedPageIDs.isEmpty, scrollView.zoomScale > 0 else {
            activePageID = nil
            return
        }
        // bounds.midY already includes the offset; adding contentOffset again picked a page below the middle, which
        // shorter (landscape PDF) pages made the wrong page.
        let visibleCenterY = scrollView.bounds.midY / scrollView.zoomScale
        let nearestID = pageFramesInOrder.map { frames in
            NotebookCanvasLayout.nearest(in: frames, toMidY: visibleCenterY).map { orderedPageIDs[$0] }
        } ?? orderedPageIDs.min { leftID, rightID in
            guard let left = pageViews[leftID], let right = pageViews[rightID] else { return false }
            return abs(left.frame.midY - visibleCenterY) < abs(right.frame.midY - visibleCenterY)
        }
        activePageID = nearestID
        guard let nearestID, nearestID != previousActivePageID else { return }
        previousActivePageID = nearestID
        Task { @MainActor [weak self] in
            guard let self, self.activePageID == nearestID else { return }
            self.onActivePageChanged(nearestID)
        }
    }

    #if DEBUG
    // UI tests can't pinch while one finger draws, so they open the page already zoomed in. Applied once the zoom
    // limits exist, which in canvas mode is only after the first layout with real bounds.
    func applyTestZoomOnce() {
        let testZoom = UserDefaults.standard.double(forKey: "EtchUITestZoom")
        let testCenter = UserDefaults.standard.string(forKey: "EtchUITestCanvasCenter").flatMap(Self.testPoint(from:))
        guard !testZoomApplied, testZoom > 0 || testCenter != nil, currentLayout?.pageFrames.isEmpty == false, appliedMinimumZoom != nil else { return }
        testZoomApplied = true
        if mode == .canvas {
            // Relative to the opening zoom, as pages are to their fit; the center lets a test start anywhere on the canvas.
            showCanvas(center: testCenter ?? visibleCanvasCenter, zoom: canvasHomeZoom * (testZoom > 0 ? testZoom : 1))
        } else {
            scrollView.setZoomScale(min(scrollView.maximumZoomScale, pageFitZoom * testZoom), animated: false)
            centerZoomedContent()
        }
        updateRenderScale()
        logger.debug("UI test zoom applied: \(self.scrollView.zoomScale), center \(testCenter.debugDescription, privacy: .public)")
    }

    // "x,y" in page points; quotes, braces and spaces are dropped so the launch argument survives plist parsing.
    private static func testPoint(from text: String) -> CGPoint? {
        let numbers = text.filter { "0123456789-.,".contains($0) }.split(separator: ",").compactMap { Double($0) }
        return numbers.count == 2 ? CGPoint(x: numbers[0], y: numbers[1]) : nil
    }
    #endif
}

extension PagedNotebookCanvasContainerView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    // The PKCanvasViews report here too (their delegate is this view); moving a canvas window isn't the page scrolling.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        logViewport("view.scroll", throttled: true)
        if mode == .canvas {
            updateCanvasExtent()
        } else if scrollView.isZooming || scrollView.isZoomBouncing {
            clampZoomOverscroll()
        }
        updateActivePage()
        updatePictureDetail(scrolling: true)
        updatePageCreationPull()
        onViewportChanged()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        // Zooming out with ink rendered for a closer view would give the canvas window a backing far bigger than the
        // screen (past the GPU limit), so the canvas re-renders at each halving.
        if let surface = canvasSurface, surface.renderZoom > scrollView.zoomScale * 2 {
            logger.debug("Zoomed out to \(scrollView.zoomScale); re-rendering canvas ink from \(surface.renderZoom)")
            surface.setRenderZoom(scrollView.zoomScale)
        }
        centerZoomedContent()
        updateActivePage()
        updatePageCreationPull()
        onViewportChanged()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        logViewport("view.drag.begin", extra: ["touches": scrollView.panGestureRecognizer.numberOfTouches])
        // A scroll whose second finger lands and lifts quickly reads as a two-finger tap too; like a pinch, it isn't one.
        lastPinchBeganAt = ProcessInfo.processInfo.systemUptime
        cancelCanvasFlight()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        guard scrollView === self.scrollView else { return }
        logViewport("view.zoom.begin")
        lastPinchBeganAt = ProcessInfo.processInfo.systemUptime
        cancelCanvasFlight()
        // A pan that began with one finger may have locked to an axis; the pinch moves the page freely.
        scrollView.isDirectionalLockEnabled = false
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard scrollView === self.scrollView else { return }
        pageCreationReleaseVelocity = velocity.y
        guard velocity != .zero, abs(Self.decelerationRate - UIScrollView.DecelerationRate.normal.rawValue) > 0.0001 else { return }
        let inset = scrollView.contentInset
        let minimum = CGPoint(x: -inset.left, y: -inset.top)
        let maximum = CGPoint(
            x: max(minimum.x, scrollView.contentSize.width - scrollView.bounds.width + inset.right),
            y: max(minimum.y, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        )
        guard let target = NotebookCanvasLayout.projectedScrollTarget(
            offset: scrollView.contentOffset, velocity: velocity, rate: Self.decelerationRate, minimum: minimum, maximum: maximum
        ) else { return }
        logger.debug("Throw at \(velocity.debugDescription, privacy: .public) pt/ms from \(scrollView.contentOffset.debugDescription, privacy: .public): UIKit aimed for \(targetContentOffset.pointee.debugDescription, privacy: .public), rate \(Self.decelerationRate) stops at \(target.debugDescription, privacy: .public)")
        targetContentOffset.pointee = target
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === self.scrollView { logViewport("view.drag.end", extra: ["decelerates": decelerate]) }
        guard scrollView === self.scrollView else { return }
        finishPageCreationPull()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        animatesScroll = false
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard scrollView === self.scrollView else { return }
        logViewport("view.zoom.end")
        animatesScroll = false
        // A settle animation would zoom the page under a stroke that has just begun.
        if mode == .pages, !isPencilDown {
            let settled = NotebookCanvasLayout.settledPageZoom(scale, fit: pageFitZoom)
            if settled != scale {
                logger.debug("Pinch let go at \(scale), near the page fit; settling on \(settled)")
                animatesScroll = !Self.reducesMotion
                scrollView.setZoomScale(settled, animated: !Self.reducesMotion)
                if Self.reducesMotion { updateRenderScale() }
                return
            }
        }
        logger.debug("Zoom settled at \(scale); re-rendering ink at that scale")
        updateRenderScale()
    }
}
