import Foundation

// A plain decimal numeral ("3", "-0.25", "2.4142"), which says how precisely it was written.
struct DecimalLiteral: Equatable, Sendable {
    let decimals: Int
    let significantDigits: Int
    // Scientific notation's power of ten: "6.022e23", "6.022×10^23", "1.6*10^(-19)". Zero for a plain decimal.
    var exponent = 0
    let value: Double
    // The same number held exactly in base ten, so "6.02e23" writes out as 602000000000000000000000.
    let decimalValue: Decimal?

    init?(_ text: String) {
        var body = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if let match = body.wholeMatch(of: #/(.+?)\s*(?:[eE]|(?:[×x*·]\s*10\s*\^))\s*\(?\s*([-+−]?\d+)\s*\)?/#) {
            guard let mantissa = DecimalLiteral(String(match.output.1)), mantissa.exponent == 0,
                  let power = Int(match.output.2.replacingOccurrences(of: "−", with: "-")) else { return nil }
            decimals = mantissa.decimals
            significantDigits = mantissa.significantDigits
            exponent = power
            value = mantissa.value * Foundation.pow(10, Double(power))
            decimalValue = mantissa.decimalValue.map { Decimal(sign: .plus, exponent: power, significand: $0) }
            return
        }
        guard let plain = Double(body.replacingOccurrences(of: "−", with: "-")) else { return nil }
        value = plain
        decimalValue = Decimal(string: body.replacingOccurrences(of: "−", with: "-"), locale: Locale(identifier: "en_US_POSIX"))
        if body.first == "-" || body.first == "+" || body.first == "−" { body = body.dropFirst() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard parts.count == 1 || !fraction.isEmpty else { return nil }
        decimals = fraction.count
        significantDigits = (parts[0] + fraction).drop { $0 == "0" }.count
    }

    var halfUnit: Double { 0.5 * Foundation.pow(10, Double(exponent - decimals)) }
    // Four significant figures with a point (the prompt's rounding), or three after at least three places ("0.739");
    // in scientific notation, three ("6.02e23" is Avogadro's number rounded).
    var isApproximation: Bool {
        guard decimals >= 1 else { return false }
        return exponent != 0 ? significantDigits >= 3 : significantDigits >= 4 || (decimals >= 3 && significantDigits >= 3)
    }
}

// Ascending coefficients with negligible leading terms trimmed against the scale of the two sides they came from, so
// rounding dust in "x + 0.1 + 0.2 = x + 0.3" doesn't turn an identity into "no solution".
struct Polynomial: Equatable, Sendable {
    struct Root: Equatable, Sendable {
        let value: Double
        // A root where the polynomial touches zero without crossing (even multiplicity).
        let touching: Bool
    }

    let coefficients: [Double]

    init(coefficients: [Double]) {
        let scale = coefficients.map(abs).max() ?? 0
        self.init(trimming: coefficients, scale: scale)
    }

    // Each coefficient trimmed against its own scale (MathExpression.polynomialScales of each side, added), so one
    // large coefficient can't erase a small real one: against the largest, "x^2 = 1e40" lost its x^2 and had no
    // solution.
    init(subtracting right: [Double], from left: [Double], scales: [Double]) {
        var difference = Array(repeating: 0.0, count: max(left.count, right.count))
        for (i, c) in left.enumerated() { difference[i] += c }
        for (i, c) in right.enumerated() { difference[i] -= c }
        let trimmed = difference.enumerated().map { i, c in abs(c) <= 1e-12 * (i < scales.count ? scales[i] : 0) ? 0 : c }
        self.init(trimming: trimmed, scale: 0)
    }

    static func scales(_ left: [Double], _ right: [Double]) -> [Double] {
        (0..<max(left.count, right.count)).map { (($0 < left.count) ? left[$0] : 0) + (($0 < right.count) ? right[$0] : 0) }
    }

    private init(trimming raw: [Double], scale: Double) {
        var trimmed = raw.map { abs($0) <= 1e-12 * scale ? 0 : $0 }
        while trimmed.count > 1, trimmed.last == 0 { trimmed.removeLast() }
        coefficients = trimmed.isEmpty ? [0] : trimmed
    }

    var degree: Int { coefficients.count - 1 }
    var isZero: Bool { coefficients.allSatisfy { $0 == 0 } }

