import SwiftUI

// Pressing the island's pen button and sliding fans these inks out toward the page, then, past a gap, the two tools
// not in hand; letting go on one picks it.
struct IslandInkFan: Equatable {
    enum Slot: Equatable {
        case ink(InkNamedColor)
        case tool(DrawingToolKind)
    }

    static let inks: [InkNamedColor] = [.black, .blue, .red] + ["forest green"].compactMap(InkColorCatalog.color(named:))
    // Far enough out that the ends of the fan clear the island it opens from.
    static let radius: CGFloat = 120
    static let swatch: CGFloat = 40
    static let spacing = Double.pi / 8.5
    // The extra turn between the last ink and the first tool, so colors and tools read as two groups.
    static let groupGap = spacing * 0.6
    // Letting go this close to the button picks nothing, so a hold that changes its mind can just let go.
    static let deadZone: CGFloat = 38

    // Pen, highlighter and eraser, less the one in hand. The lasso counts as the pen put down.
    static func tools(besides active: DrawingToolKind) -> [DrawingToolKind] {
        switch active {
        case .pen: [.highlighter, .eraser]
        case .highlighter: [.pen, .eraser]
        case .eraser: [.pen, .highlighter]
        case .lasso: [.pen, .eraser]
        }
    }

    static func slots(besides active: DrawingToolKind) -> [Slot] {
        inks.map(Slot.ink) + tools(besides: active).map(Slot.tool)
    }

    let center: CGPoint
    let slots: [Slot]
    let radius: CGFloat
    let spacing: Double
    let angles: [Double]
    var highlighted: Int?

    // The fan opens toward the middle of `area`. Where that would run off screen (a corner), it turns and then reaches
    // further out, keeping the swatches as far apart as they are at the usual radius.
    init(center: CGPoint, area: CGRect, activeTool: DrawingToolKind = .pen) {
        self.center = center
        slots = Self.slots(besides: activeTool)
        let dx = area.midX - center.x, dy = area.midY - center.y
        let facing = (dx == 0 && dy == 0) ? 0 : atan2(dy, dx)
        let inkCount = Self.inks.count, count = slots.count
        let chord = 2 * Self.radius * sin(Self.spacing / 2)
        let bounds = area.insetBy(dx: Self.swatch / 2, dy: Self.swatch / 2)

        func layout(radius: CGFloat, turn: Double) -> (spacing: Double, angles: [Double]) {
            let spacing = 2 * asin(min(1, Double(chord / (2 * radius))))
            let gap = spacing * (Self.groupGap / Self.spacing)
            let span = spacing * Double(count - 1) + gap
            let first = facing + turn - span / 2
            return (spacing, (0..<count).map { first + spacing * Double($0) + ($0 >= inkCount ? gap : 0) })
        }
        func fits(_ angles: [Double], radius: CGFloat) -> Bool {
            angles.allSatisfy { bounds.contains(CGPoint(x: center.x + radius * cos($0), y: center.y + radius * sin($0))) }
        }

        // Straight on first, then turned 4 degrees at a time either way, up to 72.
        var turns: [Double] = [0]
        for step in 1...18 {
            let turn = Double(step) * Double.pi / 45
            turns += [turn, -turn]
        }
        var chosen = (radius: Self.radius, layout: layout(radius: Self.radius, turn: 0))
        search: for growth in 0...6 {
            let radius = Self.radius + CGFloat(growth) * 12
            for turn in turns {
                let candidate = layout(radius: radius, turn: turn)
                if fits(candidate.angles, radius: radius) {
                    chosen = (radius, candidate)
                    break search
                }
            }
        }
        radius = chosen.radius
        spacing = chosen.layout.spacing
        angles = chosen.layout.angles
    }

    func position(of index: Int) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angles[index]), y: center.y + radius * sin(angles[index]))
    }

    // The slot whose slice of the fan the finger is in; nothing near the button, in the gap, or off either end.
    func index(at point: CGPoint) -> Int? {
        let dx = point.x - center.x, dy = point.y - center.y
        guard hypot(dx, dy) >= Self.deadZone else { return nil }
        let angle = atan2(dy, dx)
        let nearest = angles.indices.min { Self.gap(angles[$0], angle) < Self.gap(angles[$1], angle) }
        guard let nearest, Self.gap(angles[nearest], angle) <= spacing * 0.75 else { return nil }
        return nearest
    }

    private static func gap(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 2 * .pi)
        return min(d, 2 * .pi - d)
    }
}

struct IslandInkFanView: View {
    let fan: IslandInkFan
    let current: InkNamedColor
    let reduceMotion: Bool
    @State private var shown = false

    var body: some View {
        ZStack {
            ForEach(fan.slots.indices, id: \.self) { index in
                let lit = fan.highlighted == index
                bubble(fan.slots[index], lit: lit)
                    .frame(width: IslandInkFan.swatch, height: IslandInkFan.swatch)
                    .scaleEffect(lit ? 1.3 : 1)
                    // Each scrap is sketched in from the button's side, a beat after the one before it.
                    .graphiteSketchIn(from: revealEdge(of: index), seed: "fan-reveal-\(index)", delay: Double(index) * 0.018)
                    .position(shown ? fan.position(of: index) : fan.center)
                    .animation(GraphiteMotion.motion(GraphiteMotion.quick.delay(Double(index) * 0.018), reduceMotion: reduceMotion),
                               value: shown)
            }
        }
        .animation(GraphiteMotion.motion(GraphiteMotion.quick, reduceMotion: reduceMotion), value: fan.highlighted)
        .allowsHitTesting(false)
        .onAppear { shown = true }
    }

    @ViewBuilder
    private func bubble(_ slot: IslandInkFan.Slot, lit: Bool) -> some View {
        switch slot {
        case .ink(let ink):
            // Just the ink scribbled on the page, no scrap around it (asked for on the iPad); the frame keeps the slot
            // as big to land on. The ink in use is circled in blue pencil, close around the swatch.
            PencilSwatch(color: ink.uiColor, seed: "fan-\(ink.key)", diameter: IslandInkFan.swatch - 10)
                .frame(width: IslandInkFan.swatch, height: IslandInkFan.swatch)
                .overlay {
                    GraphiteCircleMark(isDrawn: ink == current, seed: "fan-current-\(ink.key)", lineWidth: 1.8)
                        .padding(-1)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ink.title)
                .accessibilityIdentifier("ink-fan-\(ink.key)")
        case .tool(let tool):
            // The tools keep their scrap: a bare pencil glyph would be lost against the ink under it.
            GraphiteIcon(tool.graphiteIcon, size: IslandInkFan.swatch - 14, seed: "fan-tool-\(tool.rawValue)")
                .frame(width: IslandInkFan.swatch, height: IslandInkFan.swatch)
                .background(GraphitePalette.sheet, in: Circle())
                .overlay { SketchCircle(seed: "fan-edge-\(tool.rawValue)", lineWidth: lit ? 1.6 : 1.3, ink: lit ? .graphite : .graphiteSoft) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tool.title)
                .accessibilityIdentifier("ink-fan-tool-\(tool.rawValue)")
        }
    }

    private func revealEdge(of index: Int) -> Edge {
        let angle = fan.angles[index]
        if abs(cos(angle)) >= abs(sin(angle)) { return cos(angle) > 0 ? .leading : .trailing }
        return sin(angle) > 0 ? .top : .bottom
    }
}
