import OSLog
import UIKit

extension PagedNotebookCanvasContainerView {
    // A palm resting while writing lands as a finger touch; any tap the Pencil was used during is the hand, not a tap.
    // Three- and four-finger taps undo and redo, and a writing hand lifting to move along the line comes down and up
    // like one, so they need a longer gap after the Pencil.
    func isPalmTap(_ recognizer: UIGestureRecognizer) -> Bool {
        let key = ObjectIdentifier(recognizer)
        let began = fingerTouchBeganAt[key] ?? 0
        let radius = fingerTouchRadius[key] ?? .infinity
        let touches = (recognizer as? UITapGestureRecognizer)?.numberOfTouchesRequired ?? 1
        let palm = Self.isPalmTap(touches: touches, beganAt: began, pencilDown: isPencilDown, lastPencilLiftAt: lastPencilLiftAt, largestRadius: radius)
        if palm { logger.debug("Ignoring a \(touches)-finger tap (largest touch \(radius) pt) made while the Pencil was writing") }
        return palm
    }

    // iPads report a fingertip's majorRadius as about 10.4, 20.8 or 31.2 pt; the side of a hand reads larger.
    static let fingertipRadius: CGFloat = 32

    // Three clearly fingertip-sized touches undo even right after writing; anything larger then is the hand lifting.
    static func isPalmTap(touches: Int, beganAt began: TimeInterval, pencilDown: Bool, lastPencilLiftAt: TimeInterval, largestRadius: CGFloat = .infinity) -> Bool {
        let fingertips = largestRadius <= fingertipRadius
        return pencilDown || lastPencilLiftAt >= began - (touches >= 3 && !fingertips ? 0.6 : 0.15)
    }

    // A pinch begun with a finger off the selection zooms the page, unless the first finger already holds the selection.
    static func pinchBelongsToSelection(touches: [CGPoint], holdingSelection: Bool, contains: (CGPoint) -> Bool) -> Bool {
        holdingSelection || (!touches.isEmpty && touches.allSatisfy(contains))
    }

    @objc func handleEdgeSwipe(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .changed, recognizer.translation(in: self).x > 40 else { return }
        logger.info("Swipe from the left edge opens the notebook list")
        // Toggling ends this swipe so one swipe opens the list once.
        recognizer.isEnabled = false
        recognizer.isEnabled = true
        onEdgeSwipe()
    }

