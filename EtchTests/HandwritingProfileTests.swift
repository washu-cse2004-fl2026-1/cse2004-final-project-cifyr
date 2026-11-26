import PencilKit
import Testing
import UIKit
@testable import Etch

// A made-up writer whose hand is far from the stock one: a strong lean, taller and rounder digits, a 2 with a loop at
// its foot, a crossed 7 with a curved stem, and a 1 with a flag and a base.
enum SyntheticHand {
    static let xHeight: CGFloat = 24
    static let slant: CGFloat = 0.38
    static let digitScale: CGFloat = 1.15
    // The writer's digits stand 1.4 * 1.15 x-heights; answers are sized from them the way the "=" flow sizes them.
    static var answerXHeight: CGFloat { xHeight * digitScale }

    static func glyph(_ character: Character) -> (strokes: [[CGPoint]], advance: CGFloat)? {
        var strokes: [[CGPoint]]
        switch character {
        case "2":
            strokes = [arc(0.45, 1.0, 0.42, 0.4, 160, -10) + [p(0.55, 0.6), p(0.14, 0.14)]
                + arc(0.25, 0.14, 0.11, 0.11, 180, 540) + [p(0.95, 0.04)]]
        case "7":
            strokes = [[p(-0.02, 1.2), p(0.06, 1.4), p(0.9, 1.42)] + bezier(p(0.9, 1.42), p(0.42, 0.85), p(0.36, 0)),
                       [p(0.3, 0.72), p(0.85, 0.72)]]
        case "1":
            strokes = [[p(0.05, 1.12), p(0.4, 1.4), p(0.4, 0)], [p(0.1, 0.0), p(0.7, 0.0)]]
        case "4":
            strokes = [[p(0.55, 1.4), p(0.02, 0.5), p(0.9, 0.5)], [p(0.68, 0.95), p(0.68, 0)]]
        default:
            guard let stock = InkGestureSynthesizer.glyphStrokes(character) else { return nil }
            strokes = stock
            // Rounder: the bowls of these digits are drawn much wider than the stock ones.
            if "03689".contains(character) { strokes = strokes.map { $0.map { p($0.x * 1.4, $0.y) } } }
        }
        if character.isNumber { strokes = strokes.map { $0.map { p($0.x * digitScale, $0.y * digitScale) } } }
        let maxX = strokes.flatMap { $0 }.map(\.x).max() ?? 0
        return (strokes, maxX + 0.12)
    }

    static func write(_ text: String, origin: CGPoint, seed: UInt64, start: Date = Date(timeIntervalSinceReferenceDate: 1000)) -> [PKStroke] {
        var marks: [InkGestureSynthesizer.Mark] = []
        var cursor: CGFloat = 0
        for character in text {
            guard let glyph = glyph(character) else {
                cursor += 1.1
                continue
            }
            marks.append(InkGestureSynthesizer.Mark(strokes: glyph.strokes, x: cursor))
            cursor += glyph.advance + 0.42
        }
        let style = InkGestureSynthesizer.Style(xHeight: xHeight, slant: slant, jitter: 0.03, letterSpacing: 0.42, pointsPerSecond: 600, seed: seed)
        return InkGestureSynthesizer.strokes(for: marks, origin: origin, style: style, seed: seed, ink: PKInk(.pen, color: .black), width: 2.5, start: start)
    }

    static let lessons = ["2147", "7 + 2 = 9", "x+7=12", "4862", "3x+27", "2706", "68+4", "x2 = 17", "9036", "x = 72", "8 + 4 = 12", "5x+3"]

    static func taughtProfile() -> HandwritingProfile {
        var profile = HandwritingProfile()
        for (index, text) in lessons.enumerated() {
            let strokes = write(text, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: UInt64(index + 1))
            guard let line = HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .explicit) else {
                Issue.record("\(text) didn't segment into one mark per character")
                continue
            }
            profile.learn(line, now: Date(timeIntervalSinceReferenceDate: 2000))
        }
        return profile
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    private static func arc(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ from: CGFloat, _ to: CGFloat) -> [CGPoint] {
        let steps = max(6, Int(abs(to - from) / 12))
        return (0...steps).map { index in
            let radians = (from + (to - from) * CGFloat(index) / CGFloat(steps)) * .pi / 180
            return p(cx + cos(radians) * rx, cy + sin(radians) * ry)
        }
    }

