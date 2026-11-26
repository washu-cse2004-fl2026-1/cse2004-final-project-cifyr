import CoreGraphics
import Foundation
import OSLog
import Synchronization

private let handLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting")

// One character ready to place, in synthesizer units (y up from the baseline, digit height 1.4).
struct HandwritingGlyph: Sendable, Equatable {
    var strokes: [[CGPoint]]
    var advance: CGFloat
    var bottom: CGFloat
    var top: CGFloat
    // How far this occurrence sits off the baseline, the way a hand never lands every letter on the line.
    var baselineShift: CGFloat = 0
    var learned = false
}

// The writer's hand as learned so far: learned samples where there are some, stock glyphs reshaped to the writer's
// proportions elsewhere. Nil-able at every call site so an empty profile leaves the stock hand exactly as it was.
struct HandwritingHand: Sendable, Equatable {
    let profile: HandwritingProfile
    private let shapes: HandwritingShapeCache

    // `shapes` must belong to this profile: HandwritingStore keeps one beside its combined profile.
    init?(_ profile: HandwritingProfile, shapes: HandwritingShapeCache = HandwritingShapeCache()) {
        guard !profile.isEmpty else { return nil }
        self.profile = profile
        self.shapes = shapes
    }

    static func == (lhs: HandwritingHand, rhs: HandwritingHand) -> Bool { lhs.profile == rhs.profile }

    var slant: CGFloat { profile.currentSlant }
    var letterSpacing: CGFloat { profile.letterSpacing.map { CGFloat($0.value) } ?? HandwritingProfile.stockLetterSpacing }
    var wordSpace: CGFloat { profile.wordSpace.map { CGFloat($0.value) } ?? HandwritingProfile.stockWordSpace }
    var force: CGFloat { profile.force.map { min(max(CGFloat($0.value), 0.2), 4) } ?? 1 }
    private var wobble: CGFloat { profile.baselineWobble.map { min(CGFloat($0.value), 0.12) } ?? 0 }
    private var letterScale: CGFloat { HandwritingMath.letterScale(digitRatio: profile.currentDigitRatio) }

    func style(xHeight: CGFloat, seed: UInt64 = 1) -> InkGestureSynthesizer.Style {
        var style = InkGestureSynthesizer.Style(xHeight: xHeight)
        style.slant = slant
        // Learned samples carry the writer's own wobble; the synthesizer's point jitter only needs to keep repeats apart.
        style.jitter = profile.glyphs.isEmpty ? style.jitter : 0.018
        style.letterSpacing = letterSpacing
        if let speed = profile.speed { style.pointsPerSecond = min(max(CGFloat(speed.value) * xHeight, 120), 2400) }
        if let gap = profile.strokeGap { style.strokeGap = min(max(gap.value, 0.02), 0.6) }
        style.seed = seed
        return style
    }

    // `occurrence` counts how many times this character came before in the same answer, so repeats vary a little and
    // the same answer always comes out the same.
    func glyph(for character: Character, occurrence: Int) -> HandwritingGlyph? {
        var random = HandwritingRandom(character: character, occurrence: occurrence)
        let shift = wobble == 0 ? 0 : (random.unit() * 2 - 1) * wobble
        if let shape = shapes.shape(for: character, resolve: { resolvedShape(for: character) }) {
            // A few percent of size and lean, so a repeated letter isn't a photocopy.
            let sx = 1 + (random.unit() - 0.5) * 0.06
            let sy = 1 + (random.unit() - 0.5) * 0.05
            let shear = (random.unit() - 0.5) * 0.04
            let left = shape.flatMap { $0 }.map(\.x).min() ?? 0
            let strokes = shape.map { $0.map { CGPoint(x: ($0.x - left + HandwritingProfile.sideBearing) * sx + $0.y * shear, y: $0.y * sy) } }
            let xs = strokes.flatMap { $0 }.map(\.x), ys = strokes.flatMap { $0 }.map(\.y)
            return HandwritingGlyph(
                strokes: strokes,
                advance: (xs.max() ?? 0) + HandwritingProfile.sideBearing,
                bottom: ys.min() ?? 0,
                top: ys.max() ?? 0,
                baselineShift: shift,
                learned: true
            )
        }
        // No samples, or one that doesn't line up with the stock letter: the stock letter in the writer's proportions.
        guard var stock = Self.stock(character) else { return nil }
        let scale = HandwritingMath.stockScale(for: character, digitRatio: profile.currentDigitRatio)
        if scale != 1 {
            stock.strokes = stock.strokes.map { $0.map { CGPoint(x: $0.x * scale, y: $0.y * scale) } }
            stock.advance *= scale
            stock.bottom *= scale
            stock.top *= scale
        }
        stock.baselineShift = shift
        return stock
    }

