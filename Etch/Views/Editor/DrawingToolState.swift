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
    var onDrawingApplied: ((PKDrawing) -> Void)?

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

    func viewRect(for drawingBounds: CGRect) -> CGRect? {
        guard let containerView else { return nil }
        return containerView.convert(drawingBounds, from: containerView.paperView)
    }

    func applyDrawing(_ drawing: PKDrawing, actionName: String) {
        guard let canvasView, canvasView.drawing != drawing else { return }
        let previousDrawing = canvasView.drawing
        canvasView.undoManager?.registerUndo(withTarget: self) { target in
            target.applyDrawing(previousDrawing, actionName: actionName)
        }
        canvasView.undoManager?.setActionName(actionName)
        canvasView.drawing = drawing
        onDrawingApplied?(drawing)
        objectWillChange.send()
    }
}

struct DrawingToolConfiguration: Equatable {
    var kind: DrawingToolKind
    var color: UIColor
    var width: CGFloat
    var fingerDrawing: Bool
}