    private static func bezier(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) -> [CGPoint] {
        (1...8).map { step in
            let t = CGFloat(step) / 8
            let u = 1 - t
            return p(u * u * a.x + 2 * u * t * c.x + t * t * b.x, u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
    }
}

// Shape distance between two characters: symmetric chamfer (mean nearest-point distance both ways) between their ink
// resampled evenly, each centred on its own centroid, in units of the x-height. Stroke order and direction don't
// count; size, lean and form do.
enum ShapeDistance {
    static func points(_ inks: [HandwritingInk], count: Int = 64) -> [CGPoint] {
        let total = inks.reduce(0) { $0 + max($1.points.pathLength, 0.01) }
        let sampled = inks.flatMap { ink in
            ink.points.resampled(count: max(2, Int((CGFloat(count) * max(ink.points.pathLength, 0.01) / total).rounded())))
        }
        let centre = CGPoint(x: sampled.map(\.x).reduce(0, +) / CGFloat(sampled.count), y: sampled.map(\.y).reduce(0, +) / CGFloat(sampled.count))
        return sampled.map { CGPoint(x: $0.x - centre.x, y: $0.y - centre.y) }
    }

    static func chamfer(_ a: [HandwritingInk], _ b: [HandwritingInk], unit: CGFloat) -> CGFloat {
        let pa = points(a), pb = points(b)
        func oneWay(_ from: [CGPoint], _ to: [CGPoint]) -> CGFloat {
            from.reduce(0) { sum, point in sum + (to.map { point.distance(to: $0) }.min() ?? 0) } / CGFloat(from.count)
        }
        return (oneWay(pa, pb) + oneWay(pb, pa)) / 2 / unit
    }

    // Splits written ink into characters the way the segmenter does.
    static func characters(_ strokes: [PKStroke]) -> [[HandwritingInk]] {
        let inks = strokes.map(HandwritingInk.init)
        return HandwritingSegmenter.marks(inks).map { $0.map { inks[$0] } }
    }
}

struct HandwritingProfileTests {
    private let origin = CGPoint(x: 60, y: 120)

    @Test func everyLessonSegmentsAndTeachesTheHandItsStyle() throws {
        let profile = SyntheticHand.taughtProfile()
        #expect(profile.linesLearned == SyntheticHand.lessons.count)
        #expect(abs(profile.currentSlant - SyntheticHand.slant) < 0.08, "slant \(profile.currentSlant)")
        let ratio = HandwritingProfile.stockDigitRatio * SyntheticHand.digitScale
        #expect(abs(profile.currentDigitRatio - ratio) < 0.15, "digit ratio \(profile.currentDigitRatio) vs \(ratio)")
        let spacing = try #require(profile.letterSpacing?.value)
        #expect(spacing > HandwritingProfile.stockLetterSpacing, "the writer spaces letters wider: \(spacing)")
        let wordSpace = try #require(profile.wordSpace?.value)
        #expect(wordSpace > 0.5, "word space \(wordSpace)")
        #expect(profile.speed != nil && profile.strokeWidth != nil && profile.force != nil)
        for character in "0123456789x+=" {
            #expect(!profile.samples(for: character).isEmpty, "learned \(character)")
        }
        #expect(profile.samples(for: "2").count <= HandwritingProfile.samplesPerCharacter)
    }

    // On the writer's pages, Vision filed m's and humps under "n", and dropping the oldest sample let each stray push
    // out a real n. A full list now drops the sample least like the rest, and never a certain one while a read one is left.
    // Found in review: a line with more letter gaps than the memory moved the measure past its sample, below zero.
    @Test func aHeavySampleNeverOvershootsIt() {
        let settled = HandwritingProfile.Measure(value: 0.28, weight: HandwritingProfile.Measure.memory)
        let heavy = HandwritingProfile.Measure.blend(settled, 0.02, weight: 60)
        #expect(abs(heavy.value - 0.02) < 1e-12)
        let light = HandwritingProfile.Measure.blend(settled, 0.02, weight: 3)
        #expect(light.value > 0.02 && light.value < 0.28)
    }

    @Test func aFullListDropsTheStrayNotTheOldest() {
        func arch(_ lean: CGFloat) -> [[CGPoint]] {
            [[CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0.9), CGPoint(x: 0.3 + lean, y: 1.05), CGPoint(x: 0.6, y: 0.9), CGPoint(x: 0.6, y: 0)]]
        }
        let humps: [[CGPoint]] = [[CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0.9), CGPoint(x: 0.3, y: 1), CGPoint(x: 0.5, y: 0.2),
                                    CGPoint(x: 0.7, y: 1), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 1.1, y: 0)]]
        let date = Date(timeIntervalSinceReferenceDate: 0)
        var list = [HandwritingProfile.GlyphSample(strokes: humps, advance: 1.2, learnedAt: date, source: .transcription)]
        for index in 0..<HandwritingProfile.samplesPerCharacter {
            list.append(.init(strokes: arch(CGFloat(index % 4) * 0.02), advance: 0.7, learnedAt: date, source: .transcription))
        }
        #expect(HandwritingProfile.leastTypical(in: list) == 0, "the m-like humps go, though they're the oldest only by chance")
        list.swapAt(0, 9)
        #expect(HandwritingProfile.leastTypical(in: list) == 9)
        var certain = list.map { HandwritingProfile.GlyphSample(strokes: $0.strokes, advance: $0.advance, learnedAt: date, source: .lesson) }
        certain[3] = .init(strokes: arch(0), advance: 0.7, learnedAt: date, source: .transcription)
        #expect(HandwritingProfile.leastTypical(in: certain) == 3, "a read sample goes before any certain one")
    }

    @Test func learnedOutputIsMuchCloserToTheWritersHand() throws {
        let hand = try #require(HandwritingHand(SyntheticHand.taughtProfile()))
        let xHeight = SyntheticHand.answerXHeight
        for text in ["2724", "486", "1907"] {
            // A fresh sample of the writer's hand, not one of the lessons.
            let writer = ShapeDistance.characters(SyntheticHand.write(text, origin: origin, seed: 99))
            let stock = ShapeDistance.characters(MathAnswerWriter.strokes(lines: [text], origin: origin, xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3))
            let learned = ShapeDistance.characters(MathAnswerWriter.strokes(lines: [text], origin: origin, xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3, hand: hand))
            try #require(writer.count == text.count && stock.count == text.count && learned.count == text.count, "\(text): \(writer.count) \(stock.count) \(learned.count)")
            var stockTotal: CGFloat = 0, learnedTotal: CGFloat = 0
            for index in writer.indices {
                let s = ShapeDistance.chamfer(stock[index], writer[index], unit: SyntheticHand.xHeight)
                let l = ShapeDistance.chamfer(learned[index], writer[index], unit: SyntheticHand.xHeight)
                stockTotal += s
                learnedTotal += l
                #expect(l < s, "\(Array(text)[index]) in \(text): learned \(l) vs stock \(s)")
            }
            #expect(learnedTotal < stockTotal * 0.5, "\(text): learned \(learnedTotal) vs stock \(stockTotal)")
        }
    }

    // Each learned digit must still look most like the digit it stands for, not like another of the writer's digits.
    @Test func learnedDigitsStayLegible() throws {
        let hand = try #require(HandwritingHand(SyntheticHand.taughtProfile()))
        let digits = "0123456789"
        let reference = ShapeDistance.characters(SyntheticHand.write(digits, origin: origin, seed: 123))
        let learned = ShapeDistance.characters(MathAnswerWriter.strokes(lines: [digits], origin: origin, xHeight: SyntheticHand.answerXHeight, ink: PKInk(.pen, color: .black), width: 3, hand: hand))
        try #require(reference.count == 10 && learned.count == 10, "\(reference.count) \(learned.count)")
        for (index, character) in digits.enumerated() {
            let distances = reference.map { ShapeDistance.chamfer(learned[index], $0, unit: SyntheticHand.xHeight) }
            let nearest = distances.indices.min { distances[$0] < distances[$1] }
            #expect(nearest == index, "learned \(character) looks most like \(nearest.map { Array(digits)[$0] } ?? "?"): \(distances)")
        }
    }

    @Test func unlearnedCharactersLeanLikeTheWriter() throws {
        let hand = try #require(HandwritingHand(SyntheticHand.taughtProfile()))
        #expect(hand.profile.samples(for: "H").isEmpty)
        func lean(_ strokes: [PKStroke]) -> CGFloat {
            let unit = SyntheticHand.answerXHeight
            return HandwritingMath.slantEstimate(strokes.map { $0.path.map { CGPoint(x: $0.location.x / unit, y: -$0.location.y / unit) } }).mean
        }
        let stock = lean(MathAnswerWriter.strokes(lines: ["H"], origin: origin, xHeight: SyntheticHand.answerXHeight, ink: PKInk(.pen, color: .black), width: 3))
        let learned = lean(MathAnswerWriter.strokes(lines: ["H"], origin: origin, xHeight: SyntheticHand.answerXHeight, ink: PKInk(.pen, color: .black), width: 3, hand: hand))
        #expect(abs(learned - SyntheticHand.slant) < 0.08 && abs(stock - HandwritingProfile.stockSlant) < 0.05, "stock \(stock), learned \(learned)")
    }

    @Test func cachedGlyphsMatchOnesWorkedOutFresh() throws {
        let profile = SyntheticHand.taughtProfile()
        let hand = try #require(HandwritingHand(profile))
        for character in "0123456789x+=H" {
            for occurrence in 0..<3 {
                let first = hand.glyph(for: character, occurrence: occurrence)
                let cached = hand.glyph(for: character, occurrence: occurrence)
                // A hand with its own empty cache works every shape out again.
                let fresh = HandwritingHand(profile)?.glyph(for: character, occurrence: occurrence)
                #expect(first == fresh && cached == fresh, "\(character) #\(occurrence)")
            }
        }
    }

    @Test func aStoresCachedShapesFollowWhatItLearns() throws {
        let store = HandwritingStore(url: nil)
        let first = SyntheticHand.write("2147", origin: origin, seed: 3)
        store.learn([try #require(HandwritingSegmenter.align(first.map(HandwritingInk.init), text: "2147", source: .explicit))])
        let before = try #require(store.hand?.glyph(for: "2", occurrence: 0))
        #expect(store.hand?.glyph(for: "2", occurrence: 0) == before)
        for seed in 4...6 {
            let more = SyntheticHand.write("2706", origin: origin, seed: UInt64(seed))
            store.learn([try #require(HandwritingSegmenter.align(more.map(HandwritingInk.init), text: "2706", source: .explicit))])
        }
        let after = store.hand?.glyph(for: "2", occurrence: 0)
        #expect(after == HandwritingHand(store.profile)?.glyph(for: "2", occurrence: 0))
        #expect(after != before, "new samples of 2 change its shape")
    }

    @Test func anEmptyProfileWritesTheStockHandExactly() {
        #expect(HandwritingHand(HandwritingProfile()) == nil)
        #expect(HandwritingStore(url: nil).hand == nil)
        let lines = ["x^3/3 + C", "[19 22]", "[43 50]"]
        let plain = MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: 22, ink: PKInk(.pen, color: .black), width: 3)
        let viaStore = MathAnswerWriter.strokes(lines: lines, origin: origin, xHeight: 22, ink: PKInk(.pen, color: .black), width: 3, hand: HandwritingStore(url: nil).hand)
        #expect(plain.map { $0.path.map(\.location) } == viaStore.map { $0.path.map(\.location) })
    }

    @Test func handwritingUsesTheLearnedHand() throws {
        let hand = try #require(HandwritingHand(SyntheticHand.taughtProfile()))
        let style = InkGestureSynthesizer.Style(xHeight: SyntheticHand.answerXHeight)
        let stock = InkGestureSynthesizer.handwriting("27", origin: origin, style: style)
        let learned = InkGestureSynthesizer.handwriting("27", origin: origin, style: style, hand: hand)
        #expect(stock.count == 2, "stock 2 and 7 are one stroke each")
        #expect(learned.count == 3, "the writer's looped 2 is one stroke and the crossed 7 two: \(learned.count)")
    }

    @Test func linesThatDontMatchTheirTextTeachNothing() {
        let strokes = SyntheticHand.write("2147", origin: origin, seed: 5)
        #expect(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: "214", source: .explicit) == nil)
        #expect(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: "21477", source: .explicit) == nil)
        let line = HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: "21*47", source: .explicit)
        #expect(line?.text == "2147", "a reader's * isn't written, so it's dropped")
    }

    @Test func aMislabeledLetterIsRejected() throws {
        // "7" written where the label says "-": a flat mark can't be 1.6 units tall.
        let strokes = SyntheticHand.write("2747", origin: origin, seed: 6)
        let line = try #require(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: "2-47", source: .explicit))
        var profile = HandwritingProfile()
        let report = profile.learn(line)
        #expect(!report.learned.contains("-"))
        #expect(report.learned.count == 3, "\(report)")
    }

    // MARK: Persistence

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("EtchHandwriting-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("profile.json")
    }

    @Test func theProfileSurvivesARelaunch() throws {
        let url = temporaryURL()
        let store = HandwritingStore(url: url)
        for (index, text) in SyntheticHand.lessons.enumerated() {
            let strokes = SyntheticHand.write(text, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: UInt64(index + 1))
            let line = try #require(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .verifiedMath))
            store.learn([line])
        }
        let saved = store.profile
        let reloaded = HandwritingStore(url: url).profile
        #expect(reloaded.version == HandwritingProfile.currentVersion)
        #expect(Set(reloaded.glyphs.keys) == Set(saved.glyphs.keys))
        #expect(reloaded.slant == saved.slant && reloaded.letterSpacing == saved.letterSpacing && reloaded.linesLearned == saved.linesLearned)
        for (key, samples) in saved.glyphs {
            let other = try #require(reloaded.glyphs[key])
            #expect(other.count == samples.count)
            for (a, b) in zip(samples, other) {
                #expect(a.source == b.source && a.learnedAt == b.learnedAt)
                let pa = a.strokes.flatMap { $0 }, pb = b.strokes.flatMap { $0 }
                #expect(pa.count == pb.count && zip(pa, pb).allSatisfy { $0.distance(to: $1) < 0.002 }, "points of \(key) round to thousandths")
            }
        }
        let bytes = try Data(contentsOf: url).count
        #expect(bytes < 200_000, "a profile of \(saved.sampleCount) samples is \(bytes) bytes")
    }

    @Test func profilesStayBounded() throws {
        var profile = HandwritingProfile()
        for round in 0..<6 {
            for (index, text) in SyntheticHand.lessons.enumerated() {
                let strokes = SyntheticHand.write(text, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: UInt64(round * 100 + index))
                if let line = HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .explicit) { profile.learn(line) }
            }
        }
        #expect(profile.glyphs.values.allSatisfy { $0.count <= HandwritingProfile.samplesPerCharacter })
        #expect(profile.glyphs.values.flatMap { $0 }.allSatisfy { sample in
            sample.strokes.count <= HandwritingProfile.strokesPerSample && sample.strokes.allSatisfy { $0.count <= HandwritingProfile.pointsPerStroke }
        })
        #expect(try JSONEncoder().encode(profile).count < 300_000)
    }

    @Test func resetForgetsTheHand() throws {
        let url = temporaryURL()
        let store = HandwritingStore(url: url)
        let strokes = SyntheticHand.write("2147", origin: origin, seed: 3)
        store.learn([try #require(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: "2147", source: .explicit))])
        #expect(store.hand != nil)
        store.reset()
        #expect(store.hand == nil)
        #expect(HandwritingStore(url: url).hand == nil, "the reset is saved")
    }

    @Test func anUnreadableOrNewerFileIsSetAsideNotLost() throws {
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(HandwritingStore(url: url).profile.isEmpty)
        var newer = HandwritingProfile()
        newer.version = HandwritingProfile.currentVersion + 1
        newer.slant = .init(value: 0.3, weight: 1)
        try JSONEncoder().encode(newer).write(to: url)
        #expect(HandwritingStore(url: url).profile.isEmpty)
        let kept = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(kept.contains { $0.contains("unreadable") } && kept.contains { $0.contains("v\(HandwritingProfile.currentVersion + 1)") }, "\(kept)")
    }
}

// Real iPad strokes, segmented with labels and by Vision.
struct HandwritingFixtureTests {
    private final class FixtureMarker {}

    private func strokes(_ name: String) throws -> [PKStroke] {
        let url = try #require(Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: "drawing"))
        return try PKDrawing(data: Data(contentsOf: url)).strokes
    }

    // "pen" written on the iPad Air: the p's tail must land below the baseline, the e and n on it.
    @Test func realPenSegmentsWithItsLabel() throws {
        let all = try strokes("ipad-air-controls")
        let pen = all.filter { $0.renderBounds.minX > 450 && $0.renderBounds.maxX < 525 && $0.renderBounds.minY > 425 && $0.renderBounds.maxY < 485 }
        try #require(pen.count == 3, "\(pen.map(\.renderBounds))")
        let line = try #require(HandwritingSegmenter.align(pen.map(HandwritingInk.init), text: "pen", source: .explicit))
        #expect(line.text == "pen")
        var profile = HandwritingProfile()
        let report = profile.learn(line)
        #expect(report.learned == ["p", "e", "n"], "\(report)")
        let p = try #require(profile.samples(for: "p").first?.strokes.flatMap { $0 })
        let e = try #require(profile.samples(for: "e").first?.strokes.flatMap { $0 })
        #expect((p.map(\.y).min() ?? 0) < -0.4, "the p's tail hangs below the line")
        #expect(abs(e.map(\.y).min() ?? 1) < 0.25, "the e sits on it")
    }

    // The "14" of the integral fixture: the 4 is two strokes and must stay one character.
    @Test func realDigitsSegmentWithTheirLabel() throws {
        let all = try strokes("ipad-integral-limits").sorted { $0.path.creationDate < $1.path.creationDate }
        let fourteen = all.filter { $0.renderBounds.minX > 524 && $0.renderBounds.maxX < 572 && $0.renderBounds.minY > 1515 }
        try #require(fourteen.count == 3, "\(fourteen.map(\.renderBounds))")
        let line = try #require(HandwritingSegmenter.align(fourteen.map(HandwritingInk.init), text: "14", source: .verifiedMath))
        #expect(line.letters.map(\.inks.count) == [1, 2])
        var profile = HandwritingProfile()
        #expect(profile.learn(line).learned == ["1", "4"])
        let one = try #require(profile.samples(for: "1").first?.strokes.flatMap { $0 })
        #expect(abs((one.map(\.y).max() ?? 0) - 1.4) < 0.2, "digits are 1.4 units tall in the writer's units")
    }

    // Plain writing, read by Vision once the writer pauses, teaches the hand without any label.
    @Test func pausedWritingIsReadAndLearned() async throws {
        let all = try strokes("ipad-air-controls")
        let line = all.filter { $0.renderBounds.maxY < 165 && $0.renderBounds.minX > 120 && $0.renderBounds.maxX < 410 }
        let loop = InkGestureSynthesizer.loop(around: CGRect(x: 120, y: 110, width: 280, height: 50))
        let store = HandwritingStore(url: nil, observeIdle: .milliseconds(50))
        store.observe(line + [loop], pageID: UUID())
        // Vision can take a minute or more on a busy simulator (50-100 s seen); the wait ends as soon as it's done.
        for _ in 0..<4500 where store.profile.sampleCount == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.profile.sampleCount > 0, "Vision's confident reading of the line taught the hand")
        #expect(HandwritingObserver.writing(in: (line + [loop]).map(HandwritingInk.init)).count == line.count, "the loop isn't writing")
    }

    @Test func visionReadsAndSegmentsRealWriting() throws {
        let all = try strokes("ipad-air-controls")
        let pen = all.filter { $0.renderBounds.minX > 450 && $0.renderBounds.maxX < 525 && $0.renderBounds.minY > 425 && $0.renderBounds.maxY < 485 }
        let lines = HandwritingSegmenter.transcribe(pen.map(HandwritingInk.init), minimumConfidence: 0.3)
        print("HANDWRITING-VISION pen -> \(lines.map(\.text))")
        let firstLine = all.filter { $0.renderBounds.maxY < 165 && $0.renderBounds.minX > 120 && $0.renderBounds.maxX < 410 }
        let read = HandwritingSegmenter.transcribe(firstLine.map(HandwritingInk.init), minimumConfidence: 0.3)
        print("HANDWRITING-VISION first line -> \(read.map(\.text))")
        for line in lines + read {
            #expect(line.letters.allSatisfy { !$0.inks.isEmpty })
        }
    }
}

