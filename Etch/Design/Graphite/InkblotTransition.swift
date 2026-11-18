import OSLog
import QuartzCore
import SwiftUI
import UIKit

private let inkblotLog = Logger(subsystem: "com.cadenwarren.etch", category: "inkblot")

enum InkblotCorner: Int, Sendable {
    case topRight = 0, topLeft, bottomLeft, bottomRight
}

/// Where a point of the screen sits during the sweep, ignoring antialiasing and the shader's breathing band width.
enum InkblotRegion: Equatable {
    case revealed, ink, old
}

/// The pure timing and threshold maths behind the shader; the shader receives these values as uniforms.
enum InkblotMath {
    // Quick: it plays on every switch, and at 0.42 s the sweep itself still read as waiting to get to the page.
    static let defaultDuration: TimeInterval = 0.21
    // Reduce Motion gets a plain fade instead of the sweep, a little shorter still.
    static let reducedMotionDuration: TimeInterval = 0.12
    /// Largest displacement of the field by noise, in diagonal units. The shader tapers it to zero at both corners,
    /// so the warped field stays within 0...1.
    static let warp: Double = 0.09
    static let band: Double = 0.062
    /// The shader's per-lobe band never exceeds this multiple of `band`.
    static let maxBandFactor: Double = 1.25
    static let islandReach: Double = 0.05
    /// The shader's leading-edge bulge pushes ink up to this far ahead of the band (0.7 x warp).
    static let bulgeReach: Double = warp * 0.7
    /// Torn ink streaks reach this fraction of the widest band behind the front.
    static let trailReach: Double = 0.4
    private static let margin: Double = 0.02

    /// Quick start (the ink appears at once), soft landing: cubic-bezier(0.2, 0, 0.35, 1), solved for x by Newton steps.
    static func eased(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        let (x1, y1, x2, y2) = (0.2, 0.0, 0.35, 1.0)
        func bezier(_ u: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - u) * (1 - u) * u * a + 3 * (1 - u) * u * u * b + u * u * u
        }
        func slope(_ u: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - u) * (1 - u) * a + 6 * (1 - u) * u * (b - a) + 3 * u * u * (1 - b)
        }
        var u = x
        for _ in 0..<8 {
            let dx = slope(u, x1, x2)
            if abs(dx) < 1e-6 { break }
            u = min(max(u - (bezier(u, x1, x2) - x) / dx, 0), 1)
        }
        return bezier(u, y1, y2)
    }

    /// The blot widens as it leaves the corner and thins over the last stretch, so the ink lifts off instead of
    /// piling into the far corner.
    static func band(at progress: Double) -> Double {
        let p = min(max(progress, 0), 1)
        return band * (0.6 + 0.4 * smoothstep(0, 0.25, p)) * (1 - 0.7 * smoothstep(0.65, 1, p))
    }

    static func inkOpacity(at progress: Double) -> Double {
        1 - smoothstep(0.7, 0.92, min(max(progress, 0), 1))
    }

    /// Trailing edge of the solid band (torn streaks reach a little behind it). At 0 the whole band and its flecks sit before the corner; at 1 the front has
    /// passed the far corner even where the noise pushes the field furthest.
    static func front(at progress: Double) -> Double {
        let start = -(band(at: 0) * maxBandFactor + islandReach + bulgeReach + margin)
        let end = 1 + band(at: 1) * maxBandFactor * trailReach + margin
        return start + (end - start) * eased(progress)
    }

    /// Where the front waits while the swap runs: ink already pooled in the corner, but nothing behind it can be
    /// revealed yet (with the blot held solid, the shader draws ink from the corner to the leading edge).
    static let holdFront: Double = 0.02

    /// Seconds over which a held, solid blot opens from the corner outward once the swap is done; about a fifth of the
    /// sweep, as it was at the slower duration.
    static let solidRelease: TimeInterval = 0.04

    /// Field value up to which the held blot is solid: the whole band as it sits at the hold.
    static var solidReach: Double { holdFront + band(at: holdProgress) * maxBandFactor }

    /// Progress at which `front` reaches `holdFront`, found by bisection (front only moves forward).
    static let holdProgress: Double = {
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if front(at: mid) < holdFront { low = mid } else { high = mid }
        }
        return low
    }()

    /// Where a reveal starts: the band is just touching the corner, so ink shows on the first frame instead of
    /// spending the opening frames crossing the off-screen margin that guarantees nothing shows at progress 0.
    static let entryProgress: Double = {
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if front(at: mid) + band(at: mid) * 0.8 < 0 { low = mid } else { high = mid }
        }
        return low
    }()

    static func region(forField field: Double, progress: Double) -> InkblotRegion {
        let front = front(at: progress)
        if field < front - band(at: progress) * maxBandFactor * trailReach { return .revealed }
        if field < front + band(at: progress) * maxBandFactor + islandReach + bulgeReach { return .ink }
        return .old
    }

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Draws the old notebook's snapshot through the inkblot shader (or a plain fade for Reduce Motion).
struct InkblotOverlay: View {
    let snapshot: UIImage
    let progress: Double
    var style: InkblotTransitionController.Style = .inkblot
    var seed: Float = 0
    var corner: InkblotCorner = .topRight
    /// 1 keeps the corner blot solid ink (nothing behind it shows through); used while the swap is still running.
    var solidity: Double = 0

