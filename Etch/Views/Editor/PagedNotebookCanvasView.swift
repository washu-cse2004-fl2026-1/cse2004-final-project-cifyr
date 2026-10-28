import PencilKit
import SwiftUI
import UIKit

enum NotebookCanvasMode: Equatable {
    case pages
    case canvas
}

struct NotebookCanvasPage: Identifiable, Equatable {
    let page: NotePage
    var drawing: PKDrawing
    var assetURL: URL?

    var id: UUID { page.id }
}

struct NotebookStrokeCommit {
    let pageID: UUID
    let before: PKDrawing
    let after: PKDrawing
    let addedStrokes: [PKStroke]
    let removedStrokeIDs: [UUID]

    init(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        self.pageID = pageID
        self.before = before
        self.after = after
        let beforeIDs = Set(before.strokes.map(\.id))
        let afterIDs = Set(after.strokes.map(\.id))
        addedStrokes = after.strokes.filter { !beforeIDs.contains($0.id) }
        removedStrokeIDs = before.strokes.map(\.id).filter { !afterIDs.contains($0) }
    }

    var addedStrokeIDs: [UUID] { addedStrokes.map(\.id) }
}

struct NotebookCanvasLayout: Equatable {
    let pageFrames: [CGRect]
    let contentSize: CGSize

    static let horizontalPadding: CGFloat = 56
    static let verticalPadding: CGFloat = 56
    static let pageGap: CGFloat = 44
    static let canvasExpansion: CGFloat = 1_024

    static func pages(sizes: [CGSize]) -> NotebookCanvasLayout {
        guard !sizes.isEmpty else { return NotebookCanvasLayout(pageFrames: [], contentSize: .zero) }
        let widestPage = sizes.map(\.width).max() ?? 0
        let contentWidth = widestPage + horizontalPadding * 2
        var nextY = verticalPadding
        var frames: [CGRect] = []

        for size in sizes {
            frames.append(CGRect(
                x: (contentWidth - size.width) / 2,
                y: nextY,
                width: size.width,
                height: size.height
            ))
            nextY += size.height + pageGap
        }

        let height = nextY - pageGap + verticalPadding
        return NotebookCanvasLayout(
            pageFrames: frames,
            contentSize: CGSize(width: contentWidth, height: height)
        )
    }

    static func canvas(minimumSize: CGSize, drawingBounds: CGRect) -> NotebookCanvasLayout {
        let requiredWidth = drawingBounds.isEmpty
            ? minimumSize.width
            : max(minimumSize.width, drawingBounds.maxX + canvasExpansion)
        let requiredHeight = drawingBounds.isEmpty
            ? minimumSize.height * 3
            : max(minimumSize.height * 3, drawingBounds.maxY + canvasExpansion)
        let frame = CGRect(origin: .zero, size: CGSize(width: requiredWidth, height: requiredHeight))
        return NotebookCanvasLayout(pageFrames: [frame], contentSize: frame.size)
    }

    static func minimumZoomScale(viewportWidth: CGFloat, contentWidth: CGFloat) -> CGFloat {
        guard viewportWidth > 0, contentWidth > 0 else { return 1 }
        return min(1, viewportWidth / contentWidth)
    }

    static func shouldRequestNextPage(
        visibleBottom: CGFloat,
        lastPageBottom: CGFloat,
        threshold: CGFloat
    ) -> Bool {
        visibleBottom >= lastPageBottom - threshold
    }
}

@MainActor
final class NotebookCanvasController: ObservableObject {
    fileprivate weak var containerView: PagedNotebookCanvasContainerView?

    var activePageID: UUID? { containerView?.activePageID }
    var zoomScale: CGFloat { containerView?.zoomScale ?? 1 }
    var viewportSize: CGSize { containerView?.bounds.size ?? .zero }
    var canUndo: Bool { containerView?.activeCanvasView?.undoManager?.canUndo == true }
    var canRedo: Bool { containerView?.activeCanvasView?.undoManager?.canRedo == true }

    func undo() {
        containerView?.activeCanvasView?.undoManager?.undo()
        objectWillChange.send()
    }

    func redo() {
        containerView?.activeCanvasView?.undoManager?.redo()
        objectWillChange.send()
    }

    func scrollToPage(id: UUID, animated: Bool = true) {
        containerView?.scrollToPage(id: id, animated: animated)
    }

    func viewRect(for pageRect: CGRect, on pageID: UUID) -> CGRect? {
        containerView?.viewRect(for: pageRect, on: pageID)
    }

    func viewRect(for drawingRect: CGRect, pageID: UUID) -> CGRect? {
        containerView?.viewRect(for: drawingRect, on: pageID)
    }

    func pageRect(for viewRect: CGRect, on pageID: UUID) -> CGRect? {
        containerView?.pageRect(for: viewRect, on: pageID)
    }

