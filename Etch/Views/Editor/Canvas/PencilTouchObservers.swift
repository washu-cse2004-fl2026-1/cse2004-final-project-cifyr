import UIKit
import UIKit.UIGestureRecognizerSubclass

// Watches Pencil touches without claiming them, so taps that leave no ink still report where and how long they were.
@MainActor
final class PencilTouchObserver: UIGestureRecognizer {
    struct Touch {
        let location: CGPoint
        let duration: TimeInterval
        let travel: CGFloat
        let endedAt: TimeInterval
        let restingTime: TimeInterval
    }

    var onTouchBegan: () -> Void = {}
    var onTouchEnded: (Touch) -> Void = { _ in }
    // The first finger's touch let go because a second finger came down: no lift will be reported for it.
    var onTouchAbandoned: () -> Void = {}
    var onHold: ([CGPoint]) -> Void = { _ in }
    var onHoldReleased: () -> Void = {}
    // Moving on after a hold; true when the snapped shape follows the tip, so the hold stays.
    var onHoldMoved: (CGPoint) -> Bool = { _ in false }
    // Reported a few times a second while the tip moves, so a scratch-out can show what it erases before the lift.
    var onDrawing: ([CGPoint]) -> Void = { _ in }
    // Every point as the tip moves, and an empty call with true at the lift: live writing streams these.
    var onPoints: ([CGPoint], _ ended: Bool) -> Void = { _, _ in }
    // Asked where the tip lands: true takes the whole touch for a drag (a shape's handle), so it never writes or holds.
    var claimsTouch: (CGPoint) -> Bool = { _ in false }
    var onClaimedMove: (CGPoint) -> Void = { _ in }
    // True when the system cancelled the touch.
    var onClaimedEnd: (Bool) -> Void = { _ in }
    private var claimed = false
    private var lastDrawingReport: TimeInterval = 0
    private var points: [CGPoint] = []
    private var holdFired = false
    var holdThreshold: TimeInterval = 0.25
    private var startedAt: TimeInterval = 0
    private var lastLocation = CGPoint.zero
    private var travel: CGFloat = 0
    private var rest = PencilRest(anchor: .zero, startedAt: 0)
    private var holdTask: Task<Void, Never>?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        // A second finger down is a scroll or a pinch, not the pen resting: whatever the first finger began is let go.
        if touch.type == .direct, (event.allTouches?.filter { $0.type == .direct }.count ?? 1) > 1 {
            holdTask?.cancel()
            holdTask = nil
            if holdFired { onHoldReleased() }
            holdFired = false
            onPoints([], true)
            // Without this the page thought the pen was still down and refused the scroll the two fingers began.
            onTouchAbandoned()
            state = .failed
            return
        }
        startedAt = touch.timestamp
        lastLocation = touch.location(in: view)
        travel = 0
        rest = PencilRest(anchor: lastLocation, startedAt: touch.timestamp)
        points = [lastLocation]
        holdFired = false
        lastDrawingReport = touch.timestamp
        holdTask?.cancel()
        holdTask = nil
        onTouchBegan()
        claimed = claimsTouch(lastLocation)
        if !claimed { onPoints([lastLocation], false) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let location = touch.location(in: view)
        if claimed {
            lastLocation = location
            onClaimedMove(location)
            return
        }
        let fresh = (event.coalescedTouches(for: touch) ?? [touch]).map { $0.location(in: view) }
        points += fresh
        onPoints(fresh, false)
        travel += hypot(location.x - lastLocation.x, location.y - lastLocation.y)
        lastLocation = location
        if !holdFired, travel >= 60, touch.timestamp - lastDrawingReport >= 0.12 {
            lastDrawingReport = touch.timestamp
            onDrawing(points)
        }
        if holdFired, onHoldMoved(location) { return }
        guard rest.moved(to: location, at: touch.timestamp) else { return }
        if holdFired {
            // Drawing on after a hold cancels it: the previewed erase or shape is undone.
            holdFired = false
            onHoldReleased()
        }
        guard travel >= 20, holdTask == nil else { return }
        // Fire the hold cue while the Pencil is still down, so the writer knows lifting now will snap or erase. One
        // waiter covers the whole stroke: it sleeps until the current rest would be long enough and checks again,
        // instead of a new task for every few points of travel.
        holdTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.state == .possible else { return }
                let wait = self.rest.remaining(until: self.holdThreshold, at: ProcessInfo.processInfo.systemUptime)
                if wait <= 0 {
                    self.holdTask = nil
                    self.holdFired = true
                    self.onHold(self.points)
                    return
                }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        holdTask?.cancel()
        holdTask = nil
        if claimed {
            claimed = false
            onClaimedEnd(false)
        }
        onPoints([], true)
        if let touch = touches.first {
            onTouchEnded(Touch(
                location: lastLocation,
                duration: touch.timestamp - startedAt,
                travel: travel,
                endedAt: touch.timestamp,
                restingTime: travel >= 20 ? touch.timestamp - rest.startedAt : 0
            ))
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        holdTask?.cancel()
        holdTask = nil
        if claimed {
            claimed = false
            onClaimedEnd(true)
        }
        onPoints([], true)
        if let touch = touches.first {
            onTouchEnded(Touch(location: lastLocation, duration: touch.timestamp - startedAt, travel: travel, endedAt: touch.timestamp, restingTime: 0))
        }
        state = .failed
    }
}

// Where and since when the Pencil tip has stayed within 4 pt; moving further starts a new rest.
struct PencilRest: Equatable {
    private(set) var anchor: CGPoint
    private(set) var startedAt: TimeInterval

