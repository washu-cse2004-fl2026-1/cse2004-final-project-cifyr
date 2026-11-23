import OSLog
import PencilKit

// How Etch learns to write like the writer.
//
// Options weighed: a Graves-style RNN (mixture-density LSTM primed on the writer's strokes) or a diffusion model
// (DiffusionPen, WordStylist) imitate a hand best, but need a trained network of several MB, a training set, and
// enough compute to sample point by point; none of that fits a notebook app that has to answer in milliseconds
// without shipping a model. Template harvesting, as in "My Text in Your Handwriting" (Haines et al., 2016), works
// with no training: segment the writer's ink into labeled characters, keep a few samples of each, and lay out new
// text from those samples with the writer's measured slant, spacing and baseline. It's cheap, explainable and
// improves with every labeled sample, so that's what this does:
//
// - Samples come from lines whose text is known: a math reading the writer confirmed by tapping its answer, or a
//   Vision transcription read with high confidence. HandwritingSegmenter splits each line into characters.
// - Each character is normalized into the synthesizer's units (y up from the baseline, unit = digit height / 1.4,
//   so a learned "4" drops into answer layouts sized by the writer's own digits) and deslanted.
// - Global style (slant, digit-to-letter ratio, letter and word gaps, baseline wobble, pen width, pressure, speed)
//   is a running mean that keeps adapting; characters keep their newest few samples.
// - HandwritingHand writes from this: a learned sample when there is one (rotating, with small variation),
//   otherwise the stock glyph resized and slanted like the writer's hand.

private let profileLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting")

// One Pencil stroke as the learner needs it: page points (y down) and timing. Copied off PKStroke so it can leave
// the main actor.
struct HandwritingInk: Sendable, Equatable {
    var points: [CGPoint]
    var times: [TimeInterval]
    var start: Date
    var width: CGFloat
    var force: CGFloat

    init(points: [CGPoint], times: [TimeInterval], start: Date, width: CGFloat = 3, force: CGFloat = 1) {
        self.points = points
        self.times = times
        self.start = start
        self.width = width
        self.force = force
    }

    init(_ stroke: PKStroke) {
        let path = Array(stroke.path)
        points = path.map { $0.location.applying(stroke.transform) }
        times = path.map(\.timeOffset)
        start = stroke.path.creationDate
        width = HandwritingMath.median(path.map(\.size.width)) ?? 3
        force = HandwritingMath.median(path.map(\.force)) ?? 1
    }

    var bounds: CGRect { points.bounds }
    var duration: TimeInterval { max(0, (times.last ?? 0) - (times.first ?? 0)) }
}

struct HandwritingLetter: Sendable {
    let character: Character
    let inks: [HandwritingInk]
    // A space came before this letter in the text, so the gap before it is a word gap.
    var startsWord = false
}

// A line of writing whose text is known, one letter per written character.
struct HandwritingLine: Sendable {
    enum Source: String, Codable, Sendable {
        case verifiedMath
        case transcription
        case explicit
        // Circled words whose reading the writer confirmed by tapping what it proposed ("red", "30 mph to km/h").
        case confirmed
        // Copied from a prompt in the handwriting lesson: labels are certain, spacing is the lesson's, not the hand's.
        case lesson
    }

    var letters: [HandwritingLetter]
    var source: Source

    var text: String {
        letters.map { ($0.startsWord ? " " : "") + String($0.character) }.joined()
    }
}

struct HandwritingLearnReport: Sendable, Equatable {
    var learned: [Character] = []
    var rejected: [String] = []
    // Set when the whole line was turned down.
    var lineRejection: String?
}

struct HandwritingProfile: Codable, Equatable, Sendable {
    static let currentVersion = 1
    // Room for the writer's real letters to outnumber Vision's strays (an m's hump filed as "n", a 3 as "z"), which
    // the consensus then sets aside; at 8 the newest stray pushed out a good sample.
    static let samplesPerCharacter = 16
    static let strokesPerSample = 6
    static let pointsPerStroke = 40
    // The stock hand's proportions, which hold until the writer's are measured.
    static let stockSlant: CGFloat = 0.12
    static let stockDigitRatio: CGFloat = 1.4
    static let stockLetterSpacing: CGFloat = 0.28
    static let stockWordSpace: CGFloat = 0.7
    // Room either side of a learned sample's ink inside its advance; the stock glyphs leave about this much.
    static let sideBearing: CGFloat = 0.04