    func pagePoint(for viewPoint: CGPoint, pageID: UUID) -> CGPoint? {
        containerView?.pagePoint(for: viewPoint, on: pageID)
    }

    func visibleRect(on pageID: UUID) -> CGRect? {
        containerView?.visibleRect(on: pageID)
    }

    func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        containerView?.applyDrawing(drawing, to: pageID)
        objectWillChange.send()
    }
}

struct PagedNotebookCanvasView: UIViewRepresentable {
    let pages: [NotebookCanvasPage]
    let mode: NotebookCanvasMode
    let configuration: DrawingToolConfiguration
    let controller: NotebookCanvasController
    var onDrawingChanged: (UUID, PKDrawing) -> Void
    var onStrokeCommitted: (UUID, PKDrawing, PKDrawing) -> Void = { _, _, _ in }
    var onRequestNextPage: (UUID) -> Void
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }

    func makeUIView(context: Context) -> PagedNotebookCanvasContainerView {
        let view = PagedNotebookCanvasContainerView()
        view.onDrawingChanged = onDrawingChanged
        view.onStrokeCommitted = onStrokeCommitted
        view.onRequestNextPage = onRequestNextPage
        view.onActivePageChanged = onActivePageChanged
        view.onPencilAction = onPencilAction
        view.onFingerTap = onFingerTap
        view.update(pages: pages, mode: mode, configuration: configuration)
        controller.containerView = view
        return view
    }

    func updateUIView(_ view: PagedNotebookCanvasContainerView, context: Context) {
        view.onDrawingChanged = onDrawingChanged
        view.onStrokeCommitted = onStrokeCommitted
        view.onRequestNextPage = onRequestNextPage
        view.onActivePageChanged = onActivePageChanged
        view.onPencilAction = onPencilAction
        view.onFingerTap = onFingerTap
        view.update(pages: pages, mode: mode, configuration: configuration)
        controller.containerView = view
    }
}

@MainActor
final class PagedNotebookCanvasContainerView: UIView {
    private let scrollView = UIScrollView()
    private let contentView = UIView()
    private var pageViews: [UUID: NotebookPageSurfaceView] = [:]
    private var orderedPageIDs: [UUID] = []
    private var mode = NotebookCanvasMode.pages
    private var configuration = DrawingToolConfiguration(kind: .pen, color: .black, width: 7, fingerDrawing: false)
    private var appliedMinimumZoom: CGFloat?
    private var lastRequestedTerminalPageID: UUID?
    private var previousActivePageID: UUID?
    private var hasUserScrolled = false

