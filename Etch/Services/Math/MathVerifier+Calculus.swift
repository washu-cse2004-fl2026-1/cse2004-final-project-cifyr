import Foundation
import OSLog

extension MathVerifier {
    static func checkDerivative(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let function = try parse(reading.expression, "expression")
        let derivative = try parse(answer.expression, "answer.expression")
        let variable = try resolveVariable(reading.variable, function.variables.union(derivative.variables))
        try compareDerivative(of: function, with: derivative, variable: variable, label: "the derivative")
        try checkExpressionDisplay(display, matches: derivative, withConstant: false)
    }

    // An antiderivative is right when its derivative is the integrand; a "+ C" in it is just another parameter.
    // Σ n read as an integral comes back as "∫ n d?" or "∫ n dx": the integrand doesn't use the variable of integration.
    private static func requireIntegrationVariable(_ named: String?, _ integrand: MathExpression, _ variable: String) throws {
        if named == nil || named?.trimmingCharacters(in: .whitespaces).isEmpty == true, integrand.variables.count == 1,
           variable != "x" {
            throw Stop.rejected("no differential was read and the integrand uses \(variable), not x; it may not be an integral")
        }
        if !integrand.variables.isEmpty, !integrand.variables.contains(variable) {
            throw Stop.rejected("the integrand doesn't use \(variable), the variable of integration; it may be misread")
        }
    }

    static func checkIndefiniteIntegral(_ reading: MathReading, _ answer: MathReading.Answer,
                                                _ display: [String]) throws {
        let integrand = try parse(reading.expression, "expression")
        let antiderivative = try parse(answer.expression, "answer.expression")
        let variable = try resolveVariable(reading.variable, integrand.variables.union(antiderivative.variables))
        try requireIntegrationVariable(reading.variable, integrand, variable)
        try compareDerivative(of: antiderivative, with: integrand, variable: variable,
                              label: "the derivative of the antiderivative")
        try checkExpressionDisplay(display, matches: antiderivative, withConstant: true)
    }

    static func compareDerivative(of function: MathExpression, with target: MathExpression, variable: String,
                                          label: String) throws {
        let parameters = function.variables.union(target.variables).subtracting([variable]).sorted()
        var generator = SplitMix64(seed: 0xD1FF)
        var agreed: [Double] = []
        var unusable = 0
        var attempt = 0
        while agreed.count < 6, attempt < 400 {
            let x = samplePoint(attempt, &generator)
            attempt += 1
            var binding = Dictionary(uniqueKeysWithValues: parameters.map { ($0, generator.uniform(0.5, 2.5)) })
            guard let estimate = numericDerivative(function, variable, x, binding) else {
                unusable += 1
                continue
            }
            binding[variable] = x
            guard let expected = try? target.evaluate(binding), expected.isFinite else {
                unusable += 1
                continue
            }
            let tolerance = 1e-4 * max(abs(estimate.value), abs(expected)) + estimate.noise
            logger.debug("At \(variable) = \(x): numeric \(estimate.value), expected \(expected), tolerance \(tolerance)")
            guard abs(estimate.value - expected) <= tolerance else {
                throw Stop.rejected("at \(variable) = \(format(x)), \(label) is \(format(estimate.value)) but the "
                    + "comparison gives \(format(expected))")
            }
            agreed.append(x)
        }
        logger.debug("\(label) agreed at \(agreed.count) points; \(unusable) points were undefined or near a singularity")
        guard agreed.count >= 4 else {
            throw Stop.unverifiable("only \(agreed.count) sample points were defined for both sides")
        }
    }

    private struct DerivativeEstimate {
        let value: Double
        // Rounding error in the difference quotient, which dominates when the derivative is near zero.
        let noise: Double
    }

