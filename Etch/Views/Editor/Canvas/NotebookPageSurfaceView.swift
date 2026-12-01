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

    // PencilKit adds subviews as ink is drawn; once all four of its taps are found and off, none is looked for again.
    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        if !systemTapsOff { suppressSystemMenus() }
    }

    private(set) var systemTapsOff = false
    // The page this canvas draws, so a delegate callback finds it without searching every page.
    weak var surface: NotebookPageSurfaceView?

    func suppressSystemMenus() {
        var removed = 0
        var off: Set<String> = []
        func walk(_ view: UIView) {
            for interaction in view.interactions where interaction is UIEditMenuInteraction {
                view.removeInteraction(interaction)
                removed += 1
            }
            for recognizer in view.gestureRecognizers ?? [] {
                guard let name = recognizer.name, Self.systemTapNames.contains(name) else { continue }
                if recognizer.isEnabled {
                    recognizer.isEnabled = false
                    removed += 1
                }
                off.insert(name)
            }
            view.subviews.forEach(walk)
        }
        walk(self)
        systemTapsOff = off.count == Self.systemTapNames.count
        if removed > 0 { NotebookPageSurfaceView.logger.debug("Turned off \(removed) PencilKit menu interactions and taps") }
    }
}

final class NotebookPageSurfaceView: UIView, UIPencilInteractionDelegate {
    let pageID: UUID
    let paperView = PaperBackgroundView()
    let imagesView = PlacedImagesView()
    let canvasView: PKCanvasView = EtchCanvasView()
    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "canvas")
    var isApplyingDrawing = false
    var drawingAtInteractionStart: PKDrawing? {
        didSet {
            startStrokeIDs = nil
            if drawingAtInteractionStart == nil { inkTouchEnds.removeAll() }
        }
    }
    // The interaction's starting stroke IDs, built once per interaction instead of on every check at each lift.
    private var startStrokeIDs: Set<UUID>?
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

        (canvasView as? EtchCanvasView)?.surface = self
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
            paperArea = nil
            if !page.strokes.isEmpty {
                isApplyingDrawing = true
                canvasView.drawing = PKDrawing(strokes: NotebookCanvasLayout.shiftedStrokes(page.strokes, by: inkShift))
                isApplyingDrawing = false
            }
            canvasWindow = nil
            setRenderZoom(requestedRenderZoom)
            setNeedsLayout()
        }
    }
    // How far the PKCanvasView's ink sits from page coordinates; zero for a paper page.
    private var inkShift: CGFloat = 0
    private var shiftCache: ShiftCache?

    private struct ShiftCache {
        let canvas: PKDrawing
        let page: PKDrawing
        let canvasIDs: [UUID]
    }

    // The page's ink in page coordinates. Read through here, never from canvasView.drawing. Cached per canvas drawing
    // so reads of an unchanged canvas compare equal, as PencilKit's own drawing does.
    var drawing: PKDrawing {
        let shown = canvasView.drawing
        guard inkShift != 0 else { return shown }
        if let cache = shiftCache, cache.canvas == shown { return cache.page }
        let shownStrokes = shown.strokes
        let page: PKDrawing
        let canvasIDs: [UUID]
        if let cache = shiftCache, shownStrokes.count > cache.canvasIDs.count,
           zip(cache.canvasIDs, shownStrokes).allSatisfy({ $0 == $1.id }) {
            // A stroke written lands at the end; only it is moved back, and appended to the page already read, since
            // PKDrawing(strokes:) of a full page costs several ms where PencilKit's append copies it in about one.
            // The appended drawing is new, so there's no shared history for the append to merge.
            let added = shownStrokes[cache.canvasIDs.count...]
            page = cache.page.appending(PKDrawing(strokes: NotebookCanvasLayout.shiftedStrokes(Array(added), by: -inkShift)))
            canvasIDs = cache.canvasIDs + added.map(\.id)
        } else {
            page = PKDrawing(strokes: NotebookCanvasLayout.shiftedStrokes(shownStrokes, by: -inkShift))
            canvasIDs = shownStrokes.map(\.id)
        }
        shiftCache = ShiftCache(canvas: shown, page: page, canvasIDs: canvasIDs)
        return page
    }
    // Endless mode: the page area PencilKit covers, a little more than the screen (NotebookCanvasLayout.canvasWindow)
    // so PencilKit's backing stays near screen size at any zoom yet isn't moved on every scroll frame.
    private(set) var canvasWindow: CGRect?
    // Endless mode: the page area on screen, which the paper covers.
    private var paperArea: CGRect?

    func setCanvasWindow(_ area: CGRect, paperCovering visible: CGRect) {
        guard isEndless, area.width > 0, area.height > 0 else { return }
        if visible != paperArea, visible.width > 0, visible.height > 0 {
            paperArea = visible
            layoutPaper()
        }
        guard area != canvasWindow else { return }
        canvasWindow = area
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
        guard isEndless, let area = paperArea ?? canvasWindow else { return }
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
        let zoom = (Self.forcesUnitCanvasZoom
            ? 1
            : NotebookCanvasLayout.cappedRenderZoom(renderZoom, pageSize: area.size, screenScale: window?.screen.scale ?? traitCollection.displayScale))
            * retileNudge
        let rezooms = canvasView.zoomScale != zoom
        let size = canvasView.bounds.size, offset = canvasView.contentOffset
        let windowMoves = abs(size.width - area.width * zoom) > 0.5 || abs(size.height - area.height * zoom) > 0.5
            || abs(offset.x - (area.minX + inkShift) * zoom) > 0.5 || abs(offset.y - (area.minY + inkShift) * zoom) > 0.5
        if rezooms || windowMoves {
            let change = rezooms ? "zoom \(canvasView.zoomScale) -> \(zoom)" : "window moved to \(area.debugDescription)"
            Self.logger.debug("Page \(self.pageID.uuidString, privacy: .public) canvas \(change, privacy: .public)")
            coverRedraw(reason: rezooms ? "zoom \(canvasView.zoomScale) -> \(zoom)" : "canvas window moved", measuresInk: rezooms)
        }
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

    // PencilKit redraws every stroke when its zoom or size changes, blank until it's done, so the page flashed after a
    // pinch (or at the next lift, when the Pencil was down as the zoom settled). A still of the ink on screen sits under
    // the canvas meanwhile. PencilKit's canvasViewDidFinishRendering doesn't come for a rezoom, and its tiles can hold a
    // picture before it's drawn, so the still stays until the canvas itself shows most of the ink the still does
    // (reported again 2026-11-26, "blinks all text" after a zoom or scroll and then writing).
    static let redrawMinimumHold: Duration = .milliseconds(150)
    static let redrawMaximumHold: Duration = .seconds(3)
    static let redrawPoll: Duration = .milliseconds(100)
    // Redrawn ink lands a little thinner or thicker at the new zoom; a blank tile loses far more than this.
    static let redrawnInkShare = 0.9
    // A still is never lifted while ink is being written (PencilKit redraws at the lift), but a touch that never lands
    // its stroke mustn't hold it for good.
    static let redrawInkHold: Duration = .seconds(10)

    static func redrawFinished(elapsed: Duration, blankTiles: Int, inkShown: Int? = nil, inkBefore: Int? = nil) -> Bool {
        if elapsed >= redrawMaximumHold { return true }
        guard elapsed >= redrawMinimumHold, blankTiles == 0 else { return false }
        guard let inkShown, let inkBefore, inkBefore > 0 else { return true }
        return Double(inkShown) >= Double(inkBefore) * redrawnInkShare
    }
    private(set) var redrawCover: UIView?
    // Watches the redraw and lifts the still; internal so tests can cancel it.
    private(set) var redrawCoverTimeout: Task<Void, Never>?

    // The part of the canvas on screen, in the canvas's own coordinates.
    private func canvasAreaOnScreen() -> CGRect? {
        guard let window else { return nil }
        let onScreen = convert(window.bounds, from: window).intersection(bounds)
        guard !onScreen.isNull else { return nil }
        let area = canvasView.convert(onScreen, from: self).intersection(canvasView.bounds)
        return area.isNull || area.width < 1 || area.height < 1 ? nil : area
    }

    // Each costs a render of the canvas on the main thread; counted so tests can hold the scroll path to none.
    private(set) var inkMeasurements = 0

    // Inked pixels the canvas alone shows on screen (not the still under it), at a small size: what's really drawn,
    // whatever PencilKit's tiles claim. With `pageArea`, only that part of the page (in this view's coordinates), so
    // a measure before and after a move compares the same ink. Nil when there's nothing there to look at.
    func inkShownOnScreen(in pageArea: CGRect? = nil) -> Int? {
        let shown: CGRect?
        if let pageArea {
            let area = canvasView.convert(pageArea, from: self).intersection(canvasView.bounds)
            shown = area.isNull || area.width < 1 || area.height < 1 ? nil : area
        } else {
            shown = canvasAreaOnScreen()
        }
        guard let area = shown else { return nil }
        inkMeasurements += 1
        let format = UIGraphicsImageRendererFormat()
        format.scale = 400 / max(area.width, area.height)
        format.opaque = false
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(bounds: area, format: format).image { _ in
            _ = canvasView.drawHierarchy(in: canvasView.bounds, afterScreenUpdates: false)
        }
        guard let cg = picture.cgImage, cg.bitsPerPixel == 32, cg.alphaInfo == .premultipliedFirst || cg.alphaInfo == .premultipliedLast, let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        // Premultiplied, so a clear pixel is all zeros whatever the byte order, and black ink still has its alpha.
        var inked = 0
        for y in 0..<cg.height {
            let row = bytes + y * cg.bytesPerRow
            for x in 0..<cg.width where max(row[x * 4], row[x * 4 + 1], row[x * 4 + 2], row[x * 4 + 3]) > 12 { inked += 1 }
        }
        return inked
    }

    // Where this page sits on screen; a change between polls means it's being scrolled or zoomed.
    private func placeOnScreen() -> CGRect? {
        window.map { convert(bounds, to: $0) }
    }

    // A rezoom is checked against the ink shown before it, since its tiles can hold a picture before PencilKit draws
    // it. A window move keeps the zoom, so its tiles are drawn or blank and those decide: it comes every 0.3-2 s while
    // an endless canvas scrolls, and measuring it took a render of the canvas on the main thread at each move and each
    // 100 ms poll, which lagged the scroll (iPad, 2026-11-30, "This book seems to lag as I scroll"). Nothing is
    // measured while the page moves: what was measured before is then partly off screen, which held six stills the
    // whole 3 s with ink 0 of thousands. Nor while ink is written: PencilKit redraws at the lift, and two stills on the
    // iPad lifted right then, at the lift of a stroke begun under them ("Some text strobed as I wrote").
    private func coverRedraw(reason: String, measuresInk: Bool) {
        guard redrawCover == nil, !canvasView.drawing.strokes.isEmpty, canvasView.bounds.width > 0,
              let area = canvasAreaOnScreen() else { return }
        let onScreen = canvasView.convert(area, to: self)
        let inkBefore = measuresInk ? inkShownOnScreen(in: onScreen) : nil
        guard let still = canvasView.resizableSnapshotView(from: area, afterScreenUpdates: false, withCapInsets: .zero) else {
            EventLog.shared.record("canvas.redraw", ["page": pageID.uuidString, "reason": reason, "covered": false])
            return
        }
        still.isUserInteractionEnabled = false
        still.bounds = CGRect(origin: .zero, size: area.size)
        still.transform = canvasView.transform
        still.center = convert(CGPoint(x: area.midX, y: area.midY), from: canvasView)
        insertSubview(still, belowSubview: canvasView)
        redrawCover = still
        Self.logger.debug("Page \(self.pageID.uuidString, privacy: .public) redraws (\(reason, privacy: .public)); covering \(onScreen.debugDescription, privacy: .public) until it's done")
        redrawCoverTimeout?.cancel()
        let started = ContinuousClock.now
        redrawCoverTimeout = Task { @MainActor [weak self, weak still] in
            let ink = self?.canvasView.drawing.strokes.map(\.renderBounds) ?? []
            var polls = 0
            var place = self?.placeOnScreen()
            var stillSince = started
            while true {
                try? await Task.sleep(for: Self.redrawPoll)
                guard let self else { return }
                guard !Task.isCancelled else {
                    // Whatever cancelled the watch, nothing else would ever lift this still.
                    if let still, self.redrawCover === still { self.uncoverRedraw(reason: "its redraw watch was cancelled") }
                    return
                }
                polls += 1
                let now = ContinuousClock.now
                let elapsed = now - started
                let writing = self.hasInkInFlight
                let placed = self.placeOnScreen()
                if writing || placed != place {
                    place = placed
                    stillSince = now
                }
                if writing, elapsed < Self.redrawInkHold { continue }
                // Until the page has stood still a moment, only the maximum hold ends the wait, with no tile walk or render.
                let timedOut = elapsed >= Self.redrawMaximumHold
                let quiet = now - stillSince
                guard timedOut || quiet >= Self.redrawMinimumHold else { continue }
                let blank = Self.blankInkedTiles(in: self.canvasView.layer, ink: ink, window: self.window?.layer).count
                let inkShown = !timedOut && blank == 0 && inkBefore != nil ? self.inkShownOnScreen(in: onScreen) : nil
                guard Self.redrawFinished(elapsed: timedOut ? elapsed : quiet, blankTiles: blank, inkShown: inkShown, inkBefore: inkBefore) else { continue }
                let done = elapsed < Self.redrawMaximumHold
                if !done {
                    Self.logger.notice("Page \(self.pageID.uuidString, privacy: .public) not redrawn after \(elapsed, privacy: .public) (\(blank) blank tiles, ink \(inkShown ?? -1) of \(inkBefore ?? -1)); uncovering anyway")
                }
                EventLog.shared.record("canvas.redraw", [
                    "page": self.pageID.uuidString, "reason": reason, "covered": true, "done": done, "ms": Self.milliseconds(elapsed),
                    "polls": polls, "blankTiles": blank, "inkBefore": inkBefore ?? -1, "inkShown": inkShown ?? -1,
                ])
                self.uncoverRedraw(reason: done ? "the ink is back after \(elapsed)" : "held as long as it may")
                return
            }
        }
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    private func uncoverRedraw(reason: String, fades: Bool = true) {
        guard let still = redrawCover else { return }
        redrawCover = nil
        redrawCoverTimeout?.cancel()
        redrawCoverTimeout = nil
        Self.logger.debug("Page \(self.pageID.uuidString, privacy: .public) uncovered: \(reason, privacy: .public)")
        guard fades, window != nil else {
            still.removeFromSuperview()
            return
        }
        UIView.animate(withDuration: 0.2, animations: { still.alpha = 0 }, completion: { _ in still.removeFromSuperview() })
    }

    // A page taken off screen (removed, or its notebook closed) has no redraw to wait for, and a still kept until it
    // comes back would show a picture of another moment.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { uncoverRedraw(reason: "the page left the screen", fades: false) }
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
            // A sheet on the pad, not a card: a hard pencil-grey edge offset below it, never a blur.
            paperView.layer.shadowColor = showsPageChrome ? UIColor(GraphitePalette.graphite).cgColor : UIColor.clear.cgColor
            paperView.layer.shadowOpacity = showsPageChrome ? 0.16 : 0
            paperView.layer.shadowRadius = 0
            paperView.layer.shadowOffset = showsPageChrome ? CGSize(width: 1.5, height: 2.5) : .zero
            // A drawn edge too: on a bright screen the paper and the desk alone are too close to tell apart.
            paperView.layer.borderColor = UIColor(red: 0.722, green: 0.741, blue: 0.761, alpha: 1).cgColor
            paperView.layer.borderWidth = showsPageChrome ? 1 : 0
        }

        let takesInk = isLoaded && !configuration.readOnly
        if canvasView.isUserInteractionEnabled != takesInk {
            Self.logger.debug("Page \(self.pageID.uuidString, privacy: .public) \(takesInk ? "takes ink" : isLoaded ? "is view only; takes no ink" : "still loading; takes no ink", privacy: .public)")
            canvasView.isUserInteractionEnabled = takesInk
        }
        if appliedDrawing != drawing {
            Self.logger.debug("Page update sets \(drawing.strokes.count) strokes; canvas had \(self.canvasView.drawing.strokes.count), ink shifted \(self.inkShift)")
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
        uncoverIfInkRemoved(from: shown, to: drawing, reason: "the page's ink was replaced")
        isApplyingDrawing = true
        // A PKDrawing carries its edit history and merges with newer versions of itself: an undo that puts back an
        // older copy gets merged with the canvas's state on the next stroke, and the undone ink returns. A new drawing
        // holding the same strokes has no history to merge, so it replaces the page outright.
        canvasView.drawing = PKDrawing(strokes: NotebookCanvasLayout.shiftedStrokes(drawing.strokes, by: inkShift))
        // Only strokes PencilKit appends are shifted incrementally; the app's drawings are shifted whole.
        shiftCache = nil
        isApplyingDrawing = false
        // A touch still open (one that erased nothing stays open) would otherwise report this change as the writer's.
        if let start = drawingAtInteractionStart {
            drawingAtInteractionStart = Self.rebased(start, from: shown, to: self.drawing)
        }
        scheduleTileCheck()
    }

    // Applies the app's change (shown -> drawing) to a touch's starting drawing, keeping what the touch itself did.
    static func rebased(_ start: PKDrawing, from shown: PKDrawing, to drawing: PKDrawing) -> PKDrawing {
        if start.hasSameStrokes(as: shown) { return drawing }
        let shownIDs = Set(shown.strokes.map(\.id))
        let drawingIDs = Set(drawing.strokes.map(\.id))
        let kept = start.strokes.filter { !shownIDs.contains($0.id) || drawingIDs.contains($0.id) }
        let keptIDs = Set(kept.map(\.id))
        let added = drawing.strokes.filter { !shownIDs.contains($0.id) && !keptIDs.contains($0.id) }
        return PKDrawing(strokes: kept + added)
    }

    // Ink drawn on the canvas is already there; remembering it stops the next update from setting it again.
    func noteCanvasDrawing(_ drawing: PKDrawing) {
        if let shown = appliedDrawing { uncoverIfInkRemoved(from: shown, to: drawing, reason: "ink was erased") }
        appliedDrawing = drawing
        scheduleTileCheck()
    }

    // New strokes draw over the still; a stroke taken away would show through it, so that uncovers.
    private func uncoverIfInkRemoved(from shown: PKDrawing, to drawing: PKDrawing, reason: String) {
        guard redrawCover != nil else { return }
        let kept = Set(drawing.strokes.map(\.id))
        if !shown.strokes.allSatisfy({ kept.contains($0.id) }) { uncoverRedraw(reason: reason) }
    }

    // PencilKit draws the page in square tiles of the drawing. On a busy device one can be left without its picture for
    // good, even as the ink under it changes: a snapped square showed only the half below a tile edge, through a recolor
    // and a reweight (UI tests, 2026-11-20). A while after the ink changes, a tile on screen that ink crosses but that
    // has no picture is redrawn by re-zooming the canvas a hair, which redraws every tile under the redraw cover.
    static let tileCheckDelay: Duration = .milliseconds(1500)
    // A tile still being drawn isn't one left blank: the same tiles must be blank at two checks in a row, and a page
    // redraws this way at most once in `retileInterval`, since each redraw is a flash risk of its own.
    static let retileInterval: TimeInterval = 10
    private(set) var retileNudge: CGFloat = 1
    private var tileCheck: Task<Void, Never>?
    private var blankAtLastCheck: [CGRect] = []
    private var lastRetileAt: TimeInterval = -.infinity

    private func scheduleTileCheck() {
        tileCheck?.cancel()
        tileCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.tileCheckDelay)
            guard let self, !Task.isCancelled else { return }
            self.checkTiles()
        }
    }

    // Returns the tiles it found blank, for tests.
    @discardableResult
    func checkTiles() -> [CGRect] {
        guard window != nil, !hasInkInFlight else { return [] }
        let ink = canvasView.drawing.strokes.map(\.renderBounds)
        guard !ink.isEmpty else { return [] }
        let blank = Self.blankInkedTiles(in: canvasView.layer, ink: ink, window: window?.layer)
        let seenBefore = !blank.isEmpty && Set(blank).isSubset(of: Set(blankAtLastCheck))
        blankAtLastCheck = blank
        guard !blank.isEmpty else { return [] }
        let now = ProcessInfo.processInfo.systemUptime
        guard seenBefore, now - lastRetileAt >= Self.retileInterval else {
            Self.logger.notice("Page \(self.pageID.uuidString, privacy: .public): \(blank.count) inked tile(s) without a picture; \(seenBefore ? "redrawn lately, waiting" : "checking again before redrawing", privacy: .public)")
            scheduleTileCheck()
            return []
        }
        Self.logger.notice("Page \(self.pageID.uuidString, privacy: .public): PencilKit left \(blank.count) inked tile(s) without a picture \(blank.map(\.debugDescription).joined(separator: " "), privacy: .public); redrawing")
        lastRetileAt = now
        blankAtLastCheck = []
        retile()
        return blank
    }

    func retile() {
        retileNudge = retileNudge == 1 ? 0.999 : 1
        setNeedsLayout()
        layoutIfNeeded()
    }

    // PencilKit's tiles are plain layers inside its attachment view, frames in drawing coordinates. Found by shape, not
    // by private API: if PencilKit lays them out some other way, this finds none and nothing happens.
    static func tiles(in root: CALayer, window: CALayer?) -> [(frame: CGRect, hasPicture: Bool, onScreen: Bool)] {
        var tiles: [(frame: CGRect, hasPicture: Bool, onScreen: Bool)] = []
        func walk(_ layer: CALayer, insideAttachment: Bool) {
            let inside = insideAttachment || layer.delegate.map { isAttachmentView(type(of: $0)) } == true
            for sublayer in layer.sublayers ?? [] {
                let frame = sublayer.frame
                if inside, sublayer.delegate == nil, frame.width > 64, abs(frame.width - frame.height) < 1, sublayer.sublayers?.isEmpty ?? true {
                    let onScreen = window.map { sublayer.convert(sublayer.bounds, to: $0).intersects($0.bounds) } ?? true
                    tiles.append((frame, sublayer.contents != nil, onScreen))
                } else {
                    walk(sublayer, insideAttachment: inside)
                }
            }
        }
        walk(root, insideAttachment: false)
        return tiles
    }

    // Asked for every layer on every tile check; a class name is built once per class rather than once per layer.
    private static var attachmentViewClasses: [ObjectIdentifier: Bool] = [:]

    private static func isAttachmentView(_ type: Any.Type) -> Bool {
        let key = ObjectIdentifier(type)
        if let known = attachmentViewClasses[key] { return known }
        let found = String(describing: type).contains("CanvasAttachmentView")
        attachmentViewClasses[key] = found
        return found
    }

    static func blankInkedTiles(in root: CALayer, ink: [CGRect], window: CALayer?) -> [CGRect] {
        tiles(in: root, window: window).filter { tile in
            !tile.hasPicture && tile.onScreen && ink.contains { $0.intersects(tile.frame) }
        }.map(\.frame)
    }

    func isShowing(_ drawing: PKDrawing) -> Bool { appliedDrawing == drawing }

    // Whether everything the open interaction drew is in the drawing: a stroke for each ink touch, or for other tools
    // any change at all. `current` is the page's drawing when the caller already read it.
    func interactionLanded(current: PKDrawing? = nil) -> Bool {
        guard let start = drawingAtInteractionStart else { return false }
        let current = current ?? drawing
        guard inkTouchesAwaitingStrokes > 0 else { return current != start }
        let startIDs = interactionStartIDs(start)
        return current.strokes.lazy.filter { !startIDs.contains($0.id) }.count >= inkTouchesAwaitingStrokes
    }

    private func interactionStartIDs(_ start: PKDrawing) -> Set<UUID> {
        if let startStrokeIDs { return startStrokeIDs }
        let ids = Set(start.strokes.map(\.id))
        startStrokeIDs = ids
        return ids
    }

    // Strokes land in touch order, so once a stroke begun after a touch ended has landed, that touch's own stroke
    // isn't coming (PencilKit cancelled it). Waiting for it would chain every later stroke into one commit, which no
    // single-stroke gesture reads. Returns how many touches were given up on.
    @discardableResult
    func expireUnlandedInkTouches(current: PKDrawing? = nil) -> Int {
        guard !inkTouchEnds.isEmpty, let start = drawingAtInteractionStart else { return 0 }
        let startIDs = interactionStartIDs(start)
        var began = (current ?? drawing).strokes.filter { !startIDs.contains($0.id) }.map(\.path.creationDate).sorted()[...]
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

    // -EtchCanvasZoomOne YES keeps PencilKit at zoom 1 (ink goes soft zoomed in), to tell on a device whether a
    // flicker is PencilKit's own non-1x zoom bug (FB22297047).
    #if DEBUG
    static let forcesUnitCanvasZoom = UserDefaults.standard.bool(forKey: "EtchCanvasZoomOne")
    #else
    static let forcesUnitCanvasZoom = false
    #endif

    private(set) var renderZoom: CGFloat = 1
    private(set) var requestedRenderZoom: CGFloat = 1

    // Capped so a page zoomed far in doesn't ask PencilKit for enormous tiles. The endless canvas's window is only
    // screen-sized, so it follows the zoom all the way, with a relative tolerance since its zoom reaches a quarter.
    func setRenderZoom(_ zoom: CGFloat) {
        requestedRenderZoom = zoom
        let clamped = isEndless
            ? min(max(zoom, NotebookCanvasLayout.canvasMinimumZoom), NotebookCanvasLayout.canvasMaximumZoom)
            : min(max(zoom, 0.25), NotebookCanvasLayout.pageMaximumZoom)
        guard abs(clamped - renderZoom) > (isEndless ? renderZoom * 0.01 : 0.01) else { return }
        renderZoom = clamped
        setNeedsLayout()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onPencilAction(UIPencilInteraction.preferredTapAction)
    }
}
