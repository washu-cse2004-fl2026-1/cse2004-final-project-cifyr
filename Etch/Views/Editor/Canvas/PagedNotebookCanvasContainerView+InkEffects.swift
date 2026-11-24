import OSLog
import PencilKit
import SwiftUI

extension PagedNotebookCanvasContainerView {
    // The selected ink leaves the page as one picture that follows the finger, so a drag never re-renders the drawing.
    func liftInk(_ strokes: [PKStroke], images: [UUID: CGRect], on pageID: UUID) {
        if lifted != nil { dropLiftedInk() }
        guard let surface = pageViews[pageID] else { return }
        let area = strokes.renderBounds.insetBy(dx: -4, dy: -4)
        var floating: UIImageView?
        if !strokes.isEmpty, !area.isNull, area.width > 0, area.height > 0 {
            // Sharp at the current zoom, capped so a big selection doesn't make a huge bitmap.
            let wanted = (window?.screen.scale ?? 2) * max(scrollView.zoomScale, 1)
            let scale = max(1, min(wanted, 4096 / max(area.width, area.height)))
            let view = UIImageView(image: PKDrawing(strokes: strokes).lightImage(from: area, scale: scale))
            view.bounds = CGRect(origin: .zero, size: area.size)
            view.center = CGPoint(x: area.midX, y: area.midY)
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            // Over every page, so ink dragged down to the next page isn't hidden under it. Same scale as the page.
            contentView.addSubview(view)
            view.center = contentView.convert(view.center, from: surface)
            floating = view
        }
        lifted = (pageID, floating, area, images)
        logger.debug("Lifted \(strokes.count) strokes and \(images.count) images for a drag")
    }

    func moveLiftedInk(_ transform: CGAffineTransform) {
        guard let lifted, let surface = pageViews[lifted.pageID] else { return }
        if let view = lifted.view {
            // center' = t(center) with the linear part as the view transform equals t applied to every point.
            view.center = contentView.convert(CGPoint(x: lifted.area.midX, y: lifted.area.midY).applying(transform), from: surface)
            view.transform = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
        }
        if !lifted.images.isEmpty {
            surface.imagesView.setLiveFrames(lifted.images.mapValues { $0.applying(transform) })
        }
    }

    func dropLiftedInk() {
        guard let lifted else { return }
        self.lifted = nil
        pageViews[lifted.pageID]?.imagesView.setLiveFrames([:])
        guard let view = lifted.view else { return }
        // PencilKit draws the placed strokes a frame or two later; the picture stays until they're there.
        UIView.animate(withDuration: 0.1, delay: 0.12, options: [.curveEaseOut]) {
            view.alpha = 0
        } completion: { _ in
            MainActor.assumeIsolated { view.removeFromSuperview() }
        }
    }

    // While the Pencil rests, show what lifting will do: scribbled ink fades out, a rough shape becomes its clean form.
    func pencilHeld(_ points: [CGPoint]) {
        guard configuration.kind != .eraser, configuration.kind != .lasso, let last = points.last else { return }
        showHoldFeedback(at: last)
        guard let first = points.first,
              let surface = pageViews.values.first(where: { $0.bounds.contains($0.convert(first, from: self)) }) else { return }
        let pagePoints = points.map { surface.convert($0, from: self) }
        clearHoldPreview()
        let hand = handScaled(pagePoints)
        if configuration.kind == .pen {
            let covered = scratchOut(pagePoints, hand: hand, held: true, on: surface)
            if !covered.isEmpty {
                logger.debug("Previewing held scratch-out of \(covered.count) strokes")
                scratchPreview = covered
                showErasePreview(of: covered, on: surface)
                return
            }
        }
        // As at lift, a scribble is never a shape, whatever the tool.
        guard !InkShapeRecognizer.isScribble(hand) else { return }
        let held = pagePoints.bounds
        if let shape = InkShapeRecognizer.shape(for: pagePoints), !InkGestureSession.isWritingSized(held, beside: surface.drawing),
           let tip = pagePoints.last {
            startLiveShape(shape, rough: pagePoints, tip: tip, on: surface)
        }
    }

