import OSLog
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

extension InkGestureSession {
    func copySelection() {
        finishDrag()
        guard let selection else { return }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        // The editor copies a picture of the area instead; this copies ink.
        guard !strokes.isEmpty else {
            environment.showStatus("Pictures can't be copied yet")
            return
        }
        let drawing = PKDrawing(strokes: strokes)
        var item: [String: Any] = [Self.inkPasteboardType: drawing.dataRepresentation()]
        if let png = drawing.lightImage(from: drawing.bounds.insetBy(dx: -12, dy: -12), scale: 2).pngData() { item[UTType.png.identifier] = png }
        UIPasteboard.general.setItems([item])
        logger.info("Copied \(strokes.count) strokes as editable ink")
        environment.showStatus("Copied")
    }

    func duplicateSelection() {
        finishDrag()
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let images = environment.images(selection.pageID)
        let offset = CGPoint(x: 32, y: 32)
        let copies = drawing.strokes
            .filter { selection.strokeIDs.contains($0.id) }
            .map { Self.copy($0, translatedBy: offset) }
        let imageCopies = images
            .filter { selection.imageIDs.contains($0.id) }
            .map { PageImage(id: UUID(), filename: $0.filename, frame: $0.frame.offsetBy(dx: offset.x, dy: offset.y)) }
        guard !copies.isEmpty || !imageCopies.isEmpty else { return }
        let updated = PKDrawing(strokes: drawing.strokes + copies)
        let updatedImages = images + imageCopies
        environment.applyDrawing(updated, selection.pageID)
        if !imageCopies.isEmpty { environment.setImages(updatedImages, selection.pageID, true) }
        recordPageChange(pageID: selection.pageID, before: drawing, after: updated, imagesBefore: images, imagesAfter: updatedImages, name: "Duplicate")
        self.selection = Self.selection(of: Set(copies.map(\.id)), images: Set(imageCopies.map(\.id)), in: updated, placed: updatedImages, pageID: selection.pageID, bounds: renderBounds(of:))
        environment.showStatus("Duplicated")
    }

    func deleteSelection() {
        finishDrag()
        guard let selection else { return }
        let drawing = environment.drawing(selection.pageID)
        let images = environment.images(selection.pageID)
        let updated = removing(selection.strokeIDs, from: drawing)
        let updatedImages = images.filter { !selection.imageIDs.contains($0.id) }
        environment.dissolveInk(drawing.strokes.filter { selection.strokeIDs.contains($0.id) }, selection.pageID)
        environment.applyDrawing(updated, selection.pageID)
        if updatedImages.count != images.count { environment.setImages(updatedImages, selection.pageID, true) }
        recordPageChange(pageID: selection.pageID, before: drawing, after: updated, imagesBefore: images, imagesAfter: updatedImages, name: "Delete")
        self.selection = nil
        environment.showStatus("Deleted")
    }

