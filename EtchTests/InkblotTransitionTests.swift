import Combine
import Testing
import UIKit
@testable import Etch

@MainActor
struct InkblotTransitionTests {
    private func image(_ size: CGSize = CGSize(width: 40, height: 30)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// Polls so the main run loop keeps turning for the display link; fails instead of hanging.
    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    @Test func easingStartsAtZeroEndsAtOneAndNeverGoesBack() {
        #expect(InkblotMath.eased(0) == 0)
        #expect(abs(InkblotMath.eased(1) - 1) < 1e-9)
        var previous = InkblotMath.eased(0)
        for step in 1...200 {
            let value = InkblotMath.eased(Double(step) / 200)
            #expect(value >= previous - 1e-12, "eased curve dips at \(Double(step) / 200)")
            previous = value
        }
        #expect(InkblotMath.eased(0.15) > 0.1, "quick start: ink moves from the first frames")
        #expect(InkblotMath.eased(0.9) > 0.95, "soft landing")
        #expect(InkblotMath.eased(1) - InkblotMath.eased(0.9) < InkblotMath.eased(0.3) - InkblotMath.eased(0.2),
                "slower at the end than near the start")
        #expect(InkblotMath.eased(-1) == 0 && abs(InkblotMath.eased(2) - 1) < 1e-9, "clamped outside 0...1")
    }

    @Test func frontCoversNothingAtZeroAndEverythingAtOne() {
        let fields = stride(from: 0.0, through: 1.0, by: 0.01)
        #expect(fields.allSatisfy { InkblotMath.region(forField: $0, progress: 0) == .old })
        #expect(fields.allSatisfy { InkblotMath.region(forField: $0, progress: 1) == .revealed })
        let midway = fields.map { InkblotMath.region(forField: $0, progress: 0.5) }
        #expect(midway.contains(.revealed) && midway.contains(.washing) && midway.contains(.old))
    }

    @Test func frontOnlyMovesForwardAndInkFadesOutByTheEnd() {
        var previous = InkblotMath.front(at: 0)
        for step in 1...100 {
            let front = InkblotMath.front(at: Double(step) / 100)
            #expect(front >= previous - 1e-12)
            previous = front
        }
        #expect(InkblotMath.tideOpacity(at: 0) == 1)
        #expect(InkblotMath.tideOpacity(at: 1) == 0)
        #expect(InkblotMath.band(at: 1) < InkblotMath.band(at: 0.5), "the wash narrows at the end")
    }

    @Test func theHoldPoolsInkWithoutRevealingAnything() {
        let hold = InkblotMath.holdProgress
        #expect(hold > 0 && hold < 0.3)
        #expect(abs(InkblotMath.front(at: hold) - InkblotMath.holdFront) < 1e-6)
        let regions = stride(from: 0.0, through: 1.0, by: 0.005).map { InkblotMath.region(forField: $0, progress: hold) }
        #expect(!regions.contains(.revealed), "the live page under the wash is still the old one")
        #expect(regions.first == .washing, "the ink in the corner is already lifting")
    }

    @Test func revealStartsWithInkAtTheCorner() {
        let entry = InkblotMath.entryProgress
        #expect(entry > 0 && entry < InkblotMath.holdProgress)
        #expect(InkblotMath.region(forField: 0, progress: entry) == .washing)
        #expect(InkblotMath.region(forField: 0.2, progress: entry) == .old)
    }

    @Test func revealWaitsAtTheCornerUntilTheSwapIsDone() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        var completed = false
        controller.cover(with: image())
        controller.reveal(waitingForSwap: true, duration: 0.1) { completed = true }

        #expect(await waitUntil { controller.progress >= InkblotMath.holdProgress - 1e-9 })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!completed, "held while the swap runs, even past the 0.1 s duration")
        #expect(abs(controller.progress - InkblotMath.holdProgress) < 1e-9)
        #expect(controller.solidity == 1)
        #expect(controller.isWaitingForSwap)

