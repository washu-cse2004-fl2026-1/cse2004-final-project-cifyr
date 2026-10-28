import PencilKit
import SwiftUI

struct PencilCanvasView: UIViewRepresentable {
    let page: NotePage
    let assetURL: URL?
    let drawing: PKDrawing
    let configuration: DrawingToolConfiguration
    let handle: CanvasHandle
    let onDrawingChanged: (PKDrawing) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> OndaCanvasContainerView {
        let container = OndaCanvasContainerView()
        let canvas = container.canvasView
        canvas.drawing = drawing
        canvas.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        canvas.alwaysBounceVertical = true
        canvas.alwaysBounceHorizontal = true
        canvas.bouncesZoom = true
        canvas.maximumZoomScale = 4.5
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        container.pageSize = page.size.cgSize
        container.paperView.paper = page.paper
        container.paperView.asset = page.backgroundAsset
        container.paperView.assetURL = assetURL
        updateTool(on: canvas)
        handle.canvasView = canvas
        canvas.delegate = context.coordinator
        return container
    }

    func updateUIView(_ container: OndaCanvasContainerView, context: Context) {
        context.coordinator.parent = self
        let canvas = container.canvasView
        if canvas.drawing != drawing {
            context.coordinator.isApplyingDrawing = true
            canvas.drawing = drawing
            context.coordinator.isApplyingDrawing = false
        }
        canvas.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        container.pageSize = page.size.cgSize
        container.paperView.paper = page.paper
        container.paperView.asset = page.backgroundAsset
        container.paperView.assetURL = assetURL
        updateTool(on: canvas)
        handle.canvasView = canvas
    }

    private func updateTool(on canvas: PKCanvasView) {
        switch configuration.kind {
        case .pen:
            canvas.tool = PKInkingTool(.pen, color: configuration.color, width: configuration.width)
        case .highlighter:
            canvas.tool = PKInkingTool(.marker, color: configuration.color.withAlphaComponent(0.45), width: configuration.width * 3.5)
        case .eraser:
            canvas.tool = PKEraserTool(.vector)
        case .lasso:
            canvas.tool = PKLassoTool()
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PencilCanvasView
        var isApplyingDrawing = false

        init(_ parent: PencilCanvasView) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isApplyingDrawing else { return }
            parent.onDrawingChanged(canvasView.drawing)
            parent.handle.objectWillChange.send()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView.superview as? OndaCanvasContainerView)?.syncBackgroundFromCanvas()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView.superview as? OndaCanvasContainerView)?.syncBackgroundFromCanvas()
        }
    }
}

final class OndaCanvasContainerView: UIView {
    let canvasView = PKCanvasView()
    private let backgroundScrollView = UIScrollView()
    let paperView = PaperBackgroundView()
    var pageSize: CGSize = .zero {
        didSet {
            guard oldValue != pageSize else { return }
            canvasView.contentSize = pageSize
            backgroundScrollView.contentSize = pageSize
            paperView.frame = CGRect(origin: .zero, size: pageSize)
            initialZoomApplied = false
            setNeedsLayout()
        }
    }
    private var initialZoomApplied = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(OndaTheme.shell)
        backgroundScrollView.isUserInteractionEnabled = false
        backgroundScrollView.showsVerticalScrollIndicator = false
        backgroundScrollView.showsHorizontalScrollIndicator = false
        backgroundScrollView.delegate = self
        backgroundScrollView.addSubview(paperView)
        addSubview(backgroundScrollView)
        addSubview(canvasView)
        paperView.layer.shadowColor = UIColor.black.cgColor
        paperView.layer.shadowOpacity = 0.13
        paperView.layer.shadowRadius = 18
        paperView.layer.shadowOffset = CGSize(width: 0, height: 7)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundScrollView.frame = bounds
        canvasView.frame = bounds
        guard !initialZoomApplied, bounds.width > 0, bounds.height > 0, pageSize.width > 0 else { return }
        let horizontal = max((bounds.width - 72) / pageSize.width, 0.1)
        let vertical = max((bounds.height - 92) / pageSize.height, 0.1)
        let minimumZoom = min(horizontal, vertical)
        let inset = UIEdgeInsets(top: 44, left: 36, bottom: 44, right: 36)
        canvasView.minimumZoomScale = minimumZoom
        canvasView.maximumZoomScale = 4.5
        canvasView.contentInset = inset
        canvasView.zoomScale = minimumZoom
        backgroundScrollView.minimumZoomScale = minimumZoom
        backgroundScrollView.maximumZoomScale = 4.5
        backgroundScrollView.contentInset = inset
        backgroundScrollView.zoomScale = minimumZoom
        syncBackgroundFromCanvas()
        initialZoomApplied = true
    }

    func syncBackgroundFromCanvas() {
        guard backgroundScrollView.zoomScale != canvasView.zoomScale ||
                backgroundScrollView.contentOffset != canvasView.contentOffset else { return }
        backgroundScrollView.zoomScale = canvasView.zoomScale
        backgroundScrollView.contentOffset = canvasView.contentOffset
    }
}

extension OndaCanvasContainerView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paperView }
}
