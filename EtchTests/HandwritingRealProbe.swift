import Foundation
import PencilKit
import Testing
import UIKit
@testable import Etch

// Hand-run only (ETCH_REAL_PAGES=<dir of .drawing files>): learns the writer's hand from their real pages through
// Vision, as observation would over time, and renders answers in it next to their own writing.
@MainActor
struct HandwritingRealProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_REAL_PAGES"] != nil), .timeLimit(.minutes(20)))
    func learnFromRealPages() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: environment["ETCH_REAL_PAGES"]!)
        let out = URL(fileURLWithPath: environment["ETCH_REAL_OUT"] ?? NSTemporaryDirectory())
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "drawing" && !$0.path.contains("Versions") }
        var lines = 0, sample: [PKStroke] = []
        for file in files {
            guard let drawing = try? PKDrawing(data: Data(contentsOf: file)), !drawing.strokes.isEmpty else { continue }
            // Bands of the page, so Vision sees a few lines at a time.
            let bounds = drawing.bounds
            var top = bounds.minY
            while top < bounds.maxY {
                let band = drawing.strokes.filter { $0.renderBounds.midY >= top && $0.renderBounds.midY < top + 240 }
                top += 240
                guard band.count >= 3, band.count <= 200 else { continue }
                let found = HandwritingSegmenter.transcribe(band.map(HandwritingInk.init))
                lines += found.count
                store.learn(found)
                if sample.isEmpty, !found.isEmpty { sample = band }
            }
        }
        let profile = store.profile
        print("PROBE learned from \(lines) lines in \(files.count) pages: \(profile.glyphCount) characters, \(profile.sampleCount) samples")
        print("PROBE characters: \(String(profile.glyphs.keys.sorted().joined()))")
        let hand = store.hand
        try? JSONEncoder().encode(profile).write(to: out.appending(path: "profile.json"))
        if let hand {
            for character in "nyk" {
                let kept = hand.trusted(profile.samples(for: character), for: character, limit: nil)
                let seated = kept.map { HandwritingHand.seated($0.strokes, character: character) }
                let consensus = HandwritingBlend.consensus(seated)
                let stock = HandwritingHand.stock(character)?.strokes
                let toStock = consensus.flatMap { c in stock.flatMap { s in HandwritingBlend.matched(HandwritingBlend.resampled(s), to: c.shape).map { HandwritingBlend.mismatch($0, c.shape) } } }
                print("PROBE-BLEND \(character): \(kept.count) kept, strokes \(kept.map(\.strokes.count)), consensus of \(consensus?.count ?? 0), stock strokes \(stock?.count ?? 0), mismatch to stock \(toStock.map { String(format: "%.2f", $0) } ?? "n/a")")
            }
            for character in "fCixtohrbnwqeku" {
                let samples = profile.samples(for: character)
                let kept = hand.trusted(samples, for: character)
                let stock = HandwritingHand.stock(character).map { HandwritingMath.shapePoints($0.strokes) } ?? []
                let toStock = samples.map { String(format: "%.2f", HandwritingMath.sampleDistance(HandwritingMath.shapePoints($0.strokes), stock)) }
                let shapes = samples.map { HandwritingMath.shapePoints($0.strokes) }
                let typicality = shapes.indices.map { i in HandwritingMath.median(shapes.indices.filter { $0 != i }.map { HandwritingMath.sampleDistance(shapes[i], shapes[$0]) }) ?? 0 }
                let keptIndexes = kept.compactMap { k in samples.firstIndex(of: k) }
                print("PROBE \(character): \(samples.count) samples, kept \(keptIndexes); typicality \(typicality.map { String(format: "%.2f", $0) }.joined(separator: " ")); to stock \(toStock.joined(separator: " "))")
            }
        }
        func picture(_ strokes: [PKStroke], _ name: String) {
            if let png = MathRegion.picture(of: strokes) { try? png.write(to: out.appending(path: name)) }
        }
        picture(sample, "real-writing.png")
        for character in "tohrny" {
            var strokes: [PKStroke] = []
            for (index, glyph) in profile.samples(for: character).enumerated() {
                let ink = PKInk(.pen, color: .black)
                for points in glyph.strokes {
                    let mapped = points.map { CGPoint(x: 40 + CGFloat(index) * 60 + $0.x * 24, y: 100 - $0.y * 24) }
                    strokes.append(InkGestureSynthesizer.polyline(mapped))
                }
                _ = ink
            }
            picture(strokes, "samples-\(character).png")
        }
        let ink = PKInk(.pen, color: .black)
        for (name, lines) in [("answer-integral", ["x^3/3 + C"]), ("answer-number", ["486"]), ("answer-solve", ["2, y = -3"]), ("answer-words", ["the quick brown fox"])] {
            picture(MathAnswerWriter.strokes(lines: lines, origin: CGPoint(x: 40, y: 80), xHeight: 18, ink: ink, width: 3), "\(name)-stock.png")
            picture(MathAnswerWriter.strokes(lines: lines, origin: CGPoint(x: 40, y: 80), xHeight: 18, ink: ink, width: 3, hand: hand), "\(name)-learned.png")
        }
    }
}
