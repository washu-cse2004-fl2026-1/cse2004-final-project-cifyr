import OSLog
import PencilKit
import UIKit

extension PagedNotebookCanvasContainerView: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              !page.isApplyingDrawing else { return }
        let drawing = page.drawing
        page.noteCanvasDrawing(drawing)
        onDrawingChanged(page.pageID, drawing)
        guard !page.isUsingTool, let start = page.drawingAtInteractionStart else { return }
        expireUnlandedInkTouches(on: page, since: start)
        if page.interactionLanded(since: start) {
            commitInteraction(on: page, reason: "drawing changed after the Pencil lifted")
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }) else { return }
        activePageID = page.pageID
        // Set for the touch the color picker took; a new touch is a new stroke.
        dropsInkTouch = false
        if let start = page.drawingAtInteractionStart {
            expireUnlandedInkTouches(on: page, since: start)
            if page.inkTouchesAwaitingStrokes > 0, !page.interactionLanded(since: start) {
                // A quick dot or cross can start before PencilKit lands the stroke before it. Both commit together
                // once both have landed; committing the first alone would leave the second outside every undo step.
                logger.debug("Touch began before the previous stroke landed; keeping them as one interaction")
            } else {
                commitInteraction(on: page, reason: "next stroke began")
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
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              let before = page.drawingAtInteractionStart else { return }
        page.isUsingTool = false
        if let picker = colorPicker { liftColorPicker(picker, at: ProcessInfo.processInfo.systemUptime) }
        if dropsInkTouch {
            dropsInkTouch = false
            logger.debug("Touch ended whose stroke the color picker dropped; not waiting for it")
        } else if configuration.kind == .pen || configuration.kind == .highlighter {
            page.inkTouchEnds.append(Date())
        }
        if page.interactionLanded(since: before) {
            commitInteraction(on: page, reason: "drawing changed before the Pencil lifted")
            return
        }
        guard page.inkTouchesAwaitingStrokes > 0 else { return }
        // A touch PencilKit drew nothing for (its stroke was cancelled) must not hold back the strokes after it.
        let serial = page.interactionSerial
        Task { @MainActor [weak self, weak page] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, let page, page.interactionSerial == serial, !page.isUsingTool,
                  let start = page.drawingAtInteractionStart, !page.interactionLanded(since: start) else { return }
            let changed = page.drawing.strokes.map(\.id) != start.strokes.map(\.id)
            self.logger.info("A stroke never landed on page \(page.pageID.uuidString, privacy: .public)\(changed ? "; committing what did" : "", privacy: .public)")
            page.inkTouchEnds.removeAll()
            if changed { self.commitInteraction(on: page, reason: "a stroke never landed") }
        }
    }

    // The scroll view stops listening while the Pencil writes, so the resting hand can't drag the page.
    func pencilTouchBegan() {
        isPencilDown = true
        PencilActivity.began()
        onPencilActivity(true)
        scrollUnlockTask?.cancel()
        holdPreviewTimeout?.cancel()
        scrollView.panGestureRecognizer.isEnabled = false
        scrollView.pinchGestureRecognizer?.isEnabled = false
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

    func pencilTouchEnded(_ touch: PencilTouchObserver.Touch) {
        finishColorPicker()
        isPencilDown = false
        PencilActivity.ended(at: touch.endedAt)
        onPencilActivity(false)
        lastPencilLiftAt = touch.endedAt
        scrollUnlockTask?.cancel()
        // The stroke lands after the lift on an iPad; a zoom that waited re-renders once it has.
        scrollUnlockTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, !self.isPencilDown else { return }
            self.scrollView.panGestureRecognizer.isEnabled = true
            self.scrollView.pinchGestureRecognizer?.isEnabled = true
            if self.renderScaleWaitsForLift { self.updateRenderScale() }
        }
        lastPencilTouch = touch
        // The commit replaces the preview; this only catches a stroke that never commits. The next touch cancels it,
        // so it can't clear that touch's own preview.
        holdPreviewTimeout?.cancel()
        if !holdPreviewViews.isEmpty || !holdPreviewLayers.isEmpty {
            holdPreviewTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                self?.clearHoldPreview()
            }
        }
        guard configuration.kind == .eraser, touch.duration <= 0.3, touch.travel <= 12 else { return }
        logger.debug("Eraser tap at \(touch.location.debugDescription, privacy: .public) lasting \(touch.duration)")
        let page = pageViews.values.first { $0.bounds.contains($0.convert(touch.location, from: self)) }
            .map { InkGestureSession.EraserTapPage(pageID: $0.pageID, point: $0.convert(touch.location, from: self)) }
        onEraserTap(touch.endedAt, touch.endedAt - touch.duration, touch.location, page)
    }

    private func expireUnlandedInkTouches(on page: NotebookPageSurfaceView, since start: PKDrawing) {
        let expired = page.expireUnlandedInkTouches(since: start)
        if expired > 0 { logger.info("Gave up on \(expired) stroke(s) that never landed on page \(page.pageID.uuidString, privacy: .public)") }
    }

    private func commitInteraction(on page: NotebookPageSurfaceView, reason: String) {
        guard let before = page.drawingAtInteractionStart else { return }
        page.drawingAtInteractionStart = nil
        var after = page.drawing
        guard before != after else { return }
        if let liftedAt = pickerStrokeLiftedAt {
            let beforeIDs = Set(before.strokes.map(\.id))
            if let slide = after.strokes.filter({ !beforeIDs.contains($0.id) && $0.path.creationDate <= liftedAt }).max(by: { $0.path.creationDate < $1.path.creationDate }) {
                pickerStrokeLiftedAt = nil
                after = PKDrawing(strokes: after.strokes.filter { $0.id != slide.id })
                page.setDrawing(after)
                onDrawingChanged(page.pageID, after)
                logger.info("Dropped the stroke the slide to the color picker drew at \(slide.renderBounds.debugDescription, privacy: .public)")
                guard after.strokes.map(\.id) != before.strokes.map(\.id) else {
                    clearHoldPreview()
                    return
                }
            } else if Date().timeIntervalSince(liftedAt) > 1 {
                logger.debug("The color picker's slide stroke never landed; not waiting to drop it")
                pickerStrokeLiftedAt = nil
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let hold = lastPencilTouch.map { abs(now - $0.endedAt) <= 0.6 ? $0.restingTime : 0 } ?? 0
        logger.debug("Committing Pencil interaction on page \(page.pageID.uuidString, privacy: .public): \(reason, privacy: .public), rested \(hold)")
        onStrokeCommitted(page.pageID, before, after, hold)
        clearHoldPreview()
    }
}