@MainActor
struct HandwritingSessionTests {
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aConfirmedSumTeachesTheHandItsDigits() async throws {
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(10)))
        harness.session.environment.handwriting = store
        let written = SyntheticHand.write("12+7=", origin: CGPoint(x: 100, y: 300), seed: 4)
        harness.pencil(written)
        await harness.askForAnswer()
        guard case .writeAnswer(let answer, _, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("no answer offered: \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        #expect(answer == ["19"])
        #expect(store.hand == nil, "nothing is learned before the writer confirms the reading")
        await harness.tapProposal()
        await waitUntil { store.profile.sampleCount > 0 }
        for character in "12+7" {
            #expect(!store.profile.samples(for: character).isEmpty, "learned \(character)")
        }
    }

    @Test func aDismissedSumTeachesNothing() async throws {
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(10)))
        harness.session.environment.handwriting = store
        harness.pencil(SyntheticHand.write("12+7=", origin: CGPoint(x: 100, y: 300), seed: 4))
        await waitUntil { harness.session.proposal != nil }
        harness.session.dismissProposal(reason: "test")
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.profile.isEmpty)
    }

    @Test func answersAreWrittenInTheLearnedHand() async throws {
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        for (index, text) in SyntheticHand.lessons.enumerated() {
            let strokes = SyntheticHand.write(text, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: UInt64(index + 1))
            store.learn([try #require(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .explicit))])
        }
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(10)))
        harness.session.environment.handwriting = store
        let written = SyntheticHand.write("12+7=", origin: CGPoint(x: 100, y: 300), seed: 4)
        harness.pencil(written)
        await harness.askForAnswer()
        await harness.tapProposal()
        let answer = Array(harness.drawing.strokes.dropFirst(written.count))
        // The writer's 1 has a base stroke, so "19" in their hand is three strokes; the stock hand writes two.
        #expect(answer.count == 3, "\(answer.count) strokes")
    }
}