    init(anchor: CGPoint, startedAt: TimeInterval) {
        self.anchor = anchor
        self.startedAt = startedAt
    }

    // True when the tip left the rest spot, which restarts the rest here.
    @discardableResult
    mutating func moved(to location: CGPoint, at time: TimeInterval) -> Bool {
        guard location.distance(to: anchor) > 4 else { return false }
        anchor = location
        startedAt = time
        return true
    }

    // Seconds until the tip will have rested `threshold`; zero or less once it has.
    func remaining(until threshold: TimeInterval, at time: TimeInterval) -> TimeInterval {
        startedAt + threshold - time
    }
}

// Notes whether a palm-sized touch, or another fingertip, is on the glass, without claiming any touch.
@MainActor
final class PalmTouchObserver: UIGestureRecognizer {
    private var palms: Set<ObjectIdentifier> = []
    // When each touch on the glass landed.
    private var touchesDown: [ObjectIdentifier: TimeInterval] = [:]
    // The largest each touch on the glass has read so far.
    private var largestRadius: [ObjectIdentifier: CGFloat] = [:]
    var isPalmDown: Bool { !palms.isEmpty }
    // A fingertip-sized touch is down besides any palm: the other hand, which may scroll while the palm rests.
    var isFingertipDown: Bool {
        largestRadius.contains { !palms.contains($0.key) && $0.value <= PagedNotebookCanvasContainerView.fingertipRadius }
    }

    // A fingertip other than `touch` landed at or after `time` and is still down; a resting palm doesn't count.
    func hasOtherFinger(than touch: UITouch, landedSince time: TimeInterval) -> Bool {
        touchesDown.contains { $0.key != ObjectIdentifier(touch) && !palms.contains($0.key) && $0.value >= time }
    }

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        touches.forEach { touchesDown[ObjectIdentifier($0)] = $0.timestamp }
        note(touches)
    }

    // A palm often reads small as it lands and grows as the hand settles.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { note(touches) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, event: event) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, event: event) }

    override func reset() {
        super.reset()
        palms.removeAll()
        touchesDown.removeAll()
        largestRadius.removeAll()
    }

    private func note(_ touches: Set<UITouch>) {
        for touch in touches {
            let key = ObjectIdentifier(touch)
            largestRadius[key] = max(largestRadius[key] ?? 0, touch.majorRadius)
            if touch.majorRadius > PagedNotebookCanvasContainerView.palmRadius { palms.insert(key) }
        }
    }

    private func lift(_ touches: Set<UITouch>, event: UIEvent) {
        touches.forEach {
            palms.remove(ObjectIdentifier($0))
            touchesDown[ObjectIdentifier($0)] = nil
            largestRadius[ObjectIdentifier($0)] = nil
        }
        let stillDown = event.allTouches?.contains { $0.type == .direct && $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !stillDown { state = .failed }
    }
}

// Finger ink on the iPhone, watched like the Pencil's for live writing: one finger's points as it moves, and the end
// when it lifts or a second finger turns the touch into a scroll.
@MainActor
final class FingerPointObserver: UIGestureRecognizer {
    var onPoints: ([CGPoint], _ ended: Bool) -> Void = { _, _ in }
    private var tracking: UITouch?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking == nil, (event.allTouches?.count ?? touches.count) == 1, let touch = touches.first else {
            finish()
            return
        }
        tracking = touch
        onPoints([touch.location(in: view)], false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracking, touches.contains(tracking) else { return }
        onPoints((event.coalescedTouches(for: tracking) ?? [tracking]).map { $0.location(in: view) }, false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish() }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish() }

    private func finish() {
        if tracking != nil { onPoints([], true) }
        tracking = nil
        state = .failed
    }

    override func reset() {
        super.reset()
        tracking = nil
    }
}
