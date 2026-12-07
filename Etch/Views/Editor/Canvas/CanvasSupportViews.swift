import OSLog
import SwiftUI

// The endless canvas surface reaches past the content view, left of and above the sheet; UIKit's hit test would stop
// at the content view's bounds there and touches would never reach the canvas.
@MainActor
final class NotebookContentView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || subviews.contains { !$0.isHidden && $0.frame.contains(point) }
    }
}

// Drives a recenter frame by frame: the center moves evenly in page points and the zoom evenly in log space.
@MainActor
final class CanvasFlight: NSObject {
    static let duration: CFTimeInterval = 0.45
    private let from: (center: CGPoint, zoom: CGFloat)
    private let to: (center: CGPoint, zoom: CGFloat)
    private let step: (CGPoint, CGFloat, Bool) -> Void
    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval?

    init(from: (CGPoint, CGFloat), to: (CGPoint, CGFloat), step: @escaping (CGPoint, CGFloat, Bool) -> Void) {
        self.from = (from.0, max(from.1, 0.0001))
        self.to = (to.0, max(to.1, 0.0001))
        self.step = step
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    // The display link holds its target, so it must be invalidated to let go.
    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let start = startedAt ?? link.timestamp
        startedAt = start
        let t = min(1, (link.timestamp - start) / Self.duration)
        let eased = CGFloat(t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
        let zoom = exp(log(from.zoom) + (log(to.zoom) - log(from.zoom)) * eased)
        let center = CGPoint(
            x: from.center.x + (to.center.x - from.center.x) * eased,
            y: from.center.y + (to.center.y - from.center.y) * eased
        )
        if t >= 1 { stop() }
        step(center, zoom, t >= 1)
    }
}

@MainActor
final class PageCreationPullIndicatorView: UIView {
    // Built on the first pull, not with every editor: the label and bar were a measurable part of opening a notebook.
    private var progressView: UIProgressView?
    private var label: UILabel?

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Pull to add a page"
    }

    private func build() -> (UILabel, UIProgressView) {
        if let label, let progressView { return (label, progressView) }
        backgroundColor = UIColor(EtchTheme.elevatedPanel).withAlphaComponent(0.96)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor(EtchTheme.line).cgColor

        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textAlignment = .center
        label.textColor = UIColor(EtchTheme.ink)
        label.text = "Pull to add a page"
        addSubview(label)

        let progressView = UIProgressView(progressViewStyle: .bar)
        progressView.trackTintColor = UIColor(EtchTheme.line).withAlphaComponent(0.45)
        progressView.progressTintColor = UIColor(EtchTheme.accent)
        progressView.layer.cornerRadius = 2
        progressView.clipsToBounds = true
        addSubview(progressView)
        self.label = label
        self.progressView = progressView
        setNeedsLayout()
        return (label, progressView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label?.frame = CGRect(x: 12, y: 6, width: bounds.width - 24, height: 27)
        progressView?.frame = CGRect(x: 20, y: 36, width: bounds.width - 40, height: 4)
    }

    private var shown: (progress: CGFloat, armed: Bool)?

    // Called on every scroll frame; it animates, so it only does anything when what it shows changes.
    func update(progress: CGFloat, armed: Bool) {
        if let shown, shown.progress == progress, shown.armed == armed { return }
        // Nothing pulled yet: nothing to build or show.
        if shown == nil, progress == 0 { return }
        shown = (progress, armed)
        let (label, progressView) = build()
        progressView.setProgress(Float(progress), animated: true)
        label.text = armed ? "Release to add a page" : "Pull to add a page"
        accessibilityValue = armed ? "Ready" : "\(Int(progress * 100)) percent"
        UIView.animate(withDuration: 0.14) {
            self.alpha = progress > 0.04 ? 1 : 0
            self.transform = progress > 0.04 ? .identity : CGAffineTransform(translationX: 0, y: 12)
        }
    }
}

// Two fingers landing together on a selection pinch the selection, so the page's zoom stands aside for them.
@MainActor
final class NotebookScrollView: UIScrollView {
    // Given where each of the pinch's fingers is, in the superview's points.
    var pinchBelongsElsewhere: ([CGPoint]) -> Bool = { _ in false }
    var panBelongsToPalm: () -> Bool = { false }
    // Why the Pencil keeps the page still right now (down or hovering), or nil when it doesn't.
    var pencilHoldsScroll: () -> String? = { nil }
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "canvas")

    // One finger scrolling a zoomed page stays on the axis it started along. Two fingers are a pinch or the phone's
    // pan, and follow the hand in any direction: locked, a pinch couldn't move the page while it zoomed (2026-11-23).
    static func locksDirection(touches: Int) -> Bool { touches < 2 }

    private func isScrollGesture(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer === panGestureRecognizer || recognizer === pinchGestureRecognizer
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchGestureRecognizer {
            let touches = (0..<gestureRecognizer.numberOfTouches).map { gestureRecognizer.location(ofTouch: $0, in: superview) }
            if pinchBelongsElsewhere(touches) { return false }
        }
        if gestureRecognizer === panGestureRecognizer {
            let locks = Self.locksDirection(touches: gestureRecognizer.numberOfTouches)
            if isDirectionalLockEnabled != locks {
                logger.debug("Scroll with \(gestureRecognizer.numberOfTouches) touches; direction lock \(locks ? "on" : "off", privacy: .public)")
                isDirectionalLockEnabled = locks
            }
        }
        if isScrollGesture(gestureRecognizer) {
            if let reason = pencilHoldsScroll() {
                logger.debug("Not scrolling: \(reason, privacy: .public)")
                return false
            }
            if panBelongsToPalm() {
                logger.debug("Not scrolling: a resting palm is on the glass while writing, and no fingertip is down")
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    // A palm never joins the page's pan or pinch, so the other hand can scroll while it rests; a palm in the pan would
    // also drag the page along with it. UIKit doesn't declare this on UIScrollView, so its own answer is asked by selector.
    @objc(gestureRecognizer:shouldReceiveTouch:)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if isScrollGesture(gestureRecognizer), touch.type == .direct, touch.majorRadius > PagedNotebookCanvasContainerView.palmRadius {
            logger.debug("A \(touch.majorRadius) pt touch is a palm; the page's \(gestureRecognizer === self.panGestureRecognizer ? "pan" : "pinch", privacy: .public) leaves it out")
            return false
        }
        return Self.inheritedShouldReceive(self, gestureRecognizer, touch)
    }

    private static let shouldReceiveSelector = NSSelectorFromString("gestureRecognizer:shouldReceiveTouch:")

    private static func inheritedShouldReceive(_ view: UIScrollView, _ recognizer: UIGestureRecognizer, _ touch: UITouch) -> Bool {
        guard UIScrollView.instancesRespond(to: shouldReceiveSelector),
              let method = class_getInstanceMethod(UIScrollView.self, shouldReceiveSelector) else { return true }
        typealias ShouldReceive = @convention(c) (AnyObject, Selector, UIGestureRecognizer, UITouch) -> Bool
        let inherited = unsafeBitCast(method_getImplementation(method), to: ShouldReceive.self)
        return inherited(view, shouldReceiveSelector, recognizer, touch)
    }
}
