import OSLog
import PencilKit

extension InkGestureSession {
    // Listens until a tap or the Pencil stops it. Each phrase is written as ink when the speaker pauses, continuing
    // the line and wrapping at the page's edge; what's still being heard shows faintly where it will go.
    func startDictation(pageID: UUID, at area: CGRect, xHeight: CGFloat, ink: PKInk, width: CGFloat) {
        stopDictation(reason: nil)
        guard let listener = environment.makeDictation() else {
            logger.notice("Dictation asked for, but this device can't listen")
            environment.showStatus("Dictation isn't available here")
            return
        }
        let page = environment.pageBounds(pageID) ?? environment.visibleRect(pageID)
        let margin = max(24, xHeight * 2)
        let right = page.map { $0.maxX - margin } ?? area.minX + 640
        let bottom = page.map { $0.maxY - margin } ?? area.maxY + 2000
        let cursor = HandwrittenText.Cursor(left: area.minX, x: area.minX, baseline: area.maxY, right: max(right, area.minX + xHeight * 8),
                                            bottom: bottom, xHeight: xHeight)
        logger.info("Dictation starts at \(Self.describe(area), privacy: .public), x-height \(xHeight), wrapping at \(cursor.right)")
        trace.log("dictate-start", pageID: pageID, fields: ["at": Self.describe(area)])
        dictation = DictationState(pageID: pageID, cursor: cursor)
        dictationListener = listener
        dictationInk = (ink, width)
        environment.showStatus("Listening · tap the page to stop")
        environment.feedback()
        Task { [weak self] in
            await listener.start { [weak self] event in self?.heard(event, from: listener) }
        }
    }

    func stopDictation(reason: String?) {
        guard let listener = dictationListener else { return }
        logger.info("Dictation stopping\(reason.map { ": \($0)" } ?? "", privacy: .public)")
        dictationListener = nil
        listener.stop()
        dictation = nil
        dictationInk = nil
        if let reason { environment.showStatus(reason) }
    }

    var isDictating: Bool { dictation != nil }

    private func heard(_ event: DictationEvent, from listener: DictationListening) {
        guard listener === dictationListener, var state = dictation else { return }
        switch event {
        case .partial(let text):
            state.ghost = HandwrittenText.paths(HandwrittenText.lay(text, from: state.cursor, hand: environment.handwriting?.hand))
            dictation = state
        case .phrase(let text):
            write(phrase: text, state: state)
        case .stopped(let reason):
            dictationListener = nil
            dictation = nil
            dictationInk = nil
            if let reason { environment.showStatus(reason) }
        }
    }

    private func write(phrase: String, state: DictationState) {
        guard environment.isLoaded(state.pageID), let style = dictationInk else {
            stopDictation(reason: "The page changed")
            return
        }
        let hand = environment.handwriting?.hand
        let laid = HandwrittenText.lay(phrase, from: state.cursor, hand: hand)
        let strokes = HandwrittenText.strokes(laid, ink: style.ink, width: style.width, hand: hand)
        let drawing = environment.drawing(state.pageID)
        let updated = PKDrawing(strokes: drawing.strokes + strokes)
        environment.applyDrawing(updated, state.pageID)
        recordDrawingChange(pageID: state.pageID, before: drawing, after: updated, name: "Dictate")
        logger.info("Dictated \(phrase.split(separator: " ").count) words as \(strokes.count) strokes")
        var next = state
        next.cursor = laid.cursor
        next.ghost = []
        dictation = next
        if !laid.leftOver.isEmpty { stopDictation(reason: "Reached the bottom of the page") }
    }
}
