import PencilKit
import SwiftUI

// Bumped as the page scrolls or zooms, for the overlay that pins proposals, selections and the menu to the ink.
@MainActor
final class NotebookCanvasViewport: ObservableObject {
    @Published private(set) var revision: UInt64 = 0
    // Whether the overlay shows anything pinned to the page. With nothing showing it re-renders for nothing, every
    // scroll frame; whatever appears next reads the live positions when it renders.
    var isWatched: () -> Bool = { true }

    func changed() {
        guard isWatched() else { return }
        revision &+= 1
    }
}

@MainActor
final class NotebookCanvasController: ObservableObject {
    weak var containerView: PagedNotebookCanvasContainerView?
    let viewport = NotebookCanvasViewport()

    var zoomScale: CGFloat { containerView?.zoomScale ?? 1 }
    var hasInkInFlight: Bool { containerView?.hasInkInFlight ?? false }
    var viewportSize: CGSize { containerView?.bounds.size ?? .zero }
    func scrollToPage(id: UUID, animated: Bool = true) {
        containerView?.scrollToPage(id: id, animated: animated)
    }

    func viewRect(for pageRect: CGRect, on pageID: UUID) -> CGRect? {
        containerView?.viewRect(for: pageRect, on: pageID)
    }

    func viewPaths(for pagePaths: [[CGPoint]], on pageID: UUID) -> [[CGPoint]] {
        containerView?.viewPaths(for: pagePaths, on: pageID) ?? []
    }

    func pagePoint(for viewPoint: CGPoint, pageID: UUID) -> CGPoint? {
        containerView?.pagePoint(for: viewPoint, on: pageID)
    }

    // The page under a point of another page, and where that point falls on it; nil off every page.
    func page(under point: CGPoint, of pageID: UUID) -> (pageID: UUID, point: CGPoint)? {
        containerView?.page(under: point, of: pageID)
    }

    func visibleRect(on pageID: UUID) -> CGRect? {
        containerView?.visibleRect(on: pageID)
    }

    func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        containerView?.applyDrawing(drawing, to: pageID)
    }

    func dissolveInk(_ strokes: [PKStroke], on pageID: UUID) {
        containerView?.dissolveInk(strokes, on: pageID)
    }

    func liftInk(_ strokes: [PKStroke], images: [UUID: CGRect], on pageID: UUID) {
        containerView?.liftInk(strokes, images: images, on: pageID)
    }

    func moveLiftedInk(_ transform: CGAffineTransform) {
        containerView?.moveLiftedInk(transform)
    }

    func dropLiftedInk() {
        containerView?.dropLiftedInk()
    }

    func recenter() {
        containerView?.recenter()
    }

    #if DEBUG
    func runAutoScroll() { containerView?.runAutoScroll() }
    #endif
}

struct PagedNotebookCanvasView: UIViewRepresentable {
    let pages: [NotebookCanvasPage]
    let mode: NotebookCanvasMode
    let configuration: DrawingToolConfiguration
    let controller: NotebookCanvasController
    var onDrawingChanged: (UUID, PKDrawing) -> Void
    var onStrokeCommitted: (UUID, PKDrawing, PKDrawing, TimeInterval) -> Void = { _, _, _, _ in }
    var onShapePlaced: (UUID, String) -> Void = { _, _ in }
    var onShapeHandleBegan: (UUID, CGPoint, CGFloat) -> Bool = { _, _, _ in false }
    var onShapeHandleMoved: (CGPoint) -> Void = { _ in }
    var onShapeHandleEnded: (Bool) -> Void = { _ in }
    var onRequestNextPage: (UUID) -> Void
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }
    var onEraserTap: (TimeInterval, TimeInterval, CGPoint, InkGestureSession.EraserTapPage?) -> Void = { _, _, _, _ in }
    var history: CanvasHistoryActions = CanvasHistoryActions()
    var onEdgeSwipe: () -> Void = {}
    var onPencilActivity: (Bool) -> Void = { _ in }
    var selectionContains: (CGPoint) -> Bool = { _ in false }
    var onSelectionDrag: (CGPoint, SelectionDragPhase) -> Void = { _, _ in }
    var onSelectionPinch: (SelectionPinch, SelectionDragPhase) -> Void = { _, _ in }
    var onLivePoints: ((UUID, [CGPoint], Bool) -> Void)?

    func makeUIView(context: Context) -> PagedNotebookCanvasContainerView {
        let view = PagedNotebookCanvasContainerView()
        view.onDrawingChanged = onDrawingChanged
        view.onStrokeCommitted = onStrokeCommitted
        view.onShapePlaced = onShapePlaced
        view.onShapeHandleBegan = onShapeHandleBegan
        view.onShapeHandleMoved = onShapeHandleMoved
        view.onShapeHandleEnded = onShapeHandleEnded
        view.onRequestNextPage = onRequestNextPage
        view.onActivePageChanged = onActivePageChanged
        view.onPencilAction = onPencilAction
        view.onFingerTap = onFingerTap
        view.onEraserTap = onEraserTap
        view.history = history
        view.onEdgeSwipe = onEdgeSwipe
        view.onPencilActivity = onPencilActivity
        view.selectionContains = selectionContains
        view.onSelectionDrag = onSelectionDrag
        view.onSelectionPinch = onSelectionPinch
        view.onLivePoints = onLivePoints
        view.onViewportChanged = { [weak controller] in controller?.viewport.changed() }
        view.update(pages: pages, mode: mode, configuration: configuration)
        controller.containerView = view
        return view
    }

    func updateUIView(_ view: PagedNotebookCanvasContainerView, context: Context) {
        view.onDrawingChanged = onDrawingChanged
        view.onStrokeCommitted = onStrokeCommitted
        view.onShapePlaced = onShapePlaced
        view.onShapeHandleBegan = onShapeHandleBegan
        view.onShapeHandleMoved = onShapeHandleMoved
        view.onShapeHandleEnded = onShapeHandleEnded
        view.onRequestNextPage = onRequestNextPage
        view.onActivePageChanged = onActivePageChanged
        view.onPencilAction = onPencilAction
        view.onFingerTap = onFingerTap
        view.onEraserTap = onEraserTap
        view.history = history
        view.onEdgeSwipe = onEdgeSwipe
        view.onPencilActivity = onPencilActivity
        view.selectionContains = selectionContains
        view.onSelectionDrag = onSelectionDrag
        view.onSelectionPinch = onSelectionPinch
        view.onLivePoints = onLivePoints
        view.update(pages: pages, mode: mode, configuration: configuration)
        controller.containerView = view
    }
}

struct CanvasHistoryActions {
    var undo: () -> Void = {}
    var redo: () -> Void = {}
    var canUndo: () -> Bool = { false }
    var canRedo: () -> Bool = { false }
}
