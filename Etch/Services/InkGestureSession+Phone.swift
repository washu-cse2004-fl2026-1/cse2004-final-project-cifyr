import OSLog
import PencilKit

// The iPhone has no Pencil and a small screen. Typed text is written in the writer's hand in the middle of the view
// and comes up selected, so a finger can drag it; a tap on writing later picks up its line (or a typed block whole).
extension InkGestureSession {
    struct TypedInk {
        let pageID: UUID
        let strokes: [PKStroke]
        // Words that didn't fit above the page's bottom margin.
        let leftOver: String
        var text = ""
        var cursor: HandwrittenText.Cursor?
        // The typed block this rewrites in place, for an edit.
        var replacing: TypedBlock?
    }

    // What was typed, kept so it can be edited: its strokes (a moved stroke adds its new id), the words, and where and
    // how they were laid out.
    struct TypedBlock {
        var strokeIDs: Set<UUID>
        let text: String
        let cursor: HandwrittenText.Cursor
        let laidBounds: CGRect
        let ink: PKInk
        let width: CGFloat
    }

    // About this tall on screen at the zoom it's typed at, kept within what reads as writing on the page.
    static func typedXHeight(zoom: CGFloat) -> CGFloat {
        min(max(11 / max(zoom, 0.05), 12), 32)
    }

