import OSLog
import PencilKit

extension InkGestureSession {
    // The shape's handles, unless a proposal has taken the shape off the page to show it as dashes.
    var editableShape: InkShapeEditTarget? {
        guard let target = shapeEdit.target else { return nil }
        if let current = proposal, current.pageID == target.pageID, current.proposal.triggerStrokeIDs.contains(target.strokeID) { return nil }
        return target
    }

    // The clean shape a stroke traces, if Etch drew it; handwriting and fills have none.
    static func cleanShape(of stroke: PKStroke) -> InkShape? {
        guard !ShapeFill.isFill(stroke), stroke.path.count >= 4 else { return nil }
        return InkShape.recovered(from: stroke.points())
    }

    // The stroke's width as the pen drew most of it.
    static func typicalWidth(of stroke: PKStroke) -> CGFloat {
        typicalWidth(of: [stroke]) ?? 0
    }

    // The middle width of every point the strokes were drawn with; nil with no points.
    static func typicalWidth(of strokes: [PKStroke]) -> CGFloat? {
        let sizes = strokes.flatMap { $0.path.map(\.size.width) }.sorted()
        return sizes.isEmpty ? nil : sizes[sizes.count / 2]
    }

    // A shape that just snapped keeps handles for a moment, so the Pencil can drag an end or corner right after.
    func offerShapeEdit(_ stroke: PKStroke, shape: InkShape, pageID: UUID) {
        guard selection == nil else { return }
        logger.debug("Offering handles on the snapped \(shape.name, privacy: .public) for \(self.shapeEditWindow, privacy: .public)")
        shapeEdit.target = InkShapeEditTarget(pageID: pageID, strokeID: stroke.id, shape: shape, isSelected: false)
        scheduleShapeEditExpiry()
    }