    // The writer's samples averaged and drawn partway toward the stock letter: their style, not a copy of one time they
    // wrote it (HandwritingBlend). Every sample that passes counts, so the shape is the writer's over time. Nil when
    // there are none, or they don't line up with the stock letter.
    func resolvedShape(for character: Character) -> [[CGPoint]]? {
        let samples = trusted(profile.samples(for: character), for: character, limit: nil)
        guard !samples.isEmpty else { return nil }
        let stockScale = HandwritingMath.stockScale(for: character, digitRatio: profile.currentDigitRatio)
        let stockStrokes = Self.stock(character)?.strokes.map { $0.map { CGPoint(x: $0.x * stockScale, y: $0.y * stockScale) } }
        return HandwritingBlend.blended(samples: samples.map { Self.seated($0.strokes, character: character) }, stock: stockStrokes)
    }

    // A mislabeled sample (Vision once read an arrow as "f") must not be written. Among three or more samples the ones
    // that resemble each other are kept, most typical first; one or two must stay recognisably near the stock shape.
    // `limit` caps how many come back, most typical first; nil returns every sample that passes.
    func trusted(_ samples: [HandwritingProfile.GlyphSample], for character: Character, limit: Int? = writtenSamples) -> [HandwritingProfile.GlyphSample] {
        // Profiles learned before misreadings were caught still hold them, and repeats of one sample: both go first, or
        // two copies of a misread M outvote the writer's real H.
        let shapesOf = { (key: String) in self.shapes.sampleShapes(key) { profile.sampleShapes(key) } }
        var unique: [HandwritingProfile.GlyphSample] = []
        var shapes: [[CGPoint]] = []
        for sample in samples where !unique.contains(where: { $0.strokes == sample.strokes }) {
            let shape = profile.shape(of: sample, as: String(character), shapes: shapesOf)
            if sample.source == .transcription,
               let other = profile.looksLikeAnother(sample, not: character, shape: shape, shapes: shapesOf) {
                handLog.debug("Leaving out a \(String(character), privacy: .private) sample that looks like \(String(other), privacy: .private)")
                continue
            }
            unique.append(sample)
            shapes.append(shape)
        }
        let samples = unique
        guard !samples.isEmpty else { return [] }
        if samples.count >= 3 {
            let typicality = shapes.indices.map { index in
                HandwritingMath.median(shapes.indices.filter { $0 != index }.map { HandwritingMath.sampleDistance(shapes[index], shapes[$0]) }) ?? .infinity
            }
            let typical = HandwritingMath.median(typicality) ?? 0
            let kept = samples.indices
                .filter { typicality[$0] <= typical * Self.sampleSpread }
                .sorted { typicality[$0] < typicality[$1] }
            if kept.count < samples.count {
                handLog.debug("Writing \(String(character), privacy: .private) from \(kept.count) of \(samples.count) samples; the rest look like other marks")
            }
            // Only the most typical few are written: any stray that survived the cut sits at the end.
            return kept.prefix(limit ?? kept.count).map { samples[$0] }
        }
        guard let stock = Self.stock(character) else { return samples }
        let stockShape = HandwritingMath.shapePoints(stock.strokes)
        return samples.indices.filter { HandwritingMath.shapeDistance(shapes[$0], stockShape) <= Self.loneSampleReach }.map { samples[$0] }
    }

    // Shapes are compared at unit spread. A sample is kept while it's no further from the others than this multiple of
    // the typical sample; one or two unconfirmed samples may stray this far from the stock shape of their character.
    static let sampleSpread: CGFloat = 1.25
    static let writtenSamples = 3
    static let loneSampleReach: CGFloat = 0.6