        controller.swapDone()
        #expect(await waitUntil { completed })
        #expect(!controller.isActive)
        #expect(controller.solidity == 0)
    }

    @Test func aSwapThatNeverReportsBackStillSweeps() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        controller.swapTimeout = 0.2
        var completed = false
        controller.cover(with: image())
        controller.reveal(waitingForSwap: true, duration: 0.1) { completed = true }
        #expect(await waitUntil { completed })
        #expect(!controller.isActive)
    }

    @Test func sweepRunsTheChangeUnderTheInk() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        controller.duration = 0.1
        var sawWaiting = false
        // No window in the test host's key scene is guaranteed, so pass a real one.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 60, height: 40))
        await controller.sweep(in: window) {
            sawWaiting = controller.isActive && controller.isWaitingForSwap
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(sawWaiting)
        #expect(!controller.isWaitingForSwap)
        #expect(await waitUntil { !controller.isActive })
    }

    // The root view and the editor watch the controller; only the overlay should hear about every frame.
    @Test func framesPublishOnlyToTheOverlay() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        var controllerChanges = 0, frameChanges = 0
        let watchers = [
            controller.objectWillChange.sink { controllerChanges += 1 },
            controller.frame.objectWillChange.sink { frameChanges += 1 }
        ]
        var completed = false
        controller.run(snapshot: image(), duration: 0.2) { completed = true }
        #expect(await waitUntil { completed })
        withExtendedLifetime(watchers) {}

        #expect(frameChanges >= 5, "the sweep moved over several frames (\(frameChanges) frame changes)")
        // Cover sets the style, seed and snapshot, reveal the style again, and finish clears the snapshot.
        #expect(controllerChanges <= 5, "cover, reveal and finish only, not every frame (\(controllerChanges) controller changes)")
        #expect(controller.progress == 1)
    }

    @Test func runFinishesAndCallsCompletion() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        var completed = 0
        controller.run(snapshot: image(), duration: 0.1) { completed += 1 }
        #expect(controller.isActive)
        #expect(controller.style == .inkblot)

        let finished = await waitUntil { completed > 0 }
        #expect(finished)
        #expect(completed == 1)
        #expect(controller.snapshot == nil, "overlay removed")
        #expect(controller.progress == 1)
    }

    @Test func coverHoldsTheOldFrameUntilReveal() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        controller.cover(with: image())
        try? await Task.sleep(for: .milliseconds(100))
        #expect(controller.isActive, "cover alone never animates away")
        #expect(controller.progress == 0)

        var completed = false
        controller.reveal(duration: 0.05) { completed = true }
        #expect(await waitUntil { completed })
        #expect(!controller.isActive)
    }

    @Test func reducedMotionCrossfadesQuickly() async {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = true
        var completed = false
        let start = Date()
        controller.run(snapshot: image(), duration: 5) { completed = true }
        #expect(controller.style == .crossfade)

        #expect(await waitUntil(timeout: 2) { completed }, "the 5 s request is replaced by a short fade")
        #expect(Date().timeIntervalSince(start) < 1.5)
        #expect(!controller.isActive)
    }

    // Opening a notebook should feel immediate: the sweep is about a fifth of a second, the Reduce Motion fade shorter.
    @Test func aSwitchSweepsQuickly() async {
        #expect(InkblotMath.defaultDuration <= 0.25, "the sweep was halved from 0.42 s")
        #expect(InkblotMath.reducedMotionDuration < InkblotMath.defaultDuration)
        #expect(InkblotMath.solidRelease < InkblotMath.defaultDuration / 4)
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        #expect(controller.duration == InkblotMath.defaultDuration)
        var completed = false
        let start = Date()
        controller.run(snapshot: image()) { completed = true }
        #expect(await waitUntil { completed })
        // Generous for a loaded simulator; the old 0.42 s sweep plus a display link's start-up came in near 0.5 s.
        #expect(Date().timeIntervalSince(start) < 0.45, "took \(Date().timeIntervalSince(start)) s")
    }

    @Test func revealWithoutCoverStillCompletes() {
        let controller = InkblotTransitionController()
        var completed = false
        controller.reveal { completed = true }
        #expect(completed)
        #expect(!controller.isActive)
    }

    @Test func transitionWithoutAWindowSwapsAndCompletes() {
        let controller = InkblotTransitionController()
        var swapped = false
        var completed = false
        controller.transition(in: nil, { swapped = true }, completion: { completed = true })
        #expect(swapped && completed)
        #expect(!controller.isActive)
    }

    @Test func freezeHoldsAGivenProgress() {
        let controller = InkblotTransitionController()
        controller.reduceMotionOverride = false
        controller.freeze(snapshot: image(), progress: 0.35, seed: 7)
        #expect(controller.progress == 0.35)
        #expect(controller.seed == 7)
        #expect(controller.isActive)
        controller.cancel()
        #expect(!controller.isActive)
    }

    @Test func snapshotMatchesTheViewSize() {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        view.backgroundColor = .red
        let snapshot = InkblotTransitionController.snapshot(of: view)
        #expect(snapshot.size == CGSize(width: 120, height: 80))
    }
}