    // A running mean that keeps adapting: past `memory` samples, each new one still moves it by 1/memory.
    struct Measure: Codable, Equatable, Sendable {
        static let memory: Double = 30
        var value: Double
        var weight: Double

        static func blend(_ measure: Measure?, _ sample: Double, weight: Double = 1) -> Measure {
            guard var measure else { return Measure(value: sample, weight: min(weight, memory)) }
            measure.weight = min(measure.weight + weight, memory)
            // A sample heavier than the memory replaces the value; past it the step would overshoot the sample.
            measure.value += (sample - measure.value) * min(weight / measure.weight, 1)
            return measure
        }
    }

    struct GlyphSample: Codable, Equatable, Sendable {
        // Synthesizer units: y up from the baseline, 1 = digit height / 1.4, slant removed, ink starting near x 0.
        var strokes: [[CGPoint]]
        var advance: CGFloat
        var learnedAt: Date
        var source: HandwritingLine.Source

        enum CodingKeys: String, CodingKey { case strokes = "s", advance = "a", learnedAt = "t", source = "src" }

        init(strokes: [[CGPoint]], advance: CGFloat, learnedAt: Date, source: HandwritingLine.Source) {
            self.strokes = strokes
            self.advance = advance
            self.learnedAt = learnedAt
            self.source = source
        }

        // Points are stored flat and rounded to thousandths of a unit, which keeps a full profile to a few hundred KB.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let flat = try container.decode([[Double]].self, forKey: .strokes)
            strokes = flat.map { values in
                stride(from: 0, to: values.count - 1, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
            }
            advance = try container.decode(CGFloat.self, forKey: .advance)
            learnedAt = try container.decode(Date.self, forKey: .learnedAt)
            source = try container.decode(HandwritingLine.Source.self, forKey: .source)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            let round: (CGFloat) -> Double = { (Double($0) * 1000).rounded() / 1000 }
            try container.encode(strokes.map { $0.flatMap { [round($0.x), round($0.y)] } }, forKey: .strokes)
            try container.encode(round(advance), forKey: .advance)
            try container.encode(learnedAt, forKey: .learnedAt)
            try container.encode(source, forKey: .source)
        }
    }

    var version = currentVersion
    var glyphs: [String: [GlyphSample]] = [:]
    var slant: Measure?
    // Digit height over x-height (stock 1.4).
    var digitRatio: Measure?
    // Gap between letters of a word, and the extra a space adds, in units, as the layout spaces them.
    var letterSpacing: Measure?
    var wordSpace: Measure?
    // How far letters stray from the baseline, as a standard deviation in units.
    var baselineWobble: Measure?
    var strokeWidth: Measure?
    var force: Measure?
    // Units of path per second while the Pencil is down, and seconds between strokes of a word.
    var speed: Measure?
    var strokeGap: Measure?
    var linesLearned = 0
    var updatedAt: Date?

    var isEmpty: Bool { glyphs.isEmpty && slant == nil && digitRatio == nil && letterSpacing == nil }
    var sampleCount: Int { glyphs.values.reduce(0) { $0 + $1.count } }

    // Which sample a full list drops: one read by Vision before one whose label was certain, and among those the one
    // least like the rest (its median distance to the others is largest), so strays leave before the writer's letters.
    static func leastTypical(in list: [GlyphSample]) -> Int {
        let candidates = list.indices.filter { list[$0].source == .transcription }
        guard !candidates.isEmpty else { return 0 }
        let shapes = list.map { HandwritingMath.shapePoints($0.strokes) }
        func typicality(_ index: Int) -> CGFloat {
            HandwritingMath.median(shapes.indices.filter { $0 != index }.map { HandwritingMath.sampleDistance(shapes[index], shapes[$0]) }) ?? 0
        }
        return candidates.max { typicality($0) < typicality($1) } ?? candidates[0]
    }
    // Distinct characters with at least one learned sample.
    var glyphCount: Int { glyphs.values.filter { !$0.isEmpty }.count }

    func samples(for character: Character) -> [GlyphSample] { glyphs[String(character)] ?? [] }

    var currentSlant: CGFloat { slant.map { CGFloat($0.value) } ?? Self.stockSlant }
    var currentDigitRatio: CGFloat { digitRatio.map { CGFloat($0.value) } ?? Self.stockDigitRatio }

