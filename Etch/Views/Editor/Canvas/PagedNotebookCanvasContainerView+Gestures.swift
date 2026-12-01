import OSLog
import UIKit

extension PagedNotebookCanvasContainerView {
    // A palm resting while writing lands as a finger touch; any tap the Pencil was used during is the hand, not a tap.
    // Three- and four-finger taps undo and redo, and a writing hand lifting to move along the line comes down and up
    // like one, so they need a longer gap after the Pencil.
    func isPalmTap(_ recognizer: UIGestureRecognizer) -> Bool {
        // Where a finger is the pen (the iPhone) there's no Pencil for a palm to rest beside, and the tapping finger
        // itself counts as the tip going down.
        if configuration.fingerDrawing { return false }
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

    // Clearly fingertip-sized touches undo even right after writing; anything larger then is the hand lifting.
    static func isPalmTap(touches: Int, beganAt began: TimeInterval, pencilDown: Bool, lastPencilLiftAt: TimeInterval, largestRadius: CGFloat = .infinity) -> Bool {
        let fingertips = largestRadius <= fingertipRadius
        return pencilDown || lastPencilLiftAt >= began - (touches >= 2 && !fingertips ? 0.6 : 0.15)
    }

    // How long after a lift a palm-sized touch is still taken for the writing hand.
    static let palmWindow: TimeInterval = 1

    // A palm resting while writing holds the page still, unless a fingertip is down too: that's the other hand scrolling.
    static func panBelongsToPalm(palmDown: Bool, fingertipDown: Bool, pencilDown: Bool, now: TimeInterval, lastPencilLiftAt: TimeInterval) -> Bool {
        palmDown && !fingertipDown && (pencilDown || now - lastPencilLiftAt < palmWindow)
    }

    // A pinch begun with a finger off the selection zooms the page, unless the first finger already holds the selection.
    static func pinchBelongsToSelection(touches: [CGPoint], holdingSelection: Bool, contains: (CGPoint) -> Bool) -> Bool {
        holdingSelection || (!touches.isEmpty && touches.allSatisfy(contains))
    }

    // A zoomed-in page scrolled right has more of itself to the left, and a drag from the edge there scrolls it.
    static func edgeSwipeOpensList(mode: NotebookCanvasMode, contentOffsetX: CGFloat, leftInset: CGFloat) -> Bool {
        mode == .canvas || contentOffsetX <= -leftInset + 0.5
    }

    @objc func handlePencilHover(_ recognizer: UIHoverGestureRecognizer) {
        let hovering = recognizer.state == .began || recognizer.state == .changed
        guard hovering != isPencilHovering else { return }
        isPencilHovering = hovering
        logger.debug("Pencil \(hovering ? "hovering; scrolling waits until it leaves" : "stopped hovering; scrolling free", privacy: .public) at \(recognizer.location(in: self).debugDescription, privacy: .public)")
    }

    // The Pencil writing keeps fingers from grabbing, pinching or tapping. Where the finger is the pen (the phone), the
    // first finger of a pinch or a three-finger tap is the "pen", and holding the others back meant those never fired.
    var pencilHoldsFingers: Bool { isPencilDown && !configuration.fingerDrawing }

    // Switching the page's pan and pinch off and on ends what they're tracking. With `onlyRunning`, one not running is
    // left alone so a finger landing next still scrolls.
    func cancelScrollGestures(reason: String, onlyRunning: Bool = false) {
        for recognizer in [scrollView.panGestureRecognizer, scrollView.pinchGestureRecognizer].compactMap({ $0 })
        where !onlyRunning || recognizer.state == .began || recognizer.state == .changed {
            logger.debug("Cancelling the page's \(recognizer === self.scrollView.panGestureRecognizer ? "pan" : "pinch", privacy: .public): \(reason, privacy: .public)")
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    @objc func handleEdgeSwipe(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .changed, recognizer.translation(in: self).x > 40 else { return }
        EventLog.shared.record("touch.edge.swipe", ["at": EventLog.point(recognizer.location(in: self))])
        logger.info("Swipe from the left edge opens the notebook list")
        // Toggling ends this swipe so one swipe opens the list once.
        recognizer.isEnabled = false
        recognizer.isEnabled = true
        onEdgeSwipe()
    }

    enum HistoryTap { case undo, redo }

    // A quick two-finger tap undoes and three fingers redo; two fingers resting longer are a pinch that didn't move.
    // UIKit's tap checks only where the fingers' middle moves, and a quick even pinch keeps that still, so a pinch begun
    // while the fingers were down isn't a tap either (iPad, 2026-11-30: "pinch to zoom causing undo sometimes").
    static func historyTap(fingers: Int, held: TimeInterval?, fingersDownAt: TimeInterval? = nil, pinchBeganAt: TimeInterval = -.infinity) -> HistoryTap? {
        if let fingersDownAt, pinchBeganAt >= fingersDownAt { return nil }
        return switch fingers {
        case 2: (held ?? 0) <= 0.3 ? .undo : nil
        case 3: .redo
        default: nil
        }
    }

    @objc func handleHistoryTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let downAt = fingerTouchBeganAt[ObjectIdentifier(recognizer)]
        let held = downAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        let palm = isPalmTap(recognizer)
        let pinched = downAt.map { lastPinchBeganAt >= $0 } ?? false
        EventLog.shared.record("touch.fingers.tap", ["fingers": recognizer.numberOfTouchesRequired, "held": held ?? -1, "palm": palm,
                                                     "pinched": pinched, "at": EventLog.point(recognizer.location(in: self))])
        guard !palm else { return }
        switch Self.historyTap(fingers: recognizer.numberOfTouchesRequired, held: held, fingersDownAt: downAt, pinchBeganAt: lastPinchBeganAt) {
        case .undo:
            logger.info("Two-finger tap: undo")
            history.undo()
        case .redo:
            logger.info("Three-finger tap: redo")
            history.redo()
        case nil:
            logger.debug("\(recognizer.numberOfTouchesRequired)-finger tap held \(held ?? 0) s (pinched: \(pinched)): a pinch, not an undo")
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
            EventLog.shared.record("touch.selection.grab", ["at": EventLog.point(location)])
            cancelScrollGestures(reason: "a finger holds the selection")
        case .changed:
            // A finger that barely moves is a tap; the tap recognizer handles it. A second finger turns it into a pinch.
            guard activePinch == nil, active.moved || hypot(delta.x, delta.y) >= 3 else { return }
            if !active.moved { onSelectionDrag(.zero, .began) }
            active.moved = true
            activeGrip = active
            onSelectionDrag(pageDelta, .changed)
        case .ended, .cancelled, .failed:
            EventLog.shared.record("touch.selection.release", ["moved": active.moved, "delta": EventLog.point(pageDelta),
                                                               "state": recognizer.state.rawValue])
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
            lastPinchBeganAt = ProcessInfo.processInfo.systemUptime
            cancelScrollGestures(reason: "two fingers pinch the selection")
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
        guard recognizer.state == .ended else { return }
        let location = recognizer.location(in: self)
        let palm = isPalmTap(recognizer)
        EventLog.shared.record("touch.finger.tap", ["at": EventLog.point(location), "palm": palm, "zoom": Double(scrollView.zoomScale)])
        guard !palm else { return }
        guard let surface = surface(at: location) else { return onFingerTap(nil, .zero) }
        onFingerTap(surface.pageID, surface.convert(location, from: self))
    }
}

extension PagedNotebookCanvasContainerView: UIGestureRecognizerDelegate {
    // iPads report majorRadius in steps of about 10.4 pt, and a firmly pressed fingertip can read 31; a resting palm
    // reads larger.
    static let palmRadius: CGFloat = 42

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIScreenEdgePanGestureRecognizer {
            // A palm drifting off the edge mid-word shouldn't pull out the notebook list.
            let recentlyWriting = isPencilDown || touch.timestamp - lastPencilLiftAt < Self.palmWindow
            return touch.type != .pencil && !(recentlyWriting && touch.majorRadius > Self.palmRadius)
        }
        if gestureRecognizer === selectionPress {
            // Keyed on the recognizer's state, not activeGrip: a press that failed before its action ran leaves the
            // grip behind, and must not block every later drag.
            // A finger landing just after another (a pinch begun off the selection), or while the page scrolls, is part
            // of that gesture, not a grab. A thumb resting on the glass for longer doesn't count.
            let scrolling = [.began, .changed].contains(scrollView.panGestureRecognizer.state)
            guard selectionPress.state == .possible, touch.type == .direct, !pencilHoldsFingers,
                  !(touch.majorRadius > Self.palmRadius && touch.timestamp - lastPencilLiftAt < Self.palmWindow),
                  !scrolling, !palmTouches.hasOtherFinger(than: touch, landedSince: touch.timestamp - 0.3),
                  selectionContains(touch.location(in: self)) else { return false }
            activeGrip = (touch.location(in: self), false)
            return true
        }
        if gestureRecognizer === selectionPinch || gestureRecognizer === selectionRotation {
            // Both fingers have to be on the selection, or on it while the first is already holding it.
            // A third finger is a three-finger tap for redo, not part of the pinch.
            guard gestureRecognizer.numberOfTouches < 2 else { return false }
            let accepts = touch.type == .direct && !pencilHoldsFingers && (activeGrip != nil || activePinch != nil || selectionContains(touch.location(in: self)))
            logger.debug("Selection \(gestureRecognizer === self.selectionPinch ? "pinch" : "rotation", privacy: .public) \(accepts ? "takes" : "skips", privacy: .public) a touch at \(touch.location(in: self).debugDescription, privacy: .public)")
            return accepts
        }
        guard fingerTapRecognizers.contains(where: { $0 === gestureRecognizer }) else { return true }
        // Only while writing, since that's when a hand rests on the glass.
        if touch.majorRadius > Self.palmRadius, isPencilDown || touch.timestamp - lastPencilLiftAt < Self.palmWindow {
            logger.debug("Ignoring a \(touch.majorRadius) pt touch as a resting hand")
            return false
        }
        if pencilHoldsFingers { return false }
        let key = ObjectIdentifier(gestureRecognizer)
        if gestureRecognizer.numberOfTouches == 0 || fingerTouchBeganAt[key] == nil || gestureRecognizer.state == .possible {
            fingerTouchBeganAt[key] = touch.timestamp
        }
        let earlier = gestureRecognizer.numberOfTouches == 0 ? 0 : fingerTouchRadius[key] ?? 0
        fingerTouchRadius[key] = max(earlier, touch.majorRadius)
        return true
    }

    // This view is the delegate of its own recognizers, so this answers for them as both view and delegate.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === edgeSwipe {
            let opens = Self.edgeSwipeOpensList(mode: mode, contentOffsetX: scrollView.contentOffset.x, leftInset: scrollView.contentInset.left)
            if !opens { logger.debug("Edge swipe left to the page: it can scroll left from x \(self.scrollView.contentOffset.x)") }
            return opens
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // One drag from the edge either opens the list or scrolls the page, never both.
        let pair = [gestureRecognizer, otherGestureRecognizer]
        if pair.contains(where: { $0 === edgeSwipe }), pair.contains(where: { $0 === scrollView.panGestureRecognizer }) { return false }
        // Holding a selection excludes scrolling and zooming, but taps on it still go through.
        let selectionRecognizers: [UIGestureRecognizer] = [selectionPress, selectionPinch, selectionRotation]
        let mine = selectionRecognizers.contains { $0 === gestureRecognizer }
        if mine || selectionRecognizers.contains(where: { $0 === otherGestureRecognizer }) {
            let other = mine ? otherGestureRecognizer : gestureRecognizer
            return selectionRecognizers.contains { $0 === other } || fingerTapRecognizers.contains { $0 === other } ||
                other is PencilTouchObserver || other is PalmTouchObserver || other is FingerPointObserver
        }
        return true
    }
}
