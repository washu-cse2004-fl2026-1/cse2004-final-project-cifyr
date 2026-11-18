import SwiftUI

// Port of the Etch Graphite prototype's pencil generator (design-lab/2026-11-16/b-graphite/index.html:
// lineD, loopD, curveD, catmull, pline, ppoly, arrowHead). Every element carries a string seed so its wobble
// is identical on every redraw.

/// SplitMix64. String seeds go through 64-bit FNV-1a, so "island:stack" always draws the same stack.
struct SketchRNG: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }
    init(_ seed: String) { state = SketchRNG.fnv1a(seed) }

    static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(UInt64(1) << 53) }

    /// Uniform in [-amount, amount).
    mutating func jitter(_ amount: CGFloat) -> CGFloat { (unit() - 0.5) * 2 * amount }
}

/// One pencil pass: a polyline already sampled from its curves, with its own weight and darkness.
struct SketchPass: Equatable, Sendable {
    var points: [CGPoint]
    var width: CGFloat
    var opacity: Double
    /// Overrides the view's ink, e.g. the coloured scribble dot on the pencil icon.
    var ink: GraphiteInk?

    var path: Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() { path.addLine(to: point) }
        return path
    }
}

/// What to sketch inside a view's rect.
enum SketchGeometry: Sendable {
    case line(from: UnitPoint, to: UnitPoint)
    case roundedRect(cornerRadius: CGFloat)
    case capsule
    case ellipse
    /// The quick circling stroke: an open spiral that runs past its start. `squareness` < 1 squares it up.
    case loop(turns: CGFloat = 1.08, startAngle: CGFloat? = nil, squareness: CGFloat = 1)
    /// Points in unit coordinates of the rect, drawn segment by segment like the prototype's ppoly.
    case polyline([UnitPoint], closed: Bool)
    /// Any path in the view's local coordinates.
    case path(SendablePath)
}

/// CGPath is immutable but not annotated Sendable in every SDK.
struct SendablePath: @unchecked Sendable {
    let cgPath: CGPath
    init(_ cgPath: CGPath) { self.cgPath = cgPath }
}

enum GraphiteSketch {
    static let samplesPerCurve = 12

    // MARK: Lines

    /// One pass of a straight-ish line: bowed, jittered ends, slight overshoot (prototype `lineD`).
    static func lineCurve(from a: CGPoint, to b: CGPoint, wobble: CGFloat, rng: inout SketchRNG) -> [CGPoint] {
        let len = max(hypot(b.x - a.x, b.y - a.y), 1)
        let dx = (b.x - a.x) / len, dy = (b.y - a.y) / len
        let nx = -dy, ny = dx
        let off = (min(len * 0.03, 2.4) + 0.25) * wobble
        let os = min(len * 0.025, 4) * min(wobble, 1.5)
        let start = CGPoint(x: a.x - dx * os * rng.unit() + rng.jitter(off * 0.6),
                            y: a.y - dy * os * rng.unit() + rng.jitter(off * 0.6))
        let end = CGPoint(x: b.x + dx * os * rng.unit() + rng.jitter(off * 0.6),
                          y: b.y + dy * os * rng.unit() + rng.jitter(off * 0.6))
        let bow = len * 0.011 * wobble * rng.jitter(1)
        let c1 = CGPoint(x: a.x + (b.x - a.x) * 0.3 + nx * (bow + rng.jitter(off)),
                         y: a.y + (b.y - a.y) * 0.3 + ny * (bow + rng.jitter(off)))
        let c2 = CGPoint(x: a.x + (b.x - a.x) * 0.7 + nx * (bow + rng.jitter(off)),
                         y: a.y + (b.y - a.y) * 0.7 + ny * (bow + rng.jitter(off)))
        return sampleCubic(start, c1, c2, end, includeStart: true)
    }

    /// Farthest any point of `lineCurve` can sit from the ideal segment. The cubic stays inside the hull of its
    /// four points, so the bound is the worst displacement of an end (overshoot + jitter) or a control (bow + jitter).
    static func lineBound(length: CGFloat, wobble: CGFloat) -> CGFloat {
        let len = max(length, 1)
        let off = (min(len * 0.03, 2.4) + 0.25) * wobble
        let os = min(len * 0.025, 4) * min(wobble, 1.5)
        return max(os + off * 0.6 * 2.0.squareRoot(), len * 0.011 * wobble + off) + 0.001
    }