    var onDrawingChanged: (UUID, PKDrawing) -> Void = { _, _ in }
    var onStrokeCommitted: (UUID, PKDrawing, PKDrawing) -> Void = { _, _, _ in }
    var onRequestNextPage: (UUID) -> Void = { _ in }
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }

    private(set) var activePageID: UUID?
    var zoomScale: CGFloat { scrollView.zoomScale }
    var activeCanvasView: PKCanvasView? {
        activePageID.flatMap { pageViews[$0]?.canvasView }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(EtchTheme.shell)
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.bounces = false
        scrollView.bouncesZoom = false
        scrollView.decelerationRate = .fast
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.maximumZoomScale = 4
        scrollView.panGestureRecognizer.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]
        scrollView.pinchGestureRecognizer?.allowedTouchTypes = [
            NSNumber(value: UITouch.TouchType.direct.rawValue),
            NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        ]

        scrollView.addSubview(contentView)
        addSubview(scrollView)

        let fingerTap = UITapGestureRecognizer(target: self, action: #selector(handleFingerTap(_:)))
        fingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fingerTap.cancelsTouchesInView = false
        fingerTap.delegate = self
        addGestureRecognizer(fingerTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        applyZoomLimitsIfNeeded()
        updateActivePage()
        evaluatePageCreation()
    }

    func update(
        pages: [NotebookCanvasPage],
        mode: NotebookCanvasMode,
        configuration: DrawingToolConfiguration
    ) {
        let pageIDs = Set(pages.map(\.id))
        pageViews.keys.filter { !pageIDs.contains($0) }.forEach { id in
            pageViews.removeValue(forKey: id)?.removeFromSuperview()
        }

        for item in pages {
            let surface = pageViews[item.id] ?? makePageSurface(id: item.id)
            surface.update(
                page: item.page,
                drawing: item.drawing,
                assetURL: item.assetURL,
                configuration: configuration,
                showsPageChrome: mode == .pages
            )
            pageViews[item.id] = surface
        }

        let terminalPageChanged = orderedPageIDs.last != pages.last?.id
        orderedPageIDs = pages.map(\.id)
        self.mode = mode
        self.configuration = configuration
        configureFingerInput()
        layoutPageSurfaces(items: pages)

        if terminalPageChanged {
            lastRequestedTerminalPageID = nil
        }
        updateActivePage()
        evaluatePageCreation()
    }

    func scrollToPage(id: UUID, animated: Bool) {
        guard let surface = pageViews[id] else { return }
        let target = CGRect(
            x: 0,
            y: max(0, surface.frame.minY * scrollView.zoomScale - 24),
            width: bounds.width,
            height: bounds.height
        )
        scrollView.scrollRectToVisible(target, animated: animated)
    }

    func viewRect(for pageRect: CGRect, on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        return convert(pageRect, from: surface.canvasView)
    }

    func pageRect(for viewRect: CGRect, on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        return surface.canvasView.convert(viewRect, from: self)
    }

    func pagePoint(for viewPoint: CGPoint, on pageID: UUID) -> CGPoint? {
        guard let surface = pageViews[pageID] else { return nil }
        return surface.canvasView.convert(viewPoint, from: self)
    }

    func visibleRect(on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        let visibleInPage = surface.canvasView.convert(bounds, from: self).intersection(surface.canvasView.bounds)
        return visibleInPage.isNull ? nil : visibleInPage
    }

    func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        guard let surface = pageViews[pageID], surface.canvasView.drawing != drawing else { return }
        surface.isApplyingDrawing = true
        surface.canvasView.drawing = drawing
        surface.isApplyingDrawing = false
        onDrawingChanged(pageID, drawing)
    }

    private func makePageSurface(id: UUID) -> NotebookPageSurfaceView {
        let surface = NotebookPageSurfaceView(pageID: id)
        surface.canvasView.delegate = self
        surface.onPencilAction = { [weak self] action in self?.onPencilAction(action) }
        contentView.addSubview(surface)
        return surface
    }

    @objc private func handleFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let location = recognizer.location(in: self)
        for pageID in orderedPageIDs {
            guard let surface = pageViews[pageID] else { continue }
            let pageLocation = surface.canvasView.convert(location, from: self)
            guard surface.canvasView.bounds.contains(pageLocation) else { continue }
            onFingerTap(pageID, pageLocation)
            return
        }
        onFingerTap(nil, .zero)
    }

    private func layoutPageSurfaces(items: [NotebookCanvasPage]) {
        let layout: NotebookCanvasLayout
        switch mode {
        case .pages:
            layout = NotebookCanvasLayout.pages(sizes: items.map { $0.page.size.cgSize })
        case .canvas:
            guard let first = items.first else {
                layout = NotebookCanvasLayout(pageFrames: [], contentSize: .zero)
                break
            }
            layout = NotebookCanvasLayout.canvas(
                minimumSize: first.page.size.cgSize,
                drawingBounds: first.drawing.bounds
            )
        }

        for (index, item) in items.enumerated() {
            pageViews[item.id]?.frame = index < layout.pageFrames.count ? layout.pageFrames[index] : .zero
        }
        contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        appliedMinimumZoom = nil
        setNeedsLayout()
    }

    private func configureFingerInput() {
        scrollView.panGestureRecognizer.minimumNumberOfTouches = configuration.fingerDrawing ? 2 : 1
        pageViews.values.forEach { surface in
            surface.canvasView.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        }
    }

    private func applyZoomLimitsIfNeeded() {
        guard bounds.width > 0, contentView.bounds.width > 0 else { return }
        let minimum = NotebookCanvasLayout.minimumZoomScale(
            viewportWidth: bounds.width,
            contentWidth: contentView.bounds.width
        )
        guard appliedMinimumZoom != minimum else { return }

        let previousMinimum = scrollView.minimumZoomScale
        let wasAtMinimum = appliedMinimumZoom == nil || abs(scrollView.zoomScale - previousMinimum) < 0.01
        scrollView.minimumZoomScale = minimum
        scrollView.maximumZoomScale = max(4, minimum)
        if wasAtMinimum || scrollView.zoomScale < minimum {
            scrollView.zoomScale = minimum
        }
        appliedMinimumZoom = minimum
    }

    private func evaluatePageCreation() {
        guard mode == .pages,
              hasUserScrolled,
              let terminalID = orderedPageIDs.last,
              lastRequestedTerminalPageID != terminalID,
              let terminalSurface = pageViews[terminalID],
              scrollView.zoomScale > 0 else { return }

        let visibleBottom = (scrollView.contentOffset.y + scrollView.bounds.height) / scrollView.zoomScale
        let threshold = min(260, terminalSurface.bounds.height * 0.14)
        guard NotebookCanvasLayout.shouldRequestNextPage(
            visibleBottom: visibleBottom,
            lastPageBottom: terminalSurface.frame.maxY,
            threshold: threshold
        ) else { return }

        lastRequestedTerminalPageID = terminalID
        onRequestNextPage(terminalID)
    }

    private func updateActivePage() {
        guard !orderedPageIDs.isEmpty, scrollView.zoomScale > 0 else {
            activePageID = nil
            return
        }
        let visibleCenterY = (scrollView.contentOffset.y + scrollView.bounds.midY) / scrollView.zoomScale
        let nearestID = orderedPageIDs.min { leftID, rightID in
            guard let left = pageViews[leftID], let right = pageViews[rightID] else { return false }
            return abs(left.frame.midY - visibleCenterY) < abs(right.frame.midY - visibleCenterY)
        }
        activePageID = nearestID
        guard let nearestID, nearestID != previousActivePageID else { return }
        previousActivePageID = nearestID
        Task { @MainActor [weak self] in
            guard let self, self.activePageID == nearestID else { return }
            self.onActivePageChanged(nearestID)
        }
    }
}

