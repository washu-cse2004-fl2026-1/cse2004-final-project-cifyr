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
    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
}

@MainActor
final class InkToolState: ObservableObject {
    static let palette: [UIColor] = [
        UIColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1),
        UIColor(red: 0.76, green: 0.18, blue: 0.16, alpha: 1),
        UIColor(red: 0.12, green: 0.33, blue: 0.72, alpha: 1)
    ]
    static let colorNames = ["Black", "Red", "Blue"]

    @Published var tool: DrawingToolKind = .pen
    @Published var previousTool: DrawingToolKind = .pen
    @Published var colorIndex: Int {
        didSet { defaults.set(colorIndex, forKey: "favoriteColorIndex") }
    }
    @Published var penWidth: Double {
        didSet { defaults.set(penWidth, forKey: "penWidth") }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        colorIndex = (defaults.object(forKey: "favoriteColorIndex") as? Int) ?? 0
        penWidth = (defaults.object(forKey: "penWidth") as? Double) ?? 7
    }

    var color: UIColor { Self.palette[colorIndex % Self.palette.count] }
    var colorName: String { Self.colorNames[colorIndex % Self.colorNames.count] }
}
