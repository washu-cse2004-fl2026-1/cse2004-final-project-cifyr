import PencilKit
import SwiftUI

enum DrawingToolKind: String, CaseIterable, Identifiable {
    case pen
    case highlighter
    case eraser
    case lasso

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .eraser: "eraser"
        case .lasso: "lasso"
        }
    }

    var title: String { rawValue.capitalized }
}

struct DrawingToolConfiguration: Equatable {
    // Fountain pen ink thins and swells with speed and angle, so writing reads as real ink rather than a marker line.
    static var penInk: PKInkingTool.InkType { .fountainPen }

    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
}

@MainActor
final class InkToolState: ObservableObject {
    static let palette: [UIColor] = InkNamedColor.palette.map(\.uiColor)
    static let colorNames = InkNamedColor.palette.map(\.title)

    @Published var tool: DrawingToolKind = .pen
    @Published var previousTool: DrawingToolKind = .pen
    @Published var inkColor: InkNamedColor {
        didSet {
            if oldValue != inkColor { previousInkColor = oldValue }
            defaults.set(inkColor.key, forKey: "inkColor")
            if let index = InkNamedColor.palette.firstIndex(of: inkColor) { defaults.set(index, forKey: "favoriteColorIndex") }
        }
    }
    // The ink before the current one, for "|||" (back to the last color).
    private(set) var previousInkColor: InkNamedColor?
    @Published var penWidth: Double {
        didSet { defaults.set(penWidth, forKey: "penWidth") }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let paletteIndex = (defaults.object(forKey: "favoriteColorIndex") as? Int) ?? 0
        inkColor = defaults.string(forKey: "inkColor").flatMap(InkColorCatalog.color(named:))
            ?? InkNamedColor.palette[paletteIndex % InkNamedColor.palette.count]
        penWidth = (defaults.object(forKey: "penWidth") as? Double) ?? 7
    }

    // -1 when the ink is a named color outside the three-color palette.
    var colorIndex: Int {
        get { InkNamedColor.palette.firstIndex(of: inkColor) ?? -1 }
        set { inkColor = InkNamedColor.palette[max(0, newValue) % InkNamedColor.palette.count] }
    }

    var color: UIColor { inkColor.uiColor }
    var colorName: String { inkColor.title }
}
