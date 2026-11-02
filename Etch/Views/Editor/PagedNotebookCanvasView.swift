import OSLog
import PencilKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

enum NotebookCanvasMode: Equatable {
    case pages
    case canvas
}

struct NotebookCanvasPage: Identifiable, Equatable {
    let page: NotePage
    var drawing: PKDrawing
    var assetURL: URL?
    var imageURLs: [String: URL] = [:]
    // Frames shown while an image is being dragged, before the move is saved to the page.
    var liveImages: [PageImage]?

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

    // PencilKit backs the whole canvas with one Metal texture. Past the GPU's size limit live ink lands in the wrong
    // place (the simulator aborts), which a tall, grown canvas page reaches at modest zoom; ink just renders softer.
    static func cappedRenderZoom(_ zoom: CGFloat, pageSize: CGSize, screenScale: CGFloat, textureLimit: CGFloat = textureLimit) -> CGFloat {
        let longest = max(pageSize.width, pageSize.height) * max(screenScale, 1)
        guard longest > 0 else { return zoom }
        return min(zoom, textureLimit / longest)
    }

    #if targetEnvironment(simulator)
    static let textureLimit: CGFloat = 8_192 - 64
    #else
    static let textureLimit: CGFloat = 16_384 - 64
    #endif

    static let horizontalPadding: CGFloat = 56
    static let verticalPadding: CGFloat = 56
    static let pageGap: CGFloat = 44
    static let pageFitMargin: CGFloat = 28
    static let pageCreationPullThreshold: CGFloat = 96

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

    static let canvasMinimumZoom: CGFloat = 0.05
    static let canvasMaximumZoom: CGFloat = 4
    static let recenterMargin: CGFloat = 64
    // PencilKit drops strokes at negative drawing coordinates, so the endless canvas's PKCanvasView holds its ink this
    // far right and down; page coordinates everywhere else are unchanged. PencilKit keeps doubles (ink renders and
    // saves identically this far out); the cap is Core Animation's float compositing of the canvas offset at 4x zoom.
    static let canvasInkOffset: CGFloat = 262_144

    // The area an endless canvas can scroll over, in page points. It always reaches a screen past what's shown, so
    // the edge moves away as you go; it's regrown with room to spare so a fling doesn't move it every frame. Left and
    // up it stops where shifted ink would reach PencilKit's origin.
    static func canvasExtent(current: CGRect?, visible: CGRect, pageSize: CGSize, reach: CGFloat = canvasInkOffset) -> CGRect {
        let page = CGRect(origin: .zero, size: pageSize)
        func walled(_ rect: CGRect) -> CGRect {
            let minX = max(rect.minX, -reach), minY = max(rect.minY, -reach)
            return CGRect(x: minX, y: minY, width: max(rect.maxX - minX, 0), height: max(rect.maxY - minY, 0))
        }
        let needed = walled(visible.insetBy(dx: -visible.width, dy: -visible.height).union(page))
        if let current, current.contains(needed) { return current }
        return walled(visible.insetBy(dx: -visible.width * 2, dy: -visible.height * 2).union(page))
    }

    // Moves every stroke by changing its transform only, which keeps stroke IDs, so history and gestures still match.
    static func shiftedInk(_ drawing: PKDrawing, by offset: CGFloat) -> PKDrawing {
        guard offset != 0 else { return drawing }
        let shift = CGAffineTransform(translationX: offset, y: offset)
        return PKDrawing(strokes: drawing.strokes.map { stroke in
            var moved = stroke
            moved.transform = stroke.transform.concatenating(shift)
            return moved
        })
    }

    // The content view holds just the page; everything else the canvas reaches is scroll inset around it.
    static func canvasInsets(extent: CGRect, pageSize: CGSize, zoom: CGFloat) -> UIEdgeInsets {
        UIEdgeInsets(
            top: max(0, -extent.minY) * zoom,
            left: max(0, -extent.minX) * zoom,
            bottom: max(0, extent.maxY - pageSize.height) * zoom,
            right: max(0, extent.maxX - pageSize.width) * zoom
        )
    }

    // Recentering shows all the ink with a margin, never closer than actual size; with no ink, the page as it opens.
    static func recenterTarget(inkBounds: CGRect, pageSize: CGSize, viewportSize: CGSize, homeZoom: CGFloat) -> (center: CGPoint, zoom: CGFloat) {
        let home = (center: CGPoint(x: pageSize.width / 2, y: pageSize.height / 2), zoom: homeZoom)
        guard !inkBounds.isNull, !inkBounds.isInfinite, inkBounds.width > 0 || inkBounds.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else { return home }
        let available = CGSize(
            width: max(1, viewportSize.width - recenterMargin * 2),
            height: max(1, viewportSize.height - recenterMargin * 2)
        )
        let fit = min(available.width / max(inkBounds.width, 1), available.height / max(inkBounds.height, 1))
        let zoom = min(max(fit, canvasMinimumZoom), max(1, homeZoom))
        return (CGPoint(x: inkBounds.midX, y: inkBounds.midY), zoom)
    }

    // Where the canvas paper sits: over the screen with a margin, snapped to the pattern so lines don't drift as it
    // moves. Kept while it still covers the screen and isn't far bigger, since every line or dot is a layer.
    static func paperFrame(current: CGRect, covering visible: CGRect, spacing: CGFloat) -> CGRect {
        guard visible.width > 0, visible.height > 0, spacing > 0 else { return current }
        if current.contains(visible), current.width <= visible.width * 3, current.height <= visible.height * 3 { return current }
        let width = ((visible.width * 1.5 + spacing * 2) / spacing).rounded(.up) * spacing
        let height = ((visible.height * 1.5 + spacing * 2) / spacing).rounded(.up) * spacing
        return CGRect(
            x: ((visible.midX - width / 2) / spacing).rounded(.down) * spacing,
            y: ((visible.midY - height / 2) / spacing).rounded(.down) * spacing,
            width: width,
            height: height
        )
    }

    // Zoomed far out, lines a few points apart read as gray haze, so the pattern fades out between 14 and 8 points apart.
    static func paperPatternOpacity(zoom: CGFloat, spacing: CGFloat) -> Float {
        Float(min(1, max(0, (spacing * zoom - 8) / 6)))
    }

    static func minimumZoomScale(viewportSize: CGSize, pageSize: CGSize) -> CGFloat {
        guard viewportSize.width > 0,
              viewportSize.height > 0,
              pageSize.width > 0,
              pageSize.height > 0 else { return 1 }
        let availableWidth = max(1, viewportSize.width - pageFitMargin * 2)
        let availableHeight = max(1, viewportSize.height - pageFitMargin * 2)
        return min(1, min(availableWidth / pageSize.width, availableHeight / pageSize.height))
    }

    static func minimumZoomScale(viewportSize: CGSize, pageSizes: [CGSize]) -> CGFloat {
        pageSizes.map { minimumZoomScale(viewportSize: viewportSize, pageSize: $0) }.min() ?? 1
    }

    // Pages zoom out past the fit to see several at once, down to this share of it.
    static let pageOverviewZoom: CGFloat = 0.3

    // A pinch let go near the fit settles on it, so the page wants to sit full screen; further out it stays put.
    static func settledPageZoom(_ scale: CGFloat, fit: CGFloat) -> CGFloat {
        guard fit > 0 else { return scale }
        return scale >= fit * 0.75 && scale <= fit * 1.08 ? fit : scale
    }

    static func pageCreationPullProgress(
        contentOffsetY: CGFloat,
        viewportHeight: CGFloat,
        scaledContentHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat,
        threshold: CGFloat = pageCreationPullThreshold
    ) -> CGFloat {
        guard threshold > 0 else { return 0 }
        let maximumOffsetY = max(
            -topInset,
            scaledContentHeight - viewportHeight + bottomInset
        )
        let distance = max(0, contentOffsetY - maximumOffsetY)
        return min(1, distance / threshold)
    }
}

@MainActor
final class NotebookCanvasViewport: ObservableObject {
    @Published var revision: UInt64 = 0
}

@MainActor
final class NotebookCanvasController: ObservableObject {
    fileprivate weak var containerView: PagedNotebookCanvasContainerView?
    let viewport = NotebookCanvasViewport()

    var activePageID: UUID? { containerView?.activePageID }
    var zoomScale: CGFloat { containerView?.zoomScale ?? 1 }
    var viewportSize: CGSize { containerView?.bounds.size ?? .zero }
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

    func viewPaths(for pagePaths: [[CGPoint]], on pageID: UUID) -> [[CGPoint]] {
        containerView?.viewPaths(for: pagePaths, on: pageID) ?? []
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
    var onRequestNextPage: (UUID) -> Void
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }
    var onEraserTap: (TimeInterval, TimeInterval, CGPoint, InkGestureSession.EraserTapPage?) -> Void = { _, _, _, _ in }
    var history: CanvasHistoryActions = CanvasHistoryActions()
    var onEdgeSwipe: () -> Void = {}
    var onPencilActivity: (Bool) -> Void = { _ in }
    var onPencilColorPick: (InkNamedColor) -> Void = { _ in }
    var selectionContains: (CGPoint) -> Bool = { _ in false }
    var onSelectionDrag: (CGPoint, SelectionDragPhase) -> Void = { _, _ in }
    var onSelectionPinch: (SelectionPinch, SelectionDragPhase) -> Void = { _, _ in }

