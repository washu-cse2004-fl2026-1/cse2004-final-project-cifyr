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

@MainActor
final class CanvasHandle: ObservableObject {
    weak var canvasView: PKCanvasView?

    var canUndo: Bool { canvasView?.undoManager?.canUndo == true }
    var canRedo: Bool { canvasView?.undoManager?.canRedo == true }

    func undo() {
        canvasView?.undoManager?.undo()
        objectWillChange.send()
    }

    func redo() {
        canvasView?.undoManager?.redo()
        objectWillChange.send()
    }

    func resetZoom() {
        guard let canvasView else { return }
        canvasView.setZoomScale(canvasView.minimumZoomScale, animated: true)
    }
}

struct DrawingToolConfiguration: Equatable {
    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
}

