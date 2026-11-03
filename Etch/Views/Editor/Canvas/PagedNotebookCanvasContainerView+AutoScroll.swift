import OSLog
import UIKit

#if DEBUG
// Scrolls the whole notebook down and back at a steady finger-like speed, counting frames that miss their deadline.
extension PagedNotebookCanvasContainerView {
    @MainActor private final class AutoScrollRun: NSObject {
        weak var owner: PagedNotebookCanvasContainerView?
        var link: CADisplayLink?
        var started: CFTimeInterval = 0
        var last: CFTimeInterval = 0
        var intervals: [(actual: CFTimeInterval, expected: CFTimeInterval)] = []

        @objc func step(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            if started == 0 { started = link.timestamp; last = link.timestamp }
            intervals.append((link.timestamp - last, link.targetTimestamp - link.timestamp))
            last = link.timestamp
            if !owner.autoScrollStep(elapsed: link.timestamp - started) {
                link.invalidate()
                report()
            }
        }

        func report() {
            let frames = intervals.dropFirst()
            let hitches = frames.filter { $0.actual > $0.expected * 1.5 }
            let hitchTime = hitches.reduce(0) { $0 + ($1.actual - $1.expected) }
            let duration = frames.reduce(0) { $0 + $1.actual }
            let worst = frames.map(\.actual).max() ?? 0
            let line = String(
                format: "ETCH-PERF frames=%d hitches=%d worst=%.1fms hitchRatio=%.1fms/s duration=%.1fs",
                frames.count, hitches.count, worst * 1000, duration > 0 ? hitchTime * 1000 / duration : 0, duration
            )
            print(line + String(format: " memory=%.0fMB", Self.footprintMB()))
            Logger(subsystem: "com.cadenwarren.etch", category: "perf").notice("\(line, privacy: .public)")
        }

        // The number iOS compares against its memory limit when deciding to end an app.
        static func footprintMB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
    }

    @MainActor private static var autoScrollRun: AutoScrollRun?

    func runAutoScroll() {
        let factor = UserDefaults.standard.double(forKey: "EtchAutoScrollZoom")
        if factor > 0 {
            scrollView.setZoomScale(min(scrollView.maximumZoomScale, pageFitZoom * factor), animated: false)
            centerZoomedContent()
            updateRenderScale()
            print("ETCH-PERF zoom \(scrollView.zoomScale)")
        }
        let run = AutoScrollRun()
        run.owner = self
        let link = CADisplayLink(target: run, selector: #selector(AutoScrollRun.step(_:)))
        run.link = link
        Self.autoScrollRun = run
        link.add(to: .main, forMode: .common)
    }

    // Two passes down and up at 2400 pt/s; returns false when done.
    fileprivate func autoScrollStep(elapsed: CFTimeInterval) -> Bool {
        let top = -scrollView.contentInset.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        let span = bottom - top
        guard span > 0 else { return false }
        let travelled = CGFloat(elapsed) * 2400
        guard travelled < span * 4 else {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: top), animated: false)
            return false
        }
        let phase = travelled.truncatingRemainder(dividingBy: span * 2)
        let y = top + (phase <= span ? phase : span * 2 - phase)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
        return true
    }
}
#endif