    /// Two passes, the second lighter: how a designer goes over a line twice (prototype `pline`).
    static func line(from a: CGPoint, to b: CGPoint, width: CGFloat, wobble: CGFloat,
                     rng: inout SketchRNG) -> [SketchPass] {
        var passes = [SketchPass(points: lineCurve(from: a, to: b, wobble: wobble, rng: &rng), width: width, opacity: 0.95)]
        if wobble > 0.05 {
            passes.append(SketchPass(points: lineCurve(from: a, to: b, wobble: wobble * 0.8, rng: &rng),
                                     width: width * 0.7, opacity: 0.45))
        }
        return passes
    }

    /// Segment by segment, each a double-pass line (prototype `ppoly`).
    static func polygon(_ points: [CGPoint], closed: Bool, width: CGFloat, wobble: CGFloat,
                        rng: inout SketchRNG) -> [SketchPass] {
        guard points.count > 1 else { return [] }
        let count = closed ? points.count : points.count - 1
        return (0..<count).flatMap { i in
            line(from: points[i], to: points[(i + 1) % points.count], width: width, wobble: wobble, rng: &rng)
        }
    }

    // MARK: Curves

    /// Catmull-Rom through the points, as cubic segments sampled into a polyline (prototype `catmull`).
    static func catmullRom(_ points: [CGPoint], closed: Bool = false) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var out: [CGPoint] = [points[0]]
        for i in 0..<(points.count - 1) {
            let p0 = i > 0 ? points[i - 1] : points[i]
            let p1 = points[i], p2 = points[i + 1]
            let p3 = i + 2 < points.count ? points[i + 2] : p2
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            out += sampleCubic(p1, c1, c2, p2, includeStart: false)
        }
        if closed, let first = points.first { out.append(first) }
        return out
    }

    /// Jitter every point by up to `jitter * wobble` on each axis, then spline through them (prototype `curveD`).
    static func curve(_ points: [CGPoint], jitter: CGFloat, wobble: CGFloat, closed: Bool = false,
                      rng: inout SketchRNG) -> [CGPoint] {
        let amount = jitter * wobble
        let moved = points.map { CGPoint(x: $0.x + rng.jitter(amount), y: $0.y + rng.jitter(amount)) }
        return catmullRom(moved, closed: closed)
    }

    /// A quick circling stroke that overlaps its start, like circling a word (prototype `loopD`).
    static func loop(center: CGPoint, rx: CGFloat, ry: CGFloat, wobble: CGFloat, turns: CGFloat = 1.1,
                     startAngle: CGFloat? = nil, squareness: CGFloat = 1, rng: inout SketchRNG) -> [CGPoint] {
        let n = max(22, Int(((rx + ry) / 5).rounded()))
        let a0 = startAngle ?? (-2.2 + rng.jitter(0.5))
        let ph1 = rng.unit() * 6, ph2 = rng.unit() * 6
        let tilt = rng.jitter(0.03) * (wobble + 0.3)
        let points = (0...n).map { i -> CGPoint in
            let t = CGFloat(i) / CGFloat(n)
            let a = a0 + t * turns * .pi * 2
            let w = 1 + wobble * (0.035 * sin(2 * a + ph1) + 0.02 * sin(3 * a + ph2)) + (t - 0.5) * 0.035 * (wobble + 0.2)
            let ca = cos(a), sa = sin(a)
            // An exponent below 1 squares the loop up, so a long row is circled without the line cutting its ends.
            let x = (ca < 0 ? -1 : 1) * pow(abs(ca), squareness) * rx * w
            let y = (sa < 0 ? -1 : 1) * pow(abs(sa), squareness) * ry * w
            return CGPoint(x: center.x + x * cos(tilt) - y * sin(tilt), y: center.y + x * sin(tilt) + y * cos(tilt))
        }
        return catmullRom(points)
    }

    // MARK: Closed outlines

    /// Jitter used for outline points (the prototype's island border uses curveD(pts, r, .9)).
    static let outlineJitter: CGFloat = 0.9
    static let outlineOverlap = 3

    /// A closed outline the way the island border is drawn: one pass around plus a short overlap past the start,
    /// and a fainter second pass over part of it.
    static func outline(perimeter ideal: [CGPoint], width: CGFloat, wobble: CGFloat,
                        rng: inout SketchRNG) -> [SketchPass] {
        guard ideal.count > 2 else { return [] }
        let n = ideal.count
        let around = (0...(n + outlineOverlap)).map { ideal[$0 % n] }
        var passes = [SketchPass(points: curve(around, jitter: outlineJitter, wobble: wobble, rng: &rng),
                                 width: width, opacity: 0.95)]
        if wobble > 0.05 {
            let second = Array(around[2..<min(around.count, 2 + n / 2)])
            passes.append(SketchPass(points: curve(second, jitter: 1.4, wobble: wobble, rng: &rng),
                                     width: width * 0.6, opacity: 0.45))
        }
        return passes
    }

    /// Farthest an outline pass strays from its ideal perimeter: per-axis jitter plus a little spline overshoot.
    static func outlineBound(wobble: CGFloat, jitter: CGFloat = 1.4) -> CGFloat {
        jitter * wobble * 2.0.squareRoot() * 1.25 + 0.5
    }

    static func outlineSampleCount(perimeter: CGFloat) -> Int { max(16, Int((perimeter / 12.5).rounded())) }

    /// Evenly spaced points around a rounded rect, clockwise from the top-left end of the top edge.
    static func roundedRectPerimeter(_ rect: CGRect, cornerRadius: CGFloat) -> [CGPoint] {
        let r = max(0, min(cornerRadius, rect.width / 2, rect.height / 2))
        let top = rect.width - 2 * r, side = rect.height - 2 * r, arc = CGFloat.pi / 2 * r
        let total = 2 * top + 2 * side + 4 * arc
        guard total > 0 else { return [] }
        let n = outlineSampleCount(perimeter: total)
        return (0..<n).map { i in
            var s = CGFloat(i) / CGFloat(n) * total
            func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat) -> CGPoint {
                let a = start + (r > 0 ? s / r : 0)
                return CGPoint(x: cx + cos(a) * r, y: cy + sin(a) * r)
            }
            if s < top { return CGPoint(x: rect.minX + r + s, y: rect.minY) }
            s -= top
            if s < arc { return corner(rect.maxX - r, rect.minY + r, -.pi / 2) }
            s -= arc
            if s < side { return CGPoint(x: rect.maxX, y: rect.minY + r + s) }
            s -= side
            if s < arc { return corner(rect.maxX - r, rect.maxY - r, 0) }
            s -= arc
            if s < top { return CGPoint(x: rect.maxX - r - s, y: rect.maxY) }
            s -= top
            if s < arc { return corner(rect.minX + r, rect.maxY - r, .pi / 2) }
            s -= arc
            if s < side { return CGPoint(x: rect.minX, y: rect.maxY - r - s) }
            s -= side
            return corner(rect.minX + r, rect.minY + r, .pi)
        }
    }

    static func ellipsePerimeter(_ rect: CGRect) -> [CGPoint] {
        let rx = rect.width / 2, ry = rect.height / 2
        // Ramanujan's approximation is plenty for choosing a sample count.
        let total = CGFloat.pi * (3 * (rx + ry) - ((3 * rx + ry) * (rx + 3 * ry)).squareRoot())
        let n = outlineSampleCount(perimeter: total)
        return (0..<n).map { i in
            let a = -CGFloat.pi * 0.75 + CGFloat(i) / CGFloat(n) * 2 * .pi
            return CGPoint(x: rect.midX + cos(a) * rx, y: rect.midY + sin(a) * ry)
        }
    }

    // MARK: Arbitrary paths

    /// Flattens a path into polylines, one per subpath, resampled every `spacing` points.
    static func flatten(_ path: CGPath, spacing: CGFloat = 8) -> [(points: [CGPoint], closed: Bool)] {
        var result: [(points: [CGPoint], closed: Bool)] = []
        var current: [CGPoint] = []
        var last = CGPoint.zero
        func finish(closed: Bool) {
            if current.count > 1 { result.append((resample(current, spacing: spacing, closed: closed), closed)) }
            current = []
        }
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                finish(closed: false)
                last = e.points[0]; current = [last]
            case .addLineToPoint:
                last = e.points[0]; current.append(last)
            case .addQuadCurveToPoint:
                let c = e.points[0], p = e.points[1]
                let c1 = CGPoint(x: last.x + 2 / 3 * (c.x - last.x), y: last.y + 2 / 3 * (c.y - last.y))
                let c2 = CGPoint(x: p.x + 2 / 3 * (c.x - p.x), y: p.y + 2 / 3 * (c.y - p.y))
                current += sampleCubic(last, c1, c2, p, includeStart: false); last = p
            case .addCurveToPoint:
                let p = e.points[2]
                current += sampleCubic(last, e.points[0], e.points[1], p, includeStart: false); last = p
            case .closeSubpath:
                finish(closed: true)
            @unknown default:
                break
            }
        }
        finish(closed: false)
        return result
    }

    /// Hand-traces each subpath: jittered spline, closed ones overlapping their start, plus a faint second pass.
    static func trace(_ path: CGPath, width: CGFloat, wobble: CGFloat, rng: inout SketchRNG) -> [SketchPass] {
        flatten(path).flatMap { sub -> [SketchPass] in
            if sub.closed { return outline(perimeter: sub.points, width: width, wobble: wobble, rng: &rng) }
            var passes = [SketchPass(points: curve(sub.points, jitter: outlineJitter, wobble: wobble, rng: &rng),
                                     width: width, opacity: 0.95)]
            if wobble > 0.05 {
                passes.append(SketchPass(points: curve(sub.points, jitter: 1.4, wobble: wobble, rng: &rng),
                                         width: width * 0.6, opacity: 0.45))
            }
            return passes
        }
    }

    // MARK: Geometry in a rect

    static func passes(for geometry: SketchGeometry, in rect: CGRect, seed: String, width: CGFloat,
                       wobble: CGFloat) -> [SketchPass] {
        var rng = SketchRNG(seed)
        func at(_ u: UnitPoint) -> CGPoint { CGPoint(x: rect.minX + u.x * rect.width, y: rect.minY + u.y * rect.height) }
        switch geometry {
        case let .line(from, to):
            return line(from: at(from), to: at(to), width: width, wobble: wobble, rng: &rng)
        case let .roundedRect(cornerRadius):
            return outline(perimeter: roundedRectPerimeter(rect, cornerRadius: cornerRadius), width: width,
                           wobble: wobble, rng: &rng)
        case .capsule:
            return outline(perimeter: roundedRectPerimeter(rect, cornerRadius: min(rect.width, rect.height) / 2),
                           width: width, wobble: wobble, rng: &rng)
        case .ellipse:
            return outline(perimeter: ellipsePerimeter(rect), width: width, wobble: wobble, rng: &rng)
        case let .loop(turns, startAngle, squareness):
            let points = loop(center: CGPoint(x: rect.midX, y: rect.midY), rx: rect.width / 2, ry: rect.height / 2,
                              wobble: wobble, turns: turns, startAngle: startAngle, squareness: squareness, rng: &rng)
            return [SketchPass(points: points, width: width, opacity: 0.95)]
        case let .polyline(points, closed):
            return polygon(points.map(at), closed: closed, width: width, wobble: wobble, rng: &rng)
        case let .path(path):
            return trace(path.cgPath, width: width, wobble: wobble, rng: &rng)
        }
    }

    // MARK: Helpers

    static func sampleCubic(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint,
                            includeStart: Bool, samples: Int = samplesPerCurve) -> [CGPoint] {
        ((includeStart ? 0 : 1)...samples).map { i in
            let t = CGFloat(i) / CGFloat(samples), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p1.x, y: a * p0.y + b * c1.y + c * c2.y + d * p1.y)
        }
    }

    static func resample(_ points: [CGPoint], spacing: CGFloat, closed: Bool) -> [CGPoint] {
        var ring = points
        if closed, let first = ring.first, let last = ring.last, hypot(first.x - last.x, first.y - last.y) > 0.01 {
            ring.append(first)
        }
        var out: [CGPoint] = [ring[0]]
        var carried: CGFloat = 0
        for i in 1..<ring.count {
            let a = ring[i - 1], b = ring[i]
            let seg = hypot(b.x - a.x, b.y - a.y)
            guard seg > 0 else { continue }
            var d = spacing - carried
            while d <= seg {
                let t = d / seg
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                d += spacing
            }
            carried = seg - (d - spacing)
        }
        // A closed ring ends where it began; the outline adds its own overlap instead of a duplicate point.
        if closed {
            if let first = out.first, let last = out.last, out.count > 2, hypot(first.x - last.x, first.y - last.y) < spacing * 0.5 {
                out.removeLast()
            }
        } else if let last = ring.last, out.last != last {
            out.append(last)
        }
        return out
    }

    /// Shortest distance from `p` to the segment a-b.
    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

