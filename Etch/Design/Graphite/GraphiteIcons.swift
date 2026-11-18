import SwiftUI

enum GraphiteIconName: String, CaseIterable, Sendable {
    case notebooks, pencil, eraser, highlighter, undo, redo, search, folder, page, pdf, canvas, plus, recenter
    case dogEar, dial, share, trash, more, back, settings, sync, picture, importPage, newFolder

    /// The prototype draws island icons in a 30-unit box and row icons in 26 (back in 22); new icons use 30.
    var viewBox: CGFloat {
        switch self {
        case .search, .folder, .page, .pdf, .canvas, .plus, .dogEar, .dial, .settings, .sync, .picture, .importPage, .newFolder: 26
        case .back: 22
        default: 30
        }
    }
}

/// Icon drawings in the island's hand (prototype `ICONS` and `icon()`): lines get 3x wobble because small marks
/// need more relative jitter to read as drawn, loops 1.6x, and every weight is 1.25x, capped at 2.2 units.
enum GraphiteIcons {
    static let lineBoost: CGFloat = 3

    // Every GraphiteIcon's Canvas redraws whenever the view holding it re-renders (the island, the ink menu, each
    // switcher row), and the drawing is seeded, so the same icon always comes out the same; it's worked out once.
    static func passes(for name: GraphiteIconName, wobble: CGFloat = 1, accent: GraphiteInk? = nil,
                       seed: String = "") -> [SketchPass] {
        let key = CacheKey(name: name, wobble: wobble, accent: accent, seed: seed)
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cache[key] { return cached }
        let passes = drawnPasses(for: name, wobble: wobble, accent: accent, seed: seed)
        // Seeds can name rows (one per notebook), so the cache is bounded; starting over only costs a redraw each.
        if cache.count >= cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[key] = passes
        return passes
    }

    private struct CacheKey: Hashable {
        let name: GraphiteIconName
        let wobble: CGFloat
        let accent: GraphiteInk?
        let seed: String
    }

    private static let cacheLimit = 512
    private static let cacheLock = NSLock()
    // Guarded by cacheLock.
    nonisolated(unsafe) private static var cache: [CacheKey: [SketchPass]] = [:]