    private func scheduleShapeEditExpiry() {
        shapeEditExpiry?.cancel()
        let window = shapeEditWindow
        shapeEditExpiry = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled, let self else { return }
            // A drag under way keeps its handles until the Pencil lifts.
            guard self.handleDrag == nil, self.shapeEdit.target?.isSelected == false else { return }
            self.endShapeEdit(reason: "window passed")
        }
    }

    func endShapeEdit(reason: String) {
        shapeEditExpiry?.cancel()
        shapeEditExpiry = nil
        if handleDrag != nil { endShapeHandleDrag() }
        guard shapeEdit.target != nil else { return }
        logger.debug("Shape handles gone: \(reason, privacy: .public)")
        shapeEdit.target = nil
    }

    // One shape selected on its own shows its handles for as long as it stays selected.
    func refreshSelectedShapeEdit() {
        guard handleDrag == nil else { return }
        guard let selection, selection.imageIDs.isEmpty, (1...2).contains(selection.strokeIDs.count) else {
            if shapeEdit.target?.isSelected == true { endShapeEdit(reason: "selection changed") }
            return
        }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard strokes.count == 1, let stroke = strokes.first, let shape = Self.cleanShape(of: stroke) else {
            if shapeEdit.target?.isSelected == true { endShapeEdit(reason: "selection isn't one shape") }
            return
        }
        shapeEditExpiry?.cancel()
        let target = InkShapeEditTarget(pageID: selection.pageID, strokeID: stroke.id, shape: shape, isSelected: true)
        if shapeEdit.target != target { shapeEdit.target = target }
    }

    // The handle within `radius` page points of where the Pencil came down, if a shape is offering handles there.
    func shapeHandle(at point: CGPoint, pageID: UUID, radius: CGFloat) -> Int? {
        guard tools.tool != .eraser, let target = editableShape, target.pageID == pageID else { return nil }
        let handles = target.shape.handles
        guard let nearest = handles.indices.min(by: { handles[$0].distance(to: point) < handles[$1].distance(to: point) }),
              handles[nearest].distance(to: point) <= radius else { return nil }
        return nearest
    }

    // The Pencil came down at `point`: on a handle it takes the touch from the page and starts reshaping. False leaves
    // the touch to write as usual.
    func beginShapeHandleDrag(pageID: UUID, at point: CGPoint, radius: CGFloat) -> Bool {
        guard handleDrag == nil, shapeHandle(at: point, pageID: pageID, radius: radius) != nil else { return false }
        // Whatever waits on the page settles first; a proposal showing the shape as dashes puts it back as ink.
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "shape handle grabbed") }
        if menu != nil { closeMenu() }
        // A drag left open lands first, which gives the shape a new stroke and handles where it landed.
        if drag != nil {
            finishDrag()
            refreshSelectedShapeEdit()
        }
        guard let handle = shapeHandle(at: point, pageID: pageID, radius: radius), let target = shapeEdit.target else { return false }
        let drawing = environment.drawing(pageID)
        guard let original = drawing.strokes.first(where: { $0.id == target.strokeID }) else {
            logger.notice("The \(target.shape.name, privacy: .public) offering handles is no longer on the page")
            endShapeEdit(reason: "shape gone")
            return false
        }
        let fill = ShapeFill.fill(of: original, among: drawing.strokes).flatMap { fill in ShapeFill.ink(of: fill).map { (stroke: fill, ink: $0) } }
        handleDrag = HandleDrag(target: target, handle: handle, original: original, fill: fill, pageBefore: drawing, shape: target.shape)
        shapeEditExpiry?.cancel()
        environment.applyDrawing(removing(Set([original.id, fill?.stroke.id].compactMap { $0 }), from: drawing), pageID)
        shapeEdit.preview = InkShapeEditPreview(pageID: pageID, shape: target.shape, color: original.ink.color,
                                                width: Self.typicalWidth(of: original), handle: handle)
        logger.info("Pencil took handle \(handle) of the \(target.shape.name, privacy: .public) at \(Self.describe(point), privacy: .public)")
        trace.log("shape-handle", pageID: pageID, fields: ["shape": target.shape.name, "handle": "\(handle)", "phase": "began"])
        return true
    }

    // `point` is in page points.
    func moveShapeHandle(to point: CGPoint) {
        guard var drag = handleDrag else { return }
        let (shape, magnetized) = drag.target.shape.movingHandle(drag.handle, to: point)
        if magnetized, !drag.magnetized { environment.feedback() }
        drag.shape = shape
        drag.magnetized = magnetized
        handleDrag = drag
        if let preview = shapeEdit.preview {
            shapeEdit.preview = InkShapeEditPreview(pageID: preview.pageID, shape: shape, color: preview.color, width: preview.width, handle: preview.handle)
        }
    }

    // Lands the reshaped stroke where the original sat, in its ink and width, as one undo step. Cancelled, or never
    // moved, the original goes back as it was.
    func endShapeHandleDrag(cancelled: Bool = false) {
        guard let drag = handleDrag else { return }
        handleDrag = nil
        shapeEdit.preview = nil
        let pageID = drag.target.pageID
        let current = environment.drawing(pageID)
        let originals = [drag.original] + (drag.fill.map { [$0.stroke] } ?? [])
        let restored = Self.merging(originals, into: current, order: drag.pageBefore)
        guard !cancelled, drag.shape != drag.target.shape else {
            environment.applyDrawing(restored, pageID)
            logger.info("Shape handle let go \(cancelled ? "cancelled" : "where it started", privacy: .public); the \(drag.target.shape.name, privacy: .public) is unchanged")
            if drag.target.isSelected { refreshSelectedShapeEdit() } else { scheduleShapeEditExpiry() }
            return
        }
        let reshaped = Self.stroke(for: drag.shape, like: drag.original)
        var placed = [reshaped]
        var order = drag.pageBefore.strokes.map { $0.id == drag.original.id ? reshaped : $0 }
        if let fill = drag.fill, let outline = ShapeFill.outline(of: reshaped) {
            let refilled = ShapeFill.stroke(inside: outline, ink: fill.ink)
            placed.append(refilled)
            order = order.map { $0.id == fill.stroke.id ? refilled : $0 }
        }
        let after = Self.merging(placed, into: current, order: PKDrawing(strokes: order))
        environment.applyDrawing(after, pageID)
        recordDrawingChange(pageID: pageID, before: restored, after: after, name: "Reshape")
        logger.info("Reshaped the \(drag.target.shape.name, privacy: .public) into a \(drag.shape.name, privacy: .public) by handle \(drag.handle)")
        trace.log("shape-handle", pageID: pageID, fields: ["shape": drag.shape.name, "handle": "\(drag.handle)", "phase": "ended"])
        shapeEdit.target = InkShapeEditTarget(pageID: pageID, strokeID: reshaped.id, shape: drag.shape, isSelected: drag.target.isSelected)
        if drag.target.isSelected, let selection {
            self.selection = Self.selection(of: Set(placed.map(\.id)), in: after, pageID: pageID, bounds: renderBounds(of:)) ?? selection
        } else {
            scheduleShapeEditExpiry()
        }
        reach(.shapeCleaned)
    }
}