    func makeUIView(context: Context) -> PagedNotebookCanvasContainerView {
        let view = PagedNotebookCanvasContainerView()
        view.onDrawingChanged = onDrawingChanged
        view.onStrokeCommitted = onStrokeCommitted
        view.onRequestNextPage = onRequestNextPage
        view.onActivePageChanged = onActivePageChanged
        view.onPencilAction = onPencilAction
        view.onFingerTap = onFingerTap
        view.onEraserTap = onEraserTap
        view.history = history
        view.onEdgeSwipe = onEdgeSwipe
        view.onPencilActivity = onPencilActivity
        view.selectionContains = selectionContains
        view.onPencilColorPick = onPencilColorPick
        view.onSelectionDrag = onSelectionDrag
        view.onSelectionPinch = onSelectionPinch
        view.onViewportChanged = { [weak controller] in controller?.viewport.revision &+= 1 }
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
        view.onEraserTap = onEraserTap
        view.history = history
        view.onEdgeSwipe = onEdgeSwipe
        view.onPencilActivity = onPencilActivity
        view.selectionContains = selectionContains
        view.onPencilColorPick = onPencilColorPick
        view.onSelectionDrag = onSelectionDrag
        view.onSelectionPinch = onSelectionPinch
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

// Routes system undo (three-finger swipe, Command-Z) to the editor's history. PencilKit would otherwise keep its own
// stroke stack that knows nothing of gestures, and the two would restore different drawings.
@MainActor
private final class EditorUndoBridge: UndoManager {
    var actions = CanvasHistoryActions()

    override init() {
        super.init()
        disableUndoRegistration()
    }

    override var canUndo: Bool { actions.canUndo() }
    override var canRedo: Bool { actions.canRedo() }
    override func undo() { actions.undo() }
    override func redo() { actions.redo() }
}

@MainActor
final class PagedNotebookCanvasContainerView: UIView {
    private let scrollView = NotebookScrollView()
    private let contentView = NotebookContentView()
    private var pageViews: [UUID: NotebookPageSurfaceView] = [:]
    // Canvas mode: the page points the scroll view can currently reach, and the zoom the page opens at.
    private var canvasExtent: CGRect?
    private var canvasHomeZoom: CGFloat = 1
    private var canvasFlight: CanvasFlight?
    private var orderedPageIDs: [UUID] = []
    private var mode = NotebookCanvasMode.pages
    private var configuration = DrawingToolConfiguration(kind: .pen, color: .black, width: 7, fingerDrawing: false)
    private var currentLayout: NotebookCanvasLayout?
    private var pageSizes: [CGSize] = []
    private var appliedMinimumZoom: CGFloat?
    // The zoom that shows one whole page; the canvas's opening zoom in canvas mode.
    private var pageFitZoom: CGFloat { appliedMinimumZoom ?? scrollView.minimumZoomScale }
    private var lastRequestedTerminalPageID: UUID?
    private var previousActivePageID: UUID?
    private var pageCreationPullProgress: CGFloat = 0
    private var isPageCreationArmed = false
    private var pageCreationArmTask: Task<Void, Never>?
    private let pageCreationIndicator = PageCreationPullIndicatorView()
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "canvas")
    private var lastPencilTouch: PencilTouchObserver.Touch?
    private var holdPreviewViews: [UIView] = []
    private var holdPreviewLayers: [CALayer] = []

    var onDrawingChanged: (UUID, PKDrawing) -> Void = { _, _ in }
    var onStrokeCommitted: (UUID, PKDrawing, PKDrawing, TimeInterval) -> Void = { _, _, _, _ in }
    var onRequestNextPage: (UUID) -> Void = { _ in }
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }
    var onEraserTap: (TimeInterval, TimeInterval, CGPoint, InkGestureSession.EraserTapPage?) -> Void = { _, _, _, _ in }
    var onViewportChanged: () -> Void = {}
    var onEdgeSwipe: () -> Void = {}
    var onPencilActivity: (Bool) -> Void = { _ in }
    var onPencilColorPick: (InkNamedColor) -> Void = { _ in }
    private var colorPicker: PencilColorPickerView?
    // Whether a point in this view's points is on the selection the overlay draws.
    var selectionContains: (CGPoint) -> Bool = { _ in false }
    // Translation in page points: `.began` once on the first movement, then `.changed`, then `.ended` on lift.
    var onSelectionDrag: (CGPoint, SelectionDragPhase) -> Void = { _, _ in }
    var onSelectionPinch: (SelectionPinch, SelectionDragPhase) -> Void = { _, _ in }
    private let selectionPress = UILongPressGestureRecognizer()
    private let selectionPinch = UIPinchGestureRecognizer()
    private let selectionRotation = UIRotationGestureRecognizer()
    private var activeGrip: (start: CGPoint, moved: Bool)?
    private var activePinch: (anchor: CGPoint, last: CGPoint, began: Bool)?
    private var lifted: (pageID: UUID, view: UIImageView?, area: CGRect, images: [UUID: CGRect])?
    var history = CanvasHistoryActions() {
        didSet { undoBridge.actions = history }
    }
    private let undoBridge = EditorUndoBridge()
    private var fingerTapRecognizers: [UIGestureRecognizer] = []
    private var fingerTouchBeganAt: [ObjectIdentifier: TimeInterval] = [:]
    private var isPencilDown = false
    private var lastPencilLiftAt: TimeInterval = -.infinity
    private var scrollUnlockTask: Task<Void, Never>?

    override var undoManager: UndoManager? { undoBridge }
    // Three- and four-finger taps are Etch's undo and redo; the system's three-finger gestures would undo a second time.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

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
        scrollView.alwaysBounceVertical = true
        scrollView.bounces = true
        scrollView.bouncesZoom = false
        scrollView.decelerationRate = .normal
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
        addSubview(pageCreationIndicator)

