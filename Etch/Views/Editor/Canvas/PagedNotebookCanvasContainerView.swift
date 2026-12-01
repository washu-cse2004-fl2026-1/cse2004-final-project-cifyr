import OSLog
import PencilKit
import UIKit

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
    let scrollView = NotebookScrollView()
    let contentView = NotebookContentView()
    var pageViews: [UUID: NotebookPageSurfaceView] = [:]
    // What each surface was last given. SwiftUI hands every page back on each pass; one that's unchanged is skipped.
    var appliedPages: [UUID: NotebookCanvasPage] = [:]
    // Canvas mode: the page points the scroll view can currently reach, and the zoom the page opens at.
    var canvasExtent: CGRect?
    var canvasHomeZoom: CGFloat = 1
    var canvasFlight: CanvasFlight?
    var orderedPageIDs: [UUID] = []
    var mode = NotebookCanvasMode.pages
    var configuration = DrawingToolConfiguration(kind: .pen, color: .black, width: 7, fingerDrawing: false)
    var currentLayout: NotebookCanvasLayout?
    var pageSizes: [CGSize] = []
    var appliedMinimumZoom: CGFloat?
    // The zoom that shows one whole page; the canvas's opening zoom in canvas mode.
    var pageFitZoom: CGFloat { appliedMinimumZoom ?? scrollView.minimumZoomScale }
    var lastRequestedTerminalPageID: UUID?
    var previousActivePageID: UUID?
    var pageCreationPull = PageCreationPull()
    // Flick speed at the last lift, in points per millisecond toward the pull.
    var pageCreationReleaseVelocity: CGFloat = 0
    let pageCreationIndicator = PageCreationPullIndicatorView()
    let logger = Logger(subsystem: "com.cadenwarren.etch", category: "canvas")
    var lastPencilTouch: PencilTouchObserver.Touch?
    var holdPreviewViews: [UIView] = []
    // The strokes a scratch-out being drawn is fading, so the preview is redrawn only when that changes.
    var scratchPreview: Set<UUID> = []
    // Page ink bounds for that check, which runs every 120 ms while a scribble is drawn.
    var scratchInkBounds = StrokeBoundsCache()
    // A held stroke that snapped to a clean shape, following the tip until it lifts.
    var liveShape: LiveShape?
    // The snap took this touch's ink from PencilKit, so no stroke will land for it.
    var shapeTakesTouch = false
    // The page whose shape handle the Pencil is dragging.
    var handlePageID: UUID?

    var onDrawingChanged: (UUID, PKDrawing) -> Void = { _, _ in }
    var onStrokeCommitted: (UUID, PKDrawing, PKDrawing, TimeInterval) -> Void = { _, _, _, _ in }
    var onShapePlaced: (UUID, String) -> Void = { _, _ in }
    // The Pencil landed at a page point: true when it's on a shape's handle (within the reach, in page points) and the
    // touch now drags it. Moves and the lift follow in page points; the lift says whether the system cancelled it.
    var onShapeHandleBegan: (UUID, CGPoint, CGFloat) -> Bool = { _, _, _ in false }
    var onShapeHandleMoved: (CGPoint) -> Void = { _ in }
    var onShapeHandleEnded: (Bool) -> Void = { _ in }
    var onRequestNextPage: (UUID) -> Void = { _ in }
    var onActivePageChanged: (UUID) -> Void = { _ in }
    var onPencilAction: (UIPencilPreferredAction) -> Void = { _ in }
    var onFingerTap: (UUID?, CGPoint) -> Void = { _, _ in }
    var onEraserTap: (TimeInterval, TimeInterval, CGPoint, InkGestureSession.EraserTapPage?) -> Void = { _, _, _, _ in }
    var onViewportChanged: () -> Void = {}
    var onEdgeSwipe: () -> Void = {}
    var onPencilActivity: (Bool) -> Void = { _ in }
    // Live writing: the page a stroke is on and its points in page points as the tip moves; true at the lift. Nil
    // when the notebook isn't shared, so nothing is converted for nobody.
    var onLivePoints: ((UUID, [CGPoint], Bool) -> Void)?
    var livePointsPage: UUID?
    // A scroll or zoom this view started with animation is still moving the page.
    var animatesScroll = false
    // Whether a point in this view's points is on the selection the overlay draws.
    var selectionContains: (CGPoint) -> Bool = { _ in false }
    // Translation in page points: `.began` once on the first movement, then `.changed`, then `.ended` on lift.
    var onSelectionDrag: (CGPoint, SelectionDragPhase) -> Void = { _, _ in }
    var onSelectionPinch: (SelectionPinch, SelectionDragPhase) -> Void = { _, _ in }
    let selectionPress = UILongPressGestureRecognizer()
    let selectionPinch = UIPinchGestureRecognizer()
    let selectionRotation = UIRotationGestureRecognizer()
    var activeGrip: (start: CGPoint, moved: Bool)?
    var activePinch: (anchor: CGPoint, last: CGPoint, began: Bool)?
    var lifted: (pageID: UUID, view: UIImageView?, area: CGRect, images: [UUID: CGRect])?
    var history = CanvasHistoryActions() {
        didSet { undoBridge.actions = history }
    }
    private let undoBridge = EditorUndoBridge()
    var fingerTapRecognizers: [UIGestureRecognizer] = []
    var fingerTouchBeganAt: [ObjectIdentifier: TimeInterval] = [:]
    // The largest touch each tap recognizer has taken for the tap now on the glass.
    var fingerTouchRadius: [ObjectIdentifier: CGFloat] = [:]
    var isPencilDown = false
    var isPencilHovering = false
    var lastPencilLiftAt: TimeInterval = -.infinity
    // When the page or a selection last began a pinch or a scroll; a two-finger tap whose fingers were down then was it.
    var lastPinchBeganAt: TimeInterval = -.infinity
    var renderAfterLiftTask: Task<Void, Never>?
    // The scroll indicator sits under the writing palm, so it stays hidden while writing and a moment after.
    var hidesIndicatorForWriting = false
    var indicatorReturnTask: Task<Void, Never>?
    let edgeSwipe = UIScreenEdgePanGestureRecognizer()
    var holdPreviewTimeout: Task<Void, Never>?
    let palmTouches = PalmTouchObserver()
    // Off unless fingers draw (the iPhone); then they stream to live writing as the Pencil's touches do.
    let fingerPoints = FingerPointObserver()
    // Rests, holds and live points of the tip; on the iPhone, where a finger is the pen, of the finger too.
    let pencilTouches = PencilTouchObserver()
    // Re-zooming PencilKit's canvas while a stroke is live drops ink, so a zoom change waits for the lift.
    var renderScaleWaitsForLift = false
    var lastViewportLog: TimeInterval = 0
    // The zoom ink renders at once the page is at rest; pages take it as they come near the screen.
    var targetRenderZoom: CGFloat = 1
    // The pages the last picture-detail pass found within reach of the screen, by index; nil asks for every page.
    var detailRange: Range<Int>?

    override var undoManager: UndoManager? { undoBridge }
    // Two- and three-finger taps are Etch's undo and redo; the system's three-finger gestures would undo a second time.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    var activePageID: UUID?
    var zoomScale: CGFloat { scrollView.zoomScale }
    // The Pencil is down, or a stroke it drew hasn't landed in its page's drawing yet (on an iPad it lands after the
    // lift). Swapping a page's drawing now can drop that stroke.
    var hasInkInFlight: Bool { isPencilDown || pageViews.values.contains(where: \.hasInkInFlight) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = GraphitePaper.toothedColor(UIColor(EtchTheme.shell))
        clipsToBounds = true

        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = true
        scrollView.bounces = true
        scrollView.bouncesZoom = false
        // UIKit snaps any rate to .normal (0.998) or .fast (0.99), so a throw keeps .normal's curve and is shortened
        // to the rate's distance in scrollViewWillEndDragging.
        scrollView.decelerationRate = .normal
        logger.info("Scroll deceleration rate \(Self.decelerationRate) (throws projected; UIKit runs .normal)")
        // A mostly vertical drag on a zoomed page stays vertical instead of wobbling sideways.
        scrollView.isDirectionalLockEnabled = true
        scrollView.delaysContentTouches = false
        scrollView.canCancelContentTouches = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.maximumZoomScale = NotebookCanvasLayout.pageMaximumZoom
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

        // Two fingers undo and three redo, as in other ink apps (in simulated first use, people tried two first). A pinch
        // that barely moves also reads as a two-finger tap, so that one only counts when quick (handleHistoryTap).
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleHistoryTap(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        let threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleHistoryTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        for recognizer in [twoFingerTap, threeFingerTap] {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        fingerTapRecognizers = [fingerTap, twoFingerTap, threeFingerTap]

        // A finger on a selection grabs it on touch-down, so a drag moves it from the first point with no slop.
        selectionPress.addTarget(self, action: #selector(handleSelectionPress(_:)))
        selectionPress.minimumPressDuration = 0
        selectionPress.allowableMovement = .greatestFiniteMagnitude
        selectionPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        selectionPress.delegate = self
        addGestureRecognizer(selectionPress)
        scrollView.pinchBelongsElsewhere = { [weak self] touches in
            guard let self else { return false }
            let holding = self.activeGrip != nil && [.began, .changed].contains(self.selectionPress.state)
            return Self.pinchBelongsToSelection(touches: touches, holdingSelection: holding, contains: self.selectionContains)
        }
        for recognizer in [selectionPinch, selectionRotation] as [UIGestureRecognizer] {
            recognizer.addTarget(self, action: #selector(handleSelectionPinch(_:)))
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }

        edgeSwipe.addTarget(self, action: #selector(handleEdgeSwipe(_:)))
        edgeSwipe.edges = .left
        edgeSwipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        edgeSwipe.delegate = self
        addGestureRecognizer(edgeSwipe)

        // A system double-tap recognizer also fires on short letter strokes like the stem and dot of an "i",
        // so tip taps are judged from their size instead: ink marks in the session, touches here for the eraser.
        pencilTouches.delegate = self
        pencilTouches.onTouchBegan = { [weak self] in self?.pencilTouchBegan() }
        pencilTouches.onTouchEnded = { [weak self] touch in self?.pencilTouchEnded(touch) }
        pencilTouches.onTouchAbandoned = { [weak self] in self?.pencilTouchAbandoned() }
        pencilTouches.onHold = { [weak self] points in self?.pencilHeld(points) }
        pencilTouches.onDrawing = { [weak self] points in self?.pencilDrawing(points) }
        pencilTouches.onPoints = { [weak self] points, ended in self?.livePoints(points, ended: ended) }
        pencilTouches.onHoldReleased = { [weak self] in self?.clearHoldPreview() }
        pencilTouches.onHoldMoved = { [weak self] location in self?.moveLiveShape(to: location) ?? false }
        pencilTouches.claimsTouch = { [weak self] location in self?.pencilGrabsShapeHandle(at: location) ?? false }
        pencilTouches.onClaimedMove = { [weak self] location in self?.dragShapeHandle(to: location) }
        pencilTouches.onClaimedEnd = { [weak self] cancelled in self?.releaseShapeHandle(cancelled: cancelled) }
        pencilTouches.holdThreshold = InkGestureSession.holdThreshold
        #if DEBUG
        // The simulator has no Pencil; with this a UI test's finger rests, holds and lifts as the Pencil would.
        if UserDefaults.standard.bool(forKey: "EtchUITestFingerIsPencil") {
            pencilTouches.allowedTouchTypes += [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        }
        #endif
        addGestureRecognizer(pencilTouches)
        fingerPoints.delegate = self
        fingerPoints.onPoints = { [weak self] points, ended in self?.livePoints(points, ended: ended) }
        fingerPoints.isEnabled = false
        addGestureRecognizer(fingerPoints)

        // Between words the scroll view listens again, and a resting palm that shifts would drag or zoom the page.
        palmTouches.delegate = self
        addGestureRecognizer(palmTouches)
        scrollView.panBelongsToPalm = { [weak self] in
            guard let self else { return false }
            return Self.panBelongsToPalm(
                palmDown: self.palmTouches.isPalmDown,
                fingertipDown: self.palmTouches.isFingertipDown,
                pencilDown: self.isPencilDown,
                now: ProcessInfo.processInfo.systemUptime,
                lastPencilLiftAt: self.lastPencilLiftAt
            )
        }
        scrollView.pencilHoldsScroll = { [weak self] in
            guard let self else { return nil }
            // A finger that is the pen can't scroll alone: the page's pan needs two fingers then, which is a scroll.
            if self.isPencilDown, !self.configuration.fingerDrawing { return "the Pencil is down" }
            return self.isPencilHovering ? "the Pencil is hovering" : nil
        }

        // Pencil hover comes before the palm lands, so scrolling is locked before the hand can drag the page.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        hover.delegate = self
        addGestureRecognizer(hover)
    }

    // UIKit's normal glide: the owner tried a shorter throw on the iPad and preferred this. -EtchDecelerationRate
    // overrides it for comparisons.
    static let decelerationRate: CGFloat = {
        let override = UserDefaults.standard.double(forKey: "EtchDecelerationRate")
        return override > 0.9 && override < 1 ? override : UIScrollView.DecelerationRate.normal.rawValue
    }()

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // A touch open when the editor goes away never ends here; left down, PencilActivity would treat every later tap
    // on a control as the writing hand.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        guard newWindow == nil else { return }
        isPencilHovering = false
        guard isPencilDown else { return }
        let now = ProcessInfo.processInfo.systemUptime
        logger.info("Canvas left the window with the Pencil down; ending its touch")
        isPencilDown = false
        lastPencilLiftAt = now
        PencilActivity.ended(at: now)
        onPencilActivity(false)
    }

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
            appliedPages[id] = nil
        }

        // A page given as it was last time, under the same mode and tool, and still showing that drawing (the canvas or
        // the app may have changed it since) has nothing to apply.
        let sameSettings = mode == self.mode && configuration == self.configuration
        var addedPages: [NotebookPageSurfaceView] = []
        for item in pages {
            let isNew = pageViews[item.id] == nil
            let surface = pageViews[item.id] ?? makePageSurface(id: item.id)
            if isNew, currentLayout != nil { addedPages.append(surface) }
            pageViews[item.id] = surface
            if sameSettings, appliedPages[item.id] == item, surface.isShowing(item.drawing) { continue }
            surface.isEndless = mode == .canvas
            surface.update(
                page: item.page,
                drawing: item.drawing,
                assetURL: item.assetURL,
                configuration: configuration,
                showsPageChrome: mode == .pages,
                isLoaded: item.isLoaded
            )
            surface.imagesView.update(item.liveImages ?? item.page.images, urls: item.imageURLs)
            appliedPages[item.id] = item
        }

        let terminalPageChanged = orderedPageIDs.last != pages.last?.id
        let ids = pages.map(\.id)
        let sizes = pages.map { $0.page.size.cgSize }
        // The layout comes from the pages' order and sizes alone.
        let relayout = currentLayout == nil || mode != self.mode || ids != orderedPageIDs || sizes != pageSizes
        orderedPageIDs = ids
        self.mode = mode
        self.configuration = configuration
        pageSizes = sizes
        scrollView.alwaysBounceVertical = mode == .pages
        updateScrollIndicator()
        configureFingerInput()
        if relayout {
            layoutPageSurfaces(items: pages)
            // Pages that moved, came or went start from what the whole notebook needs; scroll frames then keep it.
            updatePictureDetail()
        }

        if terminalPageChanged {
            lastRequestedTerminalPageID = nil
        }
        addedPages.forEach(Self.slideIn)
        updateActivePage()
        updatePageCreationPull()
    }

    func viewRect(for pageRect: CGRect, on pageID: UUID) -> CGRect? {
        guard let surface = pageViews[pageID] else { return nil }
        return convert(pageRect, from: surface)
    }

    // Outlines are converted on every scroll frame they show; one map from page to view points, worked out from three
    // points, costs far less than converting each point through the view tree.
    func viewPaths(for pagePaths: [[CGPoint]], on pageID: UUID) -> [[CGPoint]] {
        guard let surface = pageViews[pageID] else { return [] }
        let origin = convert(CGPoint.zero, from: surface)
        let unitX = convert(CGPoint(x: 1, y: 0), from: surface)
        let unitY = convert(CGPoint(x: 0, y: 1), from: surface)
        let pageToView = CGAffineTransform(a: unitX.x - origin.x, b: unitX.y - origin.y, c: unitY.x - origin.x, d: unitY.y - origin.y,
                                           tx: origin.x, ty: origin.y)
        return pagePaths.map { path in path.map { $0.applying(pageToView) } }
    }

    // The page whose sheet holds a point in this view's points.
    func surface(at point: CGPoint) -> NotebookPageSurfaceView? {
        orderedPageIDs.lazy.compactMap { self.pageViews[$0] }.first { $0.bounds.contains($0.convert(point, from: self)) }
    }

    // The page a PencilKit canvas belongs to, if it's still one of this notebook's.
    func surface(for canvasView: PKCanvasView) -> NotebookPageSurfaceView? {
        guard let surface = (canvasView as? EtchCanvasView)?.surface, pageViews[surface.pageID] === surface else { return nil }
        return surface
    }

    private func livePoints(_ points: [CGPoint], ended: Bool) {
        guard let onLivePoints else { return }
        if ended {
            if let page = livePointsPage { onLivePoints(page, [], true) }
            livePointsPage = nil
            return
        }
        guard configuration.kind == .pen || configuration.kind == .highlighter, let first = points.first else { return }
        if livePointsPage == nil {
            livePointsPage = surface(at: first)?.pageID
        }
        guard let page = livePointsPage else { return }
        let converted = points.compactMap { pagePoint(for: $0, on: page) }
        if !converted.isEmpty { onLivePoints(page, converted, false) }
    }

    func page(under point: CGPoint, of pageID: UUID) -> (pageID: UUID, point: CGPoint)? {
        guard let source = pageViews[pageID] else { return nil }
        let viewPoint = convert(point, from: source)
        for (id, surface) in pageViews {
            let onPage = surface.convert(viewPoint, from: self)
            if surface.bounds.contains(onPage) { return (id, onPage) }
        }
        return nil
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
        // The editor already holds this drawing and decides when to save it (never mid-drag).
        surface.setDrawing(drawing)
    }

    private func makePageSurface(id: UUID) -> NotebookPageSurfaceView {
        let surface = NotebookPageSurfaceView(pageID: id)
        surface.canvasView.delegate = self
        surface.onPencilAction = { [weak self] action in self?.onPencilAction(action) }
        contentView.addSubview(surface)
        surface.setRenderZoom(targetRenderZoom)
        return surface
    }

    #if DEBUG
    var testZoomApplied = false
    #endif

    // An endless canvas has no length for an indicator to show.
    func updateScrollIndicator() {
        let shows = mode == .pages && !hidesIndicatorForWriting
        if scrollView.showsVerticalScrollIndicator != shows { scrollView.showsVerticalScrollIndicator = shows }
    }

    private func configureFingerInput() {
        let touches = configuration.fingerDrawing ? 2 : 1
        // Where a finger writes, it rests, holds and taps the way the Pencil does, and the tip observer follows it (and
        // streams its live points, so the finger observer stays off).
        var types = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "EtchUITestFingerIsPencil") { types.append(NSNumber(value: UITouch.TouchType.direct.rawValue)) }
        #endif
        if configuration.fingerDrawing, !types.contains(NSNumber(value: UITouch.TouchType.direct.rawValue)) {
            types.append(NSNumber(value: UITouch.TouchType.direct.rawValue))
        }
        if pencilTouches.allowedTouchTypes != types { pencilTouches.allowedTouchTypes = types }
        // Writing that starts at the left edge is writing; the dog-ear opens the notebooks.
        if edgeSwipe.isEnabled == configuration.fingerDrawing { edgeSwipe.isEnabled = !configuration.fingerDrawing }
        if scrollView.panGestureRecognizer.minimumNumberOfTouches != touches {
            scrollView.panGestureRecognizer.minimumNumberOfTouches = touches
        }
    }
}