    // While a scratch-out is still being drawn, the ink it will take away fades under it, so the lift holds no surprise.
    func pencilDrawing(_ points: [CGPoint]) {
        guard configuration.kind == .pen, let first = points.first,
              let surface = pageViews.values.first(where: { $0.bounds.contains($0.convert(first, from: self)) }) else { return }
        let pagePoints = points.map { surface.convert($0, from: self) }
        let hand = handScaled(pagePoints)
        let covered = InkShapeRecognizer.isLoopScratch(hand) || InkShapeRecognizer.isDenseScribble(hand)
            ? scratchOut(pagePoints, hand: hand, held: false, on: surface)
            : []
        guard covered != scratchPreview else { return }
        clearHoldPreview()
        guard !covered.isEmpty else { return }
        logger.debug("Fading \(covered.count) strokes under a scratch-out still being drawn")
        scratchPreview = covered
        showErasePreview(of: covered, on: surface)
    }

    // Same rule the session applies at lift, so a preview never promises an erase that won't happen.
    private func scratchOut(_ pagePoints: [CGPoint], hand: [CGPoint], held: Bool, on surface: NotebookPageSurfaceView) -> Set<UUID> {
        let area = pagePoints.bounds.insetBy(dx: -12, dy: -12)
        // Sampled as the session samples ink under a scratch at lift (scratchRecords), or zoomed in the preview would
        // fade fewer strokes than the lift erases.
        let spacing = InkGestureSession.scratchInkSpacing(scale: InkGestureSession.gestureScale(forZoom: scrollView.zoomScale))
        let content = scratchInkBounds.strokes(in: surface.drawing, intersecting: area).map { InkGestureSession.record(for: $0, spacing: spacing) }
        return InkShapeRecognizer.scratchOut(pagePoints, hand: hand, held: held, content: content)
    }

    private func handScaled(_ pagePoints: [CGPoint]) -> [CGPoint] {
        let scale = InkGestureSession.gestureScale(forZoom: scrollView.zoomScale)
        return pagePoints.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
    }

    // A page added at the bottom rises into place. Layer animations leave the frame alone for layout.
    static func slideIn(_ surface: NotebookPageSurfaceView) {
        guard !reducesMotion else { return }
        let rise = CASpringAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 90
        rise.toValue = 0
        rise.damping = 18
        rise.stiffness = 170
        rise.duration = rise.settlingDuration
        rise.isAdditive = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.25
        surface.layer.add(rise, forKey: "slide-in")
        surface.layer.add(fade, forKey: "fade-in")
    }

