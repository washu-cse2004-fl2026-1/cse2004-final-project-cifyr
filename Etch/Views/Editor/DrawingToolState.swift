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
    weak var containerView: EtchCanvasContainerView?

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

    func viewPoint(for drawingBounds: CGRect) -> CGPoint? {
        guard let containerView else { return nil }
        let point = CGPoint(x: drawingBounds.midX, y: drawingBounds.maxY)
        return containerView.convert(point, from: containerView.paperView)
    }
}

struct DrawingToolConfiguration: Equatable {
    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
}
