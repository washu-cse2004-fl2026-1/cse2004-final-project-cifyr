import SwiftUI

// Pressing the island's pen button and sliding fans these inks out toward the page; letting go on one picks it.
struct IslandInkFan: Equatable {
    static let inks: [InkNamedColor] = [.black, .blue, .red] + ["forest green"].compactMap(InkColorCatalog.color(named:))
    static let radius: CGFloat = 86
    static let swatch: CGFloat = 42
    static let spacing = Double.pi / 5.5
    // Letting go this close to the button picks nothing, so a hold that changes its mind can just let go.
    static let deadZone: CGFloat = 38

    let center: CGPoint
    let angles: [Double]
    var highlighted: Int?

    // The fan opens toward the middle of `area`, so it stays on screen wherever the island is docked.
    init(center: CGPoint, area: CGRect, count: Int = Self.inks.count) {
        self.center = center
        let dx = area.midX - center.x, dy = area.midY - center.y
        let facing = (dx == 0 && dy == 0) ? 0 : atan2(dy, dx)
        let first = facing - Self.spacing * Double(count - 1) / 2
        angles = (0..<count).map { first + Self.spacing * Double($0) }
    }

    func position(of index: Int) -> CGPoint {
        CGPoint(x: center.x + Self.radius * cos(angles[index]), y: center.y + Self.radius * sin(angles[index]))
    }

    // The ink whose slice of the fan the finger is in; nothing near the button or off either end of the fan.
    func index(at point: CGPoint) -> Int? {
        let dx = point.x - center.x, dy = point.y - center.y
        guard hypot(dx, dy) >= Self.deadZone else { return nil }
        let angle = atan2(dy, dx)
        let nearest = angles.indices.min { Self.gap(angles[$0], angle) < Self.gap(angles[$1], angle) }
        guard let nearest, Self.gap(angles[nearest], angle) <= Self.spacing * 0.75 else { return nil }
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
            ForEach(IslandInkFan.inks.indices, id: \.self) { index in
                let ink = IslandInkFan.inks[index]
                let lit = fan.highlighted == index
                // A scrap of paper with the ink scribbled on it; the ink in use is circled in blue pencil.
                PencilSwatch(color: ink.uiColor, seed: "fan-\(ink.key)", diameter: IslandInkFan.swatch - 16)
                    .frame(width: IslandInkFan.swatch, height: IslandInkFan.swatch)
                    .background(GraphitePalette.sheet, in: Circle())
                    .overlay { SketchCircle(seed: "fan-edge-\(ink.key)", lineWidth: lit ? 1.6 : 1.3, ink: lit ? .graphite : .graphiteSoft) }
                    .graphiteCircled(ink == current, seed: "fan-current-\(ink.key)", lineWidth: 1.7)
                    .scaleEffect(lit ? 1.3 : 1)
                    .position(shown ? fan.position(of: index) : fan.center)
                    .opacity(shown ? 1 : 0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ink.title)
                    .accessibilityIdentifier("ink-fan-\(ink.key)")
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.14), value: fan.highlighted)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { shown = true }
        }
    }
}
