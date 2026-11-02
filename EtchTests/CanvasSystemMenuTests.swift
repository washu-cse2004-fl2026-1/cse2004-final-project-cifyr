import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct CanvasSystemMenuTests {
    // A finger tap on PencilKit's canvas offers "Select All / Insert Space"; Etch's canvas has none of that wiring.
    @Test func pageCanvasHasNoSystemEditMenu() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 800))
        let canvas = EtchCanvasView(frame: window.bounds)
        canvas.drawingPolicy = .pencilOnly
        window.addSubview(canvas)
        window.makeKeyAndVisible()
        canvas.layoutIfNeeded()
        var menus = 0
        var liveTaps: [String] = []
        var lasso = false
        func walk(_ view: UIView) {
            menus += view.interactions.filter { $0 is UIEditMenuInteraction }.count
            for recognizer in view.gestureRecognizers ?? [] {
                if recognizer.isEnabled, EtchCanvasView.systemTapNames.contains(recognizer.name ?? "") { liveTaps.append(recognizer.name ?? "") }
                if recognizer.name == "com.apple.PencilKit.lasso" { lasso = true }
            }
            view.subviews.forEach(walk)
        }
        walk(canvas)
        #expect(menus == 0)
        #expect(liveTaps.isEmpty, "\(liveTaps)")
        #expect(lasso, "the walk reached PencilKit's selection view")
    }
}