    func callAsFunction(_ x: Double) -> Double {
        coefficients.reversed().reduce(0) { $0 * x + $1 }
    }

    private func magnitude(at x: Double) -> Double {
        coefficients.reversed().reduce(0) { $0 * abs(x) + abs($1) }
    }

    // The polynomial is monotonic between consecutive real roots of its derivative, so each such interval holds at
    // most one crossing, found by bisection. A critical point where the value is zero to rounding is a touching root,
    // which a sign-change scan alone would miss.
    func realRoots() -> [Root] {
        guard degree >= 1 else { return [] }
        if degree == 1 { return [Root(value: -coefficients[0] / coefficients[1], touching: false)] }
        // Already trimmed: trimming again against the largest term would drop a small real slope and lose roots.
        let derivative = Polynomial(trimming: (1...degree).map { Double($0) * coefficients[$0] }, scale: 0)
        let critical = derivative.realRoots().map(\.value).sorted()
        let leading = coefficients[degree]
        let bound = 1 + (coefficients.dropLast().map { abs($0 / leading) }.max() ?? 0)
        let points = [-bound] + critical.filter { $0 > -bound && $0 < bound } + [bound]
        var crossings: [Double] = []
        for (a, b) in zip(points, points.dropFirst()) where a < b {
            let fa = self(a), fb = self(b)
            guard fa != 0, fb != 0, (fa < 0) != (fb < 0) else { continue }
            crossings.append(bisect(a, b, fa))
        }
        var roots = crossings.map { Root(value: $0, touching: false) }
        for c in critical where abs(self(c)) <= 1e-9 * magnitude(at: c) {
            let nearCrossing = crossings.contains { abs($0 - c) <= 1e-6 * max(1, abs(c)) }
            let duplicate = roots.contains { $0.touching && abs($0.value - c) <= 1e-12 * max(1, abs(c)) }
            if !nearCrossing, !duplicate { roots.append(Root(value: c, touching: true)) }
        }
        return roots.sorted { $0.value < $1.value }
    }

    private func bisect(_ a: Double, _ b: Double, _ fa: Double) -> Double {
        var low = a, high = b, fLow = fa
        for _ in 0..<200 {
            let mid = (low + high) / 2
            guard mid > low, mid < high else { break }
            let fMid = self(mid)
            if fMid == 0 { return mid }
            if (fMid < 0) == (fLow < 0) {
                low = mid
                fLow = fMid
            } else {
                high = mid
            }
        }
        return (low + high) / 2
    }
}

// Adaptive Gauss-Kronrod (7-15 point), which never evaluates the endpoints, so integrable endpoint singularities such
// as ln(x) on [0, 1] work. Infinite bounds are mapped onto finite ones.
enum Quadrature {
    enum Result: Equatable, Sendable {
        case converged(value: Double, error: Double)
        case notConverged(value: Double, error: Double)
        case nonFinite(at: Double)
    }

    private static let kronrodNodes: [Double] = [
        0.991455371120812639206854697526329, 0.949107912342758524526189684047851,
        0.864864423359769072789712788640926, 0.741531185599394439863864773280788,
        0.586087235467691130294144845693013, 0.405845151377397166906606412076961,
        0.207784955007898467600689403773245, 0,
    ]
    private static let kronrodWeights: [Double] = [
        0.022935322010529224963732008058970, 0.063092092629978553290700663189204,
        0.104790010322250183839876322541518, 0.140653259715525918745189590510238,
        0.169004726639267902826583426598550, 0.190350578064785409913256402421014,
        0.204432940075298892414161999234649, 0.209482141084727828012999174891714,
    ]
    // Gauss weights for the Kronrod nodes at odd indices (1, 3, 5) and the center.
    private static let gaussWeights: [Double] = [
        0.129484966168869693270611432679082, 0.279705391489276667901467771423780,
        0.381830050505118944950369775488975, 0.417959183673469387755102040816327,
    ]

    struct Piece: Equatable, Sendable {
        let low: Double
        let high: Double
        let result: Result
    }