    // A five-point central difference, taken twice with different steps; disagreement means the point sits near a
    // singularity or a kink and is skipped rather than trusted.
    private static func numericDerivative(_ expression: MathExpression, _ variable: String, _ x: Double,
                                          _ binding: [String: Double]) -> DerivativeEstimate? {
        var scale = 0.0
        func f(_ t: Double) -> Double? {
            var full = binding
            full[variable] = t
            guard let value = try? expression.evaluateDetailed(full), value.value.isFinite, !value.overflowed,
                  !value.inconclusive else {
                return nil
            }
            scale = max(scale, abs(value.value))
            return value.value
        }
        func fivePoint(_ h: Double) -> Double? {
            guard let a = f(x - 2 * h), let b = f(x - h), let c = f(x + h), let d = f(x + 2 * h) else { return nil }
            return (a - 8 * b + 8 * c - d) / (12 * h)
        }
        let h = 1e-3 * max(1, abs(x))
        guard f(x) != nil, let coarse = fivePoint(h), let fine = fivePoint(h / 2) else { return nil }
        let noise = 1e-12 * scale / h
        guard abs(coarse - fine) <= 1e-6 * max(abs(coarse), abs(fine)) + 100 * noise else { return nil }
        return DerivativeEstimate(value: fine, noise: 100 * noise)
    }

    // Spread across ranges so restricted domains (asin on [-1, 1], ln and sqrt on x > 0) still get enough points.
    static func samplePoint(_ attempt: Int, _ generator: inout SplitMix64) -> Double {
        switch attempt % 4 {
        case 0: generator.uniform(-1, 1)
        case 1: generator.uniform(0.05, 4)
        case 2: generator.uniform(-4, 4)
        default: generator.uniform(-10, 10)
        }
    }

    static func checkDefiniteIntegral(_ reading: MathReading, _ answer: MathReading.Answer,
                                              _ display: [String]) throws {
        let integrand = try parse(reading.expression, "expression")
        let variable = try resolveVariable(reading.variable, integrand.variables)
        try requireIntegrationVariable(reading.variable, integrand, variable)
        let parameters = integrand.variables.subtracting([variable])
        guard parameters.isEmpty else {
            throw Stop.unverifiable("the integrand has other variables: \(parameters.sorted().joined(separator: ", "))")
        }
        let lower = try constant(try parse(reading.lower, "lower"), "lower").value
        let upper = try constant(try parse(reading.upper, "upper"), "upper").value
        guard !lower.isNaN, !upper.isNaN else { throw Stop.rejected("a bound isn't a number") }
        // An integrand with its own integral or series inside can fail to settle; then a NaN proves nothing.
        var unsettled = false
        let f: (Double) -> Double = { x in
            guard let evaluation = try? integrand.evaluateDetailed([variable: x]) else { return .nan }
            if evaluation.inconclusive { unsettled = true }
            return evaluation.value
        }
        let pieces = Quadrature.integrateSplitting(from: lower, to: upper, scan: integrand.containsCalculus ? 0 : Quadrature.peakScan, f)
        let result = Quadrature.combine(pieces)
        logger.debug("Integral of \(integrand.description) over [\(lower), \(upper)] in \(pieces.count) piece(s): \(String(describing: result))")
        if unsettled {
            guard case .converged = result else {
                throw Stop.unverifiable("an integral or series inside the integrand didn't settle")
            }
        }

        if answer.values.isEmpty {
            try requireUndefinedDisplay(display)
            if case .converged(let value, _) = result {
                throw Stop.rejected("the display says undefined but the integral converges to \(format(value))")
            }
            guard undefinedIntegral(from: lower, to: upper, f), !unsettled else {
                throw Stop.rejected("the display says undefined, but divergence couldn't be confirmed")
            }
            return
        }

        let (claimText, claim) = try singleValue(answer)
        let claimed = try constant(claim, "answer value")
        guard claimed.value.isFinite else {
            throw Stop.unverifiable("the claimed value \(claimText) isn't finite, and divergence can't be confirmed")
        }
        switch result {
        case .nonFinite(let x):
            throw Stop.rejected("the integrand isn't finite at \(variable) = \(format(x)), so the integral is improper "
                + "or undefined there")
        case .notConverged(let value, let error):
            throw Stop.rejected("the integral doesn't converge numerically (estimate \(format(value)) ± \(format(error))); "
                + "it may diverge")
        case .converged(let value, let error):
            let uncertainty = 2 * error + 1e-14 * abs(value)
            try require(agreement(claimText: claimText, claimed: claimed.value, computed: value,
                                  uncertainty: uncertainty + 4 * claimed.roundingError), what: "the integral")
            guard display.count == 1 else { throw Stop.rejected("expected one display line, got \(display.count)") }
            try checkDisplayedValue(display[0], computed: value, uncertainty: uncertainty)
        }
    }