    var body: some View {
        let image = Image(uiImage: snapshot).resizable()
        switch style {
        case .crossfade:
            image.opacity(1 - progress)
        case .inkblot:
            let progress = progress
            let seed = seed
            let corner = Float(corner.rawValue)
            let solidity = Float(min(max(solidity, 0), 1))
            image.visualEffect { content, proxy in
                content.layerEffect(
                    ShaderLibrary.inkblot(
                        .float2(proxy.size),
                        .float(InkblotMath.front(at: progress)),
                        .float(InkblotMath.band(at: progress)),
                        .float(InkblotMath.warp),
                        .float(InkblotMath.islandReach),
                        .float(InkblotMath.trailReach),
                        .float(progress),
                        .float(seed),
                        .float(corner),
                        .float(InkblotMath.inkOpacity(at: progress)),
                        .float(solidity),
                        .float(InkblotMath.solidReach)
                    ),
                    maxSampleOffset: .zero
                )
            }
        }
    }
}

/// Owns one notebook-switch transition: freeze the old frame, start the ink at once, let the caller swap notebooks
/// underneath while the ink pools in the corner, then sweep.
///
/// Usage: `await controller.sweep { await openTheOtherNotebook() }`. By hand: `cover()`, `reveal(waitingForSwap: true)`,
/// do the swap, `swapDone()`. When the swap is already done: `cover()`, swap, `reveal()`.
@MainActor
final class InkblotTransitionController: ObservableObject {
    enum Style: Equatable, Sendable {
        case inkblot, crossfade
    }

    @Published private(set) var snapshot: UIImage?
    // Published by `frame`, not here: the root view and the editor hold this controller, and a change here
    // re-renders both, which at every display-link tick is the whole app at 120 Hz while the new notebook loads.
    let frame = InkblotFrame()
    private(set) var progress: Double {
        get { frame.progress }
        set { frame.progress = newValue }
    }
    @Published private(set) var style: Style = .inkblot
    @Published private(set) var seed: Float = 0
    private(set) var solidity: Double {
        get { frame.solidity }
        set { frame.solidity = newValue }
    }
    var corner: InkblotCorner = .topRight
    var duration: TimeInterval = InkblotMath.defaultDuration
    /// Tests and the demo set this; nil follows the system's Reduce Motion setting.
    var reduceMotionOverride: Bool?
    /// A swap that never reports back must not leave the ink parked in the corner forever.
    var swapTimeout: TimeInterval = 3

    private var displayLink: CADisplayLink?
    private var linkTarget: DisplayLinkTarget?
    private var lastTimestamp: CFTimeInterval?
    private var runDuration: TimeInterval = 0
    private var completion: (() -> Void)?
    private var swapPending = false
    private var heldFor: TimeInterval = 0
    /// Frames to wait after swapDone so the new notebook has laid out before the band opens over it.
    private var settleFrames = 0

    var isActive: Bool { snapshot != nil }
    var isWaitingForSwap: Bool { swapPending }

