import Foundation
import OSLog
import PencilKit
import Testing
@testable import Etch

private final class BenchFixtureMarker {}

// Real human handwriting (MathWriting 2024, CC BY-NC-SA 4.0, see the fixture's attribution) through the same path as
// MathLiveSuiteTests: cut out by MathRegion from an "=", drawn as the PNG the iPad sends, read, checked, graded.
// Expressions get a synthetic "=" to their right; equations get an "x =" line under them. The always-on test checks
// conversion and the crop; the live test needs ETCH_OLLAMA_URL (+ _MODEL, _TOKEN) and grades against the answer
// computed from the ground-truth LaTeX label. ETCH_BENCH_ONLY=<text> keeps samples whose id, category or label contains it.
@MainActor
struct MathHandwritingBenchmarkTests {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-benchmark")

    struct Fixture: Decodable {
        let dataset: String
        let license: String
        let attribution: String
        let samples: [Sample]
    }

    struct Sample: Decodable {
        let id: String
        let split: String
        let category: String
        let label: String
        let strokes: [[Double]]

        var isEquation: Bool { category == "equation" }
    }

    static let fixture: Fixture? = {
        guard let url = Bundle(for: BenchFixtureMarker.self).url(forResource: "mathwriting-sample", withExtension: "json") else {
            logger.error("mathwriting-sample.json is not in the test bundle")
            return nil
        }
        do {
            return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        } catch {
            logger.error("mathwriting-sample.json failed to decode: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }()

    // MARK: Ink

    private static let pageOrigin = CGPoint(x: 80, y: 150)
    private static let equalsStyle = InkGestureSynthesizer.Style(xHeight: 30, slant: 0, jitter: 0.02, letterSpacing: 0.28, pointsPerSecond: 340, strokeGap: 0.09, seed: 3)

    static func humanStrokes(_ sample: Sample) -> [PKStroke] {
        let base = Date(timeIntervalSinceReferenceDate: 1_000)
        return sample.strokes.compactMap { flat -> PKStroke? in
            let count = flat.count / 3
            guard count >= 2 else { return nil }
            let start = flat[2]
            var last = -Double.infinity
            let points = (0..<count).map { index -> PKStrokePoint in
                let seconds = max((flat[3 * index + 2] - start) / 1000, last + 0.001)
                last = seconds
                return PKStrokePoint(
                    location: CGPoint(x: flat[3 * index] + pageOrigin.x, y: flat[3 * index + 1] + pageOrigin.y),
                    timeOffset: seconds, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
                )
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: base.addingTimeInterval(start / 1000)))
        }
    }

    // The human ink followed by the stroke pair the app treats as the "=" (the last two): at the ink's right edge and
    // mid-height, or for an equation as "x =" under its left edge.
    static func page(for sample: Sample) -> (ink: [PKStroke], all: [PKStroke]) {
        let ink = humanStrokes(sample)
        let frame = InkGestureSynthesizer.bounds(of: ink)
        let lastStart = ink.last?.path.creationDate ?? Date()
        let clock = lastStart.addingTimeInterval(1.2)
        guard sample.isEquation else {
            let drawn = InkGestureSynthesizer.handwriting("=", origin: .zero, style: equalsStyle, start: clock)
            let box = InkGestureSynthesizer.bounds(of: drawn)
            let shift = CGAffineTransform(translationX: frame.maxX + 22 - box.minX, y: frame.midY - box.midY)
            return (ink, ink + drawn.map { PKStroke(ink: $0.ink, path: $0.path, transform: shift, mask: nil) })
        }
        let drawn = InkGestureSynthesizer.handwriting("x =", origin: .zero, style: equalsStyle, start: clock)
        let box = InkGestureSynthesizer.bounds(of: drawn)
        let shift = CGAffineTransform(translationX: frame.minX - box.minX, y: frame.maxY + 56 - box.minY)
        return (ink, ink + drawn.map { PKStroke(ink: $0.ink, path: $0.path, transform: shift, mask: nil) })
    }

    // MARK: Expected answers from the label

    enum Expected {
        case values([String])
        // The answer must differentiate to this (an indefinite integral's integrand), or equal this derivative.
        case antiderivative(of: MathExpression)
        case derivative(of: MathExpression)
        case unknown
    }

    private static let samplePoints: [Double] = [0.41, 0.97, 1.53, 2.2]

    // Writes the implicit products a hand leaves out: "2000sqrt(2)", "35+2n", "n(n+2)", ")(".
    static func explicit(_ calculator: String) -> String {
        var out = calculator.replacingOccurrences(of: " ", with: "")
        out = out.replacingOccurrences(of: #"(\d|\))(?=[A-Za-z(])"#, with: "$1*", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?<![A-Za-z])([xn])(?=\()"#, with: "$1*", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\)(?=[A-Za-z])"#, with: ")*", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?<![A-Za-z])([xn])(?=(sin|cos|tan|ln|log|exp|sqrt|pi|e\^))"#, with: "$1*", options: .regularExpression)
        return out
    }

    static func expression(fromLatex latex: String) -> MathExpression? {
        try? MathExpression(explicit(MathLatex.calculatorSyntax(latex)))
    }

    static func number(_ text: String) -> Double? {
        expression(fromLatex: text).flatMap { try? $0.evaluate() }
    }

    static func shown(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e12 ? String(Int(value)) : String(format: "%.12g", value)
    }

    static func simpson(_ f: MathExpression, variable: String, from a: Double, to b: Double) -> Double? {
        let steps = 4000
        let h = (b - a) / Double(steps)
        var total = 0.0
        for index in 0...steps {
            guard let y = try? f.evaluate([variable: a + Double(index) * h]), y.isFinite else { return nil }
            total += y * (index == 0 || index == steps ? 1 : index % 2 == 1 ? 4 : 2)
        }
        return total * h / 3
    }

    static func expected(for sample: Sample) -> Expected {
        let label = sample.label
        switch sample.category {
        case "arithmetic", "fraction", "root", "power-root":
            guard let value = number(label) else { return .unknown }
            return .values([shown(value)])
        case "definite-integral":
            let pattern = #"^\\int_\{(-?[0-9.]+)\}\^\{(-?[0-9.]+)\}(.+)d([a-z])$"#
            guard let match = label.firstMatch(of: try! Regex(pattern)),
                  let lower = match.output[1].substring.flatMap({ number(String($0)) }),
                  let upper = match.output[2].substring.flatMap({ number(String($0)) }),
                  let integrand = match.output[3].substring.flatMap({ expression(fromLatex: String($0)) }),
                  let variable = match.output[4].substring.map(String.init),
                  let value = simpson(integrand, variable: variable, from: lower, to: upper) else { return .unknown }
            return .values([shown(value)])
        case "indefinite-integral":
            guard label.hasPrefix(#"\int "#), label.hasSuffix("dx"),
                  let integrand = expression(fromLatex: String(label.dropFirst(5).dropLast(2)).replacingOccurrences(of: #"\\cdot\s*$"#, with: "", options: .regularExpression)) else { return .unknown }
            return .antiderivative(of: integrand)
        case "derivative":
            let prefix = #"\frac{d}{dx}"#
            guard label.hasPrefix(prefix), let body = expression(fromLatex: String(label.dropFirst(prefix.count))) else { return .unknown }
            return .derivative(of: body)
        case "sum":
            let pattern = #"^\\sum_\{([a-z])=(\d+)\}\^\{(\d+)\}(.+)$"#
            guard let match = label.firstMatch(of: try! Regex(pattern)),
                  let variable = match.output[1].substring.map(String.init),
                  let lower = match.output[2].substring.flatMap({ Int($0) }),
                  let upper = match.output[3].substring.flatMap({ Int($0) }),
                  let body = match.output[4].substring.flatMap({ expression(fromLatex: String($0)) }) else { return .unknown }
            var total = 0.0
            for index in lower...upper {
                guard let term = try? body.evaluate([variable: Double(index)]) else { return .unknown }
                total += term
            }
            return .values([shown(total)])
        case "equation":
            let sides = label.components(separatedBy: "=")
            guard sides.count == 2, let left = expression(fromLatex: sides[0]), let right = expression(fromLatex: sides[1]) else { return .unknown }
            func residual(_ x: Double) -> Double? {
                guard let l = try? left.evaluate(["x": x]), let r = try? right.evaluate(["x": x]) else { return nil }
                return l - r
            }
            var roots: [Double] = []
            var x = -200.0
            while x < 200 {
                if let a = residual(x), let b = residual(x + 0.01), a == 0 || a * b < 0 {
                    var (lo, hi) = (x, x + 0.01)
                    for _ in 0..<80 {
                        let mid = (lo + hi) / 2
                        if let m = residual(mid), let l = residual(lo), m * l <= 0 { hi = mid } else { lo = mid }
                    }
                    let root = (lo + hi) / 2
                    if !roots.contains(where: { abs($0 - root) < 1e-6 }) { roots.append(root) }
                }
                x += 0.01
            }
            return roots.isEmpty ? .unknown : .values(roots.map { shown(($0 * 1e9).rounded() / 1e9) })
        default:
            return .unknown
        }
    }

    // MARK: Grading

    // The answer line with a leading "x = " and a trailing "+ C" removed.
    private static func bare(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if let range = text.range(of: #"^[A-Za-z]\s*=\s*"#, options: .regularExpression) { text.removeSubrange(range) }
        if let range = text.range(of: #"\s*\+\s*C$"#, options: .regularExpression) { text.removeSubrange(range) }
        return text
    }

    enum Grade: Equatable {
        case right
        case wrong(String)
        case ungradable(String)
    }

    static func grade(_ offered: [String], against expected: Expected) -> Grade {
        let lines = offered.map(bare)
        switch expected {
        case .unknown:
            return .ungradable("no expected answer could be computed from the label")
        case .values(let wanted):
            let items = lines.flatMap { $0.components(separatedBy: ", ") }
            for item in items where expression(fromLatex: item) == nil && number(item) == nil {
                return .ungradable("offered '\(item)' does not parse")
            }
            // The app shows decimals to 6 significant figures, so one number is compared with that much slack.
            if wanted.count == 1, items.count == 1, let target = number(wanted[0]), let got = number(items[0]) {
                return abs(got - target) <= 1e-5 * max(1, abs(target)) ? .right : .wrong("expected \(wanted[0])")
            }
            return MathLiveSuiteTests.grade(items.map { explicit(MathLatex.calculatorSyntax($0)) }, against: wanted) ? .right : .wrong("expected \(wanted.joined(separator: "; "))")
        case .antiderivative(let integrand):
            guard let line = lines.first, lines.count == 1, let answer = expression(fromLatex: line) else {
                return .ungradable("offered \(lines.joined(separator: "; ")) does not parse as one expression")
            }
            return slope(of: answer, matches: integrand) ? .right : .wrong("offered antiderivative does not differentiate to the integrand")
        case .derivative(let body):
            guard let line = lines.first, lines.count == 1, let answer = expression(fromLatex: line) else {
                return .ungradable("offered \(lines.joined(separator: "; ")) does not parse as one expression")
            }
            return slope(of: body, matches: answer) ? .right : .wrong("offered derivative differs from the derivative of the label")
        }
    }

    // True when the central-difference slope of `function` equals `target` at every sample point.
    private static func slope(of function: MathExpression, matches target: MathExpression) -> Bool {
        let h = 1e-5
        for x in samplePoints {
            guard let up = try? function.evaluate(["x": x + h]), let down = try? function.evaluate(["x": x - h]),
                  let want = try? target.evaluate(["x": x]), up.isFinite, down.isFinite, want.isFinite else { return false }
            if abs((up - down) / (2 * h) - want) > 1e-4 * max(1, abs(want)) { return false }
        }
        return true
    }

    // MARK: Unit tests (always on)

    @Test func fixtureLoadsWithLicenseAndSamples() throws {
        let fixture = try #require(Self.fixture)
        print("ETCH-BENCH fixture: \(fixture.dataset); \(fixture.license); \(fixture.samples.count) samples")
        #expect(fixture.license.contains("CC BY-NC-SA"))
        #expect(fixture.attribution.contains("Google"))
        #expect(fixture.samples.count >= 50)
        #expect(Set(fixture.samples.map(\.category)).count >= 8)
    }

    @Test func everyLabelHasAComputableExpectedAnswer() throws {
        let fixture = try #require(Self.fixture)
        for sample in fixture.samples {
            if case .unknown = Self.expected(for: sample) {
                print("ETCH-BENCH NO-EXPECTED \(sample.id) [\(sample.category)] \(sample.label)")
                Issue.record("no expected answer for \(sample.id) [\(sample.category)] \(sample.label)")
            }
        }
    }

    @Test func gradingTellsRightFromWrong() throws {
        func sample(_ category: String, _ label: String) -> Sample {
            Sample(id: "t", split: "t", category: category, label: label, strokes: [])
        }
        #expect(Self.grade(["27/4"], against: Self.expected(for: sample("arithmetic", #"\frac{3}{4}\cdot9"#))) == .right)
        #expect(Self.grade(["28/4"], against: Self.expected(for: sample("arithmetic", #"\frac{3}{4}\cdot9"#))) != .right)
        #expect(Self.grade(["2828.43"], against: Self.expected(for: sample("root", #"2000\sqrt{2}"#))) == .right)
        #expect(Self.grade(["2828.5"], against: Self.expected(for: sample("root", #"2000\sqrt{2}"#))) != .right)
        #expect(Self.grade(["2 sqrt(2)"], against: Self.expected(for: sample("root", #"\sqrt{8}"#))) == .right)
        #expect(Self.grade(["625/3"], against: Self.expected(for: sample("definite-integral", #"\int_{2}^{5}x^{2}dx"#))) == .wrong("expected 39"))
        #expect(Self.grade(["39"], against: Self.expected(for: sample("definite-integral", #"\int_{2}^{5}x^{2}dx"#))) == .right)
        #expect(Self.grade(["x^4/4 + 4x + C"], against: Self.expected(for: sample("indefinite-integral", #"\int x^{3}+4dx"#))) == .right)
        #expect(Self.grade(["x^4/4 + C"], against: Self.expected(for: sample("indefinite-integral", #"\int x^{3}+4dx"#))) != .right)
        #expect(Self.grade(["2x cos(x^2)"], against: Self.expected(for: sample("derivative", #"\frac{d}{dx}(sin(x^{2}))"#))) == .right)
        #expect(Self.grade(["cos(x^2)"], against: Self.expected(for: sample("derivative", #"\frac{d}{dx}(sin(x^{2}))"#))) != .right)
        #expect(Self.grade(["0"], against: Self.expected(for: sample("derivative", #"\frac{d}{dx}7"#))) == .right)
        #expect(Self.grade(["200"], against: Self.expected(for: sample("sum", #"\sum_{n=6}^{9}35+2n"#))) == .right)
        #expect(Self.grade(["8/3"], against: Self.expected(for: sample("equation", "8=3x"))) == .right)
        #expect(Self.grade(["x = 8/3"], against: Self.expected(for: sample("equation", "8=3x"))) == .right)
        #expect(Self.grade(["3"], against: Self.expected(for: sample("equation", "8=3x"))) != .right)
        #expect(Self.grade(["12"], against: Self.expected(for: sample("equation", "0=x-12"))) == .right)
    }

    // Crop misses found so far in MathRegion (kept so a fix or a regression shows up as a changed set). Causes:
    //  a) the "d" before a final "x" sits above the "=" row's centre, so "x" alone reads as "x =" (solve-for or no region)
    //  b) gaps over max(48, 1.2 lines) split wide-spaced writing
    //  c) limits or a numerator more than 0.8 lines above or below their sign or bar are left out
    //  d) an integral sign and its limits are not joined to an integrand that starts far right of the upper limit
    //  e) a fraction bar much shorter than its numerator and denominator leaves no seed on the "=" line
    static let knownCropMisses: Set<String> = []

    @Test func everySampleConvertsAndIsCroppedWhole() throws {
        let fixture = try #require(Self.fixture)
        var misses: [String] = []
        for sample in fixture.samples {
            let (ink, all) = Self.page(for: sample)
            #expect(ink.count == sample.strokes.count, "\(sample.id): \(sample.strokes.count - ink.count) strokes did not convert")
            #expect(ink.allSatisfy { $0.path.count >= 2 && $0.renderBounds.width.isFinite && $0.renderBounds.height.isFinite }, "\(sample.id): a stroke has no extent")
            let records = all.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            let equalsBounds = equals.reduce(CGRect.null) { $0.union($1.bounds) }
            guard let region = MathRegion.region(leftOf: equalsBounds, equalsStrokes: equals, in: Array(records.dropLast(2))) else {
                misses.append(sample.id)
                print("ETCH-BENCH CROP-MISS \(sample.id) [\(sample.category)] \(sample.label): no region found")
                continue
            }
            let taken = Set(region.strokes.map(\.id))
            let missing = records.filter { !taken.contains($0.id) }
            let expectedRequest: MathRegion.Region.Request = sample.isEquation ? .solveFor : .equals
            if !missing.isEmpty || region.request != expectedRequest {
                misses.append(sample.id)
                let box = missing.reduce(CGRect.null) { $0.union($1.bounds) }
                let ink = InkGestureSynthesizer.bounds(of: ink)
                print("ETCH-BENCH CROP-MISS \(sample.id) [\(sample.category)] \(sample.label): \(missing.count) of \(records.count) strokes outside the crop, request \(region.request), missing at x \(Int(box.minX - ink.minX))...\(Int(box.maxX - ink.minX)) y \(Int(box.minY - ink.minY))...\(Int(box.maxY - ink.minY)) of an ink \(Int(ink.width))x\(Int(ink.height)) pt")
            }
        }
        print("ETCH-BENCH crop: \(fixture.samples.count - misses.count) whole, \(misses.count) missed \(misses)")
        #expect(Set(misses) == Self.knownCropMisses, "crop misses changed: now \(misses.sorted())")
    }

    // MARK: Live (ETCH_OLLAMA_URL)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_OLLAMA_URL"] != nil), .timeLimit(.minutes(60)))
    func realHandwritingThroughTheTunnel() async throws {
        let environment = ProcessInfo.processInfo.environment
        let fixture = try #require(Self.fixture)
        let url = try #require(MathEngine.normalizedURL(environment["ETCH_OLLAMA_URL"] ?? "") ?? URL(string: environment["ETCH_OLLAMA_URL"] ?? ""))
        let model = environment["ETCH_OLLAMA_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? OllamaMathReader.defaultModel
        let reader = OllamaMathReader(server: .init(baseURL: url, model: model, token: environment["ETCH_OLLAMA_TOKEN"]))
        let folder = FileManager.default.temporaryDirectory.appending(path: "etch-bench")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = environment["ETCH_BENCH_ONLY"]
        var right = 0, wrong: [String] = [], missed = 0, ungraded: [String] = []
        var reasons: [String: Int] = [:]
        var byCategory: [String: (right: Int, wrong: Int, miss: Int)] = [:]
        var tried = 0
        func miss(_ category: String, _ reason: String) {
            missed += 1
            reasons[reason, default: 0] += 1
            byCategory[category, default: (0, 0, 0)].miss += 1
        }
        for sample in fixture.samples where only == nil || [sample.id, sample.category, sample.label].contains(where: { $0.contains(only!) }) {
            tried += 1
            let name = "\(sample.id) [\(sample.category)] \(sample.label)"
            let (_, all) = Self.page(for: sample)
            let records = all.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            let equalsBounds = equals.reduce(CGRect.null) { $0.union($1.bounds) }
            guard let region = MathRegion.region(leftOf: equalsBounds, equalsStrokes: equals, in: Array(records.dropLast(2))) else {
                miss(sample.category, "no region found")
                print("ETCH-BENCH MISS  \(name): no region found before the =")
                continue
            }
            let outside = records.count - region.strokes.count
            let ids = Set(region.strokes.map(\.id))
            guard let picture = MathRegion.picture(of: all.filter { ids.contains(InkGestureSession.record(for: $0).id) }) else {
                miss(sample.category, "no picture")
                print("ETCH-BENCH MISS  \(name): no picture")
                continue
            }
            try picture.write(to: folder.appending(path: "\(sample.id).png"))
            let hint: MathHint = region.request == .solveFor ? .solveFor(variable: nil) : .equals
            let started = ContinuousClock.now
            _ = hint
            do {
                // Exactly the notebook's path, second look included unless ETCH_SECOND_LOOK=0.
                let result = await MathSolver.solve(
                    strokes: all.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                    region: region,
                    reader: { try await reader.read(image: $0, hint: $1) },
                    secondLook: environment["ETCH_SECOND_LOOK"] != "0",
                    transcribe: Self.transcriber(environment)
                )
                let context = "\(name) (\(outside) outside the crop, \(ContinuousClock.now - started))"
                guard case .answer(let offered, let reading) = result else {
                    if case .noAnswer(let status, let reading) = result {
                        let reason = status ?? "quiet"
                        miss(sample.category, reading.map { "\($0.kind.rawValue) \(reason)" } ?? reason)
                        print("ETCH-BENCH MISS  \(context) read \(reading.map { $0.plainProblem ?? $0.latex } ?? "-") -> \(reason)")
                    }
                    continue
                }
                let read = reading.plainProblem ?? reading.latex
                switch Self.grade(offered, against: Self.expected(for: sample)) {
                case .right:
                    right += 1
                    byCategory[sample.category, default: (0, 0, 0)].right += 1
                    print("ETCH-BENCH RIGHT \(context) read \(read) -> \(offered.joined(separator: "; "))")
                case .wrong(let why):
                    wrong.append(sample.id)
                    byCategory[sample.category, default: (0, 0, 0)].wrong += 1
                    print("ETCH-BENCH WRONG \(context) read \(read) [\(reading.kind.rawValue)] -> \(offered.joined(separator: "; ")): \(why)")
                case .ungradable(let why):
                    ungraded.append(sample.id)
                    print("ETCH-BENCH UNGRADED \(context) read \(read) -> \(offered.joined(separator: "; ")): \(why)")
                }
            }
        }
        for (category, counts) in byCategory.sorted(by: { $0.key < $1.key }) {
            print("ETCH-BENCH category \(category): \(counts.right) right, \(counts.wrong) WRONG, \(counts.miss) miss")
        }
        for (reason, count) in reasons.sorted(by: { $0.value > $1.value }) { print("ETCH-BENCH miss reason x\(count): \(reason)") }
        print("ETCH-BENCH \(model): \(right) RIGHT, \(wrong.count) WRONG \(wrong), \(missed) MISS, \(ungraded.count) UNGRADED \(ungraded), of \(tried)")
        #expect(wrong.isEmpty, "answers offered that don't match the label's answer: \(wrong)")
    }

    // The device's own recognizer, as the notebook passes it; ETCH_DIGIT_CHECK=0 measures without it.
    static func transcriber(_ environment: [String: String]) -> MathSolver.Transcriber? {
        guard environment["ETCH_DIGIT_CHECK"] != "0" else { return nil }
        return { strokes in
            await InkGestureTextRecognizer().recognizedText(drawing: PKDrawing(strokes: strokes), strokeIDs: Set(strokes.map(\.id)))
        }
    }
}
