import OSLog
import PencilKit
@testable import Etch

// Real human handwriting (MathWriting 2024, CC BY-NC-SA 4.0, see the fixture's attribution) as the app would see it:
// expressions get a synthetic "=" to their right, equations an "x =" line under them, and each label gives the answer
// to grade against. MathHandwritingBenchmarkTests checks the conversion and crop; MathHandwritingLiveTests reads them.
@MainActor
enum MathWritingSamples {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-benchmark")

    struct DataSet: Decodable {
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

    static let fixture: DataSet? = {
        do {
            return try Fixture.json("mathwriting-sample", as: DataSet.self)
        } catch {
            logger.error("mathwriting-sample.json failed to load: \(String(describing: error), privacy: .public)")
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
        let frame = ink.renderBounds
        let lastStart = ink.last?.path.creationDate ?? Date()
        let clock = lastStart.addingTimeInterval(1.2)
        guard sample.isEquation else {
            let drawn = InkGestureSynthesizer.handwriting("=", origin: .zero, style: equalsStyle, start: clock)
            let box = drawn.renderBounds
            let shift = CGAffineTransform(translationX: frame.maxX + 22 - box.minX, y: frame.midY - box.midY)
            return (ink, ink + drawn.map { PKStroke(ink: $0.ink, path: $0.path, transform: shift, mask: nil) })
        }
        let drawn = InkGestureSynthesizer.handwriting("x =", origin: .zero, style: equalsStyle, start: clock)
        let box = drawn.renderBounds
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
            return MathGrading.grade(items.map { explicit(MathLatex.calculatorSyntax($0)) }, against: wanted) ? .right : .wrong("expected \(wanted.joined(separator: "; "))")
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
}
