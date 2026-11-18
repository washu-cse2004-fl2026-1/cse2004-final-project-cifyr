import PencilKit
import UIKit

struct LiveShape {
    let pageID: UUID
    let follow: InkShapeFollow
    var shape: InkShape
    var magnetized: Bool
    let layer: CAShapeLayer
    let ink: PKInk
    let width: CGFloat
}

extension PagedNotebookCanvasContainerView {
    // The held stroke becomes the clean shape at once, in its own ink. PencilKit's rough stroke is dropped, so moving
    // on adjusts the shape instead of drawing a tail, and lifting lands the shape as the stroke written.
    func startLiveShape(_ shape: InkShape, rough: [CGPoint], tip: CGPoint, on surface: NotebookPageSurfaceView) {
        guard liveShape == nil, let tool = surface.canvasView.tool as? PKInkingTool else { return }
        let width = Self.strokeWidth(for: tool, beside: surface.drawing)
        shapeTakesTouch = true
        surface.canvasView.drawingGestureRecognizer.isEnabled = false
        surface.canvasView.drawingGestureRecognizer.isEnabled = true

        let layer = CAShapeLayer()
        let outline = shape.outline()
        layer.path = Self.path(through: outline)
        layer.fillColor = UIColor.clear.cgColor
        layer.strokeColor = tool.ink.color.cgColor
        layer.opacity = tool.ink.inkType == .marker ? 0.45 : 1
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        // The rough stroke pulls itself into the clean shape rather than the shape popping in.
        if !Self.reducesMotion {
            let morph = CABasicAnimation(keyPath: "path")
            morph.fromValue = Self.path(through: rough.resampled(count: 120))
            morph.toValue = Self.path(through: outline.resampled(count: 120))
            morph.duration = 0.18
            morph.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            layer.add(morph, forKey: "morph")
        }
        surface.layer.addSublayer(layer)
        let follow = InkShapeFollow(base: shape, anchor: tip)
        liveShape = LiveShape(pageID: surface.pageID, follow: follow, shape: shape, magnetized: follow.shape(at: tip).magnetized,
                              layer: layer, ink: tool.ink, width: width)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.7)
        logger.info("Held stroke snapped to a live \(shape.name, privacy: .public) on page \(surface.pageID.uuidString, privacy: .public)")
    }

    // `location` is in this view; false when no shape is following, so the move cancels the hold as before.
    func moveLiveShape(to location: CGPoint) -> Bool {
        guard var live = liveShape, let surface = pageViews[live.pageID] else { return false }
        let (shape, magnetized) = live.follow.shape(at: surface.convert(location, from: self))
        if magnetized, !live.magnetized { UISelectionFeedbackGenerator().selectionChanged() }
        live.shape = shape
        live.magnetized = magnetized
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.layer.removeAnimation(forKey: "morph")
        live.layer.path = Self.path(through: shape.outline())
        CATransaction.commit()
        liveShape = live
        return true
    }

    // Lands the shape as this touch's stroke, through the same commit as written ink, so circling words with it works.
    func placeLiveShape() {
        guard let live = liveShape else { return }
        liveShape = nil
        defer { Self.fadeOut(live.layer) }
        guard let surface = pageViews[live.pageID] else {
            logger.error("Page \(live.pageID.uuidString, privacy: .public) went away before its \(live.shape.name, privacy: .public) landed")
            return
        }
        let stroke = InkGestureSession.stroke(for: live.shape, ink: live.ink, width: live.width)
        let start = surface.drawingAtInteractionStart ?? surface.drawing
        // An append, not a rebuild of the page; setDrawing hands PencilKit a fresh drawing of it either way.
        let after = surface.drawing.appending(PKDrawing(strokes: [stroke]))
        surface.isUsingTool = false
        surface.setDrawing(after)
        // setDrawing treats the change as the app's and moves the touch's start along with it; this one is the writer's.
        surface.drawingAtInteractionStart = start
        // setDrawing reports nothing, as for the app's changes, but this is written ink: the editor saves only what the
        // canvas reports and hands it back on its next update, which took an unreported shape off the page.
        let placed = surface.drawing
        surface.noteCanvasDrawing(placed)
        onDrawingChanged(live.pageID, placed)
        logger.info("Placed a \(live.shape.name, privacy: .public) on page \(live.pageID.uuidString, privacy: .public); the page holds \(placed.strokes.count) strokes")
        commitInteraction(on: surface, reason: "a held shape landed", hold: 0)
        onShapePlaced(live.pageID, live.shape.name)
    }

    // PencilKit draws the placed stroke a frame or two later; the live shape stays until it's there.
    private static func fadeOut(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { layer.removeFromSuperlayer() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.opacity
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + 0.12
        fade.duration = 0.08
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    // How near a handle the tip must land to take it, in screen points: a fingertip's reach, tighter than a tap target
    // so a stroke begun beside a shape's end still writes.
    static let handleReach: CGFloat = 16

    // The Pencil landed on a shape's handle: the touch drags the handle instead of writing.
    func pencilGrabsShapeHandle(at location: CGPoint) -> Bool {
        guard configuration.kind == .pen || configuration.kind == .highlighter, liveShape == nil,
              let surface = pageViews.values.first(where: { $0.bounds.contains($0.convert(location, from: self)) }) else { return false }
        let point = surface.convert(location, from: self)
        guard onShapeHandleBegan(surface.pageID, point, Self.handleReach / max(scrollView.zoomScale, 0.1)) else { return false }
        // Switching the page's drawing recognizer off and on cancels the stroke it began for this touch.
        shapeTakesTouch = true
        surface.canvasView.drawingGestureRecognizer.isEnabled = false
        surface.canvasView.drawingGestureRecognizer.isEnabled = true
        handlePageID = surface.pageID
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        logger.info("Pencil took a shape handle at \(point.debugDescription, privacy: .public) on page \(surface.pageID.uuidString, privacy: .public)")
        return true
    }

    func dragShapeHandle(to location: CGPoint) {
        guard let pageID = handlePageID, let surface = pageViews[pageID] else { return }
        onShapeHandleMoved(surface.convert(location, from: self))
    }

    func releaseShapeHandle(cancelled: Bool) {
        guard let pageID = handlePageID else { return }
        handlePageID = nil
        logger.info("Pencil let go of a shape handle on page \(pageID.uuidString, privacy: .public)\(cancelled ? " (cancelled)" : "", privacy: .public)")
        onShapeHandleEnded(cancelled)
    }

    // The rough stroke never lands, so its width comes from the last one written with this ink, matching what
    // PencilKit makes of the tool's width; the tool's width is the fallback.
    static func strokeWidth(for tool: PKInkingTool, beside drawing: PKDrawing) -> CGFloat {
        let similar = drawing.strokes.last { $0.ink.inkType == tool.inkType && $0.ink.color == tool.color && !ShapeFill.isFill($0) }
        let sizes = similar.map { Array($0.path).map(\.size.width).sorted() } ?? []
        return sizes.isEmpty ? tool.width : sizes[sizes.count / 2]
    }
}