    // A sample keeps whatever offset its line's baseline estimate gave it; letters are seated by their kind instead, so
    // an "x" can't float like an exponent. Size moves halfway (in ratio) toward the kind's usual height, which trims a
    // misjudged line's scale and keeps the writer's own proportions.
    static func seated(_ strokes: [[CGPoint]], character: Character) -> [[CGPoint]] {
        guard character.isLetter, character.isASCII, !"ij".contains(character) else { return strokes }
        let ys = strokes.flatMap { $0 }.map(\.y)
        guard let low = ys.min(), let high = ys.max(), high - low > 0.05 else { return strokes }
        let descends = "gpqy".contains(character)
        let target: CGFloat = character.isUppercase ? 1.4 : descends ? 1.45 : "bdfhkl".contains(character) ? 1.45 : character == "t" ? 1.25 : 1.0
        let scale = (target / (high - low)).squareRoot()
        let scaled = strokes.map { $0.map { CGPoint(x: $0.x * scale, y: $0.y * scale) } }
        let shift = descends ? 1.0 - high * scale : -low * scale
        return scaled.map { $0.map { CGPoint(x: $0.x, y: $0.y + shift) } }
    }

    static func stock(_ character: Character) -> HandwritingGlyph? {
        guard let metrics = InkGestureSynthesizer.metrics(of: character),
              let strokes = InkGestureSynthesizer.glyphStrokes(character) else { return nil }
        return HandwritingGlyph(strokes: strokes, advance: metrics.advance, bottom: metrics.bottom, top: metrics.top)
    }

    func describe() -> String {
        "slant \(String(format: "%.2f", slant)), digit ratio \(String(format: "%.2f", profile.currentDigitRatio)), "
            + "spacing \(String(format: "%.2f", letterSpacing)), \(profile.sampleCount) samples of \(profile.glyphs.count) characters"
    }
}

// What a hand works out per character before any occurrence's variation, kept as long as its profile is: the store drops
// it with its combined profile, so layout passes stop rebuilding the same shapes for every character.
final class HandwritingShapeCache: Sendable {
    private struct Resolved { let strokes: [[CGPoint]]? }
    private let glyphs = Mutex<[Character: Resolved]>([:])
    private let samples = Mutex<[String: [[CGPoint]]]>([:])

    // Resolved outside the lock: resolving reads `sampleShapes`, and two threads at worst work one shape out twice.
    func shape(for character: Character, resolve: () -> [[CGPoint]]?) -> [[CGPoint]]? {
        if let known = glyphs.withLock({ $0[character] }) { return known.strokes }
        let strokes = resolve()
        glyphs.withLock { $0[character] = Resolved(strokes: strokes) }
        return strokes
    }

    func sampleShapes(_ key: String, build: () -> [[CGPoint]]) -> [[CGPoint]] {
        if let known = samples.withLock({ $0[key] }) { return known }
        let shapes = build()
        samples.withLock { $0[key] = shapes }
        return shapes
    }
}

// Picks each character's glyph in writing order, counting repeats; a nil hand gives the stock glyphs unchanged.
final class HandwritingGlyphPicker {
    let hand: HandwritingHand?
    private var counts: [Character: Int] = [:]

    init(hand: HandwritingHand?) {
        self.hand = hand
        if let hand { handLog.debug("Writing in the learned hand: \(hand.describe(), privacy: .public)") }
    }

    var wordSpace: CGFloat { hand?.wordSpace ?? HandwritingProfile.stockWordSpace }

    func next(_ character: Character) -> HandwritingGlyph? {
        guard let hand else { return HandwritingHand.stock(character) }
        let occurrence = counts[character, default: 0]
        counts[character] = occurrence + 1
        return hand.glyph(for: character, occurrence: occurrence)
    }
}

// SplitMix64 seeded by the character and its occurrence, so variation is stable across runs.
private struct HandwritingRandom {
    private var state: UInt64

    init(character: Character, occurrence: Int) {
        let scalar = UInt64(character.unicodeScalars.first?.value ?? 0)
        state = scalar &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(occurrence) &* 0xBF58_476D_1CE4_E5B9 &+ 0x94D0_49BB_1331_11EB
    }

    mutating func unit() -> CGFloat {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return CGFloat(z >> 11) / CGFloat(1 << 53)
    }
}
