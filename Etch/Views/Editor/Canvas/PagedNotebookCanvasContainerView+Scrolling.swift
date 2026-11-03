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

        for (index, item) in items.enumerated() {
            pageViews[item.id]?.frame = index < layout.pageFrames.count ? layout.pageFrames[index] : .zero
        }
        guard layout != currentLayout else { return }
        resizeContent(to: layout)
        setNeedsLayout()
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

    // Fits the ink on screen, or the opening sheet when there's none.
    func recenter() {
        guard let surface = canvasSurface, let pageSize = pageSizes.first, bounds.width > 0, bounds.height > 0 else { return }
        let ink = surface.drawing.bounds
        let target = NotebookCanvasLayout.recenterTarget(inkBounds: ink, pageSize: pageSize, viewportSize: bounds.size, homeZoom: canvasHomeZoom)
        logger.info("Recentering on ink \(ink.debugDescription, privacy: .public): center \(target.center.debugDescription, privacy: .public) zoom \(target.zoom)")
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
        scrollView.maximumZoomScale = max(4, minimum)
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

    // Picture backgrounds near the screen get pixels for the current zoom; far ones let go of theirs. Page ink near the
    // screen takes the settled zoom (NotebookCanvasLayout.pageTakesRenderZoom).
    private func updatePictureDetail() {
        let zoom = scrollView.zoomScale
        guard zoom > 0 else { return }
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        let visible = CGRect(
            x: scrollView.contentOffset.x / zoom,
            y: scrollView.contentOffset.y / zoom,
            width: scrollView.bounds.width / zoom,
            height: scrollView.bounds.height / zoom
        )
        let near = visible.insetBy(dx: 0, dy: -visible.height)
        let kept = visible.insetBy(dx: 0, dy: -visible.height * 4)
        let detail: CGFloat = zoom * screenScale > 1.25 ? 2 : 1
        // Re-zooming PencilKit's canvas under a live stroke drops ink; pages catch up after the lift.
        let rendersInk = mode == .pages && !isPencilDown
        for surface in pageViews.values {
            surface.paperView.pictureScale = surface.frame.intersects(near) ? detail : (surface.frame.intersects(kept) ? 1 : 0)
            if rendersInk, NotebookCanvasLayout.pageTakesRenderZoom(pageFrame: surface.frame, visible: visible, current: surface.requestedRenderZoom, target: targetRenderZoom) {
                surface.setRenderZoom(targetRenderZoom)
            }
        }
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
        if (progress >= 1) != (pageCreationPullProgress >= 1) {
            logger.debug("Page pull progress \(progress) offsetY=\(self.scrollView.contentOffset.y) contentH=\(self.scrollView.contentSize.height) viewportH=\(self.scrollView.bounds.height) insetTop=\(self.scrollView.contentInset.top) insetBottom=\(self.scrollView.contentInset.bottom)")
        }
        pageCreationPullProgress = progress
        pageCreationIndicator.update(progress: progress, armed: isPageCreationArmed)
        if progress >= 1, !isPageCreationArmed, pageCreationArmTask == nil {
            pageCreationArmTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(320))
                } catch {
                    return
                }
                guard let self,
                      self.scrollView.isDragging,
                      self.pageCreationPullProgress >= 1 else { return }
                self.pageCreationArmTask = nil
                self.isPageCreationArmed = true
                self.pageCreationIndicator.update(progress: 1, armed: true)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        } else if progress < 0.72 {
            pageCreationArmTask?.cancel()
            pageCreationArmTask = nil
            isPageCreationArmed = false
        }
    }

    private func finishPageCreationPull() {
        defer { resetPageCreationPull() }
        logger.info("Page pull released: armed=\(self.isPageCreationArmed) progress=\(self.pageCreationPullProgress) offsetY=\(self.scrollView.contentOffset.y)")
        guard mode == .pages,
              isPageCreationArmed,
              pageCreationPullProgress >= 1,
              let terminalID = orderedPageIDs.last,
              lastRequestedTerminalPageID != terminalID else { return }
        lastRequestedTerminalPageID = terminalID
        onRequestNextPage(terminalID)
    }

    private func resetPageCreationPull() {
        pageCreationArmTask?.cancel()
        pageCreationArmTask = nil
        pageCreationPullProgress = 0
        isPageCreationArmed = false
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
        scrollView.scrollIndicatorInsets = insets
    }

    func visibleContentCenter(zoomScale: CGFloat) -> CGPoint? {
        guard currentLayout != nil, zoomScale > 0 else { return nil }
        return CGPoint(
            x: (scrollView.contentOffset.x + bounds.midX) / zoomScale,
            y: (scrollView.contentOffset.y + bounds.midY) / zoomScale
        )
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

    private func clampNonPageCreationOverscroll() {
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
        let visibleCenterY = (scrollView.contentOffset.y + scrollView.bounds.midY) / scrollView.zoomScale
        let nearestID = orderedPageIDs.min { leftID, rightID in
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
        if mode == .canvas {
            updateCanvasExtent()
        } else {
            clampNonPageCreationOverscroll()
        }
        updateActivePage()
        updatePictureDetail()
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
        cancelCanvasFlight()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        guard scrollView === self.scrollView else { return }
        cancelCanvasFlight()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === self.scrollView else { return }
        finishPageCreationPull()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        animatesScroll = false
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard scrollView === self.scrollView else { return }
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