    // The drawing itself, uncached; `passes(for:)` is what views use.
    static func drawnPasses(for name: GraphiteIconName, wobble: CGFloat = 1, accent: GraphiteInk? = nil,
                            seed: String = "") -> [SketchPass] {
        var pen = SketchPen(seed: "island:" + name.rawValue + seed, wobble: wobble, lineBoost: lineBoost)
        draw(name, accent: accent, pen: &pen)
        return pen.passes.map { pass in
            var pass = pass
            pass.width = min(2.2, pass.width * 1.25)
            return pass
        }
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // swiftlint:disable:next function_body_length
    private static func draw(_ name: GraphiteIconName, accent: GraphiteInk?, pen: inout SketchPen) {
        switch name {
        case .notebooks:
            pen.poly([p(9, 6), p(24, 6), p(24, 23), p(9, 23)], closed: true, width: 1.5, roughness: 0.5)
            pen.line(6, 9, 6, 26, width: 1.3, roughness: 0.5)
            pen.line(6, 26, 21, 26, width: 1.3, roughness: 0.5)
            pen.line(13, 12, 21, 12, width: 1.1, roughness: 0.4)
            pen.line(13, 16, 19, 16, width: 1.1, roughness: 0.4)
        case .pencil:
            pen.poly([p(7, 22), p(20, 7), p(24, 10), p(11, 25)], closed: true, width: 1.5, roughness: 0.4)
            pen.line(7, 22, 5, 27, width: 1.4, roughness: 0.3)
            pen.line(5, 27, 11, 25, width: 1.4, roughness: 0.3)
            pen.line(17, 10, 21, 13.5, width: 1.1, roughness: 0.3)
            if let accent {
                // The scribbled dot shows which pencil is loaded.
                pen.loop(center: p(24, 24), rx: 3.6, ry: 3.6, turns: 2.2, width: 2.4, ink: accent)
            }
        case .eraser:
            pen.poly([p(6, 18), p(16, 8), p(24, 16), p(14, 26)], closed: true, width: 1.5, roughness: 0.4)
            pen.line(10, 14, 18, 22, width: 1.1, roughness: 0.3)
            pen.line(16, 26, 26, 26, width: 1.1, roughness: 0.3)
            pen.line(21, 23, 23.5, 23, width: 0.9, roughness: 0.2)
        case .highlighter:
            pen.poly([p(12, 18), p(20, 8), p(25, 12), p(17, 22)], closed: true, width: 1.5, roughness: 0.4)
            pen.poly([p(12, 18), p(8, 23), p(11, 25.5), p(17, 22)], closed: false, width: 1.3, roughness: 0.3)
            pen.line(18, 10, 22.5, 13.5, width: 1.1, roughness: 0.3)
            pen.curve([p(4, 27.5), p(10, 27), p(17, 27.5)], jitter: 0.3, width: 4, opacity: 0.3, ink: accent)
        case .undo:
            // A U-turn: the head points along a straight shaft, so it reads as "back" and not as a reload ring.
            pen.curve([p(7, 11), p(17, 11), p(23.5, 15), p(22.5, 21), p(15, 24)], jitter: 0.4, width: 1.6)
            pen.arrowHead(at: p(7, 11), angle: .pi, size: 5.5, width: 1.6)
        case .redo:
            pen.curve([p(23, 11), p(13, 11), p(6.5, 15), p(7.5, 21), p(15, 24)], jitter: 0.4, width: 1.6)
            pen.arrowHead(at: p(23, 11), angle: 0, size: 5.5, width: 1.6)
        case .search:
            pen.loop(center: p(11, 11), rx: 6.5, ry: 6.5, turns: 1.05, width: 1.6)
            pen.line(16, 16, 22, 22, width: 1.8, roughness: 0.4)
        case .folder:
            pen.poly([p(3, 8), p(10, 8), p(12, 5), p(23, 5), p(23, 21), p(3, 21)], closed: true, width: 1.4, roughness: 0.4)
            pen.line(3, 10, 23, 10, width: 1, roughness: 0.3)
        case .page, .pdf:
            pen.poly([p(6, 4), p(17, 4), p(21, 8), p(21, 23), p(6, 23)], closed: true, width: 1.3, roughness: 0.4)
            pen.line(17, 4, 17, 8, width: 1, roughness: 0.2)
            pen.line(17, 8, 21, 8, width: 1, roughness: 0.2)
            pen.line(9, 13, 17, 13, width: 0.9, roughness: 0.2)
            pen.line(9, 17, 15, 17, width: 0.9, roughness: 0.2)
        case .canvas:
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (4, 4, 10, 4), (16, 4, 22, 4), (22, 4, 22, 10), (22, 16, 22, 22),
                (22, 22, 16, 22), (10, 22, 4, 22), (4, 22, 4, 16), (4, 10, 4, 4),
            ]
            for (a, b, c, d) in corners { pen.line(a, b, c, d, width: 1.3, roughness: 0.3) }
            pen.line(9, 15, 17, 11, width: 1.1, roughness: 0.3)
        case .plus:
            pen.line(13, 5, 13, 21, width: 1.6, roughness: 0.4)
            pen.line(5, 13, 21, 13, width: 1.6, roughness: 0.4)
        case .recenter:
            pen.loop(center: p(15, 15), rx: 7.5, ry: 7.5, turns: 1.05, width: 1.5)
            pen.line(15, 3, 15, 9, width: 1.3, roughness: 0.3)
            pen.line(15, 21, 15, 27, width: 1.3, roughness: 0.3)
            pen.line(3, 15, 9, 15, width: 1.3, roughness: 0.3)
            pen.line(21, 15, 27, 15, width: 1.3, roughness: 0.3)
            pen.loop(center: p(15, 15), rx: 1.2, ry: 1.2, turns: 2, width: 1.6)
        case .dogEar:
            pen.poly([p(5, 4), p(16, 4), p(22, 10), p(22, 23), p(5, 23)], closed: true, width: 1.3, roughness: 0.4)
            pen.poly([p(16, 4), p(16, 10), p(22, 10)], closed: false, width: 1.2, roughness: 0.3)
        case .dial:
            pen.loop(center: p(13, 13), rx: 9, ry: 9, turns: 1.08, width: 1.4)
            pen.line(13, 13, 17, 7, width: 1.5, roughness: 0.3)
            for k in 0..<5 {
                let a = CGFloat.pi * (0.8 + CGFloat(k) * 0.35)
                pen.line(13 + cos(a) * 11.5, 13 + sin(a) * 11.5, 13 + cos(a) * 13.5, 13 + sin(a) * 13.5,
                         width: 1, roughness: 0.1)
            }
        case .share:
            pen.poly([p(11, 12), p(7, 12), p(7, 26), p(23, 26), p(23, 12), p(19, 12)], closed: false, width: 1.4, roughness: 0.4)
            pen.line(15, 19, 15, 4, width: 1.5, roughness: 0.4)
            pen.arrowHead(at: p(15, 4), angle: -.pi / 2, size: 5, width: 1.5)
        case .trash:
            pen.line(6, 9, 24, 9, width: 1.5, roughness: 0.4)
            pen.poly([p(12, 9), p(12.5, 5.5), p(17.5, 5.5), p(18, 9)], closed: false, width: 1.2, roughness: 0.3)
            pen.poly([p(8, 9), p(10, 26), p(20, 26), p(22, 9)], closed: false, width: 1.5, roughness: 0.4)
            pen.line(13, 13, 13.5, 22, width: 1, roughness: 0.3)
            pen.line(17, 13, 16.5, 22, width: 1, roughness: 0.3)
        case .more:
            for x: CGFloat in [7, 15, 23] { pen.loop(center: p(x, 15), rx: 1.6, ry: 1.6, turns: 2.2, width: 1.8) }
        case .back:
            pen.line(18, 11, 4, 11, width: 1.5, roughness: 0.4)
            pen.arrowHead(at: p(4, 11), angle: .pi, size: 6, width: 1.5)
        case .settings:
            // Three slider rails, each knob set somewhere else along its line.
            for (y, knob): (CGFloat, CGFloat) in [(7, 17), (13, 8), (19, 14)] {
                pen.line(4, y, 22, y, width: 1.2, roughness: 0.4)
                pen.loop(center: p(knob, y), rx: 2.4, ry: 2.4, turns: 1.6, width: 1.5)
            }
        case .importPage:
            // A page with an arrow dropping into it: bringing a PDF in, not a PDF already here.
            pen.poly([p(5, 9), p(5, 23), p(21, 23), p(21, 9)], closed: false, width: 1.3, roughness: 0.4)
            pen.line(9, 9, 5, 9, width: 1.3, roughness: 0.3)
            pen.line(17, 9, 21, 9, width: 1.3, roughness: 0.3)
            pen.line(13, 3, 13, 17, width: 1.5, roughness: 0.3)
            pen.arrowHead(at: p(13, 17), angle: .pi / 2, size: 4.6, width: 1.5)
        case .newFolder:
            // The section folder with a plus on it: making one, beside the folders that already exist.
            pen.poly([p(3, 8), p(10, 8), p(12, 5), p(23, 5), p(23, 21), p(3, 21)], closed: true, width: 1.4, roughness: 0.4)
            pen.line(13, 10.5, 13, 18.5, width: 1.4, roughness: 0.3)
            pen.line(9, 14.5, 17, 14.5, width: 1.4, roughness: 0.3)
        case .picture:
            // A framed snapshot: hills and a sun, the way a photo is drawn in a margin.
            pen.poly([p(3, 5), p(23, 5), p(23, 21), p(3, 21)], closed: true, width: 1.4, roughness: 0.4)
            pen.poly([p(5, 19), p(10, 12), p(13.5, 15.5), p(16.5, 12.5), p(21, 19)], closed: false, width: 1.1, roughness: 0.3)
            pen.loop(center: p(17.5, 9), rx: 1.7, ry: 1.7, turns: 1.6, width: 1.1)
        case .sync:
            // Two arrows chasing each other round a circle: one over the top, one back underneath.
            for (from, to) in [(CGFloat(198), CGFloat(332)), (CGFloat(18), CGFloat(152))] {
                let arc = (0...8).map { k -> CGPoint in
                    let a = (from + (to - from) * CGFloat(k) / 8) * .pi / 180
                    return p(13 + 8 * cos(a), 13 + 8 * sin(a))
                }
                pen.curve(arc, jitter: 0.4, width: 1.5)
                // Pointing along the circle where the arc ends, clockwise.
                let end = to * .pi / 180
                pen.arrowHead(at: arc[arc.count - 1], angle: end + .pi / 2, size: 4.6, width: 1.5)
            }
        }
    }
}

/// A hand-drawn icon `size` points square, meant to sit centred in a 44 pt button.
struct GraphiteIcon: View {
    var name: GraphiteIconName
    var size: CGFloat
    var ink: GraphiteInk
    /// Colour of the pencil's scribbled dot or the highlighter's swipe.
    var accent: GraphiteInk?
    var seed: String
    @Environment(\.graphiteWobble) private var wobble

    init(_ name: GraphiteIconName, size: CGFloat = 30, ink: GraphiteInk = .graphite, accent: GraphiteInk? = nil,
         seed: String = "") {
        self.name = name
        self.size = size
        self.ink = ink
        self.accent = accent
        self.seed = seed
    }

    private static let bleed: CGFloat = 6

    var body: some View {
        let name = name, size = size, ink = ink, accent = accent, seed = seed, wobble = wobble
        Canvas { context, _ in
            let scale = size / name.viewBox
            context.translateBy(x: Self.bleed, y: Self.bleed)
            context.scaleBy(x: scale, y: scale)
            context.drawSketch(GraphiteIcons.passes(for: name, wobble: wobble, accent: accent, seed: seed), ink: ink)
        }
        .frame(width: size + 2 * Self.bleed, height: size + 2 * Self.bleed)
        .padding(-Self.bleed)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