        let fingerTap = UITapGestureRecognizer(target: self, action: #selector(handleFingerTap(_:)))
        fingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        fingerTap.cancelsTouchesInView = false
        fingerTap.delegate = self
        addGestureRecognizer(fingerTap)

        // Three fingers undo and four redo; two-finger touches are pinches, and a pinch that barely moves reads as a tap.
        let threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleHistoryTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        let fourFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleHistoryTap(_:)))
        fourFingerTap.numberOfTouchesRequired = 4
        for recognizer in [threeFingerTap, fourFingerTap] {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        fingerTapRecognizers = [fingerTap, threeFingerTap, fourFingerTap]

        // A finger on a selection grabs it on touch-down, so a drag moves it from the first point with no slop.
        selectionPress.addTarget(self, action: #selector(handleSelectionPress(_:)))
        selectionPress.minimumPressDuration = 0
        selectionPress.allowableMovement = .greatestFiniteMagnitude
        selectionPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        selectionPress.delegate = self
        addGestureRecognizer(selectionPress)
        scrollView.pinchBelongsElsewhere = { [weak self] point in self?.selectionContains(point) ?? false }
        for recognizer in [selectionPinch, selectionRotation] as [UIGestureRecognizer] {
            recognizer.addTarget(self, action: #selector(handleSelectionPinch(_:)))
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }

        let edgeSwipe = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
        edgeSwipe.edges = .left
        edgeSwipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        edgeSwipe.delegate = self
        addGestureRecognizer(edgeSwipe)

        // A system double-tap recognizer also fires on short letter strokes like the stem and dot of an "i",
        // so tip taps are judged from their size instead: ink marks in the session, touches here for the eraser.
        let pencilTouches = PencilTouchObserver()
        pencilTouches.delegate = self
        pencilTouches.onTouchBegan = { [weak self] in self?.pencilTouchBegan() }
        pencilTouches.onTouchEnded = { [weak self] touch in self?.pencilTouchEnded(touch) }
        pencilTouches.onHold = { [weak self] points in self?.pencilHeld(points) }
        pencilTouches.onHoldReleased = { [weak self] in self?.clearHoldPreview() }
        pencilTouches.onStillPress = { [weak self] location in self?.showColorPicker(at: location) }
        pencilTouches.onMoved = { [weak self] location in self?.trackColorPicker(at: location) }
        pencilTouches.holdThreshold = InkGestureSession.holdThreshold
        addGestureRecognizer(pencilTouches)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Rotation, Split View and Stage Manager resizes keep the same page (or the same spot when zoomed in) in view.
        let resized = currentLayout != nil && scrollView.frame.size != bounds.size && scrollView.frame.size != .zero
        let anchorPageID = resized ? activePageID : nil
        let anchorCenter = resized ? visibleContentCenter(zoomScale: scrollView.zoomScale) : nil
        let wasAtMinimumZoom = abs(scrollView.zoomScale - pageFitZoom) < 0.01
        // Assigning even an identical frame makes UIKit snap the offset back, which cancels the pull-to-add overscroll mid-drag.
        if scrollView.frame != bounds { scrollView.frame = bounds }
        pageCreationIndicator.frame = CGRect(
            x: max(20, (bounds.width - 236) / 2),
            y: bounds.height - 78,
            width: min(236, bounds.width - 40),
            height: 50
        )
        applyZoomLimitsIfNeeded()
        centerZoomedContent()
        #if DEBUG
        applyTestZoomOnce()
        #endif
        if resized {
            logger.info("Viewport resized to \(self.bounds.width)x\(self.bounds.height); keeping page \(anchorPageID?.uuidString ?? "none", privacy: .public)")
            if wasAtMinimumZoom, mode == .pages, let anchorPageID {
                scrollToPage(id: anchorPageID, animated: false)
            } else {
                restoreVisibleCenter(anchorCenter, zoomScale: scrollView.zoomScale)
            }
        }
        updateActivePage()
        updatePageCreationPull()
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

        var addedPages: [NotebookPageSurfaceView] = []
        for item in pages {
            let isNew = pageViews[item.id] == nil
            let surface = pageViews[item.id] ?? makePageSurface(id: item.id)
            if isNew, currentLayout != nil { addedPages.append(surface) }
            surface.isEndless = mode == .canvas
            surface.update(
                page: item.page,
                drawing: item.drawing,
                assetURL: item.assetURL,
                configuration: configuration,
                showsPageChrome: mode == .pages
            )
            surface.imagesView.update(item.liveImages ?? item.page.images, urls: item.imageURLs)
            pageViews[item.id] = surface
        }

        let terminalPageChanged = orderedPageIDs.last != pages.last?.id
        orderedPageIDs = pages.map(\.id)
        self.mode = mode
        self.configuration = configuration
        pageSizes = pages.map { $0.page.size.cgSize }
        scrollView.alwaysBounceVertical = mode == .pages
        // An endless canvas has no length for an indicator to show.
        scrollView.showsVerticalScrollIndicator = mode == .pages
        configureFingerInput()
        layoutPageSurfaces(items: pages)

        if terminalPageChanged {
            lastRequestedTerminalPageID = nil
        }
        addedPages.forEach(Self.slideIn)
        updateActivePage()
        updatePageCreationPull()
    }

    func scrollToPage(id: UUID, animated: Bool) {
        guard let surface = pageViews[id] else { return }
        cancelCanvasFlight()
        let scale = scrollView.zoomScale
        // The endless canvas surface spans everywhere reachable; its page is the sheet it opens on.
        let frame = mode == .canvas ? CGRect(origin: .zero, size: pageSizes.first ?? .zero) : surface.frame
        // A page that fits is centered; a zoomed page shows its top. Clamping keeps x on the centering inset at minimum zoom.
        let y = frame.height * scale <= bounds.height
            ? frame.midY * scale - bounds.height / 2
            : frame.minY * scale - 24
        // Content includes side padding and can be a little wider than the screen, so center on the page itself.
        let x = frame.width * scale <= bounds.width
            ? frame.midX * scale - bounds.width / 2
            : scrollView.contentOffset.x
        let target = clampedContentOffset(CGPoint(x: x, y: y))
        logger.info("Scrolling to page \(id.uuidString, privacy: .public) at offset \(target.y)")
        scrollView.setContentOffset(target, animated: animated)
    }

    func viewRect(for pageRect: CGRect, on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        return convert(pageRect, from: surface)
    }

    func viewPaths(for pagePaths: [[CGPoint]], on pageID: UUID) -> [[CGPoint]] {
        guard let surface = pageViews[pageID] else { return [] }
        return pagePaths.map { path in path.map { convert($0, from: surface) } }
    }

    func pageRect(for viewRect: CGRect, on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        return surface.convert(viewRect, from: self)
    }

    func pagePoint(for viewPoint: CGPoint, on pageID: UUID) -> CGPoint? {
        guard let surface = pageViews[pageID] else { return nil }
        return surface.convert(viewPoint, from: self)
    }

    func visibleRect(on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        let visibleInPage = surface.convert(bounds, from: self).intersection(surface.bounds)
        return visibleInPage.isNull ? nil : visibleInPage
    }

    func applyDrawing(_ drawing: PKDrawing, to pageID: UUID) {
        guard let surface = pageViews[pageID], !surface.isShowing(drawing) else { return }
        logger.debug("Applying \(drawing.strokes.count) strokes to page \(pageID.uuidString, privacy: .public); canvas had \(surface.drawing.strokes.count), touch open: \(surface.drawingAtInteractionStart != nil)")
        surface.setDrawing(drawing)
        onDrawingChanged(pageID, drawing)
    }

    private func makePageSurface(id: UUID) -> NotebookPageSurfaceView {
        let surface = NotebookPageSurfaceView(pageID: id)
        surface.canvasView.delegate = self
        surface.onPencilAction = { [weak self] action in self?.onPencilAction(action) }
        contentView.addSubview(surface)
        surface.setRenderZoom(scrollView.zoomScale)
        return surface
    }

    // A palm resting while writing lands as a finger touch; any tap the Pencil was used during is the hand, not a tap.
    private func isPalmTap(_ recognizer: UIGestureRecognizer) -> Bool {
        let began = fingerTouchBeganAt[ObjectIdentifier(recognizer)] ?? 0
        let palm = isPencilDown || lastPencilLiftAt >= began - 0.15
        if palm { logger.debug("Ignoring a finger tap made while the Pencil was writing") }
        return palm
    }

    @objc private func handleEdgeSwipe(_ recognizer: UIScreenEdgePanGestureRecognizer) {
        guard recognizer.state == .changed, recognizer.translation(in: self).x > 40 else { return }
        logger.info("Swipe from the left edge opens the notebook list")
        // Toggling ends this swipe so one swipe opens the list once.
        recognizer.isEnabled = false
        recognizer.isEnabled = true
        onEdgeSwipe()
    }

    @objc private func handleHistoryTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !isPalmTap(recognizer) else { return }
        if recognizer.numberOfTouchesRequired == 3 {
            logger.info("Three-finger tap: undo")
            history.undo()
        } else {
            logger.info("Four-finger tap: redo")
            history.redo()
        }
    }

    // Holding the tip still for a moment shows four inks above and below it; sliding onto one and lifting picks it.
    private func showColorPicker(at location: CGPoint) {
        guard colorPicker == nil, configuration.kind == .pen || configuration.kind == .highlighter else { return }
        let picker = PencilColorPickerView(colors: PencilColorPickerView.inks, current: configuration.color)
        picker.place(tip: location, in: bounds.inset(by: safeAreaInsets))
        addSubview(picker)
        colorPicker = picker
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        logger.debug("Color picker shown at \(location.debugDescription, privacy: .public)")
        if !Self.reducesMotion {
            picker.alpha = 0
            picker.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(withDuration: 0.08, delay: 0, options: [.curveEaseOut]) {
                picker.alpha = 1
                picker.transform = .identity
            }
        }
    }

    private func trackColorPicker(at location: CGPoint) {
        guard let picker = colorPicker else { return }
        let index = picker.cellIndex(at: picker.convert(location, from: self))
        if index != nil, !picker.stoppedInk {
            // The tip has left the page for the picker: drop the stroke PencilKit started.
            picker.stoppedInk = true
            for surface in pageViews.values {
                surface.canvasView.drawingGestureRecognizer.isEnabled = false
                surface.canvasView.drawingGestureRecognizer.isEnabled = true
            }
        }
        if index != picker.highlighted {
            picker.highlighted = index
            if index != nil { UISelectionFeedbackGenerator().selectionChanged() }
        }
        // Writing on after a pause moves away from the picker and closes it; the stroke stays.
        let reach = picker.frame.union(CGRect(origin: picker.origin, size: .zero)).insetBy(dx: -32, dy: -32)
        if !picker.stoppedInk, !reach.contains(location) { dismissColorPicker() }
    }

    private func finishColorPicker() {
        guard let picker = colorPicker else { return }
        if let index = picker.highlighted {
            let color = PencilColorPickerView.inks[index]
            logger.info("Picked \(color.name, privacy: .public) from the Pencil color picker")
            onPencilColorPick(color)
        }
        dismissColorPicker()
    }

    private func dismissColorPicker() {
        guard let picker = colorPicker else { return }
        colorPicker = nil
        UIView.animate(withDuration: Self.reducesMotion ? 0 : 0.12, animations: { picker.alpha = 0 }) { _ in
            MainActor.assumeIsolated { picker.removeFromSuperview() }
        }
    }

    @objc private func handleSelectionPress(_ recognizer: UILongPressGestureRecognizer) {
        guard var active = activeGrip else { return }
        let location = recognizer.location(in: self)
        let delta = CGPoint(x: location.x - active.start.x, y: location.y - active.start.y)
        let zoom = max(scrollView.zoomScale, 0.1)
        let pageDelta = CGPoint(x: delta.x / zoom, y: delta.y / zoom)
        switch recognizer.state {
        case .began:
            // The page must not scroll under a finger that's holding the selection.
            for pan in [scrollView.panGestureRecognizer, scrollView.pinchGestureRecognizer].compactMap({ $0 }) {
                pan.isEnabled = false
                pan.isEnabled = !isPencilDown
            }
        case .changed:
            // A finger that barely moves is a tap; the tap recognizer handles it. A second finger turns it into a pinch.
            guard activePinch == nil, active.moved || hypot(delta.x, delta.y) >= 3 else { return }
            if !active.moved { onSelectionDrag(.zero, .began) }
            active.moved = true
            activeGrip = active
            onSelectionDrag(pageDelta, .changed)
        case .ended, .cancelled, .failed:
            activeGrip = nil
            if active.moved, activePinch == nil { onSelectionDrag(pageDelta, .ended) }
        default:
            break
        }
    }

    // Pinch and rotation report together as one transform about where the two fingers first landed.
    @objc private func handleSelectionPinch(_ recognizer: UIGestureRecognizer) {
        let states = [selectionPinch.state, selectionRotation.state]
        logger.debug("Selection pinch \(self.selectionPinch.state.rawValue)/\(self.selectionRotation.state.rawValue) scale \(self.selectionPinch.scale) turn \(self.selectionRotation.rotation) touches \(recognizer.numberOfTouches)")
        let live = states.contains { $0 == .began || $0 == .changed }
        if live, activePinch == nil {
            // A one-finger drag already under way is placed first, so it becomes its own undo step.
            if let active = activeGrip, active.moved {
                let location = selectionPress.location(in: self)
                let zoom = max(scrollView.zoomScale, 0.1)
                onSelectionDrag(CGPoint(x: (location.x - active.start.x) / zoom, y: (location.y - active.start.y) / zoom), .ended)
            }
            activeGrip = nil
            let start = recognizer.location(in: self)
            activePinch = (start, start, false)
            for pan in [scrollView.panGestureRecognizer, scrollView.pinchGestureRecognizer].compactMap({ $0 }) {
                pan.isEnabled = false
                pan.isEnabled = !isPencilDown
            }
        }
        guard var pinch = activePinch else { return }
        // Fingers rarely lift together; once one is up, the midpoint is where both last were, not the one left down.
        if recognizer.numberOfTouches >= 2 { pinch.last = recognizer.location(in: self) }
        let location = pinch.last
        let state = SelectionPinch(
            scale: selectionPinch.state == .possible ? 1 : selectionPinch.scale,
            rotation: selectionRotation.state == .possible ? 0 : selectionRotation.rotation,
            anchor: pinch.anchor,
            translation: CGPoint(x: location.x - pinch.anchor.x, y: location.y - pinch.anchor.y)
        )
        if live {
            if !pinch.began { onSelectionPinch(state, .began) }
            pinch.began = true
            activePinch = pinch
            onSelectionPinch(state, .changed)
        } else {
            activePinch = nil
            if pinch.began { onSelectionPinch(state, .ended) }
        }
    }

    // The selected ink leaves the page as one picture that follows the finger, so a drag never re-renders the drawing.
    func liftInk(_ strokes: [PKStroke], images: [UUID: CGRect], on pageID: UUID) {
        if lifted != nil { dropLiftedInk() }
        guard let surface = pageViews[pageID] else { return }
        let area = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }.insetBy(dx: -4, dy: -4)
        var floating: UIImageView?
        if !strokes.isEmpty, !area.isNull, area.width > 0, area.height > 0 {
            // Sharp at the current zoom, capped so a big selection doesn't make a huge bitmap.
            let wanted = (window?.screen.scale ?? 2) * max(scrollView.zoomScale, 1)
            let scale = max(1, min(wanted, 4096 / max(area.width, area.height)))
            var image: UIImage?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = PKDrawing(strokes: strokes).image(from: area, scale: scale)
            }
            let view = UIImageView(image: image)
            view.bounds = CGRect(origin: .zero, size: area.size)
            view.center = CGPoint(x: area.midX, y: area.midY)
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            surface.addSubview(view)
            floating = view
        }
        lifted = (pageID, floating, area, images)
        logger.debug("Lifted \(strokes.count) strokes and \(images.count) images for a drag")
    }

    func moveLiftedInk(_ transform: CGAffineTransform) {
        guard let lifted, let surface = pageViews[lifted.pageID] else { return }
        if let view = lifted.view {
            // center' = t(center) with the linear part as the view transform equals t applied to every point.
            view.center = CGPoint(x: lifted.area.midX, y: lifted.area.midY).applying(transform)
            view.transform = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
        }
        if !lifted.images.isEmpty {
            surface.imagesView.setLiveFrames(lifted.images.mapValues { $0.applying(transform) })
        }
    }

    func dropLiftedInk() {
        guard let lifted else { return }
        self.lifted = nil
        pageViews[lifted.pageID]?.imagesView.setLiveFrames([:])
        guard let view = lifted.view else { return }
        // PencilKit draws the placed strokes a frame or two later; the picture stays until they're there.
        UIView.animate(withDuration: 0.1, delay: 0.12, options: [.curveEaseOut]) {
            view.alpha = 0
        } completion: { _ in
            MainActor.assumeIsolated { view.removeFromSuperview() }
        }
    }

    @objc private func handleFingerTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, !isPalmTap(recognizer) else { return }
        let location = recognizer.location(in: self)
        for pageID in orderedPageIDs {
            guard let surface = pageViews[pageID] else { continue }
            let pageLocation = surface.convert(location, from: self)
            guard surface.bounds.contains(pageLocation) else { continue }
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
            // The content view holds the opening sheet; the canvas reaches past it on every side through insets.
            let pageSize = items.first?.page.size.cgSize ?? .zero
            layout = NotebookCanvasLayout(pageFrames: [CGRect(origin: .zero, size: pageSize)], contentSize: pageSize)
            guard layout != currentLayout else { return }
            configureCanvasContent(layout)
            setNeedsLayout()
            return
        }

        for (index, item) in items.enumerated() {
            pageViews[item.id]?.frame = index < layout.pageFrames.count ? layout.pageFrames[index] : .zero
        }
        guard layout != currentLayout else { return }
        resizeContent(to: layout)
        setNeedsLayout()
    }

    private func configureCanvasContent(_ layout: NotebookCanvasLayout) {
        logger.info("Endless canvas set up around a \(layout.contentSize.width)x\(layout.contentSize.height) sheet")
        cancelCanvasFlight()
        scrollView.setZoomScale(1, animated: false)
        contentView.transform = .identity
        contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        currentLayout = layout
        canvasExtent = nil
        appliedMinimumZoom = nil
        // Goes to the opening view once the viewport has a size; layoutSubviews does it otherwise.
        applyZoomLimitsIfNeeded()
    }

    private var canvasSurface: NotebookPageSurfaceView? {
        guard mode == .canvas, let id = orderedPageIDs.first else { return nil }
        return pageViews[id]
    }

    // Grows the reachable area around the screen and moves the canvas window and its paper to what's on screen.
    private func updateCanvasExtent() {
        let zoom = scrollView.zoomScale
        guard let surface = canvasSurface, let pageSize = pageSizes.first, bounds.width > 0, bounds.height > 0, zoom > 0 else { return }
        let visible = CGRect(
            x: scrollView.contentOffset.x / zoom,
            y: scrollView.contentOffset.y / zoom,
            width: bounds.width / zoom,
            height: bounds.height / zoom
        )
        let extent = NotebookCanvasLayout.canvasExtent(current: canvasExtent, visible: visible, pageSize: pageSize)
        if extent != canvasExtent || surface.bounds != extent {
            canvasExtent = extent
            // Bounds and frame match, so the surface keeps page coordinates while reaching left of and above the sheet.
            surface.bounds = extent
            surface.center = CGPoint(x: extent.midX, y: extent.midY)
            logger.debug("Canvas reach grew to \(extent.debugDescription, privacy: .public) around \(visible.debugDescription, privacy: .public)")
        }
        let insets = NotebookCanvasLayout.canvasInsets(extent: extent, pageSize: pageSize, zoom: zoom)
        if scrollView.contentInset != insets {
            scrollView.contentInset = insets
            scrollView.scrollIndicatorInsets = insets
        }
        surface.paperView.patternOpacity = NotebookCanvasLayout.paperPatternOpacity(zoom: zoom, spacing: PaperBackgroundView.spacing)
        surface.setCanvasWindow(visible)
    }

    // Fits the ink on screen, or the opening sheet when there's none.
    func recenter() {
        guard let surface = canvasSurface, let pageSize = pageSizes.first, bounds.width > 0, bounds.height > 0 else { return }
        let ink = surface.drawing.bounds
        let target = NotebookCanvasLayout.recenterTarget(inkBounds: ink, pageSize: pageSize, viewportSize: bounds.size, homeZoom: canvasHomeZoom)
        logger.info("Recentering on ink \(ink.debugDescription, privacy: .public): center \(target.center.debugDescription, privacy: .public) zoom \(target.zoom)")
        fly(to: target.center, zoom: target.zoom)
    }

    private var visibleCanvasCenter: CGPoint {
        let zoom = max(scrollView.zoomScale, 0.0001)
        return CGPoint(x: (scrollView.contentOffset.x + bounds.width / 2) / zoom, y: (scrollView.contentOffset.y + bounds.height / 2) / zoom)
    }

    private func showCanvas(center: CGPoint, zoom: CGFloat) {
        let zoom = min(max(zoom, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        if scrollView.zoomScale != zoom { scrollView.setZoomScale(zoom, animated: false) }
        scrollView.contentOffset = CGPoint(x: center.x * zoom - bounds.width / 2, y: center.y * zoom - bounds.height / 2)
        updateCanvasExtent()
        onViewportChanged()
    }

    // Moves in page points with zoom eased in log space, so a long trip out and back in reads as one motion. UIKit's
    // animated zoom moves the canvas window to the end at once and would leave ink blank on the way.
    private func fly(to center: CGPoint, zoom: CGFloat) {
        cancelCanvasFlight()
        guard !Self.reducesMotion, window != nil else {
            showCanvas(center: center, zoom: zoom)
            updateRenderScale()
            return
        }
        let flight = CanvasFlight(from: (visibleCanvasCenter, scrollView.zoomScale), to: (center, zoom)) { [weak self] center, zoom, done in
            guard let self else { return }
            self.showCanvas(center: center, zoom: zoom)
            if done {
                self.canvasFlight = nil
                self.updateRenderScale()
            }
        }
        canvasFlight = flight
        flight.start()
    }

    private func cancelCanvasFlight() {
        guard let flight = canvasFlight else { return }
        canvasFlight = nil
        flight.stop()
        updateRenderScale()
    }

    private func resizeContent(to layout: NotebookCanvasLayout) {
        let hadLayout = currentLayout != nil
        let previousZoom = scrollView.zoomScale
        let previousCenter = visibleContentCenter(zoomScale: previousZoom)

        scrollView.setZoomScale(1, animated: false)
        contentView.transform = .identity
        contentView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.contentSize = layout.contentSize
        currentLayout = layout
        appliedMinimumZoom = nil
        applyZoomLimitsIfNeeded()

        let restoredZoom = !hadLayout
            ? pageFitZoom
            : min(scrollView.maximumZoomScale, max(scrollView.minimumZoomScale, previousZoom))
        scrollView.setZoomScale(restoredZoom, animated: false)
        if hadLayout {
            restoreVisibleCenter(previousCenter, zoomScale: restoredZoom)
        }
        centerZoomedContent()
        // Growing the canvas passed through the minimum zoom; ink must render at the zoom it came back to.
        updateRenderScale()
        if !hadLayout {
            scrollView.setContentOffset(
                CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top),
                animated: false
            )
        }
    }

    #if DEBUG
    private var testZoomApplied = false

    // UI tests can't pinch while one finger draws, so they open the page already zoomed in. Applied once the zoom
    // limits exist, which in canvas mode is only after the first layout with real bounds.
    private func applyTestZoomOnce() {
        let testZoom = UserDefaults.standard.double(forKey: "EtchUITestZoom")
        let testCenter = UserDefaults.standard.string(forKey: "EtchUITestCanvasCenter").flatMap(Self.testPoint(from:))
        guard !testZoomApplied, testZoom > 0 || testCenter != nil, currentLayout?.pageFrames.isEmpty == false, appliedMinimumZoom != nil else { return }
        testZoomApplied = true
        if mode == .canvas {
            // Relative to the opening zoom, as pages are to their fit; the center lets a test start anywhere on the canvas.
            showCanvas(center: testCenter ?? visibleCanvasCenter, zoom: canvasHomeZoom * (testZoom > 0 ? testZoom : 1))
        } else {
            scrollView.setZoomScale(min(scrollView.maximumZoomScale, pageFitZoom * testZoom), animated: false)
            centerZoomedContent()
        }
        updateRenderScale()
        logger.debug("UI test zoom applied: \(self.scrollView.zoomScale), center \(testCenter.debugDescription, privacy: .public)")
    }

    // "x,y" in page points; quotes, braces and spaces are dropped so the launch argument survives plist parsing.
    private static func testPoint(from text: String) -> CGPoint? {
        let numbers = text.filter { "0123456789-.,".contains($0) }.split(separator: ",").compactMap { Double($0) }
        return numbers.count == 2 ? CGPoint(x: numbers[0], y: numbers[1]) : nil
    }
    #endif

    private func configureFingerInput() {
        scrollView.panGestureRecognizer.minimumNumberOfTouches = configuration.fingerDrawing ? 2 : 1
        pageViews.values.forEach { surface in
            surface.canvasView.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        }
    }

    private func applyZoomLimitsIfNeeded() {
        guard bounds.width > 0, bounds.height > 0, !pageSizes.isEmpty else { return }
        if mode == .canvas {
            applyCanvasZoomLimitsIfNeeded()
            return
        }
        let minimum = NotebookCanvasLayout.minimumZoomScale(
            viewportSize: bounds.size,
            pageSizes: pageSizes
        )
        guard appliedMinimumZoom != minimum else { return }

        let wasAtFit = appliedMinimumZoom.map { abs(scrollView.zoomScale - $0) < 0.01 } ?? true
        scrollView.minimumZoomScale = minimum * NotebookCanvasLayout.pageOverviewZoom
        scrollView.maximumZoomScale = max(4, minimum)
        if wasAtFit || scrollView.zoomScale < scrollView.minimumZoomScale {
            scrollView.zoomScale = minimum
        }
        appliedMinimumZoom = minimum
        centerZoomedContent()
        updateRenderScale()
    }

    // The canvas zooms far past the sheet both ways; it opens with the sheet fit to the screen, as a page does.
    private func applyCanvasZoomLimitsIfNeeded() {
        guard let pageSize = pageSizes.first else { return }
        let home = NotebookCanvasLayout.minimumZoomScale(viewportSize: bounds.size, pageSize: pageSize)
        guard appliedMinimumZoom != home else { return }
        let opening = appliedMinimumZoom == nil
        canvasHomeZoom = home
        scrollView.minimumZoomScale = min(NotebookCanvasLayout.canvasMinimumZoom, home)
        scrollView.maximumZoomScale = max(NotebookCanvasLayout.canvasMaximumZoom, home)
        appliedMinimumZoom = home
        if opening {
            logger.info("Opening the canvas at zoom \(home) on a \(self.bounds.width)x\(self.bounds.height) screen")
            showCanvas(center: CGPoint(x: pageSize.width / 2, y: pageSize.height / 2), zoom: home)
        }
        updateRenderScale()
    }

    // Pages are far larger than the screen and shown scaled down; PencilKit renders ink for its own zoom, so each
    // canvas is told the outer zoom. Otherwise 2x tiles get downsampled (grainy) or upsampled (soft).
    private func updateRenderScale() {
        let zoom = scrollView.zoomScale
        pageViews.values.forEach { $0.setRenderZoom(zoom) }
        updatePictureDetail()
    }

    // Picture backgrounds near the screen get pixels for the current zoom; far ones let go of theirs.
    private func updatePictureDetail() {
        let zoom = scrollView.zoomScale
        guard zoom > 0 else { return }
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        let visible = CGRect(
            x: scrollView.contentOffset.x / zoom,
            y: scrollView.contentOffset.y / zoom,
            width: scrollView.bounds.width / zoom,
            height: scrollView.bounds.height / zoom
        )
        let near = visible.insetBy(dx: 0, dy: -visible.height)
        let kept = visible.insetBy(dx: 0, dy: -visible.height * 4)
        let detail: CGFloat = zoom * screenScale > 1.25 ? 2 : 1
        for surface in pageViews.values {
            surface.paperView.pictureScale = surface.frame.intersects(near) ? detail : (surface.frame.intersects(kept) ? 1 : 0)
        }
    }

    private func updatePageCreationPull() {
        guard mode == .pages,
              scrollView.isDragging,
              orderedPageIDs.last != nil else {
            resetPageCreationPull()
            return
        }

        let progress = NotebookCanvasLayout.pageCreationPullProgress(
            contentOffsetY: scrollView.contentOffset.y,
            viewportHeight: scrollView.bounds.height,
            scaledContentHeight: scrollView.contentSize.height,
            topInset: scrollView.contentInset.top,
            bottomInset: scrollView.contentInset.bottom
        )
        if (progress >= 1) != (pageCreationPullProgress >= 1) {
            logger.debug("Page pull progress \(progress) offsetY=\(self.scrollView.contentOffset.y) contentH=\(self.scrollView.contentSize.height) viewportH=\(self.scrollView.bounds.height) insetTop=\(self.scrollView.contentInset.top) insetBottom=\(self.scrollView.contentInset.bottom)")
        }
        pageCreationPullProgress = progress
        pageCreationIndicator.update(progress: progress, armed: isPageCreationArmed)
        if progress >= 1, !isPageCreationArmed, pageCreationArmTask == nil {
            pageCreationArmTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(320))
                } catch {
                    return
                }
                guard let self,
                      self.scrollView.isDragging,
                      self.pageCreationPullProgress >= 1 else { return }
                self.pageCreationArmTask = nil
                self.isPageCreationArmed = true
                self.pageCreationIndicator.update(progress: 1, armed: true)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        } else if progress < 0.72 {
            pageCreationArmTask?.cancel()
            pageCreationArmTask = nil
            isPageCreationArmed = false
        }
    }

    private func finishPageCreationPull() {
        defer { resetPageCreationPull() }
        logger.info("Page pull released: armed=\(self.isPageCreationArmed) progress=\(self.pageCreationPullProgress) offsetY=\(self.scrollView.contentOffset.y)")
        guard mode == .pages,
              isPageCreationArmed,
              pageCreationPullProgress >= 1,
              let terminalID = orderedPageIDs.last,
              lastRequestedTerminalPageID != terminalID else { return }
        lastRequestedTerminalPageID = terminalID
        onRequestNextPage(terminalID)
    }

    private func resetPageCreationPull() {
        pageCreationArmTask?.cancel()
        pageCreationArmTask = nil
        pageCreationPullProgress = 0
        isPageCreationArmed = false
        pageCreationIndicator.update(progress: 0, armed: false)
    }

    private func centerZoomedContent() {
        if mode == .canvas {
            updateCanvasExtent()
            return
        }
        let horizontal = max(0, (bounds.width - scrollView.contentSize.width) / 2)
        let vertical = max(0, (bounds.height - scrollView.contentSize.height) / 2)
        let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        guard scrollView.contentInset != insets else { return }
        scrollView.contentInset = insets
        scrollView.scrollIndicatorInsets = insets
    }

    private func visibleContentCenter(zoomScale: CGFloat) -> CGPoint? {
        guard currentLayout != nil, zoomScale > 0 else { return nil }
        return CGPoint(
            x: (scrollView.contentOffset.x + bounds.midX) / zoomScale,
            y: (scrollView.contentOffset.y + bounds.midY) / zoomScale
        )
    }

    private func restoreVisibleCenter(_ center: CGPoint?, zoomScale: CGFloat) {
        guard let center else { return }
        let target = CGPoint(
            x: center.x * zoomScale - bounds.midX,
            y: center.y * zoomScale - bounds.midY
        )
        scrollView.setContentOffset(clampedContentOffset(target), animated: false)
    }

    private func clampedContentOffset(_ proposed: CGPoint) -> CGPoint {
        // The canvas's reach grows to wherever it's sent.
        if mode == .canvas { return proposed }
        let minimumX = -scrollView.contentInset.left
        let minimumY = -scrollView.contentInset.top
        let maximumX = max(minimumX, scrollView.contentSize.width - bounds.width + scrollView.contentInset.right)
        let maximumY = max(minimumY, scrollView.contentSize.height - bounds.height + scrollView.contentInset.bottom)
        return CGPoint(
            x: min(maximumX, max(minimumX, proposed.x)),
            y: min(maximumY, max(minimumY, proposed.y))
        )
    }

    private func clampNonPageCreationOverscroll() {
        let minimumX = -scrollView.contentInset.left
        let maximumX = max(
            minimumX,
            scrollView.contentSize.width - bounds.width + scrollView.contentInset.right
        )
        let minimumY = -scrollView.contentInset.top
        let corrected = CGPoint(
            x: min(maximumX, max(minimumX, scrollView.contentOffset.x)),
            y: max(minimumY, scrollView.contentOffset.y)
        )
        guard corrected != scrollView.contentOffset else { return }
        scrollView.contentOffset = corrected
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

#if DEBUG
// Scrolls the whole notebook down and back at a steady finger-like speed, counting frames that miss their deadline.
extension PagedNotebookCanvasContainerView {
    @MainActor private final class AutoScrollRun: NSObject {
        weak var owner: PagedNotebookCanvasContainerView?
        var link: CADisplayLink?
        var started: CFTimeInterval = 0
        var last: CFTimeInterval = 0
        var intervals: [(actual: CFTimeInterval, expected: CFTimeInterval)] = []

        @objc func step(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            if started == 0 { started = link.timestamp; last = link.timestamp }
            intervals.append((link.timestamp - last, link.targetTimestamp - link.timestamp))
            last = link.timestamp
            if !owner.autoScrollStep(elapsed: link.timestamp - started) {
                link.invalidate()
                report()
            }
        }

        func report() {
            let frames = intervals.dropFirst()
            let hitches = frames.filter { $0.actual > $0.expected * 1.5 }
            let hitchTime = hitches.reduce(0) { $0 + ($1.actual - $1.expected) }
            let duration = frames.reduce(0) { $0 + $1.actual }
            let worst = frames.map(\.actual).max() ?? 0
            let line = String(
                format: "ETCH-PERF frames=%d hitches=%d worst=%.1fms hitchRatio=%.1fms/s duration=%.1fs",
                frames.count, hitches.count, worst * 1000, duration > 0 ? hitchTime * 1000 / duration : 0, duration
            )
            print(line + String(format: " memory=%.0fMB", Self.footprintMB()))
            Logger(subsystem: "com.cadenwarren.etch", category: "perf").notice("\(line, privacy: .public)")
        }

        // The number iOS compares against its memory limit when deciding to end an app.
        static func footprintMB() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
            }
            return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
        }
    }

    @MainActor private static var autoScrollRun: AutoScrollRun?

    func runAutoScroll() {
        let factor = UserDefaults.standard.double(forKey: "EtchAutoScrollZoom")
        if factor > 0 {
            scrollView.setZoomScale(min(scrollView.maximumZoomScale, pageFitZoom * factor), animated: false)
            centerZoomedContent()
            updateRenderScale()
            print("ETCH-PERF zoom \(scrollView.zoomScale)")
        }
        let run = AutoScrollRun()
        run.owner = self
        let link = CADisplayLink(target: run, selector: #selector(AutoScrollRun.step(_:)))
        run.link = link
        Self.autoScrollRun = run
        link.add(to: .main, forMode: .common)
    }

    // Two passes down and up at 2400 pt/s; returns false when done.
    fileprivate func autoScrollStep(elapsed: CFTimeInterval) -> Bool {
        let top = -scrollView.contentInset.top
        let bottom = max(top, scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
        let span = bottom - top
        guard span > 0 else { return false }
        let travelled = CGFloat(elapsed) * 2400
        guard travelled < span * 4 else {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: top), animated: false)
            return false
        }
        let phase = travelled.truncatingRemainder(dividingBy: span * 2)
        let y = top + (phase <= span ? phase : span * 2 - phase)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
        return true
    }
}
#endif