    private var reduceMotion: Bool { reduceMotionOverride ?? UIAccessibility.isReduceMotionEnabled }

    /// Freezes the current frame over the app. Call before the notebook changes. Returns false if nothing could be
    /// captured (no window), in which case the caller simply swaps without a transition.
    @discardableResult
    func cover(window: UIWindow? = InkblotTransitionController.keyWindow()) -> Bool {
        guard let window else {
            inkblotLog.error("Inkblot cover skipped: no key window to snapshot")
            return false
        }
        cover(with: Self.snapshot(of: window))
        return true
    }

    func cover(with image: UIImage) {
        inkblotLog.debug("Inkblot cover with \(Int(image.size.width))x\(Int(image.size.height)) pt snapshot")
        stopLink()
        finishPending()
        style = reduceMotion ? .crossfade : .inkblot
        seed = Float.random(in: 0..<97)
        progress = 0
        solidity = 1
        swapPending = false
        snapshot = image
    }

    /// Starts sweeping the covered frame away. With `waitingForSwap`, the ink runs to the corner at once and pools
    /// there, solid, until `swapDone()`; the old page never shows through while it is still live underneath.
    /// A no-op (completion still runs) if `cover` wasn't called.
    func reveal(waitingForSwap: Bool = false, duration: TimeInterval? = nil, completion: (() -> Void)? = nil) {
        guard snapshot != nil else {
            inkblotLog.debug("Inkblot reveal without a cover; nothing to animate")
            completion?()
            return
        }
        style = reduceMotion ? .crossfade : .inkblot
        let requested = duration ?? self.duration
        runDuration = style == .crossfade ? InkblotMath.reducedMotionDuration : requested
        self.completion = completion
        swapPending = waitingForSwap
        heldFor = 0
        if style == .inkblot { progress = max(progress, InkblotMath.entryProgress) }
        settleFrames = 0
        if !waitingForSwap { solidity = 0 }
        inkblotLog.debug("Inkblot reveal: style \(String(describing: self.style)), \(self.runDuration, format: .fixed(precision: 2)) s, waiting for swap \(waitingForSwap), seed \(self.seed)")
        guard runDuration > 0 else {
            if !waitingForSwap { finish() }
            return
        }
        startLink()
    }

    func run(snapshot: UIImage, duration: TimeInterval = InkblotMath.defaultDuration, completion: (() -> Void)? = nil) {
        cover(with: snapshot)
        reveal(duration: duration, completion: completion)
    }

    /// The notebook under the ink has changed; the pooled ink may now open and sweep.
    func swapDone() {
        guard swapPending else { return }
        inkblotLog.debug("Inkblot swap done after holding \(self.heldFor, format: .fixed(precision: 2)) s at progress \(self.progress, format: .fixed(precision: 2))")
        swapPending = false
        settleFrames = 2
        if runDuration <= 0 { finish() }
    }

    /// Covers the key window, starts the ink, runs `change` (the notebook swap) underneath, then lets the sweep go.
    func sweep(in window: UIWindow? = InkblotTransitionController.keyWindow(),
               during change: @MainActor () async -> Void) async {
        let covered = cover(window: window)
        if covered { reveal(waitingForSwap: true) }
        await change()
        if covered { swapDone() }
    }

    /// Captures the window, runs `swap` (the notebook change) under the frozen frame, then sweeps it away.
    func transition(in window: UIWindow? = InkblotTransitionController.keyWindow(), _ swap: () -> Void,
                    completion: (() -> Void)? = nil) {
        let covered = cover(window: window)
        swap()
        if covered {
            reveal(completion: completion)
        } else {
            completion?()
        }
    }

    /// Holds the overlay at a fixed progress (the DEBUG demo uses this for screenshots).
    func freeze(snapshot: UIImage, progress: Double, seed: Float, solidity: Double = 0) {
        stopLink()
        style = reduceMotion ? .crossfade : .inkblot
        self.seed = seed
        self.progress = min(max(progress, 0), 1)
        self.solidity = solidity
        swapPending = false
        self.snapshot = snapshot
        inkblotLog.debug("Inkblot frozen at progress \(self.progress, format: .fixed(precision: 2)), seed \(seed), solidity \(solidity)")
    }

