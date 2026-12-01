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
    // line by line while the gaps stay small. `bounds` is each stroke's render bounds, from a cache where there is one.
    nonisolated static func underlineNote(line: PKStroke, in page: PKDrawing,
                                          bounds: (PKStroke) -> CGRect = { $0.renderBounds }) -> UnderlineNote? {
        let points = line.points()
        guard let first = points.first, let last = points.last, points.count >= 2 else { return nil }
        let lineBounds = bounds(line)
        let width = abs(last.x - first.x)
        guard width >= 80, lineBounds.height <= max(16, width * 0.12), points.pathLength <= width * 1.25 else { return nil }
        let span = min(first.x, last.x)...max(first.x, last.x)

        // Measured once: the walk below reads every stroke's bounds several times.
        let others = page.strokes.filter { $0.id != line.id }.map { (stroke: $0, bounds: bounds($0)) }
        var block: [(stroke: PKStroke, bounds: CGRect)] = []
        var top = lineBounds.midY
        // Gaps between written lines stay under this; a bigger gap is a different paragraph, not the note.
        let lineGap: CGFloat = 60
        let candidates = others.filter { other in
            let b = other.bounds
            return b.maxY <= lineBounds.midY + 12 && b.maxX >= span.lowerBound - 20 && b.minX <= span.upperBound + 20 && b.height < 160
        }.sorted { $0.bounds.maxY > $1.bounds.maxY }
        for candidate in candidates {
            guard top - candidate.bounds.maxY <= lineGap else { break }
            block.append(candidate)
            top = min(top, candidate.bounds.minY)
        }
        guard block.count >= 3 else { return nil }
        // Grow the block sideways along its rows, so a line under a few words of a longer line doesn't count.
        var blockBounds = block.reduce(CGRect.null) { $0.union($1.bounds) }
        var inBlock = Set(block.map(\.stroke.id))
        var rest = others.filter { !inBlock.contains($0.stroke.id) && $0.bounds.maxY <= lineBounds.midY + 12 }
        var grew = true
        while grew {
            grew = false
            for other in rest {
                let b = other.bounds
                let sameRows = b.midY >= blockBounds.minY && b.midY <= blockBounds.maxY
                let near = b.minX <= blockBounds.maxX + lineGap && b.maxX >= blockBounds.minX - lineGap
                guard sameRows, near else { continue }
                block.append(other)
                inBlock.insert(other.stroke.id)
                blockBounds = blockBounds.union(b)
                grew = true
            }
            rest.removeAll { inBlock.contains($0.stroke.id) }
        }
        // The line runs under most of the block, so it's underlining it rather than a rule beside some words. No tighter:
        // in the 2026-11-30 logs a real, slanted note's line covered 0.73 of its block, as a heading's did beside its neighbor.
        let covered = min(blockBounds.maxX, span.upperBound) - max(blockBounds.minX, span.lowerBound)
        guard covered >= blockBounds.width * 0.7, width >= blockBounds.width * 0.6 else { return nil }
        return UnderlineNote(line: line, block: block.map(\.stroke), bounds: blockBounds.union(lineBounds))
    }

    // Notes are sentences about the app: three or more real words (labels like "op asset" don't count), and no "?", which
    // is a question written on the page.
    nonisolated static func readsAsNote(_ text: String) -> Bool {
        let words = text.split { !$0.isLetter }.filter { $0.count >= 3 }
        return words.count >= 3 && !text.contains("?")
    }

    // Checks the stroke just written; a note is logged with the recognizer's reading once that's back. Its strokes go
    // through the log's ledger, so ones already logged are named by id, and its picture is drawn on the log's queue.
    func captureUnderlineNote(_ commit: NotebookStrokeCommit) {
        guard EventLog.shared.isEnabled, commit.addedStrokes.count == 1, let line = commit.addedStrokes.first,
              let note = Self.underlineNote(line: line, in: commit.after, bounds: renderBounds(of:)) else { return }
        let id = UUID().uuidString
        let pageID = commit.pageID
        let blockIDs = Set(note.block.map(\.id))
        let recognizer = recognizer
        let drawing = commit.after
        logger.info("Underlined block at \(Self.describe(note.bounds), privacy: .public): \(note.block.count) strokes; reading it")
        Task {
            let text = await recognizer.recognizedText(drawing: drawing, strokeIDs: blockIDs) ?? ""
            guard Self.readsAsNote(text) else {
                logger.info("Underlined writing isn't a note, read as: \(text, privacy: .private)")
                return
            }
            environment.showStatus("Noted for review")
            EventLog.shared.record("note.underline") { ledger in
                // Drawn as on light paper, so white ink from dark mode doesn't vanish on the picture's clear background.
                let picture = PKDrawing(strokes: note.block + [note.line]).lightImage(from: note.bounds.insetBy(dx: -12, dy: -12), scale: 2)
                return [
                    "id": id, "page": pageID.uuidString, "text": text, "bounds": EventLog.rect(note.bounds),
                    "png": picture.pngData()?.base64EncodedString() ?? "", "strokes": ledger.encode(note.block), "line": ledger.encode(note.line),
                ]
            }
            EventLog.shared.flush()
        }
    }
}