    // MARK: Learning

    @discardableResult
    mutating func learn(_ line: HandwritingLine, now: Date = Date()) -> HandwritingLearnReport {
        var report = HandwritingLearnReport()
        let letters = line.letters.filter { !$0.inks.isEmpty && InkGestureSynthesizer.metrics(of: $0.character) != nil }
        guard letters.count >= 2 else {
            report.lineRejection = "only \(letters.count) letters the hand knows"
            profileLog.debug("Not learning from \(line.text, privacy: .private): \(report.lineRejection ?? "", privacy: .public)")
            return report
        }
        let boxes = letters.map { $0.inks.reduce(CGRect.null) { $0.union($1.bounds) } }
        let sitters = letters.indices.filter { HandwritingMath.sitsOnBaseline(letters[$0].character) }
        guard let baseline = HandwritingMath.median(sitters.map { boxes[$0].maxY }) else {
            report.lineRejection = "no letter stands on the baseline"
            profileLog.debug("Not learning from \(line.text, privacy: .private): no letter stands on the baseline")
            return report
        }
        let tall = HandwritingMath.median(letters.indices.filter { HandwritingMath.isDigitHeight(letters[$0].character) }.map { baseline - boxes[$0].minY })
        let short = HandwritingMath.median(letters.indices.filter { HandwritingMath.isXHeight(letters[$0].character) }.map { baseline - boxes[$0].minY })
        let unit: CGFloat
        if let tall {
            unit = tall / Self.stockDigitRatio
        } else if let short {
            unit = short * currentDigitRatio / Self.stockDigitRatio
        } else {
            report.lineRejection = "no digit, capital or x-height letter to size it by"
            return report
        }
        guard unit >= 2, unit <= 400 else {
            report.lineRejection = "unit \(unit) pt is out of range"
            return report
        }
        var lineRatio: CGFloat?
        if let tall, let short, short > 0, (1.05...2.4).contains(tall / short) { lineRatio = tall / short }

        let toUnits = { (point: CGPoint) in CGPoint(x: point.x / unit, y: (baseline - point.y) / unit) }
        let writer = HandwritingMath.slantEstimate(letters.flatMap { $0.inks.map { $0.points.map(toUnits) } })
        let measuredSlant = writer.weight >= 1.2 ? min(max(writer.mean, -0.4), 0.9) : nil
        let lineSlant = measuredSlant ?? currentSlant

        // Every letter in line units with the slant taken out, x from the line's left edge.
        let upright = letters.map { letter in
            letter.inks.map { ink in ink.points.map { point -> CGPoint in
                let p = toUnits(point)
                return CGPoint(x: p.x - p.y * lineSlant, y: p.y)
            } }
        }
        let uprightBoxes = upright.map { $0.flatMap { $0 }.bounds }
        var fits: [Int] = []
        for (index, letter) in letters.enumerated() {
            let box = uprightBoxes[index]
            if let why = HandwritingMath.misfit(letter.character, bottom: box.minY, top: box.maxY, width: box.width, digitRatio: lineRatio ?? currentDigitRatio) {
                report.rejected.append("\(letter.character): \(why)")
            } else {
                fits.append(index)
            }
        }
        // Several letters that don't look like their labels mean the reading or the segmentation was off, and then
        // the ones that happen to fit are as likely to be mislabeled too.
        guard report.rejected.count * 3 <= letters.count else {
            report.lineRejection = "\(report.rejected.count) of \(letters.count) letters don't fit their labels"
            profileLog.info("Not learning from a \(line.source.rawValue, privacy: .public) line of \(letters.count) letters: \(report.rejected.joined(separator: "; "), privacy: .public)")
            return report
        }
        if let lineRatio { digitRatio = Measure.blend(digitRatio, Double(lineRatio)) }
        if let measuredSlant { slant = Measure.blend(slant, Double(measuredSlant), weight: min(writer.weight / 3, 3)) }

        var kept: [Int] = []
        for index in fits {
            let letter = letters[index]
            // Vision reads words well and digits and symbols poorly (a "G" or "b" filed as "6", an arrow as "f" on the
            // writer's own pages), and digits are what answers are made of. Digits and symbols are learned only from
            // labels known for certain: kept math answers and the lesson.
            if line.source == .transcription, !letter.character.isLetter {
                kept.append(index)
                continue
            }
            let box = uprightBoxes[index]
            let strokes = upright[index].prefix(Self.strokesPerSample).map { stroke in
                HandwritingMath.simplify(stroke.map { CGPoint(x: $0.x - box.minX + Self.sideBearing, y: $0.y) }, limit: Self.pointsPerStroke)
            }
            let sample = GlyphSample(strokes: Array(strokes), advance: box.width + 2 * Self.sideBearing, learnedAt: now, source: line.source)
            var list = glyphs[String(letter.character)] ?? []
            // The same letter read twice (a page read again) would count as two votes for whatever it is.
            if list.contains(where: { $0.strokes == sample.strokes }) {
                kept.append(index)
                continue
            }
            if line.source == .transcription, let other = looksLikeAnother(sample, not: letter.character) {
                report.rejected.append("\(letter.character) looked like \(other)")
                continue
            }
            list.append(sample)
            while list.count > Self.samplesPerCharacter {
                list.remove(at: Self.leastTypical(in: list))
            }
            glyphs[String(letter.character)] = list
            report.learned.append(letter.character)
            kept.append(index)
        }

        // Spacing only between letters that fit, so a misread letter can't stretch the gaps. A lesson line is spaced
        // out on request, so it says nothing about the writer's spacing.
        let keptSet = Set(kept)
        var letterGaps: [CGFloat] = [], wordGaps: [CGFloat] = []
        for index in letters.indices.dropFirst() where line.source != .lesson && keptSet.contains(index) && keptSet.contains(index - 1) {
            let gap = uprightBoxes[index].minX - uprightBoxes[index - 1].maxX
            if letters[index].startsWord { wordGaps.append(gap) } else { letterGaps.append(gap) }
        }
        if let gap = HandwritingMath.median(letterGaps) {
            let spacing = min(max(gap - 2 * Self.sideBearing, 0.02), 0.9)
            letterSpacing = Measure.blend(letterSpacing, Double(spacing), weight: Double(letterGaps.count))
        }
        let spacing = letterSpacing.map { CGFloat($0.value) } ?? Self.stockLetterSpacing
        if let gap = HandwritingMath.median(wordGaps) {
            let space = min(max(gap - 2 * Self.sideBearing - spacing, 0.2), 2.5)
            wordSpace = Measure.blend(wordSpace, Double(space), weight: Double(wordGaps.count))
        }
        let keptSitters = sitters.filter { keptSet.contains($0) }
        if keptSitters.count >= 3 {
            let offsets = keptSitters.map { (baseline - boxes[$0].maxY) / unit }
            baselineWobble = Measure.blend(baselineWobble, Double(HandwritingMath.standardDeviation(offsets)))
        }

        let inks = kept.flatMap { letters[$0].inks }
        if let width = HandwritingMath.median(inks.map(\.width)) { strokeWidth = Measure.blend(strokeWidth, Double(width)) }
        if let pressure = HandwritingMath.median(inks.map(\.force)) { force = Measure.blend(force, Double(pressure)) }
        let timed = inks.filter { $0.duration > 0.02 }
        let drawn = timed.reduce(0) { $0 + $1.points.pathLength / unit }
        let time = timed.reduce(0) { $0 + $1.duration }
        if time > 0.05, drawn > 0 {
            speed = Measure.blend(speed, min(max(Double(drawn) / time, 1), 80))
        }
        var gaps: [CGFloat] = []
        for index in kept {
            let ordered = letters[index].inks.sorted { $0.start < $1.start }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                gaps.append(CGFloat(b.start.timeIntervalSince(a.start) - a.duration))
            }
        }
        if let gap = HandwritingMath.median(gaps.filter { (0...1.5).contains($0) }) {
            strokeGap = Measure.blend(strokeGap, Double(gap))
        }