extension PagedNotebookCanvasContainerView: UIScrollViewDelegate {
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { contentView }

    // The PKCanvasViews report here too (their delegate is this view); moving a canvas window isn't the page scrolling.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        if mode == .canvas {
            updateCanvasExtent()
        } else {
            clampNonPageCreationOverscroll()
        }
        updateActivePage()
        updatePictureDetail()
        updatePageCreationPull()
        onViewportChanged()
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        // Zooming out with ink rendered for a closer view would give the canvas window a backing far bigger than the
        // screen (past the GPU limit), so the canvas re-renders at each halving.
        if let surface = canvasSurface, surface.renderZoom > scrollView.zoomScale * 2 {
            logger.debug("Zoomed out to \(scrollView.zoomScale); re-rendering canvas ink from \(surface.renderZoom)")
            surface.setRenderZoom(scrollView.zoomScale)
        }
        centerZoomedContent()
        updateActivePage()
        updatePageCreationPull()
        onViewportChanged()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        cancelCanvasFlight()
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        guard scrollView === self.scrollView else { return }
        cancelCanvasFlight()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === self.scrollView else { return }
        finishPageCreationPull()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard scrollView === self.scrollView else { return }
        if mode == .pages {
            let settled = NotebookCanvasLayout.settledPageZoom(scale, fit: pageFitZoom)
            if settled != scale {
                logger.debug("Pinch let go at \(scale), near the page fit; settling on \(settled)")
                scrollView.setZoomScale(settled, animated: !Self.reducesMotion)
                if Self.reducesMotion { updateRenderScale() }
                return
            }
        }
        logger.debug("Zoom settled at \(scale); re-rendering ink at that scale")
        updateRenderScale()
    }
}