    func cancel() {
        inkblotLog.debug("Inkblot cancelled at progress \(self.progress, format: .fixed(precision: 2))")
        stopLink()
        swapPending = false
        snapshot = nil
        progress = 0
        finishPending()
    }

    private func startLink() {
        stopLink()
        let target = DisplayLinkTarget { [weak self] link in self?.tick(link) }
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        linkTarget = target
        displayLink = link
    }

    private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        defer { lastTimestamp = now }
        guard let last = lastTimestamp else { return }
        // A main-thread stall (opening a long PDF) mustn't be spent in one frame, or the front jumps across the page.
        let dt = min(max(0, now - last), 1.0 / 30)
        let hold = style == .crossfade ? 0 : InkblotMath.holdProgress

        if swapPending {
            let next = min(progress + dt / runDuration, max(hold, progress))
            if next >= hold {
                heldFor += dt
                if heldFor > swapTimeout {
                    inkblotLog.error("Inkblot swap did not report back within \(self.swapTimeout, format: .fixed(precision: 1)) s; sweeping anyway")
                    swapDone()
                }
            }
            progress = next
            return
        }
        if settleFrames > 0 {
            settleFrames -= 1
            return
        }
        solidity = max(0, solidity - dt / InkblotMath.solidRelease)
        let next = progress + dt / runDuration
        if next >= 1 {
            finish()
        } else {
            progress = next
        }
    }

    private func finish() {
        stopLink()
        progress = 1
        solidity = 0
        snapshot = nil
        inkblotLog.debug("Inkblot finished")
        finishPending()
    }

    private func finishPending() {
        let pending = completion
        completion = nil
        pending?()
    }

    private func stopLink() {
        displayLink?.invalidate()
        displayLink = nil
        linkTarget = nil
        lastTimestamp = nil
    }

    static func snapshot(of view: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        format.opaque = view.isOpaque
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        return renderer.image { _ in
            // afterScreenUpdates false: the frame on screen now, before the notebook change reaches it.
            if !view.drawHierarchy(in: view.bounds, afterScreenUpdates: false) {
                inkblotLog.error("drawHierarchy failed for \(String(describing: type(of: view))) \(view.bounds.debugDescription); falling back to layer render")
                if let context = UIGraphicsGetCurrentContext() { view.layer.render(in: context) }
            }
        }
    }

    static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.filter { $0.activationState == .foregroundActive }
        return (active.isEmpty ? scenes : active).lazy.compactMap { $0.keyWindow }.first
    }
}

@MainActor
private final class DisplayLinkTarget: NSObject {
    private let handler: (CADisplayLink) -> Void

    init(_ handler: @escaping (CADisplayLink) -> Void) {
        self.handler = handler
    }

    @objc func tick(_ link: CADisplayLink) {
        handler(link)
    }
}

// The sweep's values that change every frame, watched only by the overlay that draws them.
@MainActor
final class InkblotFrame: ObservableObject {
    @Published fileprivate(set) var progress: Double = 0
    @Published fileprivate(set) var solidity: Double = 0
}

private struct InkblotFrameOverlay: View {
    @ObservedObject var frame: InkblotFrame
    let snapshot: UIImage
    let style: InkblotTransitionController.Style
    let seed: Float
    let corner: InkblotCorner

    var body: some View {
        InkblotOverlay(snapshot: snapshot, progress: frame.progress, style: style,
                       seed: seed, corner: corner, solidity: frame.solidity)
    }
}

private struct InkblotTransitionModifier: ViewModifier {
    @ObservedObject var controller: InkblotTransitionController

    func body(content: Content) -> some View {
        content.overlay {
            if let snapshot = controller.snapshot {
                InkblotFrameOverlay(frame: controller.frame, snapshot: snapshot, style: controller.style,
                                    seed: controller.seed, corner: controller.corner)
                    .ignoresSafeArea()
                    // The new notebook is live under the ink; writing can start before the sweep lands.
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Put on the root view that fills the window; the overlay must line up with the window snapshot.
    func inkblotTransition(_ controller: InkblotTransitionController) -> some View {
        modifier(InkblotTransitionModifier(controller: controller))
    }
}
