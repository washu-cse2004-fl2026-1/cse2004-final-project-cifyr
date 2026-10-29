import Foundation
import PencilKit

protocol InkGestureTextRecognizing: Sendable {
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String?
}

@available(iOS 27.0, *)
actor InkGestureTextRecognizer: InkGestureTextRecognizing {
    private let recognizer: PKStrokeRecognizer

    init(preferredLanguages: [Locale.Language]? = nil) {
        recognizer = PKStrokeRecognizer(preferredLanguages: preferredLanguages)
    }

    // Recognizes only the strokes the loop selected so surrounding notes never leak into the command text.
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        let subset = PKDrawing(strokes: drawing.strokes.filter { strokeIDs.contains($0.id) })
        await recognizer.updateDrawing(subset)
        guard !Task.isCancelled else { return nil }
        return await recognizer.recognizedText()
    }
}
