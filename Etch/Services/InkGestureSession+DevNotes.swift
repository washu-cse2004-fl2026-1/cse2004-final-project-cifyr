import OSLog
import PencilKit
import UIKit

// During the beta, writing underlined with one line across the whole block is a note to the developer about an issue
// ("math didn't solve", "had to circle twice"). It's captured in the event log, with what the recognizer read, a
// picture of the handwriting and every stroke, whatever the writer then does with it (asked for 2026-11-24). The page
// itself behaves as it always does.
extension InkGestureSession {
    struct UnderlineNote {
        let line: PKStroke
        let block: [PKStroke]
        let bounds: CGRect
    }

    // A flat, nearly straight line under a block of writing it spans: the block is the strokes just above it, walking up
    // line by line while the gaps stay small.
    nonisolated static func underlineNote(line: PKStroke, in page: PKDrawing) -> UnderlineNote? {
        let points = line.path.map { $0.location.applying(line.transform) }
        guard let first = points.first, let last = points.last, points.count >= 2 else { return nil }
        let bounds = line.renderBounds
        let width = abs(last.x - first.x)
        let length = zip(points, points.dropFirst()).reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        guard width >= 80, bounds.height <= max(16, width * 0.12), length <= width * 1.25 else { return nil }
        let span = min(first.x, last.x)...max(first.x, last.x)

        let others = page.strokes.filter { $0.id != line.id }
        var block: [PKStroke] = []
        var top = bounds.midY
        // Gaps between written lines stay under this; a bigger gap is a different paragraph, not the note.
        let lineGap: CGFloat = 60
        let candidates = others.filter { stroke in
            let b = stroke.renderBounds
            return b.maxY <= bounds.midY + 12 && b.maxX >= span.lowerBound - 20 && b.minX <= span.upperBound + 20 && b.height < 160
        }.sorted { $0.renderBounds.maxY > $1.renderBounds.maxY }
        for stroke in candidates {
            let b = stroke.renderBounds
            guard top - b.maxY <= lineGap else { break }
            block.append(stroke)
            top = min(top, b.minY)
        }
        guard block.count >= 3 else { return nil }
        // Grow the block sideways along its rows, so a line under a few words of a longer line doesn't count.
        var blockBounds = block.reduce(CGRect.null) { $0.union($1.renderBounds) }
        var rest = others.filter { stroke in !block.contains { $0.id == stroke.id } && stroke.renderBounds.maxY <= bounds.midY + 12 }
        var grew = true
        while grew {
            grew = false
            for stroke in rest {
                let b = stroke.renderBounds
                let sameRows = b.midY >= blockBounds.minY && b.midY <= blockBounds.maxY
                let near = b.minX <= blockBounds.maxX + lineGap && b.maxX >= blockBounds.minX - lineGap
                guard sameRows, near else { continue }
                block.append(stroke)
                blockBounds = blockBounds.union(b)
                grew = true
            }
            rest.removeAll { stroke in block.contains { $0.id == stroke.id } }
        }
        // The line runs under most of the block, so it's underlining it rather than a rule beside some words.
        let covered = min(blockBounds.maxX, span.upperBound) - max(blockBounds.minX, span.lowerBound)
        guard covered >= blockBounds.width * 0.7, width >= blockBounds.width * 0.6 else { return nil }
        return UnderlineNote(line: line, block: block, bounds: blockBounds.union(bounds))
    }

    // Checks the stroke just written; a note is logged with the recognizer's reading once that's back.
    func captureUnderlineNote(pageID: UUID, before: PKDrawing, after: PKDrawing) {
        guard EventLog.shared.isEnabled else { return }
        let had = Set(before.strokes.map(\.id))
        let added = after.strokes.filter { !had.contains($0.id) }
        guard added.count == 1, let line = added.first, let note = Self.underlineNote(line: line, in: after) else { return }
        let id = UUID().uuidString
        let area = note.bounds.insetBy(dx: -12, dy: -12)
        // Drawn as on light paper, so white ink from dark mode doesn't vanish on the picture's clear background.
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = PKDrawing(strokes: note.block + [note.line]).image(from: area, scale: 2)
        }
        let picture = image.pngData()?.base64EncodedString() ?? ""
        let blockIDs = Set(note.block.map(\.id))
        let strokes = note.block.map(EventLog.stroke)
        let lineStroke = EventLog.stroke(note.line)
        let recognizer = recognizer
        let drawing = after
        logger.info("Underlined note at \(Self.describe(note.bounds), privacy: .public): \(note.block.count) strokes; reading it")
        environment.showStatus("Noted for review")
        Task {
            let text = await recognizer.recognizedText(drawing: drawing, strokeIDs: blockIDs) ?? ""
            EventLog.shared.record("note.underline", [
                "id": id, "page": pageID.uuidString, "text": text, "bounds": EventLog.rect(note.bounds),
                "png": picture, "strokes": strokes, "line": lineStroke,
            ])
            EventLog.shared.flush()
        }
    }
}
