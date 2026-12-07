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
    @State private var drawnAt: Date?
    @State private var finished = false

    var body: some View {
        // Drawn on a clock rather than with a SwiftUI animation: an animation here also moved the loop whenever its row
        // was laid out in the same update, so a menu opening sent its loops flying in from the side.
        TimelineView(.animation(paused: drawnAt == nil || finished)) { context in
            SketchLoopShape(seed: seed, wobble: wobble)
                .trim(from: 0, to: progress(at: context.date))
                .stroke(ink.paint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
        .id(seed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { if isDrawn { draw() } }
        // Un-drawing snaps off, so a mark moving between rows never lingers.
        .onChange(of: isDrawn) { _, drawn in
            if drawn { draw() } else { drawnAt = nil }
        }
    }

    private func progress(at date: Date) -> CGFloat {
        guard let drawnAt else { return 0 }
        guard !reduceMotion, duration > 0 else { return 1 }
        let t = min(1, max(0, date.timeIntervalSince(drawnAt) / duration))
        return CGFloat(1 - pow(1 - t, 3))
    }

    private func draw() {
        graphiteLogger.debug("Circling \(seed, privacy: .public) over \(reduceMotion ? 0 : Int(duration * 1000)) ms")
        let start = Date()
        drawnAt = start
        finished = reduceMotion
        guard !reduceMotion else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration + 0.05))
            if drawnAt == start { finished = true }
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
