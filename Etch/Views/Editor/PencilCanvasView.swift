import PencilKit
import SwiftUI

struct PencilCanvasView: UIViewRepresentable {
    let page: NotePage
    let assetURL: URL?
    let drawing: PKDrawing
    let configuration: DrawingToolConfiguration
    let handle: CanvasHandle
    let onDrawingChanged: (PKDrawing) -> Void
    let onInkCommand: (InkCommandSelection) -> Void
    let onPencilAction: (UIPencilPreferredAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EtchCanvasContainerView {
        let container = EtchCanvasContainerView()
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
        handle.containerView = container
        handle.onDrawingApplied = onDrawingChanged
        canvas.delegate = context.coordinator
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = context.coordinator
        canvas.addInteraction(pencilInteraction)
        return container
    }

    func updateUIView(_ container: EtchCanvasContainerView, context: Context) {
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
        handle.containerView = container
        handle.onDrawingApplied = onDrawingChanged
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

    final class Coordinator: NSObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
        var parent: PencilCanvasView
        var isApplyingDrawing = false
        private var strokeCountAtInteractionStart = 0
        private var recognitionWorkItem: DispatchWorkItem?

        init(_ parent: PencilCanvasView) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isApplyingDrawing else { return }
            parent.onDrawingChanged(canvasView.drawing)
            parent.handle.objectWillChange.send()
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            recognitionWorkItem?.cancel()
            strokeCountAtInteractionStart = canvasView.drawing.strokes.count
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            guard parent.configuration.kind == .pen else { return }
            let startingCount = strokeCountAtInteractionStart
            let workItem = DispatchWorkItem { [weak self, weak canvasView] in
                guard let self, let canvasView else { return }
                self.recognizeInkCommand(on: canvasView, startingCount: startingCount)
            }
            recognitionWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView.superview as? EtchCanvasContainerView)?.syncBackgroundFromCanvas()
            parent.handle.objectWillChange.send()
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView.superview as? EtchCanvasContainerView)?.syncBackgroundFromCanvas()
            parent.handle.objectWillChange.send()
        }

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            parent.onPencilAction(UIPencilInteraction.preferredTapAction)
        }

        @available(iOS 17.5, *)
        func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
            parent.onPencilAction(UIPencilInteraction.preferredTapAction)
        }

        private func recognizeInkCommand(on canvasView: PKCanvasView, startingCount: Int) {
            let strokes = canvasView.drawing.strokes
            guard strokes.count == startingCount + 1, let commandStroke = strokes.last else { return }

            let points = commandStroke.path
                .interpolatedPoints(by: .distance(8))
                .map { $0.location.applying(commandStroke.transform) }
            let contentStrokes = Array(strokes.dropLast())
            guard let match = InkCircleRecognizer.match(
                points: points,
                contentBounds: contentStrokes.map(\.renderBounds)
            ) else { return }

            guard let visibleBounds = parent.handle.viewRect(for: match.bounds),
                  InkCircleRecognizer.meetsVisibleSize(visibleBounds) else { return }

            let originalDrawing = canvasView.drawing
            let updatedDrawing = PKDrawing(strokes: contentStrokes)
            isApplyingDrawing = true
            canvasView.drawing = updatedDrawing
            isApplyingDrawing = false
            parent.onInkCommand(InkCommandSelection(
                drawingBounds: match.bounds,
                strokeIndexes: match.strokeIndexes,
                commandStroke: commandStroke,
                originalDrawing: originalDrawing,
                commandlessDrawing: updatedDrawing,
                strokeEndPoint: points.last ?? CGPoint(x: match.bounds.midX, y: match.bounds.maxY)
            ))
            parent.handle.objectWillChange.send()
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
    }
}

struct InkCommandSelection {
    let drawingBounds: CGRect
    let strokeIndexes: [Int]
    let commandStroke: PKStroke
    let originalDrawing: PKDrawing
    let commandlessDrawing: PKDrawing
    let strokeEndPoint: CGPoint
}

struct InkCircleMatch: Equatable {
    let bounds: CGRect
    let strokeIndexes: [Int]
}

enum InkCircleRecognizer {
    static func meetsVisibleSize(_ bounds: CGRect, minimumDimension: CGFloat = 96) -> Bool {
        min(bounds.width, bounds.height) >= minimumDimension
    }

    static func match(points: [CGPoint], contentBounds: [CGRect]) -> InkCircleMatch? {
        guard points.count >= 12 else { return nil }
        let bounds = points.reduce(into: CGRect.null) { $0 = $0.union(CGRect(origin: $1, size: .zero)) }
        let minimumDimension = min(bounds.width, bounds.height)
        let maximumDimension = max(bounds.width, bounds.height)
        guard minimumDimension >= 72, maximumDimension / minimumDimension <= 1.65 else { return nil }

        guard let first = points.first, let last = points.last,
              first.distance(to: last) <= minimumDimension * 0.24 else { return nil }

        let pathLength = zip(points, points.dropFirst()).reduce(CGFloat.zero) { partial, pair in
            partial + pair.0.distance(to: pair.1)
        }
        guard pathLength >= maximumDimension * 2.25,
              pathLength <= maximumDimension * 6.5 else { return nil }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let normalizedRadii = points.map { point in
            let x = (point.x - center.x) / (bounds.width / 2)
            let y = (point.y - center.y) / (bounds.height / 2)
            return sqrt(x * x + y * y)
        }
        let meanRadius = normalizedRadii.reduce(0, +) / CGFloat(normalizedRadii.count)
        let variance = normalizedRadii.reduce(CGFloat.zero) { $0 + pow($1 - meanRadius, 2) } / CGFloat(normalizedRadii.count)
        guard meanRadius >= 0.72, meanRadius <= 1.18, sqrt(variance) <= 0.28 else { return nil }

        let enclosed = contentBounds.indices.filter { index in
            let point = CGPoint(x: contentBounds[index].midX, y: contentBounds[index].midY)
            let x = (point.x - center.x) / (bounds.width / 2)
            let y = (point.y - center.y) / (bounds.height / 2)
            return x * x + y * y <= 0.72
        }
        guard !enclosed.isEmpty else { return nil }
        return InkCircleMatch(bounds: bounds, strokeIndexes: enclosed)
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat {
        hypot(x - other.x, y - other.y)
    }
}

final class EtchCanvasContainerView: UIView {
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
        backgroundColor = UIColor(EtchTheme.shell)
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

extension EtchCanvasContainerView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paperView }
}
