import SwiftUI

/// The circling stroke as a Shape, so it can be trimmed while it draws itself.
struct SketchLoopShape: Shape {
    var seed: String
    var wobble: CGFloat = 1
    var turns: CGFloat = 1.08
    var startAngle: CGFloat = -2.6
    var squareness: CGFloat = 0.55
    /// Gap between the frame and the loop, so the stroke's width stays inside.
    var inset: CGFloat = 2

    func path(in rect: CGRect) -> Path {
        var rng = SketchRNG(seed)
        let points = GraphiteSketch.loop(center: CGPoint(x: rect.midX, y: rect.midY),
                                         rx: max(1, rect.width / 2 - inset), ry: max(1, rect.height / 2 - inset),
                                         wobble: wobble, turns: turns, startAngle: startAngle,
                                         squareness: squareness, rng: &rng)
        return SketchPass(points: points, width: 0, opacity: 1).path
    }
}

/// Blue-pencil loop that draws itself around the active row in about 150 ms (prototype `drawLoop`).
/// With Reduce Motion it appears whole.
struct GraphiteCircleMark: View {
    var isDrawn: Bool
    var seed: String
    var lineWidth: CGFloat = 1.9
    var ink: GraphiteInk = .pencilBlue
    var duration: Double = 0.15
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.graphiteWobble) private var wobble
    /// False for the first frame so a mark that is drawn on appear still draws itself.
    @State private var appeared = false

    private var shown: Bool { isDrawn && appeared }

    var body: some View {
        // Declarative trim: drawing animates, un-drawing snaps off, so a mark moving between rows never lingers.
        SketchLoopShape(seed: seed, wobble: wobble)
            .trim(from: 0, to: shown ? 1 : 0)
            .stroke(ink.paint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .animation(shown && !reduceMotion ? .easeOut(duration: duration) : nil, value: shown)
            .id(seed)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { appeared = true }
            .onChange(of: shown) { _, drawn in
                if drawn {
                    graphiteLogger.debug("Circling \(seed, privacy: .public) over \(reduceMotion ? 0 : Int(duration * 1000)) ms")
                }
            }
    }
}

extension View {
    /// Circles the view in blue pencil when `isActive`, overhanging it like the switcher's row loop.
    func graphiteCircled(_ isActive: Bool, seed: String, lineWidth: CGFloat = 1.9,
                         ink: GraphiteInk = .pencilBlue) -> some View {
        overlay {
            GraphiteCircleMark(isDrawn: isActive, seed: seed, lineWidth: lineWidth, ink: ink)
                .padding(.horizontal, -8)
                .padding(.vertical, -5)
        }
    }
}