    @objc func handleHistoryTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !isPalmTap(recognizer) else { return }
        if recognizer.numberOfTouchesRequired == 3 {
            logger.info("Three-finger tap: undo")
            history.undo()
        } else {
            logger.info("Four-finger tap: redo")
            history.redo()
        }
    }

    // Holding the tip still for a moment shows four inks above and below it; sliding onto one and lifting picks it.
    func showColorPicker(at location: CGPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard colorPicker == nil, configuration.kind == .pen || configuration.kind == .highlighter else { return }
        let picker = PencilColorPickerView(colors: PencilColorPickerView.inks, current: configuration.color)
        picker.place(tip: location, in: bounds.inset(by: safeAreaInsets))
        picker.shownAt = time
        addSubview(picker)
        colorPicker = picker
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        logger.debug("Color picker shown at \(location.debugDescription, privacy: .public)")
        if !Self.reducesMotion {
            picker.alpha = 0
            picker.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut]) {
                picker.alpha = 1
                picker.transform = .identity
            }
        }
    }

    func trackColorPicker(at location: CGPoint, time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let picker = colorPicker else { return }
        let index = picker.cellIndex(at: picker.convert(location, from: self))
        if picker.track(index, point: location, at: time), index != nil {
            UISelectionFeedbackGenerator().selectionChanged()
        }
        if picker.startedLate, !picker.stoppedInk {
            logger.debug("Tip set off \(time - picker.shownAt) s after the color picker showed; it's writing, closing the picker")
            dismissColorPicker()
            return
        }
        if index != nil { armColorPickerWhenResting(picker) }
        // Writing on after a pause moves away from the picker and closes it; the stroke stays.
        let reach = picker.frame.union(CGRect(origin: picker.origin, size: .zero)).insetBy(dx: -32, dy: -32)
        if !picker.stoppedInk, !reach.contains(location) { dismissColorPicker() }
    }

    // A tall letter or a line started after a pause ("l", "1", a box's side) runs through a swatch, even slowly, so the
    // picker takes the touch only once the tip stays still on an ink. Until then the stroke is ink like any other.
    // One waiter covers the whole slide: it sleeps until the current rest would be long enough and checks again.
    private func armColorPickerWhenResting(_ picker: PencilColorPickerView) {
        guard colorPickerArmTask == nil, !picker.stoppedInk else { return }
        colorPickerArmTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.colorPicker === picker, let index = picker.highlighted else {
                    self?.colorPickerArmTask = nil
                    return
                }
                let wait = picker.restRemaining(at: ProcessInfo.processInfo.systemUptime)
                if wait <= 0.005 {
                    self.colorPickerArmTask = nil
                    guard picker.arm(at: ProcessInfo.processInfo.systemUptime) else { return }
                    self.logger.debug("Tip rested on ink \(index) of the color picker; dropping the stroke it drew")
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self.dropLiveInkStroke()
                    return
                }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    // The tip has left the page for the picker: drop the stroke PencilKit started. That touch lands no stroke, so it
    // mustn't count as one the open interaction waits for.
    func dropLiveInkStroke() {
        dropsInkTouch = true
        for surface in pageViews.values {
            surface.canvasView.drawingGestureRecognizer.isEnabled = false
            surface.canvasView.drawingGestureRecognizer.isEnabled = true
        }
    }

    func finishColorPicker(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let picker = colorPicker else { return }
        if let index = liftColorPicker(picker, at: time) {
            let color = PencilColorPickerView.inks[index]
            logger.info("Picked \(color.name, privacy: .public) from the Pencil color picker")
            onPencilColorPick(color)
        }
        dismissColorPicker()
    }

    // A quick slide picks at the lift, after PencilKit has drawn its stroke; that stroke goes when it lands (see
    // commitInteraction). Either the canvas or the touch observer may see the lift first.
    @discardableResult
    func liftColorPicker(_ picker: PencilColorPickerView, at time: TimeInterval) -> Int? {
        let decided = picker.stoppedInk || picker.pickedIndex != nil
        guard let index = picker.lift(at: time) else { return nil }
        if !decided {
            logger.debug("Quick slide onto ink \(index) of the color picker; its stroke goes when it lands")
            pickerStrokeLiftedAt = Date()
        }
        return index
    }

    private func dismissColorPicker() {
        guard let picker = colorPicker else { return }
        colorPickerArmTask?.cancel()
        colorPickerArmTask = nil
        colorPicker = nil
        UIView.animate(withDuration: Self.reducesMotion ? 0 : 0.12, animations: { picker.alpha = 0 }) { _ in
            MainActor.assumeIsolated { picker.removeFromSuperview() }
        }
    }

    @objc func handleSelectionPress(_ recognizer: UILongPressGestureRecognizer) {
        guard var active = activeGrip else { return }
        let location = recognizer.location(in: self)
        let delta = CGPoint(x: location.x - active.start.x, y: location.y - active.start.y)
        let zoom = max(scrollView.zoomScale, 0.1)
        let pageDelta = CGPoint(x: delta.x / zoom, y: delta.y / zoom)
        switch recognizer.state {
        case .began:
            // The page must not scroll under a finger that's holding the selection.
            for pan in [scrollView.panGestureRecognizer, scrollView.pinchGestureRecognizer].compactMap({ $0 }) {
                pan.isEnabled = false
                pan.isEnabled = !isPencilDown
            }
        case .changed:
            // A finger that barely moves is a tap; the tap recognizer handles it. A second finger turns it into a pinch.
            guard activePinch == nil, active.moved || hypot(delta.x, delta.y) >= 3 else { return }
            if !active.moved { onSelectionDrag(.zero, .began) }
            active.moved = true
            activeGrip = active
            onSelectionDrag(pageDelta, .changed)
        case .ended, .cancelled, .failed:
            activeGrip = nil
            if active.moved, activePinch == nil { onSelectionDrag(pageDelta, .ended) }
        default:
            break
        }
    }

    // Pinch and rotation report together as one transform about where the two fingers first landed.
    @objc func handleSelectionPinch(_ recognizer: UIGestureRecognizer) {
        let states = [selectionPinch.state, selectionRotation.state]
        logger.debug("Selection pinch \(self.selectionPinch.state.rawValue)/\(self.selectionRotation.state.rawValue) scale \(self.selectionPinch.scale) turn \(self.selectionRotation.rotation) touches \(recognizer.numberOfTouches)")
        let live = states.contains { $0 == .began || $0 == .changed }
        if live, activePinch == nil {
            // A one-finger drag already under way is placed first, so it becomes its own undo step.
            if let active = activeGrip, active.moved {
                let location = selectionPress.location(in: self)
                let zoom = max(scrollView.zoomScale, 0.1)
                onSelectionDrag(CGPoint(x: (location.x - active.start.x) / zoom, y: (location.y - active.start.y) / zoom), .ended)
            }
            activeGrip = nil
            let start = recognizer.location(in: self)
            activePinch = (start, start, false)
            for pan in [scrollView.panGestureRecognizer, scrollView.pinchGestureRecognizer].compactMap({ $0 }) {
                pan.isEnabled = false
                pan.isEnabled = !isPencilDown
            }
        }
        guard var pinch = activePinch else { return }
        // Fingers rarely lift together; once one is up, the midpoint is where both last were, not the one left down.
        if recognizer.numberOfTouches >= 2 { pinch.last = recognizer.location(in: self) }
        let location = pinch.last
        let state = SelectionPinch(
            scale: selectionPinch.state == .possible ? 1 : selectionPinch.scale,
            rotation: selectionRotation.state == .possible ? 0 : selectionRotation.rotation,
            anchor: pinch.anchor,
            translation: CGPoint(x: location.x - pinch.anchor.x, y: location.y - pinch.anchor.y)
        )
        if live {
            if !pinch.began { onSelectionPinch(state, .began) }
            pinch.began = true
            activePinch = pinch
            onSelectionPinch(state, .changed)
        } else {
            activePinch = nil
            if pinch.began { onSelectionPinch(state, .ended) }
        }
    }

    @objc func handleFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !isPalmTap(recognizer) else { return }
        let location = recognizer.location(in: self)
        for pageID in orderedPageIDs {
            guard let surface = pageViews[pageID] else { continue }
            let pageLocation = surface.convert(location, from: self)
            guard surface.bounds.contains(pageLocation) else { continue }
            onFingerTap(pageID, pageLocation)
            return
        }
        onFingerTap(nil, .zero)
    }
}