    // A point where the integrand isn't finite inside the interval (sin(x)/x at 0, 1/sqrt(abs(x)) at 0) may still be
    // integrable around; the rule never evaluates endpoints, so splitting there lets each side converge on its own.
    static func integrateSplitting(from a: Double, to b: Double, depth: Int = 0, scan: Int = 0,
                                   _ f: (Double) -> Double) -> [Piece] {
        var worst: (Double, Double)?
        let result = integrate(from: a, to: b, maximumIntervals: 2000, scan: scan, worst: &worst, f)
        if case .nonFinite(let x) = result, depth < 4, x > min(a, b), x < max(a, b) {
            return integrateSplitting(from: a, to: x, depth: depth + 1, scan: scan, f)
                + integrateSplitting(from: x, to: b, depth: depth + 1, scan: scan, f)
        }
        return [Piece(low: a, high: b, result: result)]
    }

    static func combine(_ pieces: [Piece]) -> Result {
        var value = 0.0, error = 0.0, converged = true
        for piece in pieces {
            switch piece.result {
            case .nonFinite(let x): return .nonFinite(at: x)
            case .notConverged(let v, let e):
                converged = false
                value += v
                error += e
            case .converged(let v, let e):
                value += v
                error += e
            }
        }
        return converged ? .converged(value: value, error: error) : .notConverged(value: value, error: error)
    }

    // Divergence shows as an estimate that keeps growing as the budget doubles (1/x on [0, 1] adds about ln 2 per
    // halving at 0); a hard but convergent integral settles instead. Within 400 halvings no point is closer than 1e-120
    // to the singularity, so an integrand overflowing there grows at least like x^-2.5 and can't be integrable.
    static func diverges(from a: Double, to b: Double, _ f: (Double) -> Double) -> Bool {
        var magnitudes: [Double] = []
        for budget in [100, 200, 400] {
            switch integrate(from: a, to: b, maximumIntervals: budget, f) {
            case .notConverged(let value, _): magnitudes.append(abs(value))
            case .nonFinite(let x): return f(x).isInfinite
            case .converged: return false
            }
        }
        return magnitudes[0] < magnitudes[1] && magnitudes[1] < magnitudes[2] && magnitudes[2] - magnitudes[0] > 1
    }

    static func integrate(from a: Double, to b: Double, maximumIntervals: Int = 2000,
                          _ f: (Double) -> Double) -> Result {
        var worst: (Double, Double)?
        return integrate(from: a, to: b, maximumIntervals: maximumIntervals, worst: &worst, f)
    }

    // Where refinement was still concentrated when the budget ran out: the neighborhood of a singularity.
    static func troubleSpot(from a: Double, to b: Double, _ f: (Double) -> Double) -> (Double, Double)? {
        var worst: (Double, Double)?
        guard case .notConverged = integrate(from: a, to: b, maximumIntervals: 2000, worst: &worst, f) else { return nil }
        return worst
    }

    // Samples a converged answer is checked against, for integrals not nested in another: a peak narrower than the
    // first panels can sit between every node, and the rule then calls the integrand 0 there (e^(-(x-30)^2) over the
    // whole line came out 0).
    static let peakScan = 2048

