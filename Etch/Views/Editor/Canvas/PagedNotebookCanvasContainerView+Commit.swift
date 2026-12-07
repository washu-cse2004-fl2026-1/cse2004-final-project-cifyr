import OSLog
import PencilKit
import UIKit

extension PagedNotebookCanvasContainerView: PKCanvasViewDelegate {
    // The page's drawing is read once and passed down: each read asks PencilKit for it, and on an endless canvas
    // shifts it back to page points.
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let page = surface(for: canvasView), !page.isApplyingDrawing else { return }
        let drawing = page.drawing
        page.noteCanvasDrawing(drawing)
        onDrawingChanged(page.pageID, drawing)
        guard !page.isUsingTool, page.drawingAtInteractionStart != nil else { return }
        expireUnlandedInkTouches(on: page, current: drawing)
        if page.interactionLanded(current: drawing) {
            commitInteraction(on: page, reason: "drawing changed after the Pencil lifted", current: drawing)
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard let page = surface(for: canvasView) else { return }
        activePageID = page.pageID
        shapeTakesTouch = false
        if page.drawingAtInteractionStart != nil {
            let current = page.drawing
            expireUnlandedInkTouches(on: page, current: current)
            if page.inkTouchesAwaitingStrokes > 0, !page.interactionLanded(current: current) {
                // A quick dot or cross can start before PencilKit lands the stroke before it. Both commit together
                // once both have landed; committing the first alone would leave the second outside every undo step.
                logger.debug("Touch began before the previous stroke landed; keeping them as one interaction")
            } else {
                commitInteraction(on: page, reason: "next stroke began", current: current)
            }
        }
        if page.drawingAtInteractionStart == nil { page.drawingAtInteractionStart = page.drawing }
        page.interactionSerial &+= 1
        page.isUsingTool = true
        logger.debug("Touch began on page \(page.pageID.uuidString, privacy: .public) holding \(page.drawing.strokes.count) strokes")
    }

