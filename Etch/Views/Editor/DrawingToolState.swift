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
