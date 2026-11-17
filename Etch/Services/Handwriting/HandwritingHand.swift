import CoreGraphics
import Foundation
import OSLog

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
struct HandwritingHand: Sendable {
    let profile: HandwritingProfile

    init?(_ profile: HandwritingProfile) {
        guard !profile.isEmpty else { return nil }
        self.profile = profile
    }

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

    // `occurrence` counts how many times this character came before in the same answer, so repeats rotate through
    // the samples and the same answer always comes out the same.
    func glyph(for character: Character, occurrence: Int) -> HandwritingGlyph? {
        var random = HandwritingRandom(character: character, occurrence: occurrence)
        let shift = wobble == 0 ? 0 : (random.unit() * 2 - 1) * wobble
        let samples = profile.samples(for: character)
        if !samples.isEmpty {
            let index = (occurrence + Int(character.unicodeScalars.first?.value ?? 0)) % samples.count
            let sample = samples[index]
            // A few percent of size and lean, so a repeated digit isn't a photocopy.
            let sx = 1 + (random.unit() - 0.5) * 0.06
            let sy = 1 + (random.unit() - 0.5) * 0.05
            let shear = (random.unit() - 0.5) * 0.04
            let strokes = sample.strokes.map { $0.map { CGPoint(x: $0.x * sx + $0.y * shear, y: $0.y * sy) } }
            let ys = strokes.flatMap { $0 }.map(\.y)
            return HandwritingGlyph(
                strokes: strokes,
                advance: sample.advance * sx,
                bottom: ys.min() ?? 0,
                top: ys.max() ?? 0,
                baselineShift: shift,
                learned: true
            )
        }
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
