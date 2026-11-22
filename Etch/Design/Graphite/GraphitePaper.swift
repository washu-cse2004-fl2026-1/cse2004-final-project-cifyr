import SwiftUI

/// Drawing-paper tooth, generated once in code. Stands in for the prototype's two feTurbulence layers: a fine
/// fractal grain (220 px tile, alpha 1.25n - 0.6) and a faint low-frequency mottling (alpha 0 to 0.05).
enum GraphitePaper {
    static let tileSize = 512
    /// The prototype's default grain dial.
    static let defaultGrain: Double = 0.4

    private struct TileBox: @unchecked Sendable { let image: CGImage? }

    private static let cached: TileBox = {
        let start = Date()
        let image = makeGrainTile(size: tileSize, seed: "paper")
        if image == nil {
            graphiteLogger.error("Paper grain tile (\(tileSize)px) failed to build; paper renders flat")
        } else {
            graphiteLogger.info("Built paper grain tile \(tileSize)px in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        }
        return TileBox(image: image)
    }()

    static var grainTile: CGImage? { cached.image }

    // Builds the paper and ink textures off the main thread at launch; the first page used to build them while it
    // opened (about 100 ms in a debug build).
    static func warmUp() {
        Task.detached(priority: .userInitiated) {
            _ = grainTile
            _ = GraphiteTexture.tile(for: .graphite)
        }
    }

    /// A UIKit colour of `base` with the tooth baked in, for backgrounds that don't scale (the desk around pages).
    static func toothedColor(_ base: UIColor, grain: Double = defaultGrain) -> UIColor {
        guard let tile = grainTile else { return base }
        let size = CGSize(width: CGFloat(tile.width) / 2, height: CGFloat(tile.height) / 2)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            base.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: tile, scale: 2, orientation: .up).draw(in: CGRect(origin: .zero, size: size), blendMode: .normal, alpha: grain)
        }
        return UIColor(patternImage: image)
    }

    static var grainPaint: AnyShapeStyle {
        guard let tile = grainTile else { return AnyShapeStyle(Color.clear) }
        return AnyShapeStyle(ImagePaint(image: Image(decorative: tile, scale: 1)))
    }

    static var grainShading: GraphicsContext.Shading? {
        guard let tile = grainTile else { return nil }
        return .tiledImage(Image(decorative: tile, scale: 1), origin: .zero,
                           sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1), scale: 1)
    }

    /// Tileable: every lattice period divides `size`, so the tile repeats without seams.
    static func makeGrainTile(size: Int, seed: String) -> CGImage? {
        var rng = SketchRNG(seed)
        let fine2 = ValueNoise(cells: size / 2, rng: &rng)
        let mottle128 = ValueNoise(cells: max(1, size / 128), rng: &rng)
        let mottle64 = ValueNoise(cells: max(1, size / 64), rng: &rng)
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let s = CGFloat(size)
        for j in 0..<size {
            for i in 0..<size {
                let u = CGFloat(i) / s, v = CGFloat(j) / s
                let n = 0.75 * rng.unit() + 0.25 * fine2.sample(u, v)
                // Scaled to match the prototype's measured tooth: paper std about 5 grey levels at the default dial.
                let fineA = max(0, min(1, 1.25 * n - 0.6)) * 0.45
                let mottleA = (0.6 * mottle128.sample(u, v) + 0.4 * mottle64.sample(u, v)) * 0.05
                // Fine grain (0.20, 0.21, 0.24) over mottling (0.30, 0.32, 0.35), premultiplied.
                let outA = fineA + mottleA * (1 - fineA)
                let p = (j * size + i) * 4
                bytes[p] = UInt8(min(255, (fineA * 51 + mottleA * 77 * (1 - fineA)).rounded()))
                bytes[p + 1] = UInt8(min(255, (fineA * 54 + mottleA * 82 * (1 - fineA)).rounded()))
                bytes[p + 2] = UInt8(min(255, (fineA * 61 + mottleA * 89 * (1 - fineA)).rounded()))
                bytes[p + 3] = UInt8(min(255, (outA * 255).rounded()))
            }
        }
        return image(fromPremultipliedRGBA: bytes, width: size, height: size)
    }

    static func image(fromPremultipliedRGBA bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Bilinear value noise on a wrapping lattice.
    private struct ValueNoise {
        let cells: Int
        let values: [CGFloat]

        init(cells: Int, rng: inout SketchRNG) {
            self.cells = cells
            values = (0..<(cells * cells)).map { _ in rng.unit() }
        }

        func sample(_ u: CGFloat, _ v: CGFloat) -> CGFloat {
            let x = u * CGFloat(cells), y = v * CGFloat(cells)
            let x0 = Int(x) % cells, y0 = Int(y) % cells
            let x1 = (x0 + 1) % cells, y1 = (y0 + 1) % cells
            let fx = x - floor(x), fy = y - floor(y)
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            let top = values[y0 * cells + x0] * (1 - sx) + values[y0 * cells + x1] * sx
            let bottom = values[y1 * cells + x0] * (1 - sx) + values[y1 * cells + x1] * sx
            return top * (1 - sy) + bottom * sy
        }
    }
}

