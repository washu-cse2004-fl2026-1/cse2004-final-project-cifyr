import Foundation
import PencilKit

@available(iOS 27.0, *)
actor InkGestureTextRecognizer {
    struct Result: Equatable, Sendable {
        let text: String
        let action: InkGestureSemanticAction?
        let generation: UInt64
    }

    private let recognizer: PKStrokeRecognizer
    private var generations = InkGestureRecognitionGeneration()

    init(preferredLanguages: [Locale.Language]? = nil) {
        recognizer = PKStrokeRecognizer(preferredLanguages: preferredLanguages)
    }

    func recognize(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>? = nil
    ) async -> Result? {
        let requestGeneration = generations.next()
        await recognizer.updateDrawing(drawing)
        guard !Task.isCancelled,
              generations.isCurrent(requestGeneration) else { return nil }
        guard let text = await recognizer.recognizedText(strokeIDs: strokeIDs),
              !Task.isCancelled,
              generations.isCurrent(requestGeneration) else { return nil }
        return Result(
            text: text,
            action: InkGestureSemanticParser.parse(text),
            generation: requestGeneration
        )
    }

    func invalidate() {
        generations.invalidate()
    }
}