extension PagedNotebookCanvasContainerView: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              !page.isApplyingDrawing else { return }
        let drawing = page.drawing
        page.noteCanvasDrawing(drawing)
        onDrawingChanged(page.pageID, drawing)
        if !page.isUsingTool, page.drawingAtInteractionStart != nil {
            commitInteraction(on: page, reason: "drawing changed after the Pencil lifted")
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }) else { return }
        activePageID = page.pageID
        if page.drawingAtInteractionStart != nil {
            commitInteraction(on: page, reason: "next stroke began")
        }
        page.drawingAtInteractionStart = page.drawing
        page.isUsingTool = true
        logger.debug("Touch began on page \(page.pageID.uuidString, privacy: .public) holding \(page.drawing.strokes.count) strokes")
    }

    // On device PencilKit adds the finished stroke to `drawing` after this callback, so an unchanged drawing
    // here means the stroke is still on its way; canvasViewDrawingDidChange or the next stroke commits it.
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard let page = pageViews.values.first(where: { $0.canvasView === canvasView }),
              let before = page.drawingAtInteractionStart else { return }
        page.isUsingTool = false
        if page.drawing != before {
            commitInteraction(on: page, reason: "drawing changed before the Pencil lifted")
        }
    }

    // The scroll view stops listening while the Pencil writes, so the resting hand can't drag the page.
    private func pencilTouchBegan() {
        isPencilDown = true
        onPencilActivity(true)
        scrollUnlockTask?.cancel()
        scrollView.panGestureRecognizer.isEnabled = false
        scrollView.pinchGestureRecognizer?.isEnabled = false
    }

    private func pencilTouchEnded(_ touch: PencilTouchObserver.Touch) {
        finishColorPicker()
        isPencilDown = false
        onPencilActivity(false)
        lastPencilLiftAt = touch.endedAt
        scrollUnlockTask?.cancel()
        scrollUnlockTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled, !self.isPencilDown else { return }
            self.scrollView.panGestureRecognizer.isEnabled = true
            self.scrollView.pinchGestureRecognizer?.isEnabled = true
        }
        lastPencilTouch = touch
        // The commit replaces the preview; this only catches a stroke that never commits.
        if !holdPreviewViews.isEmpty || !holdPreviewLayers.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                self?.clearHoldPreview()
            }
        }
        guard configuration.kind == .eraser, touch.duration <= 0.3, touch.travel <= 12 else { return }
        logger.debug("Eraser tap at \(touch.location.debugDescription, privacy: .public) lasting \(touch.duration)")
        let page = pageViews.values.first { $0.bounds.contains($0.convert(touch.location, from: self)) }
            .map { InkGestureSession.EraserTapPage(pageID: $0.pageID, point: $0.convert(touch.location, from: self)) }
        onEraserTap(touch.endedAt, touch.endedAt - touch.duration, touch.location, page)
    }

    // While the Pencil rests, preview what lifting will do: scribbled ink fades out, a rough shape shows its clean form.
    private func pencilHeld(_ points: [CGPoint]) {
        guard colorPicker == nil, configuration.kind != .eraser, configuration.kind != .lasso, let last = points.last else { return }
        showHoldFeedback(at: last)
        guard let first = points.first,
              let surface = pageViews.values.first(where: { $0.bounds.contains($0.convert(first, from: self)) }) else { return }
        let pagePoints = points.map { surface.convert($0, from: self) }
        clearHoldPreview()
        if InkShapeRecognizer.isScribble(pagePoints) {
            let area = pagePoints.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -12, dy: -12)
            let content = surface.drawing.strokes.filter { $0.renderBounds.intersects(area) }.map(InkGestureSession.record(for:))
            let covered = InkShapeRecognizer.strokesScribbled(by: pagePoints, content: content)
            if !covered.isEmpty {
                logger.debug("Previewing scratch-out of \(covered.count) strokes")
                showErasePreview(of: covered, on: surface)
                return
            }
        }
        if let shape = InkShapeRecognizer.shape(for: pagePoints) {
            logger.debug("Previewing a clean \(shape.name, privacy: .public)")
            let outline = shape.outline()
            let preview = CAShapeLayer()
            preview.path = Self.path(through: outline)
            // The rough stroke pulls itself into the clean shape rather than the shape popping in.
            if !Self.reducesMotion {
                let morph = CABasicAnimation(keyPath: "path")
                morph.fromValue = Self.path(through: Self.resampled(pagePoints, count: 120))
                morph.toValue = Self.path(through: Self.resampled(outline, count: 120))
                morph.duration = 0.24
                morph.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                preview.add(morph, forKey: "morph")
            }
            preview.fillColor = UIColor.clear.cgColor
            preview.strokeColor = UIColor(EtchTheme.accent).withAlphaComponent(0.75).cgColor
            preview.lineWidth = 3
            preview.lineCap = .round
            preview.lineJoin = .round
            surface.layer.addSublayer(preview)
            holdPreviewLayers.append(preview)
        }
    }

    // A page added at the bottom rises into place. Layer animations leave the frame alone for layout.
    private static func slideIn(_ surface: NotebookPageSurfaceView) {
        guard !reducesMotion else { return }
        let rise = CASpringAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 90
        rise.toValue = 0
        rise.damping = 18
        rise.stiffness = 170
        rise.duration = rise.settlingDuration
        rise.isAdditive = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.25
        surface.layer.add(rise, forKey: "slide-in")
        surface.layer.add(fade, forKey: "fade-in")
    }

    static var reducesMotion: Bool { UIAccessibility.isReduceMotionEnabled || InkMotion.isStill }

    private static func path(through points: [CGPoint]) -> CGPath {
        let path = UIBezierPath()
        guard let first = points.first else { return path.cgPath }
        path.move(to: first)
        points.dropFirst().forEach { path.addLine(to: $0) }
        return path.cgPath
    }

    // Evenly spaced points along a polyline, so two shapes can be morphed point for point.
    static func resampled(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count > 1, count > 1 else { return Array(repeating: points.first ?? .zero, count: max(count, 1)) }
        let lengths = zip(points, points.dropFirst()).map { $0.distance(to: $1) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return Array(repeating: points[0], count: count) }
        var result: [CGPoint] = []
        var segment = 0
        var travelled: CGFloat = 0
        for index in 0..<count {
            let target = total * CGFloat(index) / CGFloat(count - 1)
            while segment < lengths.count - 1, travelled + lengths[segment] < target {
                travelled += lengths[segment]
                segment += 1
            }
            let t = lengths[segment] > 0 ? min(1, (target - travelled) / lengths[segment]) : 0
            let a = points[segment], b = points[segment + 1]
            result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return result
    }

    // Command ink lifts slightly, then shrinks into the status message at the bottom, so you see where it went.
    func dissolveInk(_ strokes: [PKStroke], on pageID: UUID) {
        guard let surface = pageViews[pageID], !strokes.isEmpty, window != nil else { return }
        let area = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }.insetBy(dx: -6, dy: -6)
        guard !area.isNull, area.width > 0, area.height > 0 else { return }
        let scale = max(1, (window?.screen.scale ?? 2) * scrollView.zoomScale)
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = PKDrawing(strokes: strokes).image(from: area, scale: scale)
        }
        guard let image else { return }
        let ghost = UIImageView(image: image)
        ghost.frame = surface.convert(area, to: self)
        ghost.isUserInteractionEnabled = false
        ghost.accessibilityElementsHidden = true
        addSubview(ghost)
        guard !Self.reducesMotion else {
            UIView.animate(withDuration: 0.15, animations: { ghost.alpha = 0 }, completion: { _ in ghost.removeFromSuperview() })
            return
        }
        let start = ghost.center
        let target = CGPoint(x: bounds.midX, y: bounds.maxY - 64)
        UIView.animateKeyframes(withDuration: 0.5, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.25) {
                ghost.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
                ghost.center = CGPoint(x: start.x, y: start.y - 6)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.25, relativeDuration: 0.75) {
                ghost.transform = CGAffineTransform(scaleX: 0.12, y: 0.12)
                ghost.center = target
            }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) {
                ghost.alpha = 0
            }
        } completion: { _ in
            // UIKit calls this on the main thread.
            MainActor.assumeIsolated { ghost.removeFromSuperview() }
        }
    }

    // Paints the covered strokes over in paper color, slightly thickened, so they read as already erased.
    private func showErasePreview(of strokeIDs: Set<UUID>, on surface: NotebookPageSurfaceView) {
        let paper = UIColor(red: 0.992, green: 0.978, blue: 0.941, alpha: 0.94)
        let strokes = surface.drawing.strokes.filter { strokeIDs.contains($0.id) }.map {
            PKStroke(ink: PKInk($0.ink.inkType, color: paper), path: $0.path, transform: $0.transform, mask: $0.mask)
        }
        let area = strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }.insetBy(dx: -4, dy: -4)
        var ink: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = PKDrawing(strokes: strokes).image(from: area, scale: surface.traitCollection.displayScale)
        }
        guard let ink else { return }
        let renderer = UIGraphicsImageRenderer(size: area.size)
        let dilated = renderer.image { _ in
            for dx in [-1.5, 0, 1.5] { for dy in [-1.5, 0, 1.5] { ink.draw(at: CGPoint(x: dx, y: dy)) } }
        }
        let ghost = UIImageView(image: dilated)
        ghost.frame = area
        ghost.isUserInteractionEnabled = false
        ghost.alpha = 0
        surface.addSubview(ghost)
        holdPreviewViews.append(ghost)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.12) { ghost.alpha = 1 }
    }

    private func clearHoldPreview() {
        holdPreviewViews.forEach { $0.removeFromSuperview() }
        holdPreviewLayers.forEach { $0.removeFromSuperlayer() }
        holdPreviewViews.removeAll()
        holdPreviewLayers.removeAll()
    }

    private func showHoldFeedback(at location: CGPoint) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: -14, y: -14, width: 28, height: 28)).cgPath
        ring.position = location
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(EtchTheme.accent).withAlphaComponent(0.55).cgColor
        ring.lineWidth = 2
        layer.addSublayer(ring)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.toValue = 1.5
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0
        ring.add(group, forKey: "hold")
        CATransaction.commit()
    }

    private func commitInteraction(on page: NotebookPageSurfaceView, reason: String) {
        guard let before = page.drawingAtInteractionStart else { return }
        page.drawingAtInteractionStart = nil
        let after = page.drawing
        guard before != after else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let hold = lastPencilTouch.map { abs(now - $0.endedAt) <= 0.6 ? $0.restingTime : 0 } ?? 0
        logger.debug("Committing Pencil interaction on page \(page.pageID.uuidString, privacy: .public): \(reason, privacy: .public), rested \(hold)")
        onStrokeCommitted(page.pageID, before, after, hold)
        clearHoldPreview()
    }
}