extension PagedNotebookCanvasContainerView: UIGestureRecognizerDelegate {
    // iPads report majorRadius in steps of about 10.4 pt, and a firmly pressed fingertip can read 31; a resting palm
    // reads larger.
    static let palmRadius: CGFloat = 42

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIScreenEdgePanGestureRecognizer {
            // A palm drifting off the edge mid-word shouldn't pull out the notebook list.
            let recentlyWriting = isPencilDown || touch.timestamp - lastPencilLiftAt < 3
            return touch.type != .pencil && !(recentlyWriting && touch.majorRadius > Self.palmRadius)
        }
        if gestureRecognizer === selectionPress {
            // Keyed on the recognizer's state, not activeGrip: a press that failed before its action ran leaves the
            // grip behind, and must not block every later drag.
            // A finger landing just after another (a pinch begun off the selection), or while the page scrolls, is part
            // of that gesture, not a grab. A thumb resting on the glass for longer doesn't count.
            let scrolling = [.began, .changed].contains(scrollView.panGestureRecognizer.state)
            guard selectionPress.state == .possible, touch.type == .direct, !isPencilDown,
                  !(touch.majorRadius > Self.palmRadius && touch.timestamp - lastPencilLiftAt < 3),
                  !scrolling, !palmTouches.hasOtherFinger(than: touch, landedSince: touch.timestamp - 0.3),
                  selectionContains(touch.location(in: self)) else { return false }
            activeGrip = (touch.location(in: self), false)
            return true
        }
        if gestureRecognizer === selectionPinch || gestureRecognizer === selectionRotation {
            // Both fingers have to be on the selection, or on it while the first is already holding it.
            // A third finger is a three-finger tap for undo, not part of the pinch.
            guard gestureRecognizer.numberOfTouches < 2 else { return false }
            let accepts = touch.type == .direct && !isPencilDown && (activeGrip != nil || activePinch != nil || selectionContains(touch.location(in: self)))
            logger.debug("Selection \(gestureRecognizer === self.selectionPinch ? "pinch" : "rotation", privacy: .public) \(accepts ? "takes" : "skips", privacy: .public) a touch at \(touch.location(in: self).debugDescription, privacy: .public)")
            return accepts
        }
        guard fingerTapRecognizers.contains(where: { $0 === gestureRecognizer }) else { return true }
        // Only while writing, since that's when a hand rests on the glass.
        if touch.majorRadius > Self.palmRadius, isPencilDown || touch.timestamp - lastPencilLiftAt < 3 {
            logger.debug("Ignoring a \(touch.majorRadius) pt touch as a resting hand")
            return false
        }
        if isPencilDown { return false }
        let key = ObjectIdentifier(gestureRecognizer)
        if gestureRecognizer.numberOfTouches == 0 || fingerTouchBeganAt[key] == nil || gestureRecognizer.state == .possible {
            fingerTouchBeganAt[key] = touch.timestamp
        }
        let earlier = gestureRecognizer.numberOfTouches == 0 ? 0 : fingerTouchRadius[key] ?? 0
        fingerTouchRadius[key] = max(earlier, touch.majorRadius)
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Holding a selection excludes scrolling and zooming, but taps on it still go through.
        let selectionRecognizers: [UIGestureRecognizer] = [selectionPress, selectionPinch, selectionRotation]
        let mine = selectionRecognizers.contains { $0 === gestureRecognizer }
        if mine || selectionRecognizers.contains(where: { $0 === otherGestureRecognizer }) {
            let other = mine ? otherGestureRecognizer : gestureRecognizer
            return selectionRecognizers.contains { $0 === other } || fingerTapRecognizers.contains { $0 === other } ||
                other is PencilTouchObserver || other is PalmTouchObserver
        }
        return true
    }
}
