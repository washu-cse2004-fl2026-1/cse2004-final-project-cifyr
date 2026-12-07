import SwiftUI

/// Motion in the pencil's hand: marks go down quickly and settle without overshoot, things arrive as if sketched in
/// along a dry, grainy edge, and leave as a soft smudge. Every timing here is short and calm; nothing springs.
enum GraphiteMotion {
    /// A stroke going down: fast off the mark, easing out as the pencil lifts.
    static let sketch = Animation.timingCurve(0.22, 0.75, 0.3, 1, duration: 0.22)
    /// Small marks, like the fan's swatches or a glyph swap.
    static let quick = Animation.timingCurve(0.22, 0.75, 0.3, 1, duration: 0.14)
    /// Leaving is quicker than arriving, so dismissing never waits on a fade.
    static let lift = Animation.easeOut(duration: 0.14)
    /// Something heavier sliding into place, like the thrown island: no bounce at the end.
    static let settle = Animation.timingCurve(0.2, 0.7, 0.25, 1, duration: 0.3)

    /// How far past the view's edge the reveal mask reaches, so a weight line or overhanging circle isn't clipped.
    static let overhang: CGFloat = 40
    /// Depth of the dry-brush teeth on the leading edge of a reveal.
    static let feather: CGFloat = 18

    /// Nil under Reduce Motion, so the change lands at once (the pattern of `InkGestureSession.motion`).
    static func motion(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// For call sites without the environment value, like sessions and stores.
    @MainActor
    static func motion(_ animation: Animation) -> Animation? {
        motion(animation, reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    /// A small, seeded tilt for a reveal, so two scraps never sketch in at the same angle.
    static func tilt(seed: String) -> Double {
        var rng = SketchRNG(seed + ":tilt")
        return Double(rng.jitter(0.9))
    }

    /// Depths (0 to 1) of the dry-brush teeth along a reveal's front: a slow wave with grain on top.
    static func teeth(seed: String, count: Int) -> [CGFloat] {
        var rng = SketchRNG(seed + ":teeth")
        let phase = rng.unit() * 6
        return (0..<max(count, 2)).map { index in
            let wave = (sin(CGFloat(index) * 0.55 + phase) + 1) / 2
            return min(1, max(0, 0.55 * wave + 0.45 * rng.unit()))
        }
    }
}

/// The region a reveal has uncovered: everything behind a front sweeping in from `edge`, with a ragged dry-brush edge.
/// At `progress` 1 it covers the view and its overhang; at 0 it covers nothing.
struct DryBrushWipe: Shape {
    var progress: Double
    var edge: Edge
    var seed: String

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let area = rect.insetBy(dx: -GraphiteMotion.overhang, dy: -GraphiteMotion.overhang)
        let across = edge == .leading || edge == .trailing
        let length = across ? area.width : area.height
        let breadth = across ? area.height : area.width
        let feather = GraphiteMotion.feather
        let front = CGFloat(min(max(progress, 0), 1)) * (length + feather)
        guard front > 0 else { return Path() }
        let depths = GraphiteMotion.teeth(seed: seed, count: max(2, Int(breadth / 6)))

        // (along the sweep, across it), mapped onto the rect for the edge the reveal starts from.
        func point(_ along: CGFloat, _ side: CGFloat) -> CGPoint {
            switch edge {
            case .top: CGPoint(x: area.minX + side, y: area.minY + along)
            case .bottom: CGPoint(x: area.minX + side, y: area.maxY - along)
            case .leading: CGPoint(x: area.minX + along, y: area.minY + side)
            case .trailing: CGPoint(x: area.maxX - along, y: area.minY + side)
            }
        }
        var path = Path()
        path.move(to: point(0, 0))
        for (index, depth) in depths.enumerated() {
            let side = breadth * CGFloat(index) / CGFloat(depths.count - 1)
            path.addLine(to: point(max(0, front - feather * depth), side))
        }
        path.addLine(to: point(0, breadth))
        path.closeSubpath()
        return path
    }
}

/// A view part-way through being sketched in: uncovered from `edge` by a dry-brush wipe, a touch soft and tilted
/// until it lands.
struct GraphiteReveal: ViewModifier {
    var progress: Double
    var edge: Edge
    var seed: String
    // Once drawn in, nothing is masked: the wipe is cut to the view's frame and clipped what reaches past it (the
    // selection bar's duplicate fan, seen on the iPad).
    var settled = false

    func body(content: Content) -> some View {
        let rest = CGFloat(1 - min(max(progress, 0), 1))
        content
            .mask {
                if settled {
                    Rectangle().padding(-4000)
                } else {
                    DryBrushWipe(progress: progress, edge: edge, seed: seed)
                }
            }
            .blur(radius: rest * 1.6)
            .rotationEffect(.degrees(Double(rest) * GraphiteMotion.tilt(seed: seed)))
            .offset(Self.drift(from: edge, by: rest * 6))
    }

    private static func drift(from edge: Edge, by distance: CGFloat) -> CGSize {
        switch edge {
        case .top: CGSize(width: 0, height: -distance)
        case .bottom: CGSize(width: 0, height: distance)
        case .leading: CGSize(width: -distance, height: 0)
        case .trailing: CGSize(width: distance, height: 0)
        }
    }
}

/// A view leaving like graphite rubbed with a thumb: it softens and thins out instead of sliding away.
struct GraphiteSmudge: ViewModifier {
    var amount: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: amount * 3)
            .opacity(1 - amount)
            .offset(y: amount * 3)
    }
}

/// Sketches a view in the first time it appears, for views inserted outside an animation (proposals, palettes).
struct GraphiteSketchIn: ViewModifier {
    var edge: Edge
    var seed: String
    var delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false
    @State private var settled = false

    func body(content: Content) -> some View {
        content
            .modifier(GraphiteReveal(progress: drawn || reduceMotion ? 1 : 0, edge: edge, seed: seed, settled: settled || reduceMotion))
            .onAppear {
                guard !drawn else { return }
                withAnimation(GraphiteMotion.motion(GraphiteMotion.sketch.delay(delay), reduceMotion: reduceMotion), completionCriteria: .logicallyComplete) {
                    drawn = true
                } completion: {
                    settled = true
                }
            }
    }
}

extension AnyTransition {
    /// Arrives sketched in from `edge` and leaves as a smudge.
    static func graphiteSketch(from edge: Edge = .top, seed: String = "sketch") -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: GraphiteReveal(progress: 0, edge: edge, seed: seed),
                                 identity: GraphiteReveal(progress: 1, edge: edge, seed: seed)),
            removal: .graphiteSmudge
        )
    }

    /// Fades out softly, as if rubbed away.
    static var graphiteSmudge: AnyTransition {
        .modifier(active: GraphiteSmudge(amount: 1), identity: GraphiteSmudge(amount: 0))
    }
}

extension View {
    /// Sketches the view in from `edge` when it first appears; whole at once under Reduce Motion.
    func graphiteSketchIn(from edge: Edge = .leading, seed: String, delay: Double = 0) -> some View {
        modifier(GraphiteSketchIn(edge: edge, seed: seed, delay: delay))
    }
}