extension PagedNotebookCanvasContainerView: UIGestureRecognizerDelegate {
    // iPads report majorRadius in steps of about 10.4 pt, and a firmly pressed fingertip can read 31; a resting palm
    // reads larger.
    static let palmRadius: CGFloat = 42

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UIScreenEdgePanGestureRecognizer {
            // A palm drifting off the edge mid-word shouldn't pull out the notebook list.
            let recentlyWriting = isPencilDown || touch.timestamp - lastPencilLiftAt < 3
            return touch.type != .pencil && !(recentlyWriting && touch.majorRadius > Self.palmRadius)
        }
        if gestureRecognizer === selectionPress {
            // Keyed on the recognizer's state, not activeGrip: a press that failed before its action ran leaves the
            // grip behind, and must not block every later drag.
            guard selectionPress.state == .possible, touch.type == .direct, !isPencilDown,
                  !(touch.majorRadius > Self.palmRadius && touch.timestamp - lastPencilLiftAt < 3),
                  selectionContains(touch.location(in: self)) else { return false }
            activeGrip = (touch.location(in: self), false)
            return true
        }
        if gestureRecognizer === selectionPinch || gestureRecognizer === selectionRotation {
            // Both fingers have to be on the selection, or on it while the first is already holding it.
            // A third finger is a three-finger tap for undo, not part of the pinch.
            guard gestureRecognizer.numberOfTouches < 2 else { return false }
            let accepts = touch.type == .direct && !isPencilDown && (activeGrip != nil || activePinch != nil || selectionContains(touch.location(in: self)))
            logger.debug("Selection \(gestureRecognizer === self.selectionPinch ? "pinch" : "rotation", privacy: .public) \(accepts ? "takes" : "skips", privacy: .public) a touch at \(touch.location(in: self).debugDescription, privacy: .public)")
            return accepts
        }
        guard fingerTapRecognizers.contains(where: { $0 === gestureRecognizer }) else { return true }
        // Only while writing, since that's when a hand rests on the glass.
        if touch.majorRadius > Self.palmRadius, isPencilDown || touch.timestamp - lastPencilLiftAt < 3 {
            logger.debug("Ignoring a \(touch.majorRadius) pt touch as a resting hand")
            return false
        }
        if isPencilDown { return false }
        let key = ObjectIdentifier(gestureRecognizer)
        if gestureRecognizer.numberOfTouches == 0 || fingerTouchBeganAt[key] == nil || gestureRecognizer.state == .possible {
            fingerTouchBeganAt[key] = touch.timestamp
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Holding a selection excludes scrolling and zooming, but taps on it still go through.
        let selectionRecognizers: [UIGestureRecognizer] = [selectionPress, selectionPinch, selectionRotation]
        let mine = selectionRecognizers.contains { $0 === gestureRecognizer }
        if mine || selectionRecognizers.contains(where: { $0 === otherGestureRecognizer }) {
            let other = mine ? otherGestureRecognizer : gestureRecognizer
            return selectionRecognizers.contains { $0 === other } || fingerTapRecognizers.contains { $0 === other } || other is PencilTouchObserver
        }
        return true
    }
}