    private static func integrate(from a: Double, to b: Double, maximumIntervals: Int, scan: Int = 0,
                                  worst: inout (Double, Double)?, _ f: (Double) -> Double) -> Result {
        if a == b { return .converged(value: 0, error: 0) }
        if a > b {
            switch integrate(from: b, to: a, maximumIntervals: maximumIntervals, scan: scan, worst: &worst, f) {
            case .converged(let value, let error): return .converged(value: -value, error: error)
            case .notConverged(let value, let error): return .notConverged(value: -value, error: error)
            case .nonFinite(let x): return .nonFinite(at: x)
            }
        }
        // x(t) and dx/dt for each kind of bound; t stays inside its interval because the rule skips endpoints.
        let map: (Double) -> (x: Double, weight: Double)
        let range: (Double, Double)
        switch (a.isInfinite, b.isInfinite) {
        case (false, false):
            map = { ($0, 1) }
            range = (a, b)
        case (false, true):
            map = { t in (a + t / (1 - t), 1 / ((1 - t) * (1 - t))) }
            range = (0, 1)
        case (true, false):
            map = { t in (b - (1 - t) / t, 1 / (t * t)) }
            range = (0, 1)
        case (true, true):
            map = { t in (t / (1 - t * t), (1 + t * t) / ((1 - t * t) * (1 - t * t))) }
            range = (-1, 1)
        }

        struct Piece {
            let low: Double, high: Double, value: Double, error: Double
        }
        var nonFiniteAt: Double?
        // The largest |f| the rule has seen, which a peak it missed would exceed.
        var largest = 0.0
        func rule(_ low: Double, _ high: Double) -> Piece? {
            let center = (low + high) / 2, half = (high - low) / 2
            var kronrod = 0.0, gauss = 0.0
            for (i, node) in kronrodNodes.enumerated() {
                let points = node == 0 ? [center] : [center - half * node, center + half * node]
                for t in points {
                    let (x, weight) = map(t)
                    let y = f(x) * weight
                    guard y.isFinite else {
                        nonFiniteAt = x
                        return nil
                    }
                    largest = max(largest, abs(y))
                    kronrod += kronrodWeights[i] * y
                    if i % 2 == 1 { gauss += gaussWeights[i / 2] * y }
                }
            }
            return Piece(low: low, high: high, value: kronrod * half, error: abs(kronrod - gauss) * half)
        }

        var pieces: [Piece] = []
        let width = range.1 - range.0
        for k in 0..<4 {
            let low = range.0 + width * Double(k) / 4, high = k == 3 ? range.1 : range.0 + width * Double(k + 1) / 4
            guard let piece = rule(low, high) else { return .nonFinite(at: nonFiniteAt ?? .nan) }
            pieces.append(piece)
        }
        var rescans = 0
        while true {
            let value = pieces.reduce(0) { $0 + $1.value }
            let error = pieces.reduce(0) { $0 + $1.error }
            if error <= max(1e-12 * abs(value), 1e-14) {
                guard scan > 0, let peak = unseenPeak(range, cells: scan, above: largest, { let (x, w) = map($0); return f(x) * w })
                else { return .converged(value: value, error: error) }
                rescans += 1
                guard rescans <= 8, pieces.count + 2 < maximumIntervals,
                      let index = pieces.firstIndex(where: { $0.low < peak.t && peak.t < $0.high }) else {
                    worst = (map(peak.t - peak.cell).x, map(peak.t + peak.cell).x)
                    return .notConverged(value: value, error: error)
                }
                // The piece holding the peak, cut around it so the rule's nodes land on it.
                let piece = pieces[index]
                let cuts = [piece.low, max(piece.low, peak.t - peak.cell), min(piece.high, peak.t + peak.cell), piece.high]
                var parts: [Piece] = []
                for (low, high) in zip(cuts, cuts.dropFirst()) where high > low {
                    guard let part = rule(low, high) else { return .nonFinite(at: nonFiniteAt ?? .nan) }
                    parts.append(part)
                }
                pieces.replaceSubrange(index...index, with: parts)
                continue
            }
            guard let largest = pieces.indices.max(by: { pieces[$0].error < pieces[$1].error }) else {
                return .notConverged(value: value, error: error)
            }
            let piece = pieces[largest]
            guard pieces.count < maximumIntervals else {
                worst = (map(piece.low).x, map(piece.high).x)
                return .notConverged(value: value, error: error)
            }
            let mid = (piece.low + piece.high) / 2
            // No width floor: an integrable singularity such as 1/sqrt(x) at 0 needs dozens of halvings to converge.
            guard mid > piece.low, mid < piece.high else {
                worst = (map(piece.low).x, map(piece.high).x)
                return .notConverged(value: value, error: error)
            }
            guard let left = rule(piece.low, mid), let right = rule(mid, piece.high) else {
                return .nonFinite(at: nonFiniteAt ?? .nan)
            }
            pieces[largest] = left
            pieces.append(right)
        }
    }
}

extension Quadrature {
    // The middle of each of `cells` equal cells of `range`, where |g| is over 4 times the largest the rule saw (any
    // nonzero value when it saw only zeros): the biggest such point, or nil.
    static func unseenPeak(_ range: (Double, Double), cells: Int, above largest: Double,
                           _ g: (Double) -> Double) -> (t: Double, cell: Double)? {
        let cell = (range.1 - range.0) / Double(cells)
        var best: (t: Double, size: Double)?
        for index in 0..<cells {
            let t = range.0 + cell * (Double(index) + 0.5)
            let size = abs(g(t))
            guard size.isFinite, size > 4 * largest, size > (best?.size ?? 0) else { continue }
            best = (t, size)
        }
        return best.map { ($0.t, cell) }
    }
}

// SplitMix64, so sample points are the same on every run and a failure can be replayed.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform(_ low: Double, _ high: Double) -> Double {
        low + (high - low) * Double(next() >> 11) / Double(1 << 53)
    }
}