@MainActor
struct HandwritingSampleImages {
    // Set TEST_RUNNER_ETCH_HAND_DIR to a folder to save before/after PNGs for a visual check.
    @Test func renderBeforeAndAfter() throws {
        #if DEBUG
        guard let folder = ProcessInfo.processInfo.environment["ETCH_HAND_DIR"] else { return }
        let hand = try #require(HandwritingHand(SyntheticHand.taughtProfile()))
        let xHeight = SyntheticHand.answerXHeight
        let samples: [(String, [String])] = [("integral", ["x^3/3 + C"]), ("number", ["486"]), ("digits", ["0123456789"]), ("solve", ["x = 27", "x = -14"])]
        for (name, lines) in samples {
            var strokes: [PKStroke] = []
            // Row 1: the writer's own hand (where it can write the text); row 2: stock; row 3: learned.
            let plain = lines.joined(separator: " ").replacingOccurrences(of: "^", with: "")
            strokes += SyntheticHand.write(plain, origin: CGPoint(x: 40, y: 80), seed: 77)
            strokes += MathAnswerWriter.strokes(lines: lines, origin: CGPoint(x: 40, y: 200), xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3)
            let stockHeight = MathAnswerWriter.size(lines: lines, xHeight: xHeight).height
            strokes += MathAnswerWriter.strokes(lines: lines, origin: CGPoint(x: 40, y: 220 + stockHeight + 40), xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3, hand: hand)
            let bounds = InkGestureSynthesizer.bounds(of: strokes)
            let image = render(strokes, size: CGSize(width: bounds.maxX + 40, height: bounds.maxY + 40))
            let url = URL(fileURLWithPath: folder).appendingPathComponent("hand-\(name).png")
            try #require(image.pngData()).write(to: url)
        }
        let lessons = SyntheticHand.lessons.enumerated().flatMap { index, text in
            SyntheticHand.write(text, origin: CGPoint(x: 40, y: 60 + CGFloat(index) * 60), seed: UInt64(index + 1))
        }
        let bounds = InkGestureSynthesizer.bounds(of: lessons)
        try #require(render(lessons, size: CGSize(width: bounds.maxX + 40, height: bounds.maxY + 40)).pngData())
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("hand-lessons.png"))
        #endif
    }

    // The real iPad page read by Vision and learned from, then answers written in that hand under the page's own
    // writing.
    @Test func renderRealHand() throws {
        #if DEBUG
        guard let folder = ProcessInfo.processInfo.environment["ETCH_HAND_DIR"] else { return }
        final class Marker {}
        let url = try #require(Bundle(for: Marker.self).url(forResource: "ipad-air-controls", withExtension: "drawing"))
        let page = try PKDrawing(data: Data(contentsOf: url)).strokes
        let heights = page.map { $0.renderBounds.height }.sorted()
        let writing = page.filter { $0.renderBounds.height <= heights[heights.count / 2] * 3 && $0.renderBounds.width < 120 }
        var profile = HandwritingProfile()
        let bands: [ClosedRange<CGFloat>] = [100...170, 340...480, 480...560, 560...640]
        for band in bands {
            let inks = writing.filter { band.contains($0.renderBounds.midY) }.map(HandwritingInk.init)
            for line in HandwritingSegmenter.transcribe(inks, minimumConfidence: 0.5) {
                let report = profile.learn(line)
                print("HANDWRITING-REAL read \(line.text) learned \(String(report.learned)) rejected \(report.rejected) \(report.lineRejection ?? "")")
            }
        }
        print("HANDWRITING-REAL slant \(profile.currentSlant) ratio \(profile.currentDigitRatio) spacing \(String(describing: profile.letterSpacing)) samples \(profile.sampleCount)")
        let hand = try #require(HandwritingHand(profile))
        let source = writing.filter { (100...170).contains($0.renderBounds.midY) }
        var strokes = source.map { stroke -> PKStroke in
            var moved = stroke
            moved.transform = stroke.transform.translatedBy(x: -80, y: -60)
            return moved
        }
        let xHeight: CGFloat = 13
        strokes += InkGestureSynthesizer.handwriting("this is a test", origin: CGPoint(x: 40, y: 170), style: .init(xHeight: xHeight), ink: PKInk(.pen, color: .black), width: 3.6)
        strokes += InkGestureSynthesizer.handwriting("this is a test", origin: CGPoint(x: 40, y: 240), style: .init(xHeight: xHeight), ink: PKInk(.pen, color: .black), width: 3.6, hand: hand)
        strokes += MathAnswerWriter.strokes(lines: ["x^3/3 + C", "486"], origin: CGPoint(x: 40, y: 320), xHeight: xHeight, ink: PKInk(.pen, color: .black), width: 3.6, hand: hand)
        let bounds = InkGestureSynthesizer.bounds(of: strokes)
        try #require(render(strokes, size: CGSize(width: bounds.maxX + 40, height: bounds.maxY + 40)).pngData())
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("hand-real.png"))
        #endif
    }

    private func render(_ strokes: [PKStroke], size: CGSize) -> UIImage {
        var ink = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            ink = PKDrawing(strokes: strokes).image(from: CGRect(origin: .zero, size: size), scale: 2)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ink.draw(at: .zero)
        }
    }
}