    // On device PencilKit adds the finished stroke to `drawing` after this callback, so a drawing without it here
    // means the stroke is still on its way; canvasViewDrawingDidChange or the next stroke commits it.
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard let page = surface(for: canvasView), page.drawingAtInteractionStart != nil else { return }
        page.isUsingTool = false
        if shapeTakesTouch {
            logger.debug("Touch ended whose stroke became a live shape; not waiting for it")
        } else if configuration.kind == .pen || configuration.kind == .highlighter {
            page.inkTouchEnds.append(Date())
        }
        let current = page.drawing
        if page.interactionLanded(current: current) {
            commitInteraction(on: page, reason: "drawing changed before the Pencil lifted", current: current)
            return
        }
        guard page.inkTouchesAwaitingStrokes > 0 else { return }
        // A touch PencilKit drew nothing for (its stroke was cancelled) must not hold back the strokes after it.
        let serial = page.interactionSerial
        Task { @MainActor [weak self, weak page] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, let page, page.interactionSerial == serial, !page.isUsingTool,
                  let start = page.drawingAtInteractionStart, !page.interactionLanded() else { return }
            let changed = !page.drawing.hasSameStrokes(as: start)
            self.logger.info("A stroke never landed on page \(page.pageID.uuidString, privacy: .public)\(changed ? "; committing what did" : "", privacy: .public)")
            page.inkTouchEnds.removeAll()
            if changed { self.commitInteraction(on: page, reason: "a stroke never landed") }
        }
    }

    // The page's pan and pinch won't begin while the Pencil is down (NotebookScrollView), so the resting hand can't
    // drag the page. They stay enabled: a recognizer switched back on ignores fingers already on the glass.
    func pencilTouchBegan() {
        EventLog.shared.record("touch.pen.down", ["finger": configuration.fingerDrawing, "zoom": Double(scrollView.zoomScale)])
        isPencilDown = true
        PencilActivity.began()
        onPencilActivity(true)
        renderAfterLiftTask?.cancel()
        holdPreviewTimeout?.cancel()
        hideScrollIndicatorForWriting()
        cancelScrollGestures(reason: "the Pencil touched down", onlyRunning: true)
        // A fling or a recenter still moving would slide the page under the tip; disabling the pan doesn't stop either.
        cancelCanvasFlight()
        // So would a zoom settling on the page fit or an animated scroll to a page.
        if scrollView.isDecelerating || animatesScroll {
            logger.debug("Pencil down while the page was still moving (gliding \(self.scrollView.isDecelerating), animating \(self.animatesScroll)); stopping it")
            if animatesScroll { scrollView.setZoomScale(scrollView.zoomScale, animated: false) }
            animatesScroll = false
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
    }

    // On the phone a finger is the pen: a second finger turns its touch into a scroll or pinch, which a page that still
    // thought the pen was down refused (pencilHoldsScroll), so two-finger scrolling stuck until the next lift.
    func pencilTouchAbandoned() {
        EventLog.shared.record("touch.pen.abandoned", ["reason": "second finger"])
        guard isPencilDown else { return }
        logger.info("A second finger came down; the first finger's touch is a scroll or pinch now, not ink")
        isPencilDown = false
        PencilActivity.ended(at: ProcessInfo.processInfo.systemUptime)
        onPencilActivity(false)
        showScrollIndicatorAfterWriting()
        if renderScaleWaitsForLift { updateRenderScale() }
    }

    func pencilTouchEnded(_ touch: PencilTouchObserver.Touch) {
        EventLog.shared.record("touch.pen.up", ["at": EventLog.point(touch.location), "duration": touch.duration, "travel": Double(touch.travel),
                                                "resting": touch.restingTime, "finger": configuration.fingerDrawing])
        placeLiveShape()
        isPencilDown = false
        PencilActivity.ended(at: touch.endedAt)
        onPencilActivity(false)
        lastPencilLiftAt = touch.endedAt
        renderAfterLiftTask?.cancel()
        // The stroke lands after the lift on an iPad; a zoom that waited re-renders once it has. Scrolling doesn't wait.
        if renderScaleWaitsForLift {
            renderAfterLiftTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, !self.isPencilDown, self.renderScaleWaitsForLift else { return }
                self.updateRenderScale()
            }
        }
        showScrollIndicatorAfterWriting()
        lastPencilTouch = touch
        // The commit replaces the preview; this only catches a stroke that never commits. The next touch cancels it,
        // so it can't clear that touch's own preview.
        holdPreviewTimeout?.cancel()
        if !holdPreviewViews.isEmpty {
            holdPreviewTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                self?.clearHoldPreview()
            }
        }
        guard configuration.kind == .eraser, touch.duration <= 0.3, touch.travel <= 12 else { return }
        logger.debug("Eraser tap at \(touch.location.debugDescription, privacy: .public) lasting \(touch.duration)")
        let page = surface(at: touch.location)
            .map { InkGestureSession.EraserTapPage(pageID: $0.pageID, point: $0.convert(touch.location, from: self)) }
        onEraserTap(touch.endedAt, touch.endedAt - touch.duration, touch.location, page)
    }

    private func hideScrollIndicatorForWriting() {
        indicatorReturnTask?.cancel()
        indicatorReturnTask = nil
        guard !hidesIndicatorForWriting else { return }
        hidesIndicatorForWriting = true
        updateScrollIndicator()
    }

    private func showScrollIndicatorAfterWriting() {
        indicatorReturnTask?.cancel()
        indicatorReturnTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, !self.isPencilDown else { return }
            self.hidesIndicatorForWriting = false
            self.updateScrollIndicator()
        }
    }

    private func expireUnlandedInkTouches(on page: NotebookPageSurfaceView, current: PKDrawing? = nil) {
        let expired = page.expireUnlandedInkTouches(current: current)
        if expired > 0 { logger.info("Gave up on \(expired) stroke(s) that never landed on page \(page.pageID.uuidString, privacy: .public)") }
    }

    // `hold` overrides how long the Pencil rested before lifting, which otherwise comes from the last touch. `current`
    // is the page's drawing when the caller already read it.
    func commitInteraction(on page: NotebookPageSurfaceView, reason: String, hold override: TimeInterval? = nil, current: PKDrawing? = nil) {
        guard let before = page.drawingAtInteractionStart else { return }
        page.drawingAtInteractionStart = nil
        let after = current ?? page.drawing
        guard before != after else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let hold = override ?? lastPencilTouch.map { abs(now - $0.endedAt) <= 0.6 ? $0.restingTime : 0 } ?? 0
        logger.debug("Committing Pencil interaction on page \(page.pageID.uuidString, privacy: .public): \(reason, privacy: .public), rested \(hold)")
        onStrokeCommitted(page.pageID, before, after, hold)
        clearHoldPreview()
    }
}