        if !kept.isEmpty {
            linesLearned += 1
            updatedAt = now
        }
        profileLog.info("Learned \(report.learned.count) of \(letters.count) letters from a \(line.source.rawValue, privacy: .public) line (unit \(unit, format: .fixed(precision: 1)) pt, slant \(lineSlant, format: .fixed(precision: 2))); rejected: \(report.rejected.joined(separator: "; "), privacy: .public)")
        return report
    }
}

enum HandwritingMath {
    // `count` points spaced evenly along all of a glyph's strokes, centred on their mean: a shape to compare.
    static func shapePoints(_ strokes: [[CGPoint]], count: Int = 32) -> [CGPoint] {
        let segments = strokes.flatMap { stroke in zip(stroke, stroke.dropFirst()).map { ($0, $1) } }
        let length = segments.reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        var points: [CGPoint] = []
        if length <= 0 {
            points = strokes.flatMap { $0 }
        } else {
            for index in 0..<count {
                var target = length * CGFloat(index) / CGFloat(max(count - 1, 1))
                for (a, b) in segments {
                    let piece = hypot(b.x - a.x, b.y - a.y)
                    if target <= piece || (a, b) == segments.last! {
                        let t = piece > 0 ? min(target / piece, 1) : 0
                        points.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                        break
                    }
                    target -= piece
                }
            }
        }
        guard !points.isEmpty else { return [] }
        let mean = CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count), y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        let centred = points.map { CGPoint(x: $0.x - mean.x, y: $0.y - mean.y) }
        // Scaled to unit spread, so a small "6" and a large one compare by shape, and an "@" doesn't pass for a "C".
        let spread = (centred.reduce(0) { $0 + $1.x * $1.x + $1.y * $1.y } / CGFloat(centred.count)).squareRoot()
        return spread > 0 ? centred.map { CGPoint(x: $0.x / spread, y: $0.y / spread) } : centred
    }

    // Chamfer for where the ink lies plus point-by-point distance in writing order, which tells an "f" (a hooked
    // stroke down, then a bar) from an arrow (a stroke up, then a head) that covers much the same ground.
    static func sampleDistance(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        guard a.count == b.count, !a.isEmpty else { return shapeDistance(a, b) }
        let ordered = zip(a, b).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) } / CGFloat(a.count)
        return (shapeDistance(a, b) + ordered) / 2
    }

    // Symmetric chamfer distance between two shapes in x-height units: how far each one's points are from the other.
    static func shapeDistance(_ a: [CGPoint], _ b: [CGPoint]) -> CGFloat {
        guard !a.isEmpty, !b.isEmpty else { return .infinity }
        func oneWay(_ from: [CGPoint], _ to: [CGPoint]) -> CGFloat {
            from.reduce(0) { total, p in total + (to.map { hypot($0.x - p.x, $0.y - p.y) }.min() ?? 0) } / CGFloat(from.count)
        }
        return (oneWay(a, b) + oneWay(b, a)) / 2
    }

    static func median(_ values: [CGFloat]) -> CGFloat? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    static func standardDeviation(_ values: [CGFloat]) -> CGFloat {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / CGFloat(values.count)
        return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / CGFloat(values.count)).squareRoot()
    }

    private static let xHeightLetters = Set("acemnorsuvwxz")

    static func isXHeight(_ character: Character) -> Bool { xHeightLetters.contains(character) }

    static func isDigitHeight(_ character: Character) -> Bool {
        character.isNumber || (character.isUppercase && character.isLetter)
    }

    // Letters and digits whose stock form stands on the baseline and reaches at least the x-height.
    static func sitsOnBaseline(_ character: Character) -> Bool {
        guard character.isLetter || character.isNumber, let metrics = InkGestureSynthesizer.metrics(of: character) else { return false }
        return metrics.bottom >= -0.05 && metrics.top >= 0.9
    }

    // How much a lowercase letter's stock form shrinks or grows to the writer's x-height in digit units.
    static func letterScale(digitRatio: CGFloat) -> CGFloat {
        HandwritingProfile.stockDigitRatio / max(digitRatio, 0.5)
    }

    static func stockScale(for character: Character, digitRatio: CGFloat) -> CGFloat {
        character.isLetter && character.isLowercase ? letterScale(digitRatio: digitRatio) : 1
    }

    // Why a segmented letter doesn't look like the character it was labeled, or nil when it fits.
    static func misfit(_ character: Character, bottom: CGFloat, top: CGFloat, width: CGFloat, digitRatio: CGFloat) -> String? {
        guard let metrics = InkGestureSynthesizer.metrics(of: character) else { return "no stock glyph" }
        let scale = stockScale(for: character, digitRatio: digitRatio)
        let expected = (metrics.top - metrics.bottom) * scale
        let height = top - bottom
        if expected < 0.25 {
            // Dots, dashes and bars: only their size is checked.
            if height > 0.6 { return "\(fmt(height)) tall for a flat mark" }
        } else if height < expected * 0.4 || height > expected * 2.4 {
            return "height \(fmt(height)) vs \(fmt(expected))"
        }
        if abs(bottom - metrics.bottom * scale) > 0.75 { return "bottom \(fmt(bottom)) vs \(fmt(metrics.bottom * scale))" }
        if width > max(metrics.advance * scale * 2.6, 1.2) { return "width \(fmt(width))" }
        // A wide letter can't be a sliver: Vision has read a "1)" as "D)".
        let xs = (InkGestureSynthesizer.glyphStrokes(character) ?? []).flatMap { $0 }.map(\.x)
        let stockWidth = ((xs.max() ?? 0) - (xs.min() ?? 0)) * scale
        if stockWidth > 0.5, width < stockWidth * 0.35 { return "width \(fmt(width)) vs \(fmt(stockWidth))" }
        return nil
    }

    private static func fmt(_ value: CGFloat) -> String { String(format: "%.2f", Double(value)) }

    // The lean (dx per dy, y up) of the strokes' upright stretches, weighted by their height. Diagonals that are part
    // of a letter's form (the stem of a 7, the legs of an x) would pull a plain mean their way, so it settles on the
    // dominant lean: the weighted median first, then the mean of the stretches near it.
    static func slantEstimate(_ strokes: [[CGPoint]], step: CGFloat = 0.08) -> (mean: CGFloat, weight: CGFloat) {
        var leans: [(lean: CGFloat, weight: CGFloat)] = []
        for stroke in strokes {
            guard var anchor = stroke.first else { continue }
            for point in stroke.dropFirst() {
                guard anchor.distance(to: point) >= step else { continue }
                let dx = point.x - anchor.x, dy = point.y - anchor.y
                if abs(dy) >= 1.5 * abs(dx) { leans.append((dx / dy, abs(dy))) }
                anchor = point
            }
        }
        let total = leans.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return (0, 0) }
        var estimate: CGFloat = 0
        var running: CGFloat = 0
        for entry in leans.sorted(by: { $0.lean < $1.lean }) {
            running += entry.weight
            if running >= total / 2 { estimate = entry.lean; break }
        }
        var weight = total
        for _ in 0..<2 {
            let near = leans.filter { abs($0.lean - estimate) <= 0.2 }
            weight = near.reduce(0) { $0 + $1.weight }
            guard weight > 0 else { break }
            estimate = near.reduce(0) { $0 + $1.lean * $1.weight } / weight
        }
        return (estimate, weight)
    }

    // Douglas-Peucker down to the points that carry the shape, then a point either side of each sharp turn, since
    // PencilKit's smoothing would otherwise round the corners of a 7 or a 4.
    static func simplify(_ points: [CGPoint], tolerance: CGFloat = 0.02, limit: Int) -> [CGPoint] {
        guard points.count > 2 else { return points.count == 1 ? [points[0], CGPoint(x: points[0].x + 0.02, y: points[0].y - 0.02)] : points }
        var tolerance = tolerance
        var kept = douglasPeucker(points, tolerance: tolerance)
        while kept.count > limit / 2 {
            tolerance *= 1.5
            kept = douglasPeucker(points, tolerance: tolerance)
        }
        var corners: [CGPoint] = [kept[0]]
        for index in 1..<(kept.count - 1) {
            let a = kept[index - 1], b = kept[index], c = kept[index + 1]
            let turn = angle(between: CGPoint(x: b.x - a.x, y: b.y - a.y), CGPoint(x: c.x - b.x, y: c.y - b.y))
            if turn > .pi * 0.4 {
                corners.append(toward(b, a, by: 0.05))
                corners.append(b)
                corners.append(toward(b, c, by: 0.05))
            } else {
                corners.append(b)
            }
        }
        corners.append(kept[kept.count - 1])
        return Array(corners.prefix(limit))
    }

    private static func toward(_ from: CGPoint, _ to: CGPoint, by distance: CGFloat) -> CGPoint {
        let length = from.distance(to: to)
        guard length > 0 else { return from }
        let t = min(distance / length, 0.3)
        return CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
    }

    private static func angle(between u: CGPoint, _ v: CGPoint) -> CGFloat {
        let lengths = hypot(u.x, u.y) * hypot(v.x, v.y)
        guard lengths > 0 else { return 0 }
        return acos(max(-1, min(1, (u.x * v.x + u.y * v.y) / lengths)))
    }

    static func douglasPeucker(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            var farthest = first, distance: CGFloat = 0
            for index in (first + 1)..<last {
                let d = points[index].distance(toSegment: points[first], points[last])
                if d > distance { distance = d; farthest = index }
            }
            if distance > tolerance {
                keep[farthest] = true
                stack.append((first, farthest))
                stack.append((farthest, last))
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }
}