@MainActor
struct HandwritingLessonTests {
    // Every lesson prompt, written spaced out in a distinctive hand, splits into exactly its characters and teaches them.
    @Test func everyLessonPromptTeachesItsCharacters() throws {
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        for (index, prompt) in HandwritingLessonView.prompts.enumerated() {
            let text = prompt.replacingOccurrences(of: " ", with: "")
            let strokes = SyntheticHand.write(prompt, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: UInt64(index + 11))
            let line = HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .lesson)
            let report = store.learn(line.map { [$0] } ?? []).first
            #expect(line != nil, "\(prompt) didn't split into \(text.count) characters")
            #expect((report?.learned.count ?? 0) >= text.count * 3 / 4, "\(prompt): learned \(report?.learned.count ?? 0) of \(text.count); rejected \(report?.rejected ?? []) line \(report?.lineRejection ?? "-")")
        }
        #expect(store.profile.glyphCount >= 50, "knows \(store.profile.glyphCount) characters after the lesson")
    }
}

// The iPad crashed three times on 2026-11-17 in HandwritingObserver.add: an overlapping access to its pending
// batches once a page held more than batchLimit strokes. Debug builds trap on it too.
struct HandwritingObserverCapTests {
    @Test func aLongStretchOfWritingOnOnePageIsCappedNotFatal() async {
        let observer = HandwritingObserver(idle: .seconds(60))
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        let page = UUID()
        let stroke = HandwritingInk(points: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 10)], times: [0, 0.1], start: Date())
        for _ in 0..<3 {
            await observer.add(Array(repeating: stroke, count: HandwritingObserver.batchLimit - 10), pageID: page, store: store)
        }
        #expect(await observer.pendingCount(page) == HandwritingObserver.batchLimit)
    }
    // Found in review: one pause counter for every page, so writing on page B within the pause left page A's batch
    // waiting until A was written on again, erased strokes and all.
    @Test func writingOnAnotherPageDoesntHoldThisOnesBatch() async throws {
        let observer = HandwritingObserver(idle: .milliseconds(200))
        let store = HandwritingStore(url: nil, observeIdle: .seconds(60))
        let (a, b) = (UUID(), UUID())
        let stroke = HandwritingInk(points: [CGPoint(x: 0, y: 0), CGPoint(x: 4, y: 10)], times: [0, 0.1], start: Date())
        await observer.add([stroke], pageID: a, store: store)
        await observer.add([stroke], pageID: b, store: store)
        try await Task.sleep(for: .seconds(1))
        #expect(await observer.pendingCount(a) == 0)
        #expect(await observer.pendingCount(b) == 0)
    }
}