    static var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled || InkMotion.isStill }

    static func path(through points: [CGPoint]) -> CGPath {
        let path = UIBezierPath()
        guard let first = points.first else { return path.cgPath }
        path.move(to: first)
        points.dropFirst().forEach { path.addLine(to: $0) }
        return path.cgPath
    }

    // Command ink lifts slightly, then shrinks into the status message at the bottom, so you see where it went.
    func dissolveInk(_ strokes: [PKStroke], on pageID: UUID) {
        guard let surface = pageViews[pageID], !strokes.isEmpty, window != nil else { return }
        let area = strokes.renderBounds.insetBy(dx: -6, dy: -6)
        guard !area.isNull, area.width > 0, area.height > 0 else { return }
        let scale = max(1, (window?.screen.scale ?? 2) * scrollView.zoomScale)
        let ghost = UIImageView(image: PKDrawing(strokes: strokes).lightImage(from: area, scale: scale))
        ghost.frame = surface.convert(area, to: self)
        ghost.isUserInteractionEnabled = false
        ghost.accessibilityElementsHidden = true
        addSubview(ghost)
        guard !Self.reducesMotion else {
            UIView.animate(withDuration: 0.15, animations: { ghost.alpha = 0 }, completion: { _ in ghost.removeFromSuperview() })
            return
        }
        let start = ghost.center
        let target = CGPoint(x: bounds.midX, y: bounds.maxY - 64)
        UIView.animateKeyframes(withDuration: 0.5, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.25) {
                ghost.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                ghost.center = CGPoint(x: start.x, y: start.y - 6)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.25, relativeDuration: 0.75) {
                ghost.transform = CGAffineTransform(scaleX: 0.12, y: 0.12)
                ghost.center = target
            }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) {
                ghost.alpha = 0
            }
        } completion: { _ in
            // UIKit calls this on the main thread.
            MainActor.assumeIsolated { ghost.removeFromSuperview() }
        }
    }

    // Paints the covered strokes over in paper color, slightly thickened, so they read as already erased.
    private func showErasePreview(of strokeIDs: Set<UUID>, on surface: NotebookPageSurfaceView) {
        let paper = PaperBackgroundView.paperColor.withAlphaComponent(0.94)
        let strokes = surface.drawing.strokes.filter { strokeIDs.contains($0.id) }.map {
            PKStroke(ink: PKInk($0.ink.inkType, color: paper), path: $0.path, transform: $0.transform, mask: $0.mask)
        }
        let area = strokes.renderBounds.insetBy(dx: -4, dy: -4)
        let ink = PKDrawing(strokes: strokes).lightImage(from: area, scale: surface.traitCollection.displayScale)
        let renderer = UIGraphicsImageRenderer(size: area.size)
        let dilated = renderer.image { _ in
            for dx in [-1.5, 0, 1.5] { for dy in [-1.5, 0, 1.5] { ink.draw(at: CGPoint(x: dx, y: dy)) } }
        }
        let ghost = UIImageView(image: dilated)
        ghost.frame = area
        ghost.isUserInteractionEnabled = false
        ghost.alpha = 0
        surface.addSubview(ghost)
        holdPreviewViews.append(ghost)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.12) { ghost.alpha = 1 }
    }

    func clearHoldPreview() {
        holdPreviewViews.forEach { $0.removeFromSuperview() }
        holdPreviewLayers.forEach { $0.removeFromSuperlayer() }
        holdPreviewViews.removeAll()
        holdPreviewLayers.removeAll()
        scratchPreview = []
    }

    private func showHoldFeedback(at location: CGPoint) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: -14, y: -14, width: 28, height: 28)).cgPath
        ring.position = location
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(EtchTheme.accent).withAlphaComponent(0.55).cgColor
        ring.lineWidth = 2
        layer.addSublayer(ring)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.toValue = 1.5
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0
        ring.add(group, forKey: "hold")
        CATransaction.commit()
    }
}

#if DEBUG
extension PagedNotebookCanvasContainerView {
    // -EtchDumpCanvas YES: the page's views and PencilKit's layers, to find ink that's on the page but not on screen.
    func dumpCanvasLayers(pageID: UUID) {
        guard let surface = pageViews[pageID] else { return }
        var lines: [String] = []
        func walk(_ layer: CALayer, depth: Int) {
            let owner = layer.delegate.map { String(describing: type(of: $0)) } ?? ""
            let contents = layer.contents == nil ? "" : " contents"
            let shown = layer.isHidden ? " HIDDEN" : layer.opacity < 1 ? " opacity \(layer.opacity)" : ""
            let onScreen = layer.convert(layer.bounds, to: window?.layer)
            lines.append(String(repeating: "  ", count: depth) + "\(type(of: layer)) \(owner) frame \(layer.frame.integral) screen \(onScreen.integral)\(contents)\(shown)")
            guard depth < 12 else { return }
            for sublayer in layer.sublayers ?? [] { walk(sublayer, depth: depth + 1) }
        }
        walk(surface.layer, depth: 0)
        logger.debug("ETCH-DUMP canvas zoom \(surface.canvasView.zoomScale) bounds \(surface.canvasView.bounds.debugDescription, privacy: .public) offset \(surface.canvasView.contentOffset.debugDescription, privacy: .public) size \(surface.canvasView.contentSize.debugDescription, privacy: .public) strokes \(surface.canvasView.drawing.strokes.count)")
        for (index, line) in lines.enumerated() { logger.debug("ETCH-DUMP \(index) \(line, privacy: .public)") }
    }
}
#endif