    // Undefined when the integrand is undefined on a stretch of the interval, or the integral grows without bound on
    // either side of the first point where the integrand isn't finite.
    static func undefinedIntegral(from a: Double, to b: Double, _ f: (Double) -> Double) -> Bool {
        switch Quadrature.integrate(from: a, to: b, f) {
        case .converged:
            return false
        case .notConverged:
            if Quadrature.diverges(from: a, to: b, f) { return true }
            // Two divergent halves can cancel (1/x on [-1, 1]); test each side of where refinement piled up.
            guard let (low, high) = Quadrature.troubleSpot(from: a, to: b, f) else { return false }
            return [low, high].contains { c in
                c.isFinite && c > min(a, b) && c < max(a, b)
                    && (Quadrature.diverges(from: a, to: c, f) || Quadrature.diverges(from: c, to: b, f))
            }
        case .nonFinite(let x):
            if undefinedAround(x, f) {
                logger.debug("The integrand is undefined around \(x)")
                return true
            }
            guard x > min(a, b), x < max(a, b) else { return false }
            return Quadrature.diverges(from: a, to: x, f) || Quadrature.diverges(from: x, to: b, f)
        }
    }

    // NaN on both sides of a point means the integrand is undefined on a stretch of the interval (ln(x) for x < 0),
    // not just at one removable point such as sin(x)/x at 0.
    private static func undefinedAround(_ x: Double, _ f: (Double) -> Double) -> Bool {
        let step = 1e-6 * max(1, abs(x))
        return f(x).isNaN && f(x - step).isNaN && f(x + step).isNaN
    }

    enum LimitEstimate: Equatable, Sendable {
        case value(Double, uncertainty: Double)
        // Each side settles, on different values: the two-sided limit doesn't exist.
        case sidesDiffer(Double, Double)
        case unsettled
    }

    // f at the point plus or minus 10^-k (scaled to the point), or at 10^k for a limit at infinity, k = 1...14. A side
    // settles when its successive differences shrink at least twofold twice running and the run ends under 1e-6 of
    // the value; rounding noise past that point (1 - cos(x) near 0) is ignored.
    static func limitEstimate(_ f: MathExpression, _ variable: String, at point: Double) -> LimitEstimate {
        enum Side { case settled(Double, Double), undefined, unsettled }
        // Powers of ten alone alias anything periodic (cos(2 pi x) is 1 at every 10^k, cos(pi/x) at every 10^-k), so a
        // side counts only when a second run, offset by an irrational factor, settles on the same value.
        func side(_ place: (Double) -> Double) -> Side {
            switch (run { place($0) }, run { place($0 - 0.15051499783199057) }) {
            case (.undefined, .undefined): return .undefined
            case (.settled(let a, let ua), .settled(let b, let ub)) where abs(a - b) <= ua + ub + 1e-12 * max(1, abs(a)):
                return .settled(a, max(ua, ub) + abs(a - b))
            default: return .unsettled
            }
        }
        func run(_ place: (Double) -> Double) -> Side {
            let values = (1...14).map { k in (try? f.evaluate([variable: place(Double(k))])) ?? .nan }
            if values.allSatisfy({ !$0.isFinite }) { return .undefined }
            let differences = zip(values, values.dropFirst()).map { abs($1 - $0) }
            // The first run of differences that keeps at least halving, followed to its end; past it lies rounding noise,
            // where a small difference can turn up by chance.
            func shrinks(_ i: Int) -> Bool {
                differences[i].isFinite && differences[i - 1].isFinite && differences[i] <= 0.5 * differences[i - 1]
            }
            guard let start = (1..<(differences.count - 1)).first(where: { shrinks($0) && shrinks($0 + 1) }) else {
                return .unsettled
            }
            var best = start + 1
            while best + 1 < differences.count, shrinks(best + 1) { best += 1 }
            let value = values[best + 1]
            let uncertainty = max(differences[best], 0.01 * differences[best - 1]) + 4 * value.ulp
            guard uncertainty <= 1e-6 * max(1, abs(value)) else { return .unsettled }
            return .settled(value, uncertainty)
        }
        if point.isInfinite {
            let sign: Double = point > 0 ? 1 : -1
            guard case .settled(let value, let uncertainty) = side({ sign * pow(10, $0) }) else { return .unsettled }
            return .value(value, uncertainty: uncertainty)
        }
        let scale = max(1, abs(point))
        switch (side { point + scale * pow(10, -$0) }, side { point - scale * pow(10, -$0) }) {
        case (.settled(let r, let ur), .settled(let l, let ul)):
            if abs(r - l) <= ur + ul + 1e-12 * max(1, abs(r)) {
                return .value((r + l) / 2, uncertainty: max(ur, ul) + abs(r - l))
            }
            let gap = abs(r - l)
            return gap > 100 * (ur + ul) && gap > 1e-6 * max(1, abs(r)) ? .sidesDiffer(r, l) : .unsettled
        // Defined on one side only (sqrt(x) at 0): the limit is that side's.
        case (.settled(let r, let ur), .undefined): return .value(r, uncertainty: ur)
        case (.undefined, .settled(let l, let ul)): return .value(l, uncertainty: ul)
        default: return .unsettled
        }
    }