// The learned hand syncs like the learner profile: each device uploads its own, and writes in all of them together.
struct HandwritingSyncTests {
    private func taught(_ store: HandwritingStore, lessons: ArraySlice<String>, seed: UInt64) throws {
        for (index, text) in lessons.enumerated() {
            let strokes = SyntheticHand.write(text, origin: CGPoint(x: 40, y: 100 + CGFloat(index) * 70), seed: seed + UInt64(index))
            let line = try #require(HandwritingSegmenter.align(strokes.map(HandwritingInk.init), text: text, source: .verifiedMath))
            store.learn([line])
        }
    }

    private func engine(_ name: String, _ remote: MemoryRemote, hand: HandwritingStore) -> SyncEngine {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("hand-sync-\(UUID().uuidString)/state.json")
        return SyncEngine(local: MemoryLocal(LibrarySnapshot()), remote: remote, stateStore: SyncStateStore(url: state), deviceName: name,
                          handwriting: hand)
    }

    @Test func aDeviceThatNeverWroteWritesInTheHandAnotherLearned() async throws {
        let remote = MemoryRemote()
        let ipad = HandwritingStore(url: nil, device: "IPAD"), phone = HandwritingStore(url: nil, device: "PHONE")
        try taught(ipad, lessons: SyntheticHand.lessons[...], seed: 1)
        #expect(phone.hand == nil)

        try await engine("iPad", remote, hand: ipad).run(safePoint: true)
        #expect(await remote.data("handwriting/IPAD.json") != nil)
        try await engine("iPhone", remote, hand: phone).run(safePoint: true)
        #expect(phone.hand != nil, "the phone writes in the iPad's hand")
        #expect(Set(phone.profile.glyphs.keys) == Set(ipad.profile.glyphs.keys))
        #expect(phone.ownProfile.isEmpty, "what it pulled isn't its own to upload")
        #expect(await remote.data("handwriting/PHONE.json") == nil)
    }

