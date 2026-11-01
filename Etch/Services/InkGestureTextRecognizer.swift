import Foundation
import OSLog
import PencilKit

protocol InkGestureTextRecognizing: Sendable {
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String?
    // The top reading first. When `accepts` turns it down, the `vocabulary` words PencilKit also finds
    // covering the strokes follow, best matches only.
    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String]
}

extension InkGestureTextRecognizing {
    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String] {
        [await recognizedText(drawing: drawing, strokeIDs: strokeIDs)].compactMap { $0 }
    }
}

@available(iOS 27.0, *)
actor InkGestureTextRecognizer: InkGestureTextRecognizing {
    private let recognizer: PKStrokeRecognizer
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "text-recognizer")
    // A search match must cover this much of the circled ink, so a command word inside a longer note doesn't count.
    static let searchCoverage = 0.8

    init(preferredLanguages: [Locale.Language]? = nil) {
        recognizer = PKStrokeRecognizer(preferredLanguages: preferredLanguages)
    }

    // Recognizes only the strokes the loop selected so surrounding notes never leak into the command text.
    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        await read(Self.centerline(of: selected(drawing, strokeIDs)))
    }

    // PencilKit's search looks through its other readings, so a scrawled "teal" read as "tea" is still found.
    func readings(
        drawing: PKDrawing,
        strokeIDs: Set<UUID>,
        vocabulary: [String],
        accepts: @Sendable (String) -> Bool
    ) async -> [String] {
        let centerline = Self.centerline(of: selected(drawing, strokeIDs))
        let top = await read(centerline)
        if let top, accepts(top) { return [top] }
        let ids = Set(centerline.strokes.map(\.id))
        var best: [String] = []
        var bestCoverage = 0.0
        for word in vocabulary {
            guard !Task.isCancelled else { break }
            let coverage = await recognizer.coverage(of: word, strokeIDs: ids)
            guard coverage >= Self.searchCoverage else { continue }
            if coverage > bestCoverage {
                best = [word]
                bestCoverage = coverage
            } else if coverage == bestCoverage {
                best.append(word)
            }
        }
        logger.info("Top reading \(top ?? "<nil>", privacy: .public) is not usable; search found \(best, privacy: .public)")
        return [top ?? ""] + best
    }

    private func selected(_ drawing: PKDrawing, _ strokeIDs: Set<UUID>) -> [PKStroke] {
        drawing.strokes.filter { strokeIDs.contains($0.id) }
    }

    private func read(_ drawing: PKDrawing) async -> String? {
        await recognizer.updateDrawing(drawing)
        guard !Task.isCancelled else { return nil }
        return await recognizer.recognizedText()
    }

    static let centerlineWidth: CGFloat = 2.5

    // Each stroke redrawn as a thin, even black line through its middle, so wide highlighter or marker
    // letters read like pen. Only the parts left after partial erasing are kept.
    static func centerline(of strokes: [PKStroke]) -> PKDrawing {
        let ink = PKInk(.monoline, color: .black)
        let range = PKInk.InkType.monoline.validWidthRange
        let width = min(max(centerlineWidth, range.lowerBound), range.upperBound)
        var result: [PKStroke] = []
        for stroke in strokes {
            let ranges = stroke.maskedPathRanges.isEmpty && stroke.mask == nil
                ? [0...CGFloat(max(stroke.path.count - 1, 0))]
                : stroke.maskedPathRanges
            for visible in ranges {
                let points = stroke.path.interpolatedPoints(in: visible, by: .distance(2)).map { point in
                    PKStrokePoint(
                        location: point.location.applying(stroke.transform),
                        timeOffset: point.timeOffset,
                        size: CGSize(width: width, height: width),
                        opacity: 1,
                        force: 1,
                        azimuth: 0,
                        altitude: .pi / 2
                    )
                }
                guard !points.isEmpty else { continue }
                result.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate)))
            }
        }
        return PKDrawing(strokes: result)
    }
}

@available(iOS 27.0, *)
extension PKStrokeRecognizer {
    // Search results aren't Sendable, so they're reduced to a number here, on the recognizer's own actor.
    func coverage(of query: String, strokeIDs: Set<UUID>, fullWordsOnly: Bool = true) async -> Double {
        guard !strokeIDs.isEmpty else { return 0 }
        let results = await search(query, fullWordsOnly: fullWordsOnly)
        return results.map { Double($0.strokes.intersection(strokeIDs).count) / Double(strokeIDs.count) }.max() ?? 0
    }
}
