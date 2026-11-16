import OSLog
import SwiftUI

// The quick menu a user summons by drawing a bar (or circling "menu"); every pick goes through the session's undo history.
struct InkMenuView: View {
    @ObservedObject var tools: InkToolState
    let currentPaper: PaperStyle?
    let showsNewPage: Bool
    let onAction: (InkGestureSemanticAction) -> Void
    let onMore: () -> Void
    var onGuide: () -> Void = {}
    // Two columns beside an island docked on a side edge, two rows otherwise.
    var vertical = false

    // Ten 44 pt items, two dividers and the padding; placement uses it to keep the menu clear of the rail.
    static let size = CGSize(width: 480, height: 120)
    // Fine pen first; 3.5 is the default.
    private static let widths: [CGFloat] = [2, 3.5, 6, 12]
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "ink-menu")
    private static let glyphSize: CGFloat = 28

    var body: some View {
        let sections = vertical ? AnyLayout(HStackLayout(alignment: .top, spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
        let line = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        return sections {
            line {
                tool(.pen, icon: .pencil, label: "Pen")
                tool(.marker, icon: .highlighter, label: "Highlighter")
                tool(.eraser, icon: .eraser, label: "Eraser")
                divider(0)
                ForEach(InkNamedColor.palette, id: \.self) { color in
                    item(label: color.title, id: "color-\(color.key)", selected: tools.inkColor == color && tools.tool != .eraser) {
                        PencilSwatch(color: color.uiColor, seed: "menu-ink-\(color.key)", diameter: 22)
                    } action: {
                        onAction(.color(color))
                    }
                }
                divider(1)
                ForEach(Self.widths, id: \.self) { width in
                    item(label: "\(inkWidthLabel(width)) point", id: "width-\(width)", selected: tools.penWidth == Double(width)) {
                        // Drawn in the current ink, so the stroke previews the line.
                        PencilWidthStroke(color: tools.color, weight: PencilWidthStroke.weight(for: width), seed: "menu-width-\(width)")
                            .frame(width: 28, height: 22)
                    } action: {
                        onAction(.width(width))
                    }
                }
            }
            line {
                ForEach(PaperStyle.allCases) { paper in
                    item(label: "\(paper.title) paper", id: "paper-\(paper.rawValue)", selected: currentPaper == paper) {
                        ChromeGlyph(.paper(paper), size: Self.glyphSize, seed: "menu-paper-\(paper.rawValue)")
                    } action: {
                        onAction(.paper(Self.gesturePaper(paper)))
                    }
                }
                divider(2)
                // Undo and redo live on the rail, always in reach; Paste shows only when there's ink to paste.
                if UIPasteboard.general.contains(pasteboardTypes: [InkGestureSession.inkPasteboardType]) {
                    item(label: "Paste", id: "paste", selected: false) {
                        ChromeGlyph(.paste, size: Self.glyphSize, seed: "menu-paste")
                    } action: { onAction(.paste) }
                }
                if showsNewPage {
                    item(label: "New page", id: "new-page", selected: false) {
                        ChromeGlyph(.newPage, size: Self.glyphSize, seed: "menu-new-page")
                    } action: { onAction(.newPage) }
                }
                divider(3)
                item(label: "Gestures", id: "help", selected: false) {
                    ChromeGlyph(.help, size: Self.glyphSize, seed: "menu-help")
                } action: { onGuide() }
                item(label: "More settings", id: "more", selected: false) {
                    GraphiteIcon(.more, size: 26, seed: "menu-more")
                } action: { onMore() }
            }
        }
        .padding(8)
        .etchFloatingCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ink-menu")
    }

    private func divider(_ index: Int) -> some View {
        SketchLine(from: vertical ? .leading : .top, to: vertical ? .trailing : .bottom,
                   seed: "menu-divider-\(index)", lineWidth: 1, ink: .faint, roughness: 0.4)
            .frame(width: vertical ? 24 : 6, height: vertical ? 6 : 24)
            .padding(vertical ? .vertical : .horizontal, 3)
            .accessibilityHidden(true)
    }

    private func tool(_ tool: InkGestureTool, icon: GraphiteIconName, label: String) -> some View {
        let kind: DrawingToolKind = switch tool {
        case .pen: .pen
        case .eraser: .eraser
        case .marker: .highlighter
        }
        return item(label: label, id: "tool-\(kind.rawValue)", selected: tools.tool == kind) {
            GraphiteIcon(icon, size: Self.glyphSize, seed: "menu-tool-\(kind.rawValue)")
        } action: {
            onAction(.tool(tool))
        }
    }

    private func item<Content: View>(
        label: String,
        id: String,
        selected: Bool,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        let tapped = {
            Self.logger.debug("Ink menu pick: \(label, privacy: .public) (was selected: \(selected))")
            action()
        }
        return Button(action: tapped) {
            content()
                // The menu may be laid out right to left for lefties; its glyphs keep their own direction.
                .environment(\.layoutDirection, .leftToRight)
                .frame(width: 44, height: 44)
                // The chosen option is circled in blue pencil, as the switcher circles the open notebook.
                .overlay {
                    GraphiteCircleMark(isDrawn: selected, seed: "menu-chosen-\(id)", lineWidth: 1.7)
                        .padding(-1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        // Icons only; holding one names it. The Pencil that drew the menu's bar can pick from it too.
        .namedOnHold(label, action: tapped)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func gesturePaper(_ paper: PaperStyle) -> InkGesturePaper {
        switch paper {
        case .blank: .blank
        case .ruled: .ruled
        case .grid: .grid
        case .dotted: .dotted
        }
    }
}

// MARK: - Pencil swatches in any ink

extension GraphicsContext {
    /// Strokes passes in a flat colour, then knocks the graphite grain out of them so any ink reads as coloured pencil.
    func drawColoredPencil(_ passes: [SketchPass], color: Color, size: CGSize) {
        drawLayer { layer in
            for pass in passes where pass.points.count > 1 {
                var context = layer
                context.opacity *= pass.opacity
                context.stroke(pass.path, with: .color(color),
                               style: StrokeStyle(lineWidth: pass.width, lineCap: .round, lineJoin: .round))
            }
            var grain = layer
            grain.blendMode = .destinationIn
            grain.fill(Path(CGRect(origin: .zero, size: size)), with: GraphiteInk.graphite.shading)
        }
    }
}

/// A hollow pencil circle scribbled full in its ink: the menu's colours, the fan's inks, the fill choices.
struct PencilSwatch: View {
    var color: UIColor
    var seed: String
    var diameter: CGFloat
    /// How dense the scribble is; fills preview at ShapeFill.opacity.
    var fillOpacity: Double = 0.85

    var body: some View {
        let color = Color(uiColor: color), seed = seed, diameter = diameter, fillOpacity = fillOpacity
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.drawColoredPencil(Self.passes(center: center, radius: diameter / 2, seed: seed, fillOpacity: fillOpacity),
                                      color: color, size: size)
        }
        .frame(width: diameter + 8, height: diameter + 8)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func passes(center: CGPoint, radius r: CGFloat, seed: String, fillOpacity: Double) -> [SketchPass] {
        var rng = SketchRNG(seed)
        // Back-and-forth hatching across the disc at a slant, one continuous scribble kept just inside the rim.
        let step = max(2.2, r / 4.2)
        let slant = -CGFloat.pi / 4 + rng.jitter(0.15)
        let ux = cos(slant), uy = sin(slant), vx = -uy, vy = ux
        var zig: [CGPoint] = []
        var offset = -r + step * 0.6
        var flip = false
        while offset < r - step * 0.4 {
            let half = (max(0, (r * 0.86) * (r * 0.86) - offset * offset)).squareRoot()
            let a = CGPoint(x: center.x + vx * offset - ux * half, y: center.y + vy * offset - uy * half)
            let b = CGPoint(x: center.x + vx * offset + ux * half, y: center.y + vy * offset + uy * half)
            zig += flip ? [b, a] : [a, b]
            flip.toggle()
            offset += step
        }
        let fill = GraphiteSketch.curve(zig, jitter: 0.5, wobble: 1, rng: &rng)
        let rim = GraphiteSketch.loop(center: center, rx: r, ry: r, wobble: 1.2, turns: 1.12, rng: &rng)
        return [
            SketchPass(points: fill, width: max(1.6, r / 5), opacity: fillOpacity),
            SketchPass(points: rim, width: 1.6, opacity: 0.95),
        ]
    }
}

/// A short pencil stroke whose weight is the pen width it picks.
struct PencilWidthStroke: View {
    var color: UIColor
    var weight: CGFloat
    var seed: String

    /// Pen widths 2 to 12 pt as visible stroke weights that still fit a 44 pt button.
    static func weight(for width: CGFloat) -> CGFloat { min(9, 1.2 + width * 0.62) }

    var body: some View {
        let color = Color(uiColor: color), weight = weight, seed = seed
        Canvas { context, size in
            var rng = SketchRNG(seed)
            let inset = weight / 2 + 2
            let a = CGPoint(x: inset, y: size.height * 0.68), b = CGPoint(x: size.width - inset, y: size.height * 0.32)
            let points = GraphiteSketch.lineCurve(from: a, to: b, wobble: 0.6, rng: &rng)
            context.drawColoredPencil([SketchPass(points: points, width: weight, opacity: 0.95)], color: color, size: size)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Glyphs the icon kit lacks

/// Chrome glyphs drawn in the island icons' hand: a 30-unit box, 3x line wobble, weights 1.25x capped at 2.2.
struct ChromeGlyph: View {
    enum Kind: Sendable {
        case paper(PaperStyle), newPage, help, paste, copy, duplicate, capture
    }

    var kind: Kind
    var size: CGFloat
    var ink: GraphiteInk = .graphite
    var seed: String

    init(_ kind: Kind, size: CGFloat = 28, ink: GraphiteInk = .graphite, seed: String) {
        self.kind = kind
        self.size = size
        self.ink = ink
        self.seed = seed
    }

    var body: some View {
        let kind = kind
        GraphiteSketchView(seed: "glyph:" + seed, ink: ink, lineBoost: GraphiteIcons.lineBoost) { pen, size in
            let k = size.width / 30
            Self.draw(kind, pen: &pen, k: k)
        }
        .frame(width: size, height: size)
    }

    // swiftlint:disable:next function_body_length
    private static func draw(_ kind: Kind, pen: inout SketchPen, k: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        func w(_ width: CGFloat) -> CGFloat { min(2.2, width * 1.25) * k }
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ width: CGFloat, _ r: CGFloat) {
            pen.line(p(x1, y1), p(x2, y2), width: w(width), roughness: r)
        }
        func sheet(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ width: CGFloat = 1.4) {
            pen.poly([p(x0, y0), p(x1, y0), p(x1, y1), p(x0, y1)], closed: true, width: w(width), roughness: 0.4)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 0.7) {
            pen.loop(center: p(x, y), rx: r * k, ry: r * k, turns: 2, width: w(1.3))
        }

        switch kind {
        case let .paper(style):
            sheet(8, 5, 22, 25)
            switch style {
            case .blank:
                break
            case .ruled:
                for y: CGFloat in [10.5, 14.5, 18.5] { line(10.5, y, 19.5, y, 0.9, 0.2) }
            case .grid:
                for x: CGFloat in [12.7, 17.3] { line(x, 6.5, x, 23.5, 0.8, 0.15) }
                for y: CGFloat in [10, 15, 20] { line(9.5, y, 20.5, y, 0.8, 0.15) }
            case .dotted:
                for y: CGFloat in [9.5, 13.5, 17.5, 21.5] {
                    for x: CGFloat in [11.5, 15, 18.5] { dot(x, y, 0.55) }
                }
            }
        case .newPage:
            pen.poly([p(7, 4), p(18, 4), p(23, 9), p(23, 26), p(7, 26)], closed: true, width: w(1.4), roughness: 0.4)
            pen.poly([p(18, 4), p(18, 9), p(23, 9)], closed: false, width: w(1), roughness: 0.2)
            line(15, 12, 15, 21, 1.5, 0.3)
            line(10.5, 16.5, 19.5, 16.5, 1.5, 0.3)
        case .help:
            pen.curve([p(9.5, 10.5), p(11.5, 6.5), p(15.5, 5), p(19.5, 7), p(20, 11), p(16.5, 14), p(15, 17), p(15, 19.5)],
                      jitter: 0.4 * k, width: w(1.6))
            dot(15, 24.5, 1.1)
        case .paste:
            pen.poly([p(11, 6.5), p(7, 6.5), p(7, 27), p(23, 27), p(23, 6.5), p(19, 6.5)], closed: false, width: w(1.4), roughness: 0.4)
            pen.poly([p(11, 8.5), p(11, 4), p(19, 4), p(19, 8.5)], closed: true, width: w(1.2), roughness: 0.3)
            line(10.5, 14, 19.5, 14, 0.9, 0.2)
            line(10.5, 18, 19.5, 18, 0.9, 0.2)
            line(10.5, 22, 16.5, 22, 0.9, 0.2)
        case .copy:
            pen.poly([p(11, 8.5), p(11, 4), p(24, 4), p(24, 20), p(20, 20)], closed: false, width: w(1.2), roughness: 0.4)
            sheet(6, 9, 19, 26)
            line(9, 15, 16, 15, 0.9, 0.2)
            line(9, 19, 14, 19, 0.9, 0.2)
        case .duplicate:
            pen.poly([p(10, 9), p(10, 4.5), p(25, 4.5), p(25, 19.5), p(21, 19.5)], closed: false, width: w(1.2), roughness: 0.4)
            sheet(5, 10, 20, 25)
            line(12.5, 13.5, 12.5, 21.5, 1.4, 0.3)
            line(8.5, 17.5, 16.5, 17.5, 1.4, 0.3)
        case .capture:
            sheet(3, 6, 23, 21)
            pen.poly([p(5, 19), p(10, 12.5), p(13.5, 16), p(16.5, 13), p(21, 19)], closed: false, width: w(1.1), roughness: 0.3)
            pen.loop(center: p(17.5, 9.8), rx: 1.6 * k, ry: 1.6 * k, turns: 1.6, width: w(1.1))
            line(25.5, 20.5, 25.5, 28.5, 1.5, 0.3)
            line(21.5, 24.5, 29.5, 24.5, 1.5, 0.3)
        }
    }
}