    @Test func anUnchangedHandIsUploadedOnceAndAPulledOneReadOnce() async throws {
        let remote = MemoryRemote()
        let ipad = HandwritingStore(url: nil, device: "IPAD")
        try taught(ipad, lessons: SyntheticHand.lessons.prefix(2), seed: 3)
        let device = engine("iPad", remote, hand: ipad)
        try await device.run(safePoint: true)
        try await device.run(safePoint: true)
        #expect(await remote.writes.filter { $0.hasPrefix("handwriting/") }.count == 1)
    }

    @Test func handsMergeTheirNewestSamplesAndWeighTheirProportions() throws {
        let a = HandwritingStore(url: nil, device: "A"), b = HandwritingStore(url: nil, device: "B")
        try taught(a, lessons: SyntheticHand.lessons.prefix(3), seed: 5)
        try taught(b, lessons: SyntheticHand.lessons.suffix(3), seed: 9)
        let merged = HandwritingProfile.merged([a.ownProfile, b.ownProfile])
        #expect(Set(merged.glyphs.keys) == Set(a.ownProfile.glyphs.keys).union(b.ownProfile.glyphs.keys))
        #expect(merged.glyphs.values.allSatisfy { $0.count <= HandwritingProfile.samplesPerCharacter })
        #expect(merged.linesLearned == a.ownProfile.linesLearned + b.ownProfile.linesLearned)
        let slants = [a.ownProfile.slant, b.ownProfile.slant].compactMap { $0?.value }
        if let slant = merged.slant?.value, let low = slants.min(), let high = slants.max() {
            #expect(slant >= low - 1e-9 && slant <= high + 1e-9, "a weighted mean lies between the two")
        }
        #expect(HandwritingProfile.merged([a.ownProfile]) == a.ownProfile, "one hand is itself")
        #expect(HandwritingProfile.merged([a.ownProfile, HandwritingProfile()]) == a.ownProfile, "an empty hand adds nothing")
    }