extension HandwritingProfile {
    // Several devices' hands as one: each letter keeps its newest samples from any device (up to the usual count), and
    // each proportion is the mean weighted by how much each device has measured it.
    static func merged(_ parts: [HandwritingProfile]) -> HandwritingProfile {
        let parts = parts.filter { !$0.isEmpty }
        guard parts.count > 1 else { return parts.first ?? HandwritingProfile() }
        var result = HandwritingProfile()
        var pooled: [String: [GlyphSample]] = [:]
        for part in parts { for (character, samples) in part.glyphs { pooled[character, default: []] += samples } }
        result.glyphs = pooled.mapValues { samples in
            var seen = Set<String>()
            let newest = samples.sorted { $0.learnedAt > $1.learnedAt }
                .filter { seen.insert("\($0.learnedAt.timeIntervalSince1970)|\($0.advance)|\($0.strokes.count)").inserted }
                .prefix(samplesPerCharacter)
            return newest.sorted { $0.learnedAt < $1.learnedAt }
        }
        let measures: [WritableKeyPath<HandwritingProfile, Measure?>] = [
            \.slant, \.digitRatio, \.letterSpacing, \.wordSpace, \.baselineWobble, \.strokeWidth, \.force, \.speed, \.strokeGap,
        ]
        for key in measures {
            let found = parts.compactMap { $0[keyPath: key] }
            let weight = found.reduce(0) { $0 + $1.weight }
            guard !found.isEmpty else { continue }
            result[keyPath: key] = weight > 0
                ? Measure(value: found.reduce(0) { $0 + $1.value * $1.weight } / weight, weight: min(weight, Measure.memory))
                : found[0]
        }
        result.linesLearned = parts.reduce(0) { $0 + $1.linesLearned }
        result.updatedAt = parts.compactMap(\.updatedAt).max()
        return result
    }
}