extension PagedNotebookCanvasContainerView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateActivePage()
        evaluatePageCreation()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateActivePage()
        evaluatePageCreation()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        hasUserScrolled = true
    }
}

extension PagedNotebookCanvasContainerView: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              !page.isApplyingDrawing else { return }
        onDrawingChanged(page.pageID, canvasView.drawing)

        guard mode == .canvas, orderedPageIDs.first == page.pageID else { return }
        let oldSize = contentView.bounds.size
        let layout = NotebookCanvasLayout.canvas(
            minimumSize: page.minimumPageSize,
            drawingBounds: canvasView.drawing.bounds
        )
        guard layout.contentSize.width > oldSize.width || layout.contentSize.height > oldSize.height else { return }
        page.frame = layout.pageFrames[0]
        contentView.frame.size = layout.contentSize
        scrollView.contentSize = layout.contentSize
        appliedMinimumZoom = nil
        setNeedsLayout()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }) else { return }
        activePageID = page.pageID
        page.drawingAtInteractionStart = canvasView.drawing
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              let before = page.drawingAtInteractionStart else { return }
        page.drawingAtInteractionStart = nil
        let after = canvasView.drawing
        guard before != after else { return }
        onStrokeCommitted(page.pageID, before, after)
    }
}

extension PagedNotebookCanvasContainerView: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

@MainActor
private final class NotebookPageSurfaceView: UIView, UIPencilInteractionDelegate {
    let pageID: UUID
    let paperView = PaperBackgroundView()
    let canvasView = PKCanvasView()
    var isApplyingDrawing = false
    var drawingAtInteractionStart: PKDrawing?
    var minimumPageSize = CGSize.zero
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }

    init(pageID: UUID) {
        self.pageID = pageID
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false

        paperView.isUserInteractionEnabled = false
        addSubview(paperView)

        canvasView.backgroundColor = .clear
        canvasView.isOpaque = false
        canvasView.isScrollEnabled = false
        canvasView.alwaysBounceHorizontal = false
        canvasView.alwaysBounceVertical = false
        canvasView.bounces = false
        canvasView.bouncesZoom = false
        canvasView.minimumZoomScale = 1
        canvasView.maximumZoomScale = 1
        canvasView.contentInset = .zero
        addSubview(canvasView)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        canvasView.addInteraction(pencilInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        paperView.frame = bounds
        canvasView.frame = bounds
        canvasView.contentSize = bounds.size
    }

    func update(
        page: NotePage,
        drawing: PKDrawing,
        assetURL: URL?,
        configuration: DrawingToolConfiguration,
        showsPageChrome: Bool
    ) {
        minimumPageSize = page.size.cgSize
        paperView.paper = page.paper
        paperView.asset = page.backgroundAsset
        paperView.assetURL = assetURL
        paperView.layer.shadowColor = showsPageChrome ? UIColor.black.cgColor : UIColor.clear.cgColor
        paperView.layer.shadowOpacity = showsPageChrome ? 0.13 : 0
        paperView.layer.shadowRadius = showsPageChrome ? 18 : 0
        paperView.layer.shadowOffset = showsPageChrome ? CGSize(width: 0, height: 7) : .zero

        if canvasView.drawing != drawing {
            isApplyingDrawing = true
            canvasView.drawing = drawing
            isApplyingDrawing = false
        }
        canvasView.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        switch configuration.kind {
        case .pen:
            canvasView.tool = PKInkingTool(.pen, color: configuration.color, width: configuration.width)
        case .highlighter:
            canvasView.tool = PKInkingTool(
                .marker,
                color: configuration.color.withAlphaComponent(0.45),
                width: configuration.width * 3.5
            )
        case .eraser:
            canvasView.tool = PKEraserTool(.vector)
        case .lasso:
            canvasView.tool = PKLassoTool()
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }
}