// MARK: - Pen

/// Accumulates passes in one seeded hand. Icons, the sheet and any custom chrome draw through this.
struct SketchPen {
    var rng: SketchRNG
    /// Wobble for straight lines; icons boost it because small marks need more relative jitter to read as drawn.
    var lineWobble: CGFloat
    var loopWobble: CGFloat
    var curveWobble: CGFloat
    private(set) var passes: [SketchPass] = []

    init(seed: String, wobble: CGFloat = 1, lineBoost: CGFloat = 1) {
        rng = SketchRNG(seed)
        lineWobble = wobble * lineBoost
        loopWobble = wobble * min(lineBoost, 1.6)
        curveWobble = wobble
    }

    mutating func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat = 1.5, roughness k: CGFloat = 1) {
        passes += GraphiteSketch.line(from: a, to: b, width: width, wobble: lineWobble * k, rng: &rng)
    }

    mutating func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, width: CGFloat = 1.5,
                       roughness k: CGFloat = 1) {
        line(CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2), width: width, roughness: k)
    }

    mutating func poly(_ points: [CGPoint], closed: Bool, width: CGFloat = 1.5, roughness k: CGFloat = 1) {
        passes += GraphiteSketch.polygon(points, closed: closed, width: width, wobble: lineWobble * k, rng: &rng)
    }

    mutating func curve(_ points: [CGPoint], jitter: CGFloat = 1, width: CGFloat = 1.5, opacity: Double = 0.95,
                        ink: GraphiteInk? = nil) {
        let sketched = GraphiteSketch.curve(points, jitter: jitter, wobble: curveWobble, rng: &rng)
        passes.append(SketchPass(points: sketched, width: width, opacity: opacity, ink: ink))
    }

    mutating func loop(center: CGPoint, rx: CGFloat, ry: CGFloat, turns: CGFloat = 1.1, startAngle: CGFloat? = nil,
                       squareness: CGFloat = 1, width: CGFloat = 1.5, opacity: Double = 0.95, ink: GraphiteInk? = nil) {
        let sketched = GraphiteSketch.loop(center: center, rx: rx, ry: ry, wobble: loopWobble, turns: turns,
                                      startAngle: startAngle, squareness: squareness, rng: &rng)
        passes.append(SketchPass(points: sketched, width: width, opacity: opacity, ink: ink))
    }

    /// Single straight stroke with no second pass, for torn edges and fold creases.
    mutating func raw(_ points: [CGPoint], width: CGFloat, opacity: Double, ink: GraphiteInk? = nil) {
        passes.append(SketchPass(points: points, width: width, opacity: opacity, ink: ink))
    }

    mutating func arrowHead(at tip: CGPoint, angle: CGFloat, size: CGFloat, width: CGFloat = 1.5) {
        for s: CGFloat in [-1, 1] {
            let a = angle + .pi - s * 0.45
            let end = CGPoint(x: tip.x + cos(a) * size, y: tip.y + sin(a) * size)
            let sketched = GraphiteSketch.lineCurve(from: tip, to: end, wobble: lineWobble * 0.5, rng: &rng)
            passes.append(SketchPass(points: sketched, width: width, opacity: 0.95))
        }
    }
}