/// Paper colour with its tooth on top.
struct GraphitePaperBackground: View {
    var color: Color = GraphitePalette.paper
    var grain: Double = GraphitePaper.defaultGrain

    var body: some View {
        ZStack {
            color
            Rectangle().fill(GraphitePaper.grainPaint).opacity(grain)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Puts the view on toothy drawing paper.
    func graphitePaper(color: Color = GraphitePalette.paper, grain: Double = GraphitePaper.defaultGrain,
                       ignoresSafeArea: Bool = true) -> some View {
        background {
            if ignoresSafeArea {
                GraphitePaperBackground(color: color, grain: grain).ignoresSafeArea()
            } else {
                GraphitePaperBackground(color: color, grain: grain)
            }
        }
    }
}

// MARK: - Torn pad sheet

/// A sheet torn from a pad and taped down: torn top edge, see-through tilted tape with torn ends, folded
/// bottom-right corner and a drawn weight line instead of a shadow (prototype `drawSheetArt`).
struct GraphiteSheet<Content: View>: View {
    var seed: String
    var tape: Bool
    var fold: Bool
    var tilt: Angle
    var padding: EdgeInsets
    @ViewBuilder var content: Content

    init(seed: String = "sheet", tape: Bool = true, fold: Bool = true, tilt: Angle = .degrees(-0.5),
         padding: EdgeInsets = EdgeInsets(top: 34, leading: 30, bottom: 18, trailing: 30),
         @ViewBuilder content: () -> Content) {
        self.seed = seed
        self.tape = tape
        self.fold = fold
        self.tilt = tilt
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background { GraphiteSheetArt(seed: seed, tape: tape, fold: fold) }
            .rotationEffect(tilt)
    }
}

struct GraphiteSheetArt: View {
    var seed: String = "sheet"
    var tape: Bool = true
    var fold: Bool = true
    var grain: Double = GraphitePaper.defaultGrain
    @Environment(\.graphiteWobble) private var wobble

    /// Room for the tape above the sheet and the weight lines beside it.
    private static let bleed: CGFloat = 30
    static let foldSize: CGFloat = 34
    static let tornEdgeInset: CGFloat = 8

    var body: some View {
        let seed = seed, tape = tape, fold = fold, grain = grain, wobble = wobble
        Canvas { context, size in
            context.translateBy(x: Self.bleed, y: Self.bleed)
            Self.draw(in: context, size: CGSize(width: size.width - 2 * Self.bleed, height: size.height - 2 * Self.bleed),
                      seed: seed, tape: tape, fold: fold, grain: grain, wobble: wobble)
        }
        .padding(-Self.bleed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func draw(in context: GraphicsContext, size: CGSize, seed: String, tape: Bool, fold: Bool,
                     grain: Double, wobble: CGFloat) {
        let w = size.width, h = size.height
        guard w > 20, h > 20 else { return }
        var pen = SketchPen(seed: seed, wobble: wobble)

        var top: [CGPoint] = []
        var x: CGFloat = 0
        while x <= w {
            let y = tornEdgeInset + pen.rng.jitter(2.4) + (pen.rng.unit() < 0.08 ? 3 : 0)
            top.append(CGPoint(x: x, y: y))
            x += 9
        }
        if let last = top.last, last.x < w { top.append(CGPoint(x: w, y: tornEdgeInset + pen.rng.jitter(2.4))) }
        let f = fold ? foldSize : 0

        var body = Path()
        body.addLines(top + [CGPoint(x: w, y: h - f), CGPoint(x: w - f, y: h), CGPoint(x: 0, y: h)])
        body.closeSubpath()
        context.fill(body, with: .color(GraphitePalette.sheet))
        if let shading = GraphitePaper.grainShading {
            var grainContext = context
            grainContext.clip(to: body)
            grainContext.opacity = grain
            grainContext.fill(Path(CGRect(origin: .zero, size: size)), with: shading)
        }

        pen.raw(top, width: 1, opacity: 0.55)
        pen.line(w, tornEdgeInset, w, h - f, width: 1.3, roughness: 0.6)
        pen.line(0, tornEdgeInset, 0, h, width: 1.3, roughness: 0.6)
        pen.line(0, h, w - f, h, width: 1.3, roughness: 0.6)
        // Drawn weight under the sheet instead of a blurred drop shadow.
        pen.line(6, h + 3, w - f - 2, h + 3, width: 1.6, roughness: 0.15)
        pen.line(w + 3, 14, w + 3, h - f - 2, width: 1.6, roughness: 0.15)

        if fold {
            // Straight edges: a folded corner never overshoots the paper.
            let a = CGPoint(x: w, y: h - f), b = CGPoint(x: w - f, y: h), c = CGPoint(x: w - f + 5, y: h - f + 5)
            var flap = Path()
            flap.addLines([a, b, c])
            flap.closeSubpath()
            context.fill(flap, with: .color(GraphitePalette.fold))
            pen.raw([a, c], width: 1.2, opacity: 0.8)
            pen.raw([c, b], width: 1.2, opacity: 0.8)
            pen.raw([a, b], width: 1.2, opacity: 0.8)
        }
        context.drawSketch(pen.passes, ink: .graphite)

        if tape {
            let tw: CGFloat = 104, th: CGFloat = 28
            var tapeContext = context
            tapeContext.translateBy(x: w / 2, y: -4)
            tapeContext.rotate(by: .degrees(-3 + pen.rng.jitter(1)))
            var left: [CGPoint] = [], right: [CGPoint] = []
            for k in 0...6 {
                let y = -th / 2 + CGFloat(k) * th / 6
                left.append(CGPoint(x: -tw / 2 + pen.rng.jitter(3.5), y: y))
                right.append(CGPoint(x: tw / 2 + pen.rng.jitter(3.5), y: y))
            }
            var strip = Path()
            strip.addLines(left.reversed() + right)
            strip.closeSubpath()
            tapeContext.fill(strip, with: .color(GraphitePalette.tape.opacity(GraphitePalette.tapeOpacity)))
            let edges = [
                SketchPass(points: [CGPoint(x: -tw / 2 + 4, y: -th / 2), CGPoint(x: tw / 2 - 4, y: -th / 2)], width: 0.9, opacity: 0.45),
                SketchPass(points: [CGPoint(x: -tw / 2 + 4, y: th / 2), CGPoint(x: tw / 2 - 4, y: th / 2)], width: 0.9, opacity: 0.45),
            ]
            tapeContext.drawSketch(edges, ink: .graphite)
        }
    }
}