    // Lays typed text out on the page in view without writing it, so the editor can draw it on first.
    func layTyped(_ text: String, pageID: UUID, ink: PKInk, width: CGFloat) -> TypedInk? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let page = environment.pageBounds(pageID)
        guard let view = environment.visibleRect(pageID) ?? page else {
            logger.notice("Typed text for page \(pageID.uuidString, privacy: .public), which isn't on screen; not writing it")
            return nil
        }
        var area = page.map { view.intersection($0) } ?? view
        if area.isNull || area.height < 40 { area = page ?? view }
        // In the width the writer's own ink comes out at, not the tool's setting (writtenWidth).
        let width = writtenWidth(on: pageID) ?? width
        let xHeight = Self.typedXHeight(zoom: environment.zoomScale())
        let bottom = page.map { $0.maxY - max(24, xHeight * 2) } ?? area.maxY + 2000
        // Laid once from the top of the view to measure it, then again moved so the block sits in the middle of the
        // screen, where it's picked up ready to drag or pinch to size (asked for 2026-11-24).
        let top = Self.typingCursor(in: area, occupied: [], xHeight: xHeight, bottom: bottom)
        guard let measured = lay(words, at: top, pageID: pageID, ink: ink, width: width) else { return nil }
        let block = renderBounds(of: measured.strokes)
        guard !block.isNull else { return measured }
        let dx = area.midX - block.midX
        let dy = max(min(area.midY - block.midY, bottom - block.maxY), 0)
        guard abs(dx) > 0.5 || dy > 0.5 else { return measured }
        let centered = HandwrittenText.Cursor(left: top.left + dx, x: top.x + dx, baseline: top.baseline + dy, right: top.right + dx,
                                              bottom: bottom, xHeight: xHeight)
        logger.info("Centering typed text in view \(Self.describe(area), privacy: .public): moved \(Self.describe(CGPoint(x: dx, y: dy)), privacy: .public)")
        return lay(words, at: centered, pageID: pageID, ink: ink, width: width) ?? measured
    }

    private func lay(_ words: String, at cursor: HandwrittenText.Cursor, pageID: UUID, ink: PKInk, width: CGFloat, replacing: TypedBlock? = nil) -> TypedInk? {
        let hand = environment.handwriting?.hand
        let laid = HandwrittenText.lay(words, from: cursor, hand: hand)
        let strokes = HandwrittenText.strokes(laid, ink: ink, width: width, hand: hand)
        logger.info("Laid \(words.count) typed characters as \(strokes.count) strokes at \(Self.describe(CGPoint(x: cursor.left, y: cursor.baseline)), privacy: .public), x-height \(cursor.xHeight), in \(hand == nil ? "Etch's hand" : "the writer's hand", privacy: .public)\(replacing == nil ? "" : ", replacing a typed block", privacy: .public)")
        guard !strokes.isEmpty else { return nil }
        return TypedInk(pageID: pageID, strokes: strokes, leftOver: laid.leftOver, text: words, cursor: cursor, replacing: replacing)
    }

    // The typed block the selection is, whole: what the editor offers to edit.
    var selectedTypedBlock: TypedBlock? {
        guard let selection, !selection.strokeIDs.isEmpty else { return nil }
        let pageID = selection.pageID
        let present = Set(environment.drawing(pageID).strokes.map(\.id))
        return typedBlocks[pageID]?.first { $0.strokeIDs.intersection(present) == selection.strokeIDs }
    }

    // New words for a typed block, laid out where the block sits now (it may have been dragged), in its ink.
    func relayTyped(_ text: String, replacing block: TypedBlock, pageID: UUID) -> TypedInk? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let drawing = environment.drawing(pageID)
        let current = renderBounds(of: drawing.strokes.filter { block.strokeIDs.contains($0.id) })
        let dx = current.isNull ? 0 : current.minX - block.laidBounds.minX
        let dy = current.isNull ? 0 : current.minY - block.laidBounds.minY
        let old = block.cursor
        let cursor = HandwrittenText.Cursor(left: old.left + dx, x: old.left + dx, baseline: old.baseline + dy, right: old.right + dx,
                                            bottom: old.bottom + dy, xHeight: old.xHeight)
        return lay(words, at: cursor, pageID: pageID, ink: block.ink, width: block.width, replacing: block)
    }

    // Writes laid-out text as one undo step and selects it.
    func placeTyped(_ typed: TypedInk) {
        guard environment.isLoaded(typed.pageID) else {
            logger.notice("The page for typed text isn't open any more; not writing it")
            environment.showStatus("The page changed")
            return
        }
        if selection != nil { endSelection() }
        let drawing = environment.drawing(typed.pageID)
        let gone = typed.replacing?.strokeIDs ?? []
        let updated = PKDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) } + typed.strokes)
        environment.applyDrawing(updated, typed.pageID)
        recordDrawingChange(pageID: typed.pageID, before: drawing, after: updated, name: typed.replacing == nil ? "Type" : "Edit Text")
        let ids = Set(typed.strokes.map(\.id))
        let laidBounds = renderBounds(of: typed.strokes)
        if let cursor = typed.cursor, let first = typed.strokes.first {
            let block = TypedBlock(strokeIDs: ids, text: typed.text, cursor: cursor, laidBounds: laidBounds, ink: first.ink,
                                   width: typed.replacing?.width ?? first.path.first?.size.width ?? 3)
            var blocks = typedBlocks[typed.pageID, default: []]
            if let old = typed.replacing, let index = blocks.firstIndex(where: { $0.strokeIDs == old.strokeIDs }) {
                blocks[index] = block
            } else {
                blocks.append(block)
            }
            typedBlocks[typed.pageID] = blocks
        }
        selection = Self.selection(of: ids, in: updated, pageID: typed.pageID, bounds: renderBounds(of:))
        trace.log(typed.replacing == nil ? "type-write" : "type-edit", pageID: typed.pageID, fields: ["strokes": "\(typed.strokes.count)", "phone": "1"])
        if !typed.leftOver.isEmpty { environment.showStatus("Some words didn't fit on this page") }
    }

    // A moved stroke is a new stroke; its typed block takes the new id too, and keeps the old for an undo to bring back.
    func followTypedBlocks(on pageID: UUID, from old: [UUID], to new: [UUID]) {
        guard var blocks = typedBlocks[pageID], !blocks.isEmpty else { return }
        let renamed = Dictionary(zip(old, new), uniquingKeysWith: { first, _ in first })
        for index in blocks.indices {
            let added = blocks[index].strokeIDs.compactMap { renamed[$0] }
            blocks[index].strokeIDs.formUnion(added)
        }
        typedBlocks[pageID] = blocks
    }

    // The first empty line in view, from the top: room for ascenders above the baseline and descenders below. When
    // the view is full, the middle of it.
    static func typingCursor(in area: CGRect, occupied: [CGRect], xHeight: CGFloat, bottom: CGFloat) -> HandwrittenText.Cursor {
        let margin = max(16, xHeight * 2)
        let left = area.minX + margin
        let right = max(area.maxX - margin, left + xHeight * 8)
        func lane(_ baseline: CGFloat) -> CGRect {
            CGRect(x: left, y: baseline - xHeight * 2.4, width: right - left, height: xHeight * 3.4)
        }
        var baseline = area.minY + margin + xHeight * 2.4
        var spot: CGFloat?
        while baseline + xHeight <= area.maxY - margin / 2 {
            if !occupied.contains(where: { $0.intersects(lane(baseline)) }) {
                spot = baseline
                break
            }
            baseline += xHeight * 0.8
        }
        let chosen = spot ?? area.midY
        return HandwrittenText.Cursor(left: left, x: left, baseline: chosen, right: right, bottom: max(bottom, chosen), xHeight: xHeight)
    }

    // A tap on writing picks up the typed block it belongs to, or else its line of words. False when the tap missed ink.
    func selectWriting(at point: CGPoint, pageID: UUID, tolerance: CGFloat) -> Bool {
        let drawing = environment.drawing(pageID)
        let slack = max(tolerance, 6)
        let hit = drawing.strokes.last { stroke in
            guard renderBounds(of: stroke).insetBy(dx: -slack, dy: -slack).contains(point) else { return false }
            let points = Self.finePoints(of: stroke)
            if points.count == 1 { return points[0].distance(to: point) <= slack }
            return zip(points, points.dropFirst()).contains { point.distance(toSegment: $0.0, $0.1) <= slack }
        }
        guard let hit else { return false }
        let present = Set(drawing.strokes.map(\.id))
        let ids: Set<UUID>
        if let block = typedBlocks[pageID]?.first(where: { $0.strokeIDs.contains(hit.id) }) {
            ids = block.strokeIDs.intersection(present)
        } else {
            ids = Self.lineOfWriting(around: hit, in: drawing.strokes, bounds: renderBounds(of:))
        }
        guard let picked = Self.selection(of: ids, in: drawing, pageID: pageID, bounds: renderBounds(of:)) else { return false }
        logger.info("Finger tap picked up \(ids.count) strokes of writing at \(Self.describe(picked.bounds), privacy: .public)")
        trace.log("tap-select-writing", pageID: pageID, fields: ["strokes": "\(ids.count)", "bounds": Self.describe(picked.bounds)])
        selection = picked
        environment.feedback()
        reach(.selected)
        return true
    }

    // The strokes on the same line as `seed` that reach it within about a word gap, growing outward word by word. A tall
    // drawing isn't writing, so it neither joins a line nor gathers one.
    static func lineOfWriting(around seed: PKStroke, in strokes: [PKStroke], bounds strokeBounds: (PKStroke) -> CGRect = { $0.renderBounds }) -> Set<UUID> {
        let seedBounds = strokeBounds(seed)
        let size = max(seedBounds.height, 14)
        guard seedBounds.height <= size * 3, seedBounds.height < 160 else { return [seed.id] }
        var chosen: Set<UUID> = [seed.id]
        var area = seedBounds
        var grew = true
        // Measured once: the line grows a word at a time, reading every stroke's bounds each round.
        let measured = strokes.map { (id: $0.id, bounds: strokeBounds($0)) }
        while grew {
            grew = false
            let reach = area.insetBy(dx: -size * 1.6, dy: -size * 0.2)
            for (id, bounds) in measured where !chosen.contains(id) {
                guard bounds.intersects(reach), bounds.height <= max(area.height, size) * 2.5 else { continue }
                let overlap = min(bounds.maxY, area.maxY) - max(bounds.minY, area.minY)
                guard overlap >= min(bounds.height, area.height) * 0.4 else { continue }
                chosen.insert(id)
                area = area.union(bounds)
                grew = true
            }
        }
        return chosen
    }
}
