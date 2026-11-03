import OSLog
import PencilKit
import UIKit

// PencilKit pops its own edit menu (Select All, Insert Space) on taps that belong to Etch's gestures; Etch has its own
// selection and menu, so the canvas offers none.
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

final class NotebookPageSurfaceView: UIView, UIPencilInteractionDelegate {
    let pageID: UUID
    let paperView = PaperBackgroundView()
    let imagesView = PlacedImagesView()
    let canvasView: PKCanvasView = EtchCanvasView()
    var isApplyingDrawing = false
    var drawingAtInteractionStart: PKDrawing? {
        didSet { if drawingAtInteractionStart == nil { inkTouchEnds.removeAll() } }
    }
    var isUsingTool = false
    // When each pen and highlighter touch in the open interaction ended, as wall time to compare with a stroke's
    // creationDate; each lands one stroke, on an iPad after the touch ends.
    var inkTouchEnds: [Date] = []
    var inkTouchesAwaitingStrokes: Int { inkTouchEnds.count }
    // A stroke is being drawn or one already drawn hasn't landed in `drawing` yet.
    var hasInkInFlight: Bool { isUsingTool || !inkTouchEnds.isEmpty }
    var interactionSerial: UInt64 = 0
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
        showsPageChrome: Bool,
        isLoaded: Bool = true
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

        if canvasView.isUserInteractionEnabled != isLoaded {
            Logger(subsystem: "com.cadenwarren.etch", category: "canvas").debug("Page \(self.pageID.uuidString, privacy: .public) \(isLoaded ? "loaded; takes ink" : "still loading; takes no ink", privacy: .public)")
            canvasView.isUserInteractionEnabled = isLoaded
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

    // Whether everything the open interaction drew is in the drawing: a stroke for each ink touch, or for other tools
    // any change at all.
    func interactionLanded(since start: PKDrawing) -> Bool {
        let current = drawing
        guard inkTouchesAwaitingStrokes > 0 else { return current != start }
        return Self.newStrokeCount(in: current, since: start) >= inkTouchesAwaitingStrokes
    }

    // Strokes land in touch order, so once a stroke begun after a touch ended has landed, that touch's own stroke
    // isn't coming (PencilKit cancelled it). Waiting for it would chain every later stroke into one commit, which no
    // single-stroke gesture reads. Returns how many touches were given up on.
    @discardableResult
    func expireUnlandedInkTouches(since start: PKDrawing) -> Int {
        guard !inkTouchEnds.isEmpty else { return 0 }
        let startIDs = Set(start.strokes.map(\.id))
        var began = drawing.strokes.filter { !startIDs.contains($0.id) }.map(\.path.creationDate).sorted()[...]
        var kept: [Date] = []
        for ended in inkTouchEnds {
            if let first = began.first, first <= ended {
                began.removeFirst()
                kept.append(ended)
            } else if began.isEmpty {
                kept.append(ended)
            }
        }
        let expired = inkTouchEnds.count - kept.count
        inkTouchEnds = kept
        return expired
    }

    private static func newStrokeCount(in current: PKDrawing, since start: PKDrawing) -> Int {
        let startIDs = Set(start.strokes.map(\.id))
        return current.strokes.lazy.filter { !startIDs.contains($0.id) }.count
    }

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

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }
}