// Watches Pencil touches without claiming them, so taps that leave no ink still report where and how long they were.
@MainActor
private final class PencilTouchObserver: UIGestureRecognizer {
    struct Touch {
        let location: CGPoint
        let duration: TimeInterval
        let travel: CGFloat
        let endedAt: TimeInterval
        let restingTime: TimeInterval
    }

    var onTouchBegan: () -> Void = {}
    var onTouchEnded: (Touch) -> Void = { _ in }
    var onHold: ([CGPoint]) -> Void = { _ in }
    var onHoldReleased: () -> Void = {}
    // The tip pressed and kept still from the start: the color picker.
    var onStillPress: (CGPoint) -> Void = { _ in }
    var onMoved: (CGPoint) -> Void = { _ in }
    // Short, so hold, slide and lift fit in half a second; writing never rests this long without moving at its start.
    static let stillPressDuration: TimeInterval = 0.25
    private var stillPressTask: Task<Void, Never>?
    private var points: [CGPoint] = []
    private var holdFired = false
    var holdThreshold: TimeInterval = 0.25
    private var startedAt: TimeInterval = 0
    private var lastLocation = CGPoint.zero
    private var travel: CGFloat = 0
    private var restAnchor = CGPoint.zero
    private var restStartedAt: TimeInterval = 0
    private var holdTask: Task<Void, Never>?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        startedAt = touch.timestamp
        lastLocation = touch.location(in: view)
        travel = 0
        restAnchor = lastLocation
        restStartedAt = touch.timestamp
        points = [lastLocation]
        holdFired = false
        holdTask?.cancel()
        stillPressTask?.cancel()
        stillPressTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.stillPressDuration))
            guard let self, !Task.isCancelled, self.state == .possible, self.travel < 6 else { return }
            self.onStillPress(self.lastLocation)
        }
        onTouchBegan()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let location = touch.location(in: view)
        points += (event.coalescedTouches(for: touch) ?? [touch]).map { $0.location(in: view) }
        travel += hypot(location.x - lastLocation.x, location.y - lastLocation.y)
        lastLocation = location
        if travel >= 6 { stillPressTask?.cancel() }
        onMoved(location)
        guard hypot(location.x - restAnchor.x, location.y - restAnchor.y) > 4 else { return }
        restAnchor = location
        restStartedAt = touch.timestamp
        if holdFired {
            // Drawing on after a hold cancels it: the previewed erase or shape is undone.
            holdFired = false
            onHoldReleased()
        }
        guard travel >= 20 else { return }
        // Fire the hold cue while the Pencil is still down, so the writer knows lifting now will snap or erase.
        holdTask?.cancel()
        let threshold = holdThreshold
        holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(threshold))
            guard let self, !Task.isCancelled, self.state == .possible else { return }
            self.holdFired = true
            self.onHold(self.points)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        holdTask?.cancel()
        stillPressTask?.cancel()
        if let touch = touches.first {
            onTouchEnded(Touch(
                location: lastLocation,
                duration: touch.timestamp - startedAt,
                travel: travel,
                endedAt: touch.timestamp,
                restingTime: travel >= 20 ? touch.timestamp - restStartedAt : 0
            ))
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        holdTask?.cancel()
        stillPressTask?.cancel()
        if let touch = touches.first {
            onTouchEnded(Touch(location: lastLocation, duration: touch.timestamp - startedAt, travel: travel, endedAt: touch.timestamp, restingTime: 0))
        }
        state = .failed
    }
}

// The endless canvas surface reaches past the content view, left of and above the sheet; UIKit's hit test would stop
// at the content view's bounds there and touches would never reach the canvas.
@MainActor
private final class NotebookContentView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) || subviews.contains { !$0.isHidden && $0.frame.contains(point) }
    }
}

// Drives a recenter frame by frame: the center moves evenly in page points and the zoom evenly in log space.
@MainActor
private final class CanvasFlight: NSObject {
    static let duration: CFTimeInterval = 0.45
    private let from: (center: CGPoint, zoom: CGFloat)
    private let to: (center: CGPoint, zoom: CGFloat)
    private let step: (CGPoint, CGFloat, Bool) -> Void
    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval?

    init(from: (CGPoint, CGFloat), to: (CGPoint, CGFloat), step: @escaping (CGPoint, CGFloat, Bool) -> Void) {
        self.from = (from.0, max(from.1, 0.0001))
        self.to = (to.0, max(to.1, 0.0001))
        self.step = step
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    // The display link holds its target, so it must be invalidated to let go.
    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let start = startedAt ?? link.timestamp
        startedAt = start
        let t = min(1, (link.timestamp - start) / Self.duration)
        let eased = CGFloat(t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
        let zoom = exp(log(from.zoom) + (log(to.zoom) - log(from.zoom)) * eased)
        let center = CGPoint(
            x: from.center.x + (to.center.x - from.center.x) * eased,
            y: from.center.y + (to.center.y - from.center.y) * eased
        )
        if t >= 1 { stop() }
        step(center, zoom, t >= 1)
    }
}

@MainActor
private final class PageCreationPullIndicatorView: UIView {
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(EtchTheme.elevatedPanel).withAlphaComponent(0.96)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor(EtchTheme.line).cgColor
        alpha = 0
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Pull to add a page"

        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textAlignment = .center
        label.textColor = UIColor(EtchTheme.ink)
        label.text = "Pull to add a page"
        addSubview(label)

        progressView.trackTintColor = UIColor(EtchTheme.line).withAlphaComponent(0.45)
        progressView.progressTintColor = UIColor(EtchTheme.accent)
        progressView.layer.cornerRadius = 2
        progressView.clipsToBounds = true
        addSubview(progressView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 12, y: 6, width: bounds.width - 24, height: 27)
        progressView.frame = CGRect(x: 20, y: 36, width: bounds.width - 40, height: 4)
    }

    func update(progress: CGFloat, armed: Bool) {
        progressView.setProgress(Float(progress), animated: true)
        if armed {
            label.text = "Release to add a page"
        } else if progress >= 1 {
            label.text = "Hold to add a page"
        } else {
            label.text = "Pull to add a page"
        }
        accessibilityValue = armed ? "Ready" : "\(Int(progress * 100)) percent"
        UIView.animate(withDuration: 0.14) {
            self.alpha = progress > 0.04 ? 1 : 0
            self.transform = progress > 0.04 ? .identity : CGAffineTransform(translationX: 0, y: 12)
        }
    }
}

@MainActor
// PencilKit pops its own edit menu (Select All, Insert Space) on taps that belong to Etch's gestures; Etch has its own
// selection and menu, so the canvas offers none.
// Two fingers landing together on a selection pinch the selection, so the page's zoom stands aside for them.
final class NotebookScrollView: UIScrollView {
    var pinchBelongsElsewhere: (CGPoint) -> Bool = { _ in false }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchGestureRecognizer, pinchBelongsElsewhere(gestureRecognizer.location(in: superview)) {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

final class EtchCanvasView: PKCanvasView {
    // PencilKit's own taps open "Select All / Insert Space" from a subview; Etch selects with loops instead.
    static let systemTapNames: Set<String> = [
        "com.apple.PencilKit.progressiveTaps",
        "com.apple.PencilKit.longPressToSelectToken",
        "com.apple.PencilKit.modifySelection",
        "com.apple.PencilKit.noOpTap"
    ]

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { false }

    override func addInteraction(_ interaction: UIInteraction) {
        guard !(interaction is UIEditMenuInteraction) else { return }
        super.addInteraction(interaction)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        suppressSystemMenus()
    }

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        suppressSystemMenus()
    }

    func suppressSystemMenus() {
        var removed = 0
        func walk(_ view: UIView) {
            for interaction in view.interactions where interaction is UIEditMenuInteraction {
                view.removeInteraction(interaction)
                removed += 1
            }
            for recognizer in view.gestureRecognizers ?? [] where recognizer.isEnabled && Self.systemTapNames.contains(recognizer.name ?? "") {
                recognizer.isEnabled = false
                removed += 1
            }
            view.subviews.forEach(walk)
        }
        walk(self)
        if removed > 0 { Logger(subsystem: "com.cadenwarren.etch", category: "canvas").debug("Turned off \(removed) PencilKit menu interactions and taps") }
    }
}

private final class NotebookPageSurfaceView: UIView, UIPencilInteractionDelegate {
    let pageID: UUID
    let paperView = PaperBackgroundView()
    let imagesView = PlacedImagesView()
    let canvasView: PKCanvasView = EtchCanvasView()
    var isApplyingDrawing = false
    var drawingAtInteractionStart: PKDrawing?
    var isUsingTool = false
    var minimumPageSize = CGSize.zero
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    // What was last handed to PencilKit; every SwiftUI update passes all pages again, and re-applying is costly.
    private var appliedDrawing: PKDrawing?
    private var appliedConfiguration: DrawingToolConfiguration?
    private var appliedChrome: Bool?