    static func checkLimit(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let function = try parse(reading.expression, "expression")
        let variable = try resolveVariable(reading.variable, function.variables)
        guard function.variables.isSubset(of: [variable]) else {
            throw Stop.unverifiable("the limit has other variables: \(function.variables.subtracting([variable]).sorted())")
        }
        let point = try constant(try parse(reading.lower, "lower"), "the limit point").value
        guard !point.isNaN else { throw Stop.rejected("the limit point isn't a number") }
        let estimate = limitEstimate(function, variable, at: point)
        logger.debug("Limit of \(function.description) as \(variable) -> \(point): \(String(describing: estimate))")

        if answer.values.isEmpty {
            try requireUndefinedDisplay(display)
            switch estimate {
            case .sidesDiffer: return
            case .value(let value, _):
                throw Stop.rejected("the display says the limit doesn't exist, but it is \(format(value))")
            case .unsettled:
                throw Stop.unverifiable("the values near the point don't settle, so neither a limit nor its absence is clear")
            }
        }
        guard case .value(let limit, let uncertainty) = estimate else {
            throw Stop.unverifiable("the values near the point don't settle to one number")
        }
        let (claimText, claim) = try singleValue(answer)
        func limitAgreement(_ text: String, _ expression: MathExpression, approximate: Bool) throws -> Agreement {
            let value = try constant(expression, "the limit \(text)").value
            guard value.isFinite else { return .undecidable }
            let literal = DecimalLiteral(text)
            let slack = (approximate || literal?.isApproximation == true) ? (literal?.halfUnit ?? 0) : 0
            let difference = abs(value - limit)
            if difference <= uncertainty + slack + 1e-9 * max(1, abs(limit)) { return .agrees }
            if difference > 100 * (uncertainty + slack) + 1e-6 * max(1, abs(limit)) { return .disagrees }
            return .undecidable
        }
        try require(try limitAgreement(claimText, claim, approximate: false), what: "the limit")
        guard display.count == 1, !isUndefinedLine(display[0]) else {
            throw Stop.rejected("expected one display line with the limit, got \(display)")
        }
        for part in try valueParts(display[0]) {
            if part.approximate, DecimalLiteral(part.text) == nil {
                throw Stop.rejected("\"\(part.text)\" after ≈ isn't a decimal")
            }
            try require(try limitAgreement(part.text, try parseDisplay(part.text, line: display[0]), approximate: part.approximate),
                        what: "the display \"\(display[0])\"")
        }
    }
}