    // The one closed shape selected, which the bar offers to fill, and the ink it's filled with now.
    var fillableSelection: (outline: UUID, ink: InkNamedColor?)? {
        guard let selection, selection.imageIDs.isEmpty, !selection.strokeIDs.isEmpty else { return nil }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) }
        let outlines = strokes.filter { !ShapeFill.isFill($0) }
        guard outlines.count == 1, let outline = outlines.first, ShapeFill.outline(of: outline) != nil else { return nil }
        return (outline.id, ShapeFill.fill(of: outline, among: strokes).flatMap(ShapeFill.ink(of:)))
    }

    // Fills the selected shape with a tint of `ink`; the ink it's already filled with takes the fill away.
    func fillSelection(with ink: InkNamedColor) {
        finishDrag()
        guard let selection, let target = fillableSelection else { return }
        let drawing = environment.drawing(selection.pageID)
        var strokes = drawing.strokes
        guard let outline = strokes.first(where: { $0.id == target.outline }), let shape = ShapeFill.outline(of: outline) else { return }
        if let existing = ShapeFill.fill(of: outline, among: strokes) { strokes.removeAll { $0.id == existing.id } }
        var ids: Set<UUID> = [outline.id]
        if target.ink != ink {
            let fill = ShapeFill.stroke(inside: shape, ink: ink)
            // Under the outline and under anything already written inside it, so the tint never covers ink.
            let area = shape.bounds
            let index = strokes.firstIndex { $0.id == outline.id || renderBounds(of: $0).intersects(area) } ?? strokes.count
            strokes.insert(fill, at: index)
            ids.insert(fill.id)
        }
        let updated = PKDrawing(strokes: strokes)
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: target.ink == ink ? "Clear fill" : "Fill")
        logger.info("\(target.ink == ink ? "Cleared the fill of" : "Filled \(ink.name) into", privacy: .public) the selected shape at \(Self.describe(shape.bounds), privacy: .public)")
        trace.log("fill", pageID: selection.pageID, fields: ["ink": target.ink == ink ? "none" : ink.key])
        self.selection = Self.selection(of: ids, in: updated, pageID: selection.pageID, bounds: renderBounds(of:)) ?? selection
        environment.feedback()
    }

    // Pen widths the selection steps through, as the ink menu offers them.
    static let restyleWidths: [CGFloat] = InkMenuView.widths

    // The palette ink and the width the selected ink shares, for the bar to mark; nil for a mix, or with no ink selected.
    // A loop still waiting counts: its bar shows at once.
    var selectionStyle: (ink: InkNamedColor?, width: CGFloat?)? {
        guard let selection = selection ?? pendingSelection, !selection.strokeIDs.isEmpty else { return nil }
        let strokes = environment.drawing(selection.pageID).strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard !strokes.isEmpty else { return nil }
        let inks = Set(strokes.map { Self.paletteInk(of: $0)?.key ?? "" })
        let ink = inks.count == 1 ? Self.paletteInk(of: strokes[0]) : nil
        let widths = strokes.map(Self.typicalWidth(of:))
        let width = widths.allSatisfy({ abs($0 - widths[0]) < 0.25 }) ? widths[0] : nil
        return (ink, width)
    }

    // Recolors the selected ink, keeping each stroke's pen and its see-through highlighter; one undo step. Fills keep
    // their tint (the fill dots change those).
    func recolorSelection(to ink: InkNamedColor) {
        finishDrag()
        guard let selection, !selection.strokeIDs.isEmpty else { return }
        let drawing = environment.drawing(selection.pageID)
        var renamed: [UUID: UUID] = [:]
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard selection.strokeIDs.contains(stroke.id), !ShapeFill.isFill(stroke), Self.paletteInk(of: stroke) != ink else { return stroke }
            var alpha: CGFloat = 1
            stroke.ink.color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
            // A fresh ID: PencilKit doesn't redraw a stroke changed under the same one.
            let recolored = PKStroke(ink: PKInk(stroke.ink.inkType, color: ink.uiColor.withAlphaComponent(alpha)), path: stroke.path,
                                     transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID())
            renamed[stroke.id] = recolored.id
            return recolored
        }
        guard !renamed.isEmpty else {
            logger.debug("Selected ink is already \(ink.name, privacy: .public); nothing to recolor")
            environment.showStatus(ink.title)
            return
        }
        applyRestyle(PKDrawing(strokes: strokes), renamed: renamed, selection: selection, before: drawing, name: "Recolor")
        logger.info("Recolored \(renamed.count) selected strokes \(ink.name, privacy: .public)")
        trace.log("recolor", pageID: selection.pageID, fields: ["ink": ink.key, "strokes": "\(renamed.count)"])
        environment.showStatus(ink.title)
    }

    // Steps the selected ink one pen width thinner (-1) or thicker (+1) along the ink menu's widths. Every point's width
    // scales alike, so pressure still shows; one undo step.
    func reweightSelection(by step: Int) {
        finishDrag()
        guard let selection, !selection.strokeIDs.isEmpty, step != 0 else { return }
        let drawing = environment.drawing(selection.pageID)
        let targets = drawing.strokes.filter { selection.strokeIDs.contains($0.id) && !ShapeFill.isFill($0) }
        guard !targets.isEmpty else { return }
        let widths = targets.map(Self.typicalWidth(of:)).sorted()
        let current = widths[widths.count / 2]
        let steps = Self.restyleWidths
        // Past the current width by more than rounding, so a step always shows.
        let next = step > 0 ? steps.first { $0 > current * 1.05 } : steps.last { $0 < current / 1.05 }
        guard let next, current > 0 else {
            logger.debug("Selected ink at \(current) pt has no width step \(step > 0 ? "above" : "below", privacy: .public) it")
            environment.showStatus(step > 0 ? "Already the thickest" : "Already the thinnest")
            return
        }
        let factor = next / current
        var renamed: [UUID: UUID] = [:]
        let strokes = drawing.strokes.map { stroke -> PKStroke in
            guard selection.strokeIDs.contains(stroke.id), !ShapeFill.isFill(stroke) else { return stroke }
            let points = stroke.path.map { point in
                PKStrokePoint(location: point.location, timeOffset: point.timeOffset,
                              size: CGSize(width: point.size.width * factor, height: point.size.height * factor),
                              opacity: point.opacity, force: point.force, azimuth: point.azimuth, altitude: point.altitude)
            }
            let reweighted = PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate),
                                      transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: UUID())
            renamed[stroke.id] = reweighted.id
            return reweighted
        }
        applyRestyle(PKDrawing(strokes: strokes), renamed: renamed, selection: selection, before: drawing, name: step > 0 ? "Thicker" : "Thinner")
        logger.info("Reweighted \(renamed.count) selected strokes from \(current) to \(next) pt")
        trace.log("reweight", pageID: selection.pageID, fields: ["from": String(format: "%.2f", current), "to": String(format: "%.2f", next)])
        environment.showStatus("\(inkWidthLabel(next)) point")
    }

    // The restyled page goes in as one undo step and the selection follows the strokes to their new IDs.
    private func applyRestyle(_ updated: PKDrawing, renamed: [UUID: UUID], selection: InkGestureSelection, before drawing: PKDrawing, name: String) {
        environment.applyDrawing(updated, selection.pageID)
        recordDrawingChange(pageID: selection.pageID, before: drawing, after: updated, name: name)
        var moved = selection
        moved.strokeIDs = Set(selection.strokeIDs.map { renamed[$0] ?? $0 })
        moved.bounds = Self.selection(of: moved.strokeIDs, images: selection.imageIDs, in: updated,
                                      placed: environment.images(selection.pageID), pageID: selection.pageID, bounds: renderBounds(of:))?.bounds ?? selection.bounds
        self.selection = moved
        environment.feedback()
    }

    // The palette ink a stroke is written in, whatever its transparency.
    static func paletteInk(of stroke: PKStroke) -> InkNamedColor? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard stroke.ink.color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        return (IslandInkFan.inks + InkNamedColor.palette).first {
            abs($0.red - red) < 0.02 && abs($0.green - green) < 0.02 && abs($0.blue - blue) < 0.02
        }
    }

    // Puts a captured picture on the page, selected, so one drag takes it wherever it should go.
    func placeImage(_ image: PageImage, pageID: UUID) {
        flushDeferred()
        if proposal != nil { dismissProposal(reason: "image placed") }
        if selection != nil { endSelection() }
        let images = environment.images(pageID)
        let updated = images + [image]
        environment.setImages(updated, pageID, true)
        let drawing = environment.drawing(pageID)
        recordPageChange(pageID: pageID, before: drawing, after: drawing, imagesBefore: images, imagesAfter: updated, name: "Capture")
        selection = InkGestureSelection(pageID: pageID, strokeIDs: [], imageIDs: [image.id], bounds: image.frame)
        logger.info("Placed captured image \(image.filename, privacy: .public) at \(Self.describe(image.frame), privacy: .public)")
    }

    // Translation is in page coordinates; call with `finished: true` once to record a single undo step.
    // Moved strokes get fresh IDs because PKCanvasView does not redraw a stroke whose transform changed under the same ID.
    func moveSelection(by translation: CGPoint, finished: Bool) {
        guard let selection, !selection.isArea else { return }
        let base = currentDrag(named: "Move", reshapes: false, for: selection)
        updateDrag(base, transform: CGAffineTransform(translationX: translation.x, y: translation.y))
        guard finished else { return }
        let placed = finishDrag()
        if translation != .zero { reach(.moved) }
        logger.info("Moved \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images by \(Self.describe(translation), privacy: .public)")
    }

    // Two fingers on a selection scale and turn it about where they first landed (`anchor`) and carry it by
    // `translation`, all in page points. Turns snap to 45 degree steps when close; placed images only scale and move.
    func transformSelection(scale: CGFloat, rotation: CGFloat, anchor: CGPoint, translation: CGPoint, finished: Bool) {
        guard let selection, !selection.isArea else { return }
        let base = currentDrag(named: "Resize", reshapes: true, for: selection)
        guard base.bounds.width >= 1 || base.bounds.height >= 1 else { return }
        // Never smaller than 12 points across, so the ink can still be grabbed.
        let smallest = 12 / max(base.bounds.width, base.bounds.height, 12)
        let factor = min(max(scale, smallest), 20)
        let angle = selection.imageIDs.isEmpty ? Self.snappedAngle(rotation) : 0
        let transform = CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
            .concatenating(CGAffineTransform(scaleX: factor, y: factor))
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: anchor.x + translation.x, y: anchor.y + translation.y))
        updateDrag(base, transform: transform)
        guard finished else { return }
        let placed = finishDrag()
        reach(.resized)
        logger.info("Pinched \(placed?.strokes.count ?? 0) strokes and \(selection.imageIDs.count) images: scale \(factor), \(Int((angle * 180 / .pi).rounded())) degrees, moved \(Self.describe(translation), privacy: .public)")
    }

    func endSelection() {
        finishDrag()
        if selection != nil { selection = nil }
    }

    // A finger has to move this far, in view points, before it drags looped ink that's still waiting: a tap jitters a
    // few points, and that tap must still confirm what the loop offers ("red" read inside it).
    static let pendingDragDistance: CGFloat = 10

    // A finger came down on looped ink that's still waiting. It isn't taken yet (see adoptGrabbedSelection).
    func grabPendingSelection() {
        grabbedProposalID = pendingSelection != nil ? proposal?.proposal.id : nil
    }

    // The grabbing finger has moved `distance` view points: past the tap's slop it takes the loop it came down on as
    // a selection. A loop drawn while the finger was already moving isn't the one it grabbed.
    func adoptGrabbedSelection(draggedBy distance: CGFloat) -> Bool {
        guard let grabbed = grabbedProposalID, grabbed == proposal?.proposal.id, distance >= Self.pendingDragDistance else { return false }
        grabbedProposalID = nil
        return adoptPendingSelection()
    }

    // Makes the waiting loop a real selection, as a tap on it would, so a finger drag or button acts at once.
    @discardableResult
    func adoptPendingSelection() -> Bool {
        guard selection == nil, pendingSelection != nil, let current = proposal, let ids = Self.loopedInk(of: current) else { return false }
        logger.info("Finger used the looped ink directly; selecting it")
        trace.log("confirm", pageID: current.pageID, fields: ["kind": "selection", "via": "direct"])
        beginSelection(ids, from: current)
        return true
    }

    // Continues the drag already under way on this selection; anything else left open is placed and replaced.
    private func currentDrag(named name: String, reshapes: Bool, for selection: InkGestureSelection) -> SelectionDrag {
        if let drag, drag.name == name, drag.pageID == selection.pageID,
           Set(drag.originals.map(\.id)) == selection.strokeIDs, Set(drag.imageFrames.keys) == selection.imageIDs {
            return drag
        }
        finishDrag()
        let drawing = environment.drawing(selection.pageID)
        let originals = drawing.strokes.filter { selection.strokeIDs.contains($0.id) }
        let frames = Dictionary(
            environment.images(selection.pageID).filter { selection.imageIDs.contains($0.id) }.map { ($0.id, $0.frame) },
            uniquingKeysWith: { first, _ in first }
        )
        let started = SelectionDrag(
            name: name,
            pageID: selection.pageID,
            originals: originals,
            pageBefore: drawing,
            imageFrames: frames,
            bounds: selection.bounds,
            outline: selection.outline,
            reshapes: reshapes
        )
        // Set before the strokes leave, so a save of the stripped page already counts them (persistableDrawing).
        drag = started
        // The floating picture goes up before the strokes leave, so there's never a frame without the ink.
        environment.liftInk(originals, frames, selection.pageID)
        if !originals.isEmpty { environment.applyDrawing(removing(selection.strokeIDs, from: drawing), selection.pageID) }
        return started
    }

    private func updateDrag(_ base: SelectionDrag, transform: CGAffineTransform) {
        var updated = base
        updated.transform = transform
        drag = updated
        environment.moveLiftedInk(transform)
        dragState.transform = transform
    }

    // Puts the dragged ink back on the page, transformed, as one undo step. `historyBase` is the page to measure that
    // step against when a new stroke already landed, so the stroke gets its own step.
    @discardableResult
    func finishDrag(historyBase: PKDrawing? = nil) -> (pageID: UUID, strokes: [PKStroke])? {
        guard let drag else { return nil }
        self.drag = nil
        dragState.transform = nil
        let moved = drag.transform != .identity
        // A fill is one dab clipped to its shape's outline; moving its points would leave the clip behind, so a pinch
        // or twist carries it whole, clip and all, like a move does.
        let placed = !moved ? drag.originals : drag.originals.map {
            drag.reshapes && !ShapeFill.isFill($0) ? Self.reshaped($0, by: drag.transform) : Self.copy($0, transformedBy: drag.transform)
        }
        if moved, let target = page(droppedOn: drag) {
            return carry(drag, placed: placed, to: target)
        }
        if moved { followTypedBlocks(on: drag.pageID, from: drag.originals.map(\.id), to: placed.map(\.id)) }
        let current = environment.drawing(drag.pageID)
        if !placed.isEmpty { environment.applyDrawing(PKDrawing(strokes: current.strokes + placed), drag.pageID) }
        let imagesBefore = environment.images(drag.pageID)
        let imagesAfter = imagesBefore.map { image in
            guard let frame = drag.imageFrames[image.id] else { return image }
            return PageImage(id: image.id, filename: image.filename, frame: frame.applying(drag.transform))
        }
        if !drag.imageFrames.isEmpty { environment.setImages(imagesAfter, drag.pageID, true) }
        environment.dropLiftedInk()

        if let selection, selection.pageID == drag.pageID {
            var updated = Self.selection(of: Set(placed.map(\.id)), images: selection.imageIDs, in: PKDrawing(strokes: placed), placed: imagesAfter, pageID: drag.pageID) ?? selection
            updated.outline = drag.outline?.map { $0.applying(drag.transform) }
            self.selection = updated
        }
        guard moved else { return (drag.pageID, placed) }
        let base = historyBase ?? current
        let liftedIDs = Set(drag.originals.map(\.id))
        let untouched = base.strokes.map(\.id) == drag.pageBefore.strokes.map(\.id).filter { !liftedIDs.contains($0) }
        let before = untouched ? drag.pageBefore : PKDrawing(strokes: base.strokes + drag.originals)
        let after = PKDrawing(strokes: base.strokes + placed)
        let imagesOriginal = imagesBefore.map { image in
            guard let frame = drag.imageFrames[image.id] else { return image }
            return PageImage(id: image.id, filename: image.filename, frame: frame)
        }
        recordPageChange(pageID: drag.pageID, before: before, after: after, imagesBefore: imagesOriginal, imagesAfter: imagesAfter, name: drag.name)
        return (drag.pageID, placed)
    }

    // Dragged so its middle sits on another page (loaded, so its ink is all there): the page it goes to, and how far
    // its points move to get there.
    private func page(droppedOn drag: SelectionDrag) -> (pageID: UUID, offset: CGPoint)? {
        let center = CGPoint(x: drag.bounds.midX, y: drag.bounds.midY).applying(drag.transform)
        guard let under = environment.pageUnder(center, drag.pageID), under.pageID != drag.pageID else { return nil }
        guard environment.isLoaded(under.pageID) else {
            logger.info("Dropped over page \(under.pageID.uuidString, privacy: .public), whose ink hasn't loaded; keeping it on its own page")
            return nil
        }
        return (under.pageID, CGPoint(x: under.point.x - center.x, y: under.point.y - center.y))
    }

    // Asked on the iPad (2026-11-23): a picture captured in the app couldn't be moved to another page. Ink and
    // pictures dropped on another page move there, as one undo step across both pages, and stay selected there.
    private func carry(_ drag: SelectionDrag, placed: [PKStroke], to target: (pageID: UUID, offset: CGPoint)) -> (pageID: UUID, strokes: [PKStroke]) {
        let shift = CGAffineTransform(translationX: target.offset.x, y: target.offset.y)
        let carried = placed.map { Self.copy($0, transformedBy: shift) }
        let liftedIDs = Set(drag.originals.map(\.id))
        let sourceAfter = environment.drawing(drag.pageID)
        let sourceUntouched = sourceAfter.strokes.map(\.id) == drag.pageBefore.strokes.map(\.id).filter { !liftedIDs.contains($0) }
        let sourceBefore = sourceUntouched ? drag.pageBefore : PKDrawing(strokes: sourceAfter.strokes + drag.originals)
        let targetBefore = environment.drawing(target.pageID)
        let targetAfter = PKDrawing(strokes: targetBefore.strokes + carried)

        let sourceImagesBefore = environment.images(drag.pageID)
        let moving = sourceImagesBefore.compactMap { image in
            drag.imageFrames[image.id].map { PageImage(id: image.id, filename: image.filename, frame: $0.applying(drag.transform).applying(shift)) }
        }
        let sourceImagesAfter = sourceImagesBefore.filter { drag.imageFrames[$0.id] == nil }
        let targetImagesBefore = environment.images(target.pageID)
        let targetImagesAfter = targetImagesBefore + moving

        environment.dropLiftedInk()
        // Saved again now the drag is over: while it ran, the page saved with the lifted ink still counted.
        environment.applyDrawing(sourceAfter, drag.pageID)
        if !carried.isEmpty { environment.applyDrawing(targetAfter, target.pageID) }
        if !moving.isEmpty {
            environment.setImages(sourceImagesAfter, drag.pageID, true)
            environment.setImages(targetImagesAfter, target.pageID, true)
        }
        selection = Self.selection(of: Set(carried.map(\.id)), images: Set(moving.map(\.id)), in: PKDrawing(strokes: carried), placed: targetImagesAfter,
                                   pageID: target.pageID)
        logger.info("Moved \(carried.count) strokes and \(moving.count) images from page \(drag.pageID.uuidString, privacy: .public) to page \(target.pageID.uuidString, privacy: .public)")
        trace.log("move-page", pageID: target.pageID, fields: ["from": drag.pageID.uuidString, "strokes": "\(carried.count)", "images": "\(moving.count)"])
        let source = drag.pageID
        history.record(name: drag.name) { [weak self] in
            self?.replay(to: sourceBefore, from: sourceAfter, on: source)
            self?.replay(to: targetBefore, from: targetAfter, on: target.pageID)
            if !moving.isEmpty {
                self?.environment.setImages(sourceImagesBefore, source, true)
                self?.environment.setImages(targetImagesBefore, target.pageID, true)
            }
        } redo: { [weak self] in
            self?.replay(to: sourceAfter, from: sourceBefore, on: source)
            self?.replay(to: targetAfter, from: targetBefore, on: target.pageID)
            if !moving.isEmpty {
                self?.environment.setImages(sourceImagesAfter, source, true)
                self?.environment.setImages(targetImagesAfter, target.pageID, true)
            }
        }
        return (target.pageID, carried)
    }

    // The ink a loop went around: a plain selection, or a word that read as a command ("red", "undo"). Circled, a
    // command word stays something a finger can drag away; before (found in review, 2026-11-23) the drag scrolled the
    // page and only a tap, which used the word up, was left.
    static func loopedInk(of current: InkGestureActiveProposal) -> Set<UUID>? {
        switch current.proposal.kind {
        case .selection(let ids): return ids
        case .semantic where !current.selectedStrokeIDs.isEmpty: return current.selectedStrokeIDs
        default: return nil
        }
    }

    // Ready while the handwriting is still being read, so a finger can grab the loop the moment it's drawn. A
    // proposal's loop and ink stay put while its label and reading change, so it's worked out once per proposal.
    // The selection's buttons. A loop around ink shows them as it lands, while its handwriting is still read: waiting
    // for the read kept them back 60-670 ms after the lift (iPad, 2026-11-30, "the selection menu takes too long").
    // A read that turns out a command word swaps them for its own scrap ("Tap for red"), which they'd sit on.
    var showsSelectionBar: Bool {
        if selection != nil { return proposal?.isReading != true }
        return pendingSelection != nil && proposal?.proposal.kind.isSelection == true
    }

    func refreshPendingSelection() {
        guard let current = proposal, let ids = Self.loopedInk(of: current) else {
            pendingSelectionKey = nil
            if pendingSelection != nil { pendingSelection = nil }
            return
        }
        let key = PendingSelectionKey(proposalID: current.proposal.id, strokeIDs: ids)
        guard key != pendingSelectionKey else { return }
        pendingSelectionKey = key
        let loop = Self.loopOutline(of: current)
        let images = environment.images(current.pageID)
        var pending = Self.selection(of: ids, images: Self.images(images, enclosedBy: loop), in: current.drawingWithGesture, placed: images,
                                     pageID: current.pageID, bounds: renderBounds(of:))
        pending?.outline = loop.count >= 3 ? loop : nil
        pendingSelection = pending
    }

    struct PendingSelectionKey: Equatable {
        let proposalID: UUID
        let strokeIDs: Set<UUID>
    }

    // What the selection bar shows for the selection, or the loop still waiting: worked out when either changes, so
    // the overlay's redraws (every scroll frame) only read it.
    struct SelectionBar {
        var fillable: (outline: UUID, ink: InkNamedColor?)?
        var style: (ink: InkNamedColor?, width: CGFloat?)?
        var typed: TypedBlock?
    }

    func refreshSelectionBar() {
        selectionBar = SelectionBar(fillable: fillableSelection, style: selectionStyle, typed: selectedTypedBlock)
    }

    // One undo step for a change to ink, placed images, or both.
    @discardableResult
    func recordPageChange(
        pageID: UUID,
        before: PKDrawing,
        after: PKDrawing,
        imagesBefore: [PageImage],
        imagesAfter: [PageImage],
        name: String
    ) -> UUID? {
        let inkChanged = !before.hasSameStrokes(as: after)
        let imagesChanged = imagesBefore != imagesAfter
        guard inkChanged || imagesChanged else { return nil }
        return history.record(name: name) { [weak self] in
            if inkChanged { self?.replay(to: before, from: after, on: pageID) }
            if imagesChanged { self?.environment.setImages(imagesBefore, pageID, true) }
        } redo: { [weak self] in
            if inkChanged { self?.replay(to: after, from: before, on: pageID) }
            if imagesChanged { self?.environment.setImages(imagesAfter, pageID, true) }
        }
    }
}
