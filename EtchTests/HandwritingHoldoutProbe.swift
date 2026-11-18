import PencilKit
import Testing
@testable import Etch

// Hand-run only (ETCH_REAL_PAGES=<dir of .drawing files>): how much the learned hand looks like the writer. Every
// fourth page is held out; the hand learns from the rest, once from only as many lines as an iPad learns in a few days
// (ETCH_SMALL_LINES, default 46) and once from all of them. Each letter it writes is scored against the writer's own
// letters on the held-out pages, beside the stock letter and the spread between the writer's own letters.
@MainActor
struct HandwritingHoldoutProbe {
    struct Score {
        var learned: [CGFloat] = []
        var stock: [CGFloat] = []
        var own: [CGFloat] = []
        var fellBack: [Character] = []
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_REAL_PAGES"] != nil), .timeLimit(.minutes(60)))
    func learnedLettersAgainstHeldOutPages() throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: environment["ETCH_REAL_PAGES"]!)
        let smallLines = Int(environment["ETCH_SMALL_LINES"] ?? "") ?? 46
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "drawing" && !$0.path.contains("Versions") }
            .sorted { $0.path < $1.path }
        let pages = files.compactMap { file -> [HandwritingLine]? in
            guard let drawing = try? PKDrawing(data: Data(contentsOf: file)), !drawing.strokes.isEmpty else { return nil }
            return Self.lines(on: drawing)
        }
        let heldOut = pages.enumerated().filter { $0.offset % 4 == 3 }.flatMap(\.element)
        let training = pages.enumerated().filter { $0.offset % 4 != 3 }.flatMap(\.element)
        print("PROBE-HOLDOUT \(files.count) pages: \(training.count) lines to learn from, \(heldOut.count) held out")

        var truth = HandwritingProfile()
        var ownLetters: [Character: [[[CGPoint]]]] = [:]
        for line in heldOut {
            var single = HandwritingProfile()
            single.learn(line)
            truth.learn(line)
            for (key, samples) in single.glyphs {
                ownLetters[Character(key), default: []] += samples.map(\.strokes)
            }
        }
        let letters = ownLetters.filter { $0.key.isLetter && $0.value.count >= 2 }
        print("PROBE-HOLDOUT held-out letters: \(letters.keys.sorted().map { "\($0)\(letters[$0]!.count)" }.joined(separator: " "))")

        for (name, limit) in [("small", smallLines), ("all", Int.max)] {
            var profile = HandwritingProfile()
            for line in training where profile.linesLearned < limit { profile.learn(line) }
            guard let hand = HandwritingHand(profile) else { print("PROBE-HOLDOUT \(name): learned nothing"); continue }
            var score = Score()
            var rows: [String] = []
            for (character, samples) in letters.sorted(by: { $0.key < $1.key }) {
                guard let glyph = hand.glyph(for: character, occurrence: 0), let stock = HandwritingHand.stock(character) else { continue }
                if !glyph.learned { score.fellBack.append(character) }
                let truths = samples.map { Self.normalized(HandwritingHand.seated($0, character: character)) }
                let written = Self.normalized(glyph.strokes)
                let scale = HandwritingMath.stockScale(for: character, digitRatio: profile.currentDigitRatio)
                let stockShape = Self.normalized(stock.strokes.map { $0.map { CGPoint(x: $0.x * scale, y: $0.y * scale) } })
                let learned = Self.mean(truths.map { HandwritingMath.sampleDistance(written, $0) })
                let plain = Self.mean(truths.map { HandwritingMath.sampleDistance(stockShape, $0) })
                let own = Self.mean(truths.indices.flatMap { i in truths.indices.filter { $0 > i }.map { HandwritingMath.sampleDistance(truths[i], truths[$0]) } })
                score.learned.append(learned)
                score.stock.append(plain)
                score.own.append(own)
                rows.append("\(character)\(glyph.learned ? "" : "*") \(Self.f(learned))/\(Self.f(plain))/\(Self.f(own))")
            }
            // Why a letter is still written stock: its samples, which pass the trust filter, and the agreeing group.
            for character in (environment["ETCH_WHY_STOCK"] ?? "nHNz") {
                let samples = profile.samples(for: character)
                let kept = hand.trusted(samples, for: character, limit: nil)
                let seated = kept.map { HandwritingHand.seated($0.strokes, character: character) }
                let consensus = HandwritingBlend.consensus(seated)
                let stock = HandwritingHand.stock(character)?.strokes ?? []
                let toStock = consensus.flatMap { c in HandwritingBlend.matched(HandwritingBlend.resampled(stock), to: c.shape).map { HandwritingBlend.mismatch($0, c.shape) } }
                print("PROBE-WHY \(name) \(character): \(samples.count) samples with strokes \(samples.map(\.strokes.count)), \(kept.count) trusted \(kept.map(\.strokes.count)), consensus of \(consensus?.count ?? 0), stock strokes \(stock.count), consensus to stock \(toStock.map(Self.f) ?? "n/a")")
                if let out = environment["ETCH_WHY_OUT"] {
                    var strokes: [PKStroke] = []
                    for (index, sample) in samples.enumerated() {
                        for points in HandwritingHand.seated(sample.strokes, character: character) {
                            strokes.append(InkGestureSynthesizer.polyline(points.map { CGPoint(x: 40 + CGFloat(index) * 70 + $0.x * 30, y: 120 - $0.y * 30) }))
                        }
                    }
                    for points in stock { strokes.append(InkGestureSynthesizer.polyline(points.map { CGPoint(x: 40 + CGFloat(samples.count) * 70 + 20 + $0.x * 30, y: 120 - $0.y * 30) })) }
                    if let png = MathRegion.picture(of: strokes) { try? png.write(to: URL(fileURLWithPath: out).appending(path: "why-\(name)-\(character.isUppercase ? "upper" : "lower")-\(character).png")) }
                }
            }
            print("PROBE-HOLDOUT \(name): \(profile.linesLearned) lines, \(profile.sampleCount) samples of \(profile.glyphs.count) characters, slant \(Self.f(profile.currentSlant)) (held out \(Self.f(truth.currentSlant))), digit ratio \(Self.f(profile.currentDigitRatio)) (held out \(Self.f(truth.currentDigitRatio)))")
            print("PROBE-HOLDOUT \(name): mean distance to the writer's letters: written \(Self.f(Self.mean(score.learned))), stock \(Self.f(Self.mean(score.stock))), writer to writer \(Self.f(Self.mean(score.own))); closer than stock for \(zip(score.learned, score.stock).filter { $0 < $1 }.count) of \(score.learned.count); stock letters written for \(String(score.fellBack))")
            print("PROBE-HOLDOUT \(name) letters (written/stock/own, * = stock written): \(rows.joined(separator: "  "))")
        }
    }

    // Bands of the page, so Vision sees a few lines at a time, as the real-pages probe reads them.
    static func lines(on drawing: PKDrawing) -> [HandwritingLine] {
        var found: [HandwritingLine] = []
        var top = drawing.bounds.minY
        while top < drawing.bounds.maxY {
            let band = drawing.strokes.filter { $0.renderBounds.midY >= top && $0.renderBounds.midY < top + 240 }
            top += 240
            guard band.count >= 3, band.count <= 200 else { continue }
            found += HandwritingSegmenter.transcribe(band.map(HandwritingInk.init))
        }
        return found
    }

    // Left edge at 0, baseline where `seated` put it, as 32 points along the pen's path.
    static func normalized(_ strokes: [[CGPoint]]) -> [CGPoint] {
        let left = strokes.flatMap { $0 }.map(\.x).min() ?? 0
        return HandwritingMath.shapePoints(strokes.map { $0.map { CGPoint(x: $0.x - left, y: $0.y) } })
    }

    static func mean(_ values: [CGFloat]) -> CGFloat {
        let finite = values.filter(\.isFinite)
        return finite.isEmpty ? .nan : finite.reduce(0, +) / CGFloat(finite.count)
    }

    static func f(_ value: CGFloat) -> String { String(format: "%.3f", value) }
}