    @Test func anotherDevicesHandIsKeptAcrossARelaunch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EtchHandwriting-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("profile.json")
        let ipad = HandwritingStore(url: nil, device: "IPAD")
        try taught(ipad, lessons: SyntheticHand.lessons.prefix(2), seed: 7)
        let phone = HandwritingStore(url: url, device: "PHONE")
        phone.absorb(try #require(ipad.ownData()), from: "handwriting/IPAD.json")
        phone.absorb(Data("not json".utf8), from: "handwriting/OTHER.json")
        phone.absorb(try #require(ipad.ownData()), from: "handwriting/PHONE.json")
        #expect(HandwritingStore(url: url, device: "PHONE").profile.glyphCount == ipad.profile.glyphCount)
        #expect(phone.otherDevice(at: "learner/IPAD.json") == nil && phone.otherDevice(at: "handwriting/IPAD.json") == "IPAD")
    }

    // profile.json once held every device's hand merged, so a relaunch uploaded the iPad's letters as the phone's own.
    @Test func theSavedHandIsOnlyThisDevicesOwn() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("EtchHandwriting-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("profile.json")
        let ipad = HandwritingStore(url: nil, device: "IPAD")
        try taught(ipad, lessons: SyntheticHand.lessons.prefix(4), seed: 7)
        let phone = HandwritingStore(url: url, device: "PHONE")
        phone.absorb(try #require(ipad.ownData()), from: "handwriting/IPAD.json")
        try taught(phone, lessons: SyntheticHand.lessons.suffix(1), seed: 11)
        let absorbedOnly = Set(ipad.ownProfile.glyphs.keys).subtracting(phone.ownProfile.glyphs.keys)
        try #require(!absorbedOnly.isEmpty)

        let reloaded = HandwritingStore(url: url, device: "PHONE")
        #expect(Set(reloaded.ownProfile.glyphs.keys) == Set(phone.ownProfile.glyphs.keys))
        #expect(absorbedOnly.isDisjoint(with: reloaded.ownProfile.glyphs.keys), "the iPad's letters aren't the phone's own")
        #expect(reloaded.ownProfile.linesLearned == phone.ownProfile.linesLearned)
        #expect(reloaded.ownProfile.sampleCount == phone.ownProfile.sampleCount)
        #expect(absorbedOnly.isSubset(of: reloaded.profile.glyphs.keys), "it still writes in the iPad's hand")

        reloaded.reset()
        let afterReset = HandwritingStore(url: url, device: "PHONE")
        #expect(afterReset.ownProfile.isEmpty && afterReset.profile.isEmpty, "the reset sticks")
    }
}

// Misreadings: Vision filed the writer's M's as "H", two copies of one outvoted the real H, and typed H's came out as M's.
struct HandwritingMisreadTests {
    private func sample(_ character: Character, wobble: CGFloat, source: HandwritingLine.Source) throws -> HandwritingProfile.GlyphSample {
        let strokes = try #require(InkGestureSynthesizer.glyphStrokes(character))
        var index = 0
        let moved = strokes.map { stroke in stroke.map { point -> CGPoint in
            index += 1
            return CGPoint(x: point.x + sin(CGFloat(index) * 1.7) * wobble, y: point.y + cos(CGFloat(index) * 2.3) * wobble)
        } }
        let xs = moved.flatMap { $0 }.map(\.x)
        return .init(strokes: moved, advance: (xs.max() ?? 1) - (xs.min() ?? 0), learnedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(index)), source: source)
    }

    private func profileLikeTheIPads() throws -> (HandwritingProfile, misread: HandwritingProfile.GlyphSample) {
        var profile = HandwritingProfile()
        profile.glyphs["M"] = try (1...6).map { try sample("M", wobble: 0.01 * CGFloat($0), source: .transcription) }
        let misread = try sample("M", wobble: 0.015, source: .transcription)
        profile.glyphs["H"] = [try sample("H", wobble: 0.01, source: .lesson), misread, misread, try sample("H", wobble: 0.02, source: .transcription)]
        profile.glyphs["o"] = try (1...4).map { try sample("o", wobble: 0.01 * CGFloat($0), source: .transcription) }
        return (profile, misread)
    }

    @Test func anMFiledAsHIsCaughtAndARealHIsNot() throws {
        let (profile, misread) = try profileLikeTheIPads()
        #expect(profile.looksLikeAnother(misread, not: "H") == "M")
        #expect(profile.looksLikeAnother(try sample("H", wobble: 0.025, source: .transcription), not: "H") == nil)
        #expect(profile.looksLikeAnother(try sample("O", wobble: 0.01, source: .transcription), not: "O") == nil, "an O may look like an o")
        let cache = HandwritingShapeCache()
        let shapes = { (key: String) in cache.sampleShapes(key) { profile.sampleShapes(key) } }
        for (key, list) in profile.glyphs {
            for sample in list {
                #expect(profile.looksLikeAnother(sample, not: key.first!, shapes: shapes) == profile.looksLikeAnother(sample, not: key.first!),
                        "shapes worked out once give the same answer for \(key)")
            }
        }
    }

    @Test func typedHIsWrittenAsAnHEvenWhenMisreadsOutnumberIt() throws {
        let (profile, _) = try profileLikeTheIPads()
        let hand = try #require(HandwritingHand(profile))
        let kept = hand.trusted(profile.samples(for: "H"), for: "H", limit: nil)
        #expect(kept.count == 2, "the lesson's H and the real one, not the two copies of an M")
        #expect(kept.allSatisfy { $0.strokes.count > 1 || $0.source == .lesson })

        let glyph = try #require(hand.glyph(for: "H", occurrence: 0))
        let drawn = HandwritingMath.shapePoints(glyph.strokes)
        let h = HandwritingMath.shapePoints(try #require(InkGestureSynthesizer.glyphStrokes("H")))
        let m = HandwritingMath.shapePoints(try #require(InkGestureSynthesizer.glyphStrokes("M")))
        #expect(HandwritingMath.shapeDistance(drawn, h) < HandwritingMath.shapeDistance(drawn, m), "it reads as an H")
    }

    // Run against a real learned hand: TEST_RUNNER_ETCH_HAND_PROFILE=<path to profile.json>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_HAND_PROFILE"] != nil))
    func aRealHandsHIsWrittenAsAnH() throws {
        let url = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ETCH_HAND_PROFILE"]))
        let profile = try JSONDecoder().decode(HandwritingProfile.self, from: Data(contentsOf: url))
        let hand = try #require(HandwritingHand(profile))
        let kept = hand.trusted(profile.samples(for: "H"), for: "H", limit: nil)
        print("Real hand: \(profile.samples(for: "H").count) H samples, \(kept.count) kept, strokes \(kept.map(\.strokes.count))")
        let glyph = try #require(hand.glyph(for: "H", occurrence: 0))
        let drawn = HandwritingMath.shapePoints(glyph.strokes)
        let h = HandwritingMath.shapePoints(try #require(InkGestureSynthesizer.glyphStrokes("H")))
        let m = HandwritingMath.shapePoints(try #require(InkGestureSynthesizer.glyphStrokes("M")))
        #expect(HandwritingMath.shapeDistance(drawn, h) < HandwritingMath.shapeDistance(drawn, m), "the writer's H reads as an H")
    }
}
