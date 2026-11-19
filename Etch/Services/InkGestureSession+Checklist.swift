import OSLog
import PencilKit

extension InkGestureSession {
    // Asked for on the iPad: a tick in a small drawn box crosses out the line written beside it. A straight line goes
    // through that writing in its own ink and width; the tick stays, and both are one undo step. Writing already struck
    // through isn't struck again.
    func checkOff(_ tick: PKStroke, record: InkGestureStrokeRecord, commit: NotebookStrokeCommit) -> Bool {
        guard InkShapeRecognizer.isCheckMark(record.points, scale: gestureScale) else { return false }
        let near = strokeRecords(in: commit.before, near: record.bounds)
        guard let box = near.first(where: { InkShapeRecognizer.isCheckBox($0, holding: record.points, scale: gestureScale) }) else {
            logger.debug("Tick at \(Self.describe(record.bounds), privacy: .public) isn't in a drawn box; keeping it as writing")
            return false
        }
        let line = checklistLine(beside: box, in: commit.before)
        guard !line.isEmpty else {
            logger.debug("Ticked box at \(Self.describe(box.bounds), privacy: .public) has no writing beside it; the tick stays")
            return false
        }
        let text = line.reduce(CGRect.null) { $0.union(cachedRecord($1).bounds) }
        let middles = line.map { cachedRecord($0).bounds.midY }.sorted()
        let y = middles[middles.count / 2]
        if !strikes(in: line).isEmpty {
            logger.info("Ticked box at \(Self.describe(box.bounds), privacy: .public): its line is already struck through")
            return false
        }
        let written = line.first { $0.ink.inkType != .marker } ?? line[0]
        let widths = line.map(Self.typicalWidth(of:)).sorted()
        let strike = Self.stroke(
            for: .line(CGPoint(x: text.minX - 4, y: y), CGPoint(x: text.maxX + 4, y: y)),
            ink: PKInk(written.ink.inkType == .marker ? .pen : written.ink.inkType, color: written.ink.color),
            width: widths[widths.count / 2]
        )
        let after = PKDrawing(strokes: commit.after.strokes + [strike])
        environment.applyDrawing(after, commit.pageID)
        recordDrawingChange(pageID: commit.pageID, before: commit.before, after: after, name: "Check off")
        logger.info("Tick in the box at \(Self.describe(box.bounds), privacy: .public) struck through \(line.count) strokes across \(Self.describe(text), privacy: .public)")
        trace.log("check-off", pageID: commit.pageID, fields: ["box": Self.describe(box.bounds), "struck": "\(line.count)"])
        environment.feedback()
        return true
    }

    // Lines struck through a checklist line: straight, about level, and spanning most of the writing.
    private func strikes(in line: [PKStroke]) -> [PKStroke] {
        let text = line.reduce(CGRect.null) { $0.union(cachedRecord($1).bounds) }
        guard !text.isNull else { return [] }
        return line.filter { stroke in
            guard let strike = InkShapeRecognizer.straightLine(cachedRecord(stroke).points, minimumLength: text.width * 0.7) else { return false }
            let angle = InkShapeRecognizer.angle(from: strike.start, to: strike.end)
            return angle <= 12 || angle >= 168
        }
    }

    // Unticking, asked for on the iPad: the ticks in `box` and the strike through its line, as stroke ids to remove.
    func uncheckedIDs(box: InkGestureStrokeRecord, ticks: [InkGestureStrokeRecord], in drawing: PKDrawing) -> Set<UUID> {
        let tickIDs = Set(ticks.map(\.id))
        let line = checklistLine(beside: box, in: PKDrawing(strokes: drawing.strokes.filter { !tickIDs.contains($0.id) }))
        return tickIDs.union(strikes(in: line).map(\.id))
    }

    // A finger tap on a ticked box takes the tick back: the tick and the strike through its line leave, one undo step.
    // On the iPad the tap often lands on the tick's upstroke, above the box, so a tap on the tick counts as well.
    func uncheck(at point: CGPoint, pageID: UUID, padding: CGFloat) -> Bool {
        let drawing = environment.drawing(pageID)
        let near = strokeRecords(in: drawing, near: CGRect(origin: point, size: .zero).insetBy(dx: -200, dy: -200))
        let marks = near.filter { InkShapeRecognizer.isCheckMark($0.points, scale: gestureScale) }
        guard !marks.isEmpty else { return false }
        for box in near {
            let ticks = marks.filter { $0.id != box.id && InkShapeRecognizer.isCheckBox(box, holding: $0.points, scale: gestureScale) }
            let onBox = box.bounds.insetBy(dx: -padding * 0.5, dy: -padding * 0.5).contains(point)
            let onTick = ticks.contains { tick in
                zip(tick.points, tick.points.dropFirst()).contains { point.distance(toSegment: $0.0, $0.1) <= padding }
            }
            guard !ticks.isEmpty, onBox || onTick else { continue }
            let removed = uncheckedIDs(box: box, ticks: ticks, in: drawing)
            let after = removing(removed, from: drawing)
            environment.dissolveInk(drawing.strokes.filter { removed.contains($0.id) }, pageID)
            environment.applyDrawing(after, pageID)
            recordDrawingChange(pageID: pageID, before: drawing, after: after, name: "Uncheck")
            logger.info("Finger tap unticked the box at \(Self.describe(box.bounds), privacy: .public): removed \(removed.count) strokes")
            trace.log("uncheck", pageID: pageID, fields: ["box": Self.describe(box.bounds), "removed": "\(removed.count)"])
            environment.feedback()
            return true
        }
        return false
    }

    // The writing on a checkbox's line: ink right of the box whose middle sits level with it, word after word until a
    // gap wider than a few letters or the next box.
    private func checklistLine(beside box: InkGestureStrokeRecord, in drawing: PKDrawing) -> [PKStroke] {
        let band = box.bounds
        let height = max(band.height, 12)
        // Records only for ink that can pass the test below: right of the box, its points no further above or below
        // than a centered stroke 3.5 boxes tall reaches (render bounds hold the points, padded for safety).
        let rows = band.midY - height * 2.65 - 8
        let reachable = CGRect(x: band.maxX - 10, y: rows, width: .greatestFiniteMagnitude / 4, height: height * 5.3 + 16)
        let nearby = usesStrokeCaches ? drawing.strokes.filter { renderBounds(of: $0).intersects(reachable) } : drawing.strokes
        let candidates = nearby.compactMap { stroke -> (stroke: PKStroke, bounds: CGRect)? in
            guard stroke.id != box.id, !ShapeFill.isFill(stroke) else { return nil }
            let bounds = cachedRecord(stroke).bounds
            guard bounds.minX >= band.maxX - 2, abs(bounds.midY - band.midY) <= height * 0.9, bounds.height <= height * 3.5 else { return nil }
            return (stroke, bounds)
        }.sorted { $0.bounds.minX < $1.bounds.minX }
        var line: [PKStroke] = []
        var reach = band.maxX + max(band.width * 3, 60)
        for candidate in candidates {
            guard candidate.bounds.minX <= reach else { break }
            // The next box on the row ends this item's line. Held to the stricter 1.6: at a ticked box's 1.4, the
            // letters of "buy milk" counted as boxes and cut the strike short.
            if line.count > 0, InkShapeRecognizer.isCheckBox(cachedRecord(candidate.stroke), holding: [CGPoint(x: candidate.bounds.midX, y: candidate.bounds.midY)], scale: gestureScale, pathRatio: 1.6) { break }
            line.append(candidate.stroke)
            reach = max(reach, candidate.bounds.maxX + max(height * 2.5, 50))
        }
        return line
    }
}