// MARK: - Views

extension EnvironmentValues {
    /// The prototype's wobble dial (0 to 2.5, default 1). Every sketched view reads it.
    @Entry var graphiteWobble: CGFloat = 1
}

extension GraphicsContext {
    /// Strokes passes with the grained pencil texture, each at its own weight and darkness.
    func drawSketch(_ passes: [SketchPass], ink: GraphiteInk, scale: CGFloat = 1) {
        for pass in passes where pass.points.count > 1 {
            var context = self
            context.opacity *= pass.opacity
            context.stroke(pass.path, with: (pass.ink ?? ink).shading,
                           style: StrokeStyle(lineWidth: pass.width * scale, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A Canvas that sketches one geometry into its frame. Overshoot draws past the frame, never clipped.
struct GraphiteStroke: View {
    var geometry: SketchGeometry
    var seed: String
    var lineWidth: CGFloat = 1.5
    var ink: GraphiteInk = .graphite
    /// Multiplies the environment wobble, like the prototype's per-line `k`.
    var roughness: CGFloat = 1
    @Environment(\.graphiteWobble) private var wobble

    init(_ geometry: SketchGeometry, seed: String, lineWidth: CGFloat = 1.5, ink: GraphiteInk = .graphite,
         roughness: CGFloat = 1) {
        self.geometry = geometry
        self.seed = seed
        self.lineWidth = lineWidth
        self.ink = ink
        self.roughness = roughness
    }

    private static let bleed: CGFloat = 10

    var body: some View {
        let geometry = geometry, seed = seed, lineWidth = lineWidth, ink = ink, wobble = wobble * roughness
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: Self.bleed, dy: Self.bleed)
            guard rect.width > 0 || rect.height > 0 else { return }
            let passes = GraphiteSketch.passes(for: geometry, in: rect, seed: seed, width: lineWidth, wobble: wobble)
            context.drawSketch(passes, ink: ink)
        }
        .padding(-Self.bleed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Free-form sketching in one seeded hand: `GraphiteSketchView(seed: "pull") { pen, size in pen.line(...) }`.
struct GraphiteSketchView: View {
    var seed: String
    var ink: GraphiteInk = .graphite
    var lineBoost: CGFloat = 1
    var draw: @Sendable (inout SketchPen, CGSize) -> Void
    @Environment(\.graphiteWobble) private var wobble

    init(seed: String, ink: GraphiteInk = .graphite, lineBoost: CGFloat = 1,
         draw: @escaping @Sendable (inout SketchPen, CGSize) -> Void) {
        self.seed = seed
        self.ink = ink
        self.lineBoost = lineBoost
        self.draw = draw
    }

    private static let bleed: CGFloat = 10

    var body: some View {
        let seed = seed, ink = ink, lineBoost = lineBoost, wobble = wobble, draw = draw
        Canvas { context, size in
            var pen = SketchPen(seed: seed, wobble: wobble, lineBoost: lineBoost)
            draw(&pen, CGSize(width: size.width - 2 * Self.bleed, height: size.height - 2 * Self.bleed))
            context.translateBy(x: Self.bleed, y: Self.bleed)
            context.drawSketch(pen.passes, ink: ink)
        }
        .padding(-Self.bleed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SketchRoundedRect: View {
    var cornerRadius: CGFloat
    var seed: String
    var lineWidth: CGFloat = 1.5
    var ink: GraphiteInk = .graphite

    var body: some View {
        GraphiteStroke(.roundedRect(cornerRadius: cornerRadius), seed: seed, lineWidth: lineWidth, ink: ink)
    }
}

struct SketchCapsule: View {
    var seed: String
    var lineWidth: CGFloat = 1.8
    var ink: GraphiteInk = .graphite

    var body: some View { GraphiteStroke(.capsule, seed: seed, lineWidth: lineWidth, ink: ink) }
}

struct SketchCircle: View {
    var seed: String
    var lineWidth: CGFloat = 1.5
    var ink: GraphiteInk = .graphite

    var body: some View { GraphiteStroke(.ellipse, seed: seed, lineWidth: lineWidth, ink: ink) }
}

struct SketchLine: View {
    var from: UnitPoint = .leading
    var to: UnitPoint = .trailing
    var seed: String
    var lineWidth: CGFloat = 1.2
    var ink: GraphiteInk = .graphite
    var roughness: CGFloat = 0.5

    var body: some View {
        GraphiteStroke(.line(from: from, to: to), seed: seed, lineWidth: lineWidth, ink: ink, roughness: roughness)
    }
}

extension View {
    /// A pencil border around the view, drawn on its frame.
    func graphiteOutline(seed: String, cornerRadius: CGFloat = 12, lineWidth: CGFloat = 1.5,
                         ink: GraphiteInk = .graphite) -> some View {
        overlay { SketchRoundedRect(cornerRadius: cornerRadius, seed: seed, lineWidth: lineWidth, ink: ink) }
    }

    /// A pencil underline a few points below the view, slightly short and rising, like the title underline.
    func graphiteUnderline(seed: String, lineWidth: CGFloat = 1.2, offset: CGFloat = 4,
                           ink: GraphiteInk = .graphite) -> some View {
        overlay(alignment: .bottom) {
            SketchLine(from: UnitPoint(x: 0.004, y: 0.5), to: UnitPoint(x: 0.96, y: 0.375), seed: seed,
                       lineWidth: lineWidth, ink: ink)
                .frame(height: 8)
                .offset(y: offset + 4)
        }
    }
}
