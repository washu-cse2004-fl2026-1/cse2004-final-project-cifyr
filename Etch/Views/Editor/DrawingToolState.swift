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

    var graphiteIcon: GraphiteIconName {
        switch self {
        case .pen, .lasso: .pencil
        case .highlighter: .highlighter
        case .eraser: .eraser
        }
    }
}

// Controls used while writing go on the other side, under the free hand.
enum WritingHand: String, CaseIterable, Identifiable {
    case left
    case right

    static let storageKey = "writingHand"
    var id: String { rawValue }
    var title: String { self == .left ? "Left hand" : "Right hand" }
}

struct DrawingToolConfiguration: Equatable {
    // A fine pressure-sensitive pen: the fountain pen swelled too thick to write small with.
    static var penInk: PKInkingTool.InkType { .pen }
    static let defaultPenWidth: Double = 3.5

    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
    // A notebook shared to view: the canvas takes no ink.
    var readOnly = false
}

@MainActor
final class InkToolState: ObservableObject {
    @Published var tool: DrawingToolKind = .pen {
        didSet { if tool != oldValue { EventLog.shared.record("tool.change", ["tool": tool.rawValue, "from": oldValue.rawValue]) } }
    }
    @Published var previousTool: DrawingToolKind = .pen
    @Published var inkColor: InkNamedColor {
        didSet {
            if inkColor != oldValue { EventLog.shared.record("tool.color", ["color": inkColor.key, "from": oldValue.key]) }
            defaults.set(inkColor.key, forKey: "inkColor")
            if let index = InkNamedColor.palette.firstIndex(of: inkColor) { defaults.set(index, forKey: "favoriteColorIndex") }
            rememberRecent(inkColor)
        }
    }
    // Inks outside the fixed few (picked or written color names), newest first. The menu's + wears the newest, and
    // holding it offers them all.
    @Published private(set) var recentColors: [InkNamedColor]
    @Published var penWidth: Double {
        didSet {
            defaults.set(penWidth, forKey: "penWidth")
            if penWidth != oldValue { EventLog.shared.record("tool.width", ["width": penWidth, "from": oldValue]) }
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let paletteIndex = (defaults.object(forKey: "favoriteColorIndex") as? Int) ?? 0
        inkColor = defaults.string(forKey: "inkColor").flatMap(InkColorCatalog.color(named:))
            ?? InkNamedColor.palette[paletteIndex % InkNamedColor.palette.count]
        recentColors = (defaults.stringArray(forKey: Self.recentColorsKey) ?? [])
            .compactMap(InkColorCatalog.color(named:))
            .reversed()
            .reduce(into: []) { list, color in list = Self.recents(adding: color, to: list) }
        var width = (defaults.object(forKey: "penWidth") as? Double) ?? DrawingToolConfiguration.defaultPenWidth
        // 7 was the old default; anyone still on it never chose it, so they get the finer pen too.
        if !defaults.bool(forKey: Self.finePenMigrationKey) {
            if width == 7 { width = DrawingToolConfiguration.defaultPenWidth }
            defaults.set(true, forKey: Self.finePenMigrationKey)
        }
        penWidth = width
    }

    static let finePenMigrationKey = "penWidthFinePenMigrated"
    static let recentColorsKey = "recentInkColors"
    // Asked for on the iPad: holding the menu's + shows the three most recent.
    static let recentLimit = 3

    private func rememberRecent(_ color: InkNamedColor) {
        guard !InkNamedColor.palette.contains(color), recentColors.first != color else { return }
        recentColors = Self.recents(adding: color, to: recentColors)
        defaults.set(recentColors.map(\.key), forKey: Self.recentColorsKey)
    }

    static func recents(adding color: InkNamedColor, to list: [InkNamedColor]) -> [InkNamedColor] {
        Array(([color] + list.filter { $0.key != color.key }).prefix(recentLimit))
    }

    // Remembers the tool it leaves, so the Pencil's "switch to previous" and the eraser toggle come back to it.
    // Never an undo step: undo after a quick switch should take back ink, not flip the tool.
    func switchTool(to newTool: DrawingToolKind) {
        guard newTool != tool else { return }
        previousTool = tool
        tool = newTool
    }

    // -1 when the ink is a named color outside the three-color palette.
    var colorIndex: Int {
        get { InkNamedColor.palette.firstIndex(of: inkColor) ?? -1 }
        set { inkColor = InkNamedColor.palette[max(0, newValue) % InkNamedColor.palette.count] }
    }

    // One step along black, red, blue: "||" goes forward and "|||" back. A named color outside the three
    // counts as sitting just before black, so forward lands on black and back on blue.
    func cycledColor(by step: Int) -> InkNamedColor {
        let palette = InkNamedColor.palette
        let base = colorIndex >= 0 ? colorIndex : (step > 0 ? -1 : 0)
        return palette[((base + step) % palette.count + palette.count) % palette.count]
    }

    var color: UIColor { inkColor.uiColor }
    var colorName: String { inkColor.title }
}