extension HandwritingProfile {
    // Characters that are the same shape in many hands; one is never taken as a misreading of the other.
    static let lookalikes: [Set<Character>] = [Set("oO0"), Set("lI1|"), Set("sS5"), Set("zZ2"), Set("gq9")]

    // A sample read from plain writing that looks more like another character the writer has written than like this
    // one is a misreading: on Caden's iPad, M's filed as "H" outvoted the lesson's H and typed H's came out as M's.
    // Measured against the lesson's samples when there are any, since those are labeled for certain.
    func looksLikeAnother(_ sample: GlyphSample, not character: Character) -> Character? {
        let shape = HandwritingMath.shapePoints(sample.strokes)
        let own = samples(for: character).filter { $0.strokes != sample.strokes }
        let lessons = own.filter { $0.source == .lesson }
        let reference = lessons.isEmpty ? own : lessons
        let ownDistance: CGFloat
        if let distance = HandwritingMath.median(reference.map { HandwritingMath.sampleDistance(shape, HandwritingMath.shapePoints($0.strokes)) }) {
            ownDistance = distance
        } else if let stock = InkGestureSynthesizer.glyphStrokes(character) {
            ownDistance = HandwritingMath.shapeDistance(shape, HandwritingMath.shapePoints(stock))
        } else {
            return nil
        }
        let group = Self.lookalikes.first { $0.contains(character) } ?? []
        var closest: (Character, CGFloat)?
        for (key, list) in glyphs {
            guard let other = key.first, key.count == 1, other != character, other.lowercased() != character.lowercased(),
                  !group.contains(other), list.count >= 3 else { continue }
            guard let distance = HandwritingMath.median(list.map { HandwritingMath.sampleDistance(shape, HandwritingMath.shapePoints($0.strokes)) })
            else { continue }
            if distance < (closest?.1 ?? .infinity) { closest = (other, distance) }
        }
        guard let closest, closest.1 < ownDistance * Self.misreadMargin else { return nil }
        return closest.0
    }

    // How much nearer another character must be: well inside, so a letter merely written loosely isn't thrown out.
    static let misreadMargin: CGFloat = 0.7
}
