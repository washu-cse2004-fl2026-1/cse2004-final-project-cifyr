import OSLog
import PencilKit

extension InkGestureSession {
    // The stroke sampled for a scratch and what the classifiers make of it; worked out once per stroke, since a pen
    // stroke is checked as a quick scratch and again as a held one. Nil shape: no classifier could take it.
    func scratchCheck(of stroke: PKStroke, spacing: CGFloat) -> (points: [CGPoint], shape: InkShapeRecognizer.Scratch?) {
        let scale = gestureScale
        if let memo = scratchMemo, memo.id == stroke.id, memo.spacing == spacing, memo.scale == scale { return (memo.points, memo.shape) }
        let points = Self.finePoints(of: stroke, spacing: spacing)
        let shape = InkShapeRecognizer.Scratch(hand: handScaled(points))
        scratchMemo = (stroke.id, spacing, scale, points, shape)
        return (points, shape)
    }

    // Erases the ink a scribble or a pile of loops crosses out (see InkShapeRecognizer.scratchOut).
    func scratchOut(_ stroke: PKStroke, held: Bool, commit: NotebookStrokeCommit, reason: String) -> Bool {
        // Most strokes are writing; only a scratch-shaped one is worth comparing against the ink under it.
        guard case let (points, shape?) = scratchCheck(of: stroke, spacing: scratchSpacing) else { return false }
        let hand = shape.hand
        let loops = shape.loops
        let duration = stroke.path.last?.timeOffset ?? 0
        let wiggle = !held && shape.isQuickWiggle(duration: duration)
        let zigzag = !held && !wiggle && shape.isQuickZigzag(duration: duration)
        let quick = wiggle || zigzag
        guard loops || quick || shape.dense || (held && shape.scribble) else { return false }
        let covered = InkShapeRecognizer.scratchOut(points, hand: hand, held: held, quick: quick, zigzag: zigzag,
                                                    content: scratchRecords(in: commit.before, near: points.bounds), shape: shape)
        guard !covered.isEmpty else {
            logger.debug("\(reason, privacy: .public) (\(loops ? "loops" : wiggle ? "quick wiggle" : zigzag ? "quick W" : "zigzag", privacy: .public), held: \(held), \(Int(duration * 1000)) ms) at \(Self.describe(stroke.renderBounds), privacy: .public) doesn't cross out the ink under it; keeping it as ink")
            return false
        }
        var erasing = covered
        // A tick scratched out takes back the strike it made through its line.
        let near = strokeRecords(in: commit.before, near: points.bounds.insetBy(dx: -40, dy: -40))
        for tick in near where covered.contains(tick.id) && InkShapeRecognizer.isCheckMark(tick.points, scale: gestureScale) {
            guard let box = near.first(where: { $0.id != tick.id && InkShapeRecognizer.isCheckBox($0, holding: tick.points, scale: gestureScale) }) else { continue }
            erasing.formUnion(uncheckedIDs(box: box, ticks: [tick], in: commit.before))
        }
        let cleaned = removing(erasing.union([stroke.id]), from: commit.after)
        environment.dissolveInk(commit.before.strokes.filter { erasing.contains($0.id) }, commit.pageID)
        environment.applyDrawing(cleaned, commit.pageID)
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: cleaned, name: "Scratch out")
        logger.info("\(reason, privacy: .public) (\(loops ? "loops" : wiggle ? "quick wiggle" : zigzag ? "quick W" : "zigzag", privacy: .public), held: \(held), \(Int(duration * 1000)) ms) erased \(covered.count) strokes")
        trace.log("scratch-out", pageID: commit.pageID, fields: [
            "erased": "\(covered.count)", "reason": reason, "shape": loops ? "loops" : wiggle ? "wiggle" : zigzag ? "w" : "zigzag", "held": held ? "1" : "0"
        ])
        environment.feedback()
        environment.showStatus("Erased")
        reach(.scratchedOut)
        return true
    }

    // An eraser tap that removed ink may be the start of the taps back to the pen; keep it so it can be put back.
    func recordErasure(_ commit: NotebookStrokeCommit) {
        let entry = recordDrawingChange(pageID: commit.pageID, before: commit.before, after: commit.after, name: "Erase",
                                        changed: commit.changesStrokes)
        guard tools.tool == .eraser else { return }
        let now = environment.now()
        recentErasures.removeAll { now - $0.time > 1.2 }
        recentErasures.append((now, commit.pageID, commit.before, commit.after, entry))
    }

    // Where an eraser tap landed on the page, so only ink under the taps is put back.
    struct EraserTapPage: Equatable {
        let pageID: UUID
        let point: CGPoint
    }

    // A short Pencil touch in eraser mode, in view points. Eraser taps can't be confused with writing,
    // so they get looser limits than pen taps, and ink the two taps themselves erased comes back.
    func eraserTap(at time: TimeInterval, began: TimeInterval? = nil, location: CGPoint, page: EraserTapPage? = nil) {
        guard tools.tool == .eraser else { return }
        guard let previous = lastEraserTap,
              InkGestureClassifier.isQuickDoubleTap([
                  InkGestureTapRecord(location: previous.location, timestamp: previous.time),
                  InkGestureTapRecord(location: location, timestamp: time)
              ], maximumInterval: 0.5, maximumDistance: 32) else {
            lastEraserTap = (time, began ?? time - 0.3, location, page)
            return
        }
        lastEraserTap = nil
        // Right after a switch the taps are just erasing; restoring without switching would undo the erase.
        guard environment.now() - lastToggleAt > 0.6 else {
            logger.info("Two eraser taps right after a tool switch; keeping them as erasing")
            return
        }
        logger.info("Two eraser taps \(Self.describe(previous.location), privacy: .public) -> \(Self.describe(location), privacy: .public); switching back")
        trace.log("double-tap", fields: ["from": tools.tool.rawValue])
        restoreErasures(near: [previous.page, page].compactMap { $0 }, since: previous.began)
        togglePenEraser(fromTaps: true)
    }

    // Puts back strokes the taps erased. Erasing finished before the first tap began stays erased, even under the taps.
    private func restoreErasures(near taps: [EraserTapPage], since firstTapBegan: TimeInterval) {
        let now = environment.now()
        revertErasuresUntil = now + 0.4
        let erasures = recentErasures.filter { now - $0.time <= 1.2 && $0.time >= firstTapBegan - 0.02 }
        recentErasures.removeAll()
        let reach = 18 / max(environment.zoomScale(), 0.1)
        func touchedByTap(_ stroke: PKStroke, on pageID: UUID) -> Bool {
            let pageTaps = taps.filter { $0.pageID == pageID }.map(\.point)
            guard !taps.isEmpty else { return true }
            guard !pageTaps.isEmpty, pageTaps.contains(where: { stroke.renderBounds.insetBy(dx: -reach, dy: -reach).contains($0) }) else { return false }
            let points = Self.finePoints(of: stroke)
            return pageTaps.contains { tap in points.contains { $0.distance(to: tap) <= reach } }
        }
        var restoredEverything = true
        var plans: [(pageID: UUID, missing: [PKStroke])] = []
        for pageID in Set(erasures.map(\.pageID)) {
            let pageErasures = erasures.filter { $0.pageID == pageID }
            let removed = pageErasures.flatMap { erasure -> [PKStroke] in
                let remaining = Set(erasure.after.strokes.map(\.id))
                return erasure.before.strokes.filter { !remaining.contains($0.id) }
            }
            let current = environment.drawing(pageID)
            let currentIDs = Set(current.strokes.map(\.id))
            var seen: Set<UUID> = []
            let erased = removed.filter { !currentIDs.contains($0.id) && seen.insert($0.id).inserted }
            let missing = erased.filter { touchedByTap($0, on: pageID) }
            if missing.count != erased.count { restoredEverything = false }
            if !missing.isEmpty { plans.append((pageID, missing)) }
        }
        // Erase steps leave the history only when all their ink comes back; otherwise the restore is its own step.
        let undone = restoredEverything && history.discardNewest(Set(erasures.compactMap(\.entry)))
        for plan in plans {
            let current = environment.drawing(plan.pageID)
            let updated = PKDrawing(strokes: current.strokes + plan.missing)
            environment.applyDrawing(updated, plan.pageID)
            if !undone { recordDrawingChange(pageID: plan.pageID, before: current, after: updated, name: "Restore ink") }
            logger.info("Restored \(plan.missing.count) strokes erased by the double tap")
        }
    }
}