    init(pageID: UUID) {
        self.pageID = pageID
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false

        paperView.isUserInteractionEnabled = false
        addSubview(paperView)
        addSubview(imagesView)

        // Paper is always light; without this PencilKit inverts dark ink in Dark Mode and black reads as gray.
        overrideUserInterfaceStyle = .light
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
        canvasView.contentInsetAdjustmentBehavior = .never
        canvasView.showsVerticalScrollIndicator = false
        canvasView.showsHorizontalScrollIndicator = false
        addSubview(canvasView)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        canvasView.addInteraction(pencilInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // An endless canvas page: its bounds are everything the canvas can reach, in page points (reaching negative
    // ones), and the paper and PencilKit cover only the screen's part of it.
    var isEndless = false {
        didSet {
            guard isEndless != oldValue else { return }
            let page = drawing
            inkShift = isEndless ? NotebookCanvasLayout.canvasInkOffset : 0
            shiftCache = nil
            if !page.strokes.isEmpty {
                isApplyingDrawing = true
                canvasView.drawing = NotebookCanvasLayout.shiftedInk(page, by: inkShift)
                isApplyingDrawing = false
            }
            canvasWindow = nil
            setRenderZoom(requestedRenderZoom)
            setNeedsLayout()
        }
    }
    // How far the PKCanvasView's ink sits from page coordinates; zero for a paper page.
    private var inkShift: CGFloat = 0
    private var shiftCache: (canvas: PKDrawing, page: PKDrawing)?

    // The page's ink in page coordinates. Read through here, never from canvasView.drawing. Cached per canvas drawing
    // so reads of an unchanged canvas compare equal, as PencilKit's own drawing does.
    var drawing: PKDrawing {
        let shown = canvasView.drawing
        guard inkShift != 0 else { return shown }
        if let cache = shiftCache, cache.canvas == shown { return cache.page }
        let page = NotebookCanvasLayout.shiftedInk(shown, by: -inkShift)
        shiftCache = (shown, page)
        return page
    }
    // Endless mode: the page area on screen. Sized to the screen, PencilKit's backing stays screen-sized at any zoom.
    private(set) var canvasWindow: CGRect?

    func setCanvasWindow(_ area: CGRect) {
        guard isEndless, area != canvasWindow, area.width > 0, area.height > 0 else { return }
        canvasWindow = area
        layoutPaper()
        layoutCanvas()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if isEndless {
            imagesView.frame = CGRect(origin: .zero, size: minimumPageSize)
            layoutPaper()
        } else {
            paperView.frame = bounds
            imagesView.frame = bounds
        }
        layoutCanvas()
    }

    private func layoutPaper() {
        guard isEndless, let area = canvasWindow else { return }
        // A picture belongs to the sheet itself rather than stretched over whatever is on screen.
        let frame = paperView.asset != nil
            ? CGRect(origin: .zero, size: minimumPageSize)
            : NotebookCanvasLayout.paperFrame(current: paperView.frame, covering: area, spacing: PaperBackgroundView.spacing)
        if paperView.frame != frame { paperView.frame = frame }
    }

    // The canvas covers `area` (the page, or the endless canvas's window) at `renderZoom` of its size with PencilKit
    // zoomed to match and scrolled to the area's origin, then is scaled back to page points; the outer scroll view's
    // zoom then shows its tiles at one tile pixel per screen pixel.
    private func layoutCanvas() {
        let area = isEndless ? (canvasWindow ?? bounds) : bounds
        let zoom = NotebookCanvasLayout.cappedRenderZoom(renderZoom, pageSize: area.size, screenScale: window?.screen.scale ?? traitCollection.displayScale)
        if canvasView.zoomScale != zoom || canvasView.minimumZoomScale != zoom || canvasView.maximumZoomScale != zoom {
            canvasView.transform = .identity
            canvasView.minimumZoomScale = zoom
            canvasView.maximumZoomScale = zoom
            canvasView.zoomScale = zoom
        }
        // The same area in PencilKit's drawing coordinates, where the ink sits shifted.
        let inked = area.offsetBy(dx: inkShift, dy: inkShift)
        canvasView.transform = CGAffineTransform(scaleX: 1 / zoom, y: 1 / zoom)
        canvasView.bounds.size = CGSize(width: area.width * zoom, height: area.height * zoom)
        canvasView.contentSize = CGSize(width: max(inked.maxX, 1) * zoom, height: max(inked.maxY, 1) * zoom)
        canvasView.contentOffset = CGPoint(x: inked.minX * zoom, y: inked.minY * zoom)
        canvasView.center = CGPoint(x: area.midX, y: area.midY)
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
        if appliedChrome != showsPageChrome {
            appliedChrome = showsPageChrome
            paperView.layer.shadowColor = showsPageChrome ? UIColor.black.cgColor : UIColor.clear.cgColor
            paperView.layer.shadowOpacity = showsPageChrome ? 0.13 : 0
            paperView.layer.shadowRadius = showsPageChrome ? 18 : 0
            paperView.layer.shadowOffset = showsPageChrome ? CGSize(width: 0, height: 7) : .zero
        }

        if appliedDrawing != drawing {
            Logger(subsystem: "com.cadenwarren.etch", category: "canvas").debug("Page update sets \(drawing.strokes.count) strokes; canvas had \(self.canvasView.drawing.strokes.count), ink shifted \(self.inkShift)")
            setDrawing(drawing)
        }
        guard appliedConfiguration != configuration else { return }
        appliedConfiguration = configuration
        canvasView.drawingPolicy = configuration.fingerDrawing ? .anyInput : .pencilOnly
        switch configuration.kind {
        case .pen:
            canvasView.tool = PKInkingTool(DrawingToolConfiguration.penInk, color: configuration.color, width: configuration.width)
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

    func setDrawing(_ drawing: PKDrawing) {
        let shown = self.drawing
        appliedDrawing = drawing
        isApplyingDrawing = true
        // A PKDrawing carries its edit history and merges with newer versions of itself: an undo that puts back an
        // older copy gets merged with the canvas's state on the next stroke, and the undone ink returns. A new drawing
        // holding the same strokes has no history to merge, so it replaces the page outright.
        canvasView.drawing = PKDrawing(strokes: NotebookCanvasLayout.shiftedInk(drawing, by: inkShift).strokes)
        isApplyingDrawing = false
        // A touch still open (one that erased nothing stays open) would otherwise report this change as the writer's.
        if let start = drawingAtInteractionStart {
            drawingAtInteractionStart = Self.rebased(start, from: shown, to: self.drawing)
        }
    }

    // Applies the app's change (shown -> drawing) to a touch's starting drawing, keeping what the touch itself did.
    static func rebased(_ start: PKDrawing, from shown: PKDrawing, to drawing: PKDrawing) -> PKDrawing {
        if start.strokes.map(\.id) == shown.strokes.map(\.id) { return drawing }
        let shownIDs = Set(shown.strokes.map(\.id))
        let drawingIDs = Set(drawing.strokes.map(\.id))
        let kept = start.strokes.filter { !shownIDs.contains($0.id) || drawingIDs.contains($0.id) }
        let keptIDs = Set(kept.map(\.id))
        let added = drawing.strokes.filter { !shownIDs.contains($0.id) && !keptIDs.contains($0.id) }
        return PKDrawing(strokes: kept + added)
    }

    // Ink drawn on the canvas is already there; remembering it stops the next update from setting it again.
    func noteCanvasDrawing(_ drawing: PKDrawing) {
        appliedDrawing = drawing
    }

    func isShowing(_ drawing: PKDrawing) -> Bool { appliedDrawing == drawing }

    private(set) var renderZoom: CGFloat = 1
    private var requestedRenderZoom: CGFloat = 1

    // Capped so a page zoomed far in doesn't ask PencilKit for enormous tiles. The endless canvas's window is only
    // screen-sized, so it follows the zoom all the way, with a relative tolerance since its zoom reaches 0.05.
    func setRenderZoom(_ zoom: CGFloat) {
        requestedRenderZoom = zoom
        let clamped = isEndless
            ? min(max(zoom, NotebookCanvasLayout.canvasMinimumZoom), NotebookCanvasLayout.canvasMaximumZoom)
            : min(max(zoom, 0.25), 3)
        guard abs(clamped - renderZoom) > (isEndless ? renderZoom * 0.01 : 0.01) else { return }
        renderZoom = clamped
        setNeedsLayout()
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }
}

// The inks shown when the Pencil tip is held still: a column over the tip, under it near the top of the screen.
final class PencilColorPickerView: UIView {
    // Nearest the tip first: black and blue above it, red and green below.
    static let inks: [InkNamedColor] = [.black, .blue, .red] + ["forest green"].compactMap(InkColorCatalog.color(named:))
    static let cell: CGFloat = 44
    // Center of each ink's slot from the tip, so the slide is short and straight up or down.
    static let offsets: [CGFloat] = [-58, -106, 58, 106]

    var origin: CGPoint = .zero
    var stoppedInk = false
    var highlighted: Int? {
        didSet { updateHighlight() }
    }
    private var swatches: [UIView] = []
    private var slotCenters: [CGPoint] = []

    init(colors: [InkNamedColor], current: UIColor) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for (index, color) in colors.enumerated() {
            let swatch = UIView(frame: CGRect(x: 0, y: 0, width: Self.cell - 12, height: Self.cell - 12))
            swatch.backgroundColor = color.uiColor
            swatch.layer.cornerRadius = (Self.cell - 12) / 2
            swatch.layer.borderColor = UIColor.white.cgColor
            swatch.layer.borderWidth = color.uiColor.isEqual(current) ? 3 : 2
            swatch.layer.shadowColor = UIColor.black.cgColor
            swatch.layer.shadowOpacity = 0.22
            swatch.layer.shadowRadius = 6
            swatch.layer.shadowOffset = CGSize(width: 0, height: 2)
            swatch.tag = index
            addSubview(swatch)
            swatches.append(swatch)
        }
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Slot centers from the tip: two above and two below, or all four on one side when the tip is too close to an edge.
    static func offsets(for tip: CGPoint, in area: CGRect) -> [CGFloat] {
        let oneSide: [CGFloat] = [58, 106, 154, 202]
        let far = (offsets.map(abs).max() ?? 0) + cell / 2
        if tip.y - far < area.minY + 8 { return oneSide }
        if tip.y + far > area.maxY - 8 { return oneSide.map { -$0 } }
        return offsets
    }

    static func frame(for tip: CGPoint, in area: CGRect) -> CGRect {
        let ys = offsets(for: tip, in: area)
        let top = min(ys.min() ?? 0, 0) - cell / 2, bottom = max(ys.max() ?? 0, 0) + cell / 2
        let x = min(max(tip.x - cell / 2, area.minX + 8), area.maxX - cell - 8)
        return CGRect(x: x, y: tip.y + top, width: cell, height: bottom - top)
    }

    func place(tip: CGPoint, in area: CGRect) {
        origin = tip
        frame = Self.frame(for: tip, in: area)
        slotCenters = Self.offsets(for: tip, in: area).map { CGPoint(x: bounds.midX, y: tip.y - frame.minY + $0) }
        for (swatch, center) in zip(swatches, slotCenters) { swatch.center = center }
    }

    // The ink a point in this view's coordinates is on; nothing near the tip itself, so lifting without sliding
    // picks nothing.
    func cellIndex(at point: CGPoint) -> Int? {
        // Narrow sideways: a slide to an ink goes straight up or down, while a letter started after a pause drifts sideways.
        guard point.x >= -14, point.x <= bounds.width + 14 else { return nil }
        return slotCenters.indices.first { abs(point.y - slotCenters[$0].y) <= Self.cell / 2 + 2 }
    }

    private func updateHighlight() {
        for (index, swatch) in swatches.enumerated() {
            swatch.transform = index == highlighted ? CGAffineTransform(scaleX: 1.35, y: 1.35) : .identity
        }
    }
}
