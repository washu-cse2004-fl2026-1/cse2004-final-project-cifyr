import Foundation
import OSLog

// Checks Claude's proposed answer numerically on the device. Only a verified answer is ever offered to the writer;
// "rejected" means the check found it wrong, "unverifiable" means the check couldn't decide either way.
enum MathVerifier {
    enum Verdict: Equatable, Sendable {
        case verified(display: [String])
        case rejected(reason: String)
        case unverifiable(reason: String)
    }

    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-verifier")

    private enum Stop: Error {
        case rejected(String)
        case unverifiable(String)
    }

    static func verify(_ reading: MathReading) -> Verdict {
        let kind = reading.kind.rawValue
        logger.info("Verifying a \(kind, privacy: .public) reading: \(reading.latex)")
        let started = ContinuousClock.now
        let verdict: Verdict
        do {
            verdict = .verified(display: try check(reading))
        } catch Stop.rejected(let reason) {
            verdict = .rejected(reason: reason)
        } catch Stop.unverifiable(let reason) {
            verdict = .unverifiable(reason: reason)
        } catch {
            // Every path above throws Stop; anything else is a bug, kept visible rather than shown as an answer.
            logger.fault("Unexpected error verifying a \(kind, privacy: .public) reading: \(String(describing: error))")
            verdict = .unverifiable(reason: "internal error: \(error)")
        }
        let elapsed = ContinuousClock.now - started
        switch verdict {
        case .verified(let display):
            logger.info("Verified \(kind, privacy: .public) in \(elapsed, privacy: .public): \(display.joined(separator: " | "))")
        case .rejected(let reason):
            logger.notice("Rejected \(kind, privacy: .public) in \(elapsed, privacy: .public): \(reason)")
        case .unverifiable(let reason):
            logger.notice("Couldn't verify \(kind, privacy: .public) in \(elapsed, privacy: .public): \(reason)")
        }
        return verdict
    }

    private static func check(_ reading: MathReading) throws -> [String] {
        guard reading.readable else { throw Stop.rejected("Claude couldn't read the problem") }
        guard let answer = reading.answer else { throw Stop.rejected("the reading has no answer") }
        let display = answer.displayLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !display.isEmpty else { throw Stop.rejected("the answer has no display lines") }
        switch reading.kind {
        case .arithmetic, .evaluate: try checkValue(reading, answer, display)
        case .solve: try checkSolve(reading, answer, display)
        case .derivative: try checkDerivative(reading, answer, display)
        case .gradient: try checkGradient(reading, answer, display)
        case .indefiniteIntegral: try checkIndefiniteIntegral(reading, answer, display)
        case .definiteIntegral: try checkDefiniteIntegral(reading, answer, display)
        case .simplify: try checkSimplify(reading, answer, display)
        case .matrix: try checkMatrix(reading, answer, display)
        case .system: try checkSystem(reading, answer, display)
        case .quantity: try checkQuantity(reading, answer, display)
        case .limit: try checkLimit(reading, answer, display)
        case .differentialEquation: try checkDifferentialEquation(reading, answer, display)
        case .other:
            throw Stop.unverifiable("\(reading.kind.rawValue) answers can't be checked on the device")
        }
        return display
    }

    // MARK: - Arithmetic and evaluate

    private static func checkValue(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let expression = try parse(reading.expression, "expression")
        let truth = try constant(expression, "expression")
        if answer.values.isEmpty {
            try requireUndefinedDisplay(display)
            if truth.value.isFinite {
                throw Stop.rejected("the display says undefined but the expression is \(format(truth.value))")
            }
            if truth.overflowed { throw Stop.unverifiable("the expression is outside Double's range") }
            if truth.inconclusive { throw Stop.unverifiable("an integral, series or derivative in it didn't settle") }
            logger.debug("Expression \(expression.description) is undefined (\(truth.value)), as displayed")
            return
        }
        let (claimText, claim) = try singleValue(answer)
        let claimed = try constant(claim, "answer value")
        logger.debug("Expression \(expression.description) = \(truth.value) (magnitude \(truth.magnitude)); claimed \(claimed.value)")
        // Rational arithmetic is decided exactly, so a large integer product isn't left to Double's 16 digits.
        if let exact = expression.exactValue() {
            if DecimalLiteral(claimText)?.isApproximation != true, let claimedExact = claim.exactValue() {
                guard claimedExact == exact else {
                    throw Stop.rejected("the value is \(exact) but the answer says \(claimedExact)")
                }
            } else {
                try require(agreement(claimText: claimText, claimed: claimed.value, computed: exact.double,
                                      uncertainty: 4 * claimed.roundingError), what: "the value")
            }
            guard display.count == 1 else { throw Stop.rejected("expected one display line, got \(display.count)") }
            try checkDisplayedValue(display[0], computed: exact.double, uncertainty: 0, exact: exact)
            return
        }
        if !truth.value.isFinite {
            if truth.overflowed { throw Stop.unverifiable("the expression is outside Double's range") }
            if truth.inconclusive { throw Stop.unverifiable("an integral, series or derivative in it didn't settle") }
            throw Stop.rejected("the expression is undefined (a division by zero or a value outside a domain)")
        }
        guard claimed.value.isFinite else { throw Stop.rejected("the claimed value \(claimText) isn't a finite number") }
        // The bound is first order, so it gets a safety factor.
        let uncertainty = 4 * (truth.roundingError + claimed.roundingError)
        try require(agreement(claimText: claimText, claimed: claimed.value, computed: truth.value,
                              uncertainty: uncertainty), what: "the value")
        guard display.count == 1 else { throw Stop.rejected("expected one display line, got \(display.count)") }
        try checkDisplayedValue(display[0], computed: truth.value, uncertainty: 4 * truth.roundingError)
    }

    // MARK: - Solve

    private static func checkSolve(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let equation = reading.equation else { throw Stop.rejected("the solve reading has no equation") }
        let left = try parse(equation.left, "equation.left")
        let right = try parse(equation.right, "equation.right")
        let difference = MathExpression(source: "(\(equation.left)) - (\(equation.right))",
                                        root: .binary(.subtract, left.root, right.root))
        let variable = try resolveVariable(reading.variable, difference.variables)
        let texts = answer.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let values = try texts.enumerated().map { try parse($1, "answer.values[\($0)]") }
        for (text, value) in zip(texts, values) where value.variables.contains(variable) {
            throw Stop.rejected("the solution \(text) still contains \(variable)")
        }
        let parameters = values.reduce(difference.variables) { $0.union($1.variables) }.subtracting([variable]).sorted()
        logger.debug("Solving \(difference.description) = 0 for \(variable); claims \(texts); parameters \(parameters)")

        var generator = SplitMix64(seed: 0x501E)
        let bindings: [[String: Double]] = parameters.isEmpty ? [[:]] : (0..<5).map { _ in
            Dictionary(uniqueKeysWithValues: parameters.map { ($0, generator.uniform(0.6, 2.9)) })
        }
        var everChecked = Array(repeating: false, count: values.count)
        for binding in bindings {
            try checkSolveSample(left: left, right: right, difference: difference, variable: variable, texts: texts,
                                 values: values, binding: binding, everChecked: &everChecked)
        }
        if let missing = everChecked.firstIndex(of: false) {
            throw Stop.unverifiable("the solution \(texts[missing]) was never a real number at the sampled parameters")
        }
        try checkSolveDisplay(display, variable: variable, texts: texts, values: values, bindings: bindings)
    }

    private struct Claim {
        let text: String
        let value: Double
        // Half a unit in the last place of a decimal approximation such as "0.739", else nil.
        let approximation: Double?
    }

    private static func checkSolveSample(left: MathExpression, right: MathExpression, difference: MathExpression,
                                         variable: String, texts: [String], values: [MathExpression],
                                         binding: [String: Double], everChecked: inout [Bool]) throws {
        func residual(_ x: Double) -> MathExpression.Evaluation? {
            var full = binding
            full[variable] = x
            return try? difference.evaluateDetailed(full)
        }
        var claims: [Claim] = []
        // Decimal approximations of a touching root ("1.41421" for (x^2-2)^2 = 0) never change sign; they stand only
        // if a polynomial's real root lies within their last digit.
        var provisional: [String] = []
        for (index, (text, value)) in zip(texts, values).enumerated() {
            let x = try evaluate(value, binding, "the solution \(text)")
            guard x.isFinite else {
                if binding.isEmpty { throw Stop.rejected("the solution \(text) isn't a real number") }
                continue
            }
            everChecked[index] = true
            let literal = DecimalLiteral(text)
            let claim = Claim(text: text, value: x, approximation: literal?.isApproximation == true ? literal?.halfUnit : nil)
            guard let r = residual(x) else { throw Stop.unverifiable("couldn't evaluate the equation at \(text)") }
            let exact = r.value.isFinite && abs(r.value) <= 1e-9 * r.magnitude
            let bracketed = claim.approximation.map { hasRoot(near: x, within: $0, residual) } ?? false
            logger.debug("Solution \(text) = \(x): residual \(r.value) against magnitude \(r.magnitude); bracketed \(bracketed)")
            if !exact, !bracketed {
                guard claim.approximation != nil else {
                    throw Stop.rejected("\(variable) = \(text) leaves left - right = \(r.value), not 0")
                }
                provisional.append(text)
            }
            claims.append(claim)
        }

        if let leftCoefficients = left.polynomialCoefficients(in: variable, bindings: binding),
           let rightCoefficients = right.polynomialCoefficients(in: variable, bindings: binding),
           let leftScales = left.polynomialScales(in: variable, bindings: binding),
           let rightScales = right.polynomialScales(in: variable, bindings: binding) {
            let polynomial = Polynomial(subtracting: rightCoefficients, from: leftCoefficients,
                                        scales: Polynomial.scales(leftScales, rightScales))
            guard !polynomial.isZero else { throw Stop.unverifiable("the equation holds for every \(variable)") }
            let roots = polynomial.realRoots()
            logger.debug("Polynomial of degree \(polynomial.degree) has real roots \(roots.map(\.value)) (touching: \(roots.map(\.touching)))")
            for root in roots where !claims.contains(where: { matches($0, root.value, touching: root.touching) }) {
                throw Stop.rejected("missed the real solution \(variable) ≈ \(format(root.value))")
            }
            for claim in claims where !roots.contains(where: { matches(claim, $0.value, touching: $0.touching) }) {
                throw Stop.rejected("\(variable) = \(claim.text) isn't one of the polynomial's real roots")
            }
            return
        }

        if let text = provisional.first {
            throw Stop.rejected("\(variable) = \(text) doesn't solve the equation to its last digit")
        }
        guard !values.isEmpty else {
            throw Stop.unverifiable("can't confirm that a non-polynomial equation has no solutions")
        }
        let roots = scanRoots { residual($0)?.value ?? .nan }
        logger.debug("Scan found real roots \(roots) in [-100, 100]")
        for root in roots where !claims.contains(where: { matches($0, root, touching: false) }) {
            throw Stop.rejected("missed the real solution \(variable) ≈ \(format(root))")
        }
    }

    private static func matches(_ claim: Claim, _ root: Double, touching: Bool) -> Bool {
        // A touching (double) root is only located to about the square root of the rounding noise.
        let scale = max(1, abs(root))
        let tolerance = max(touching ? 1e-6 * scale : 1e-8 * scale, claim.approximation ?? 0)
        return abs(claim.value - root) <= tolerance
    }

    private static func hasRoot(near x: Double, within radius: Double,
                                _ residual: (Double) -> MathExpression.Evaluation?) -> Bool {
        guard let low = residual(x - radius)?.value, let high = residual(x + radius)?.value,
              low.isFinite, high.isFinite else { return false }
        return low == 0 || high == 0 || (low < 0) != (high < 0)
    }

    // Sign changes on a grid, refined by bisection; a sign change across a pole doesn't shrink and is dropped.
    private static func scanRoots(_ f: (Double) -> Double) -> [Double] {
        let coarse = stride(from: -100.0, through: 100.0, by: 0.1).map { $0 + 0.000_123 }
        let fine = stride(from: -10.0, through: 10.0, by: 0.01).map { $0 + 0.000_037 }
        let grid = (coarse + fine).sorted()
        let samples = grid.map { ($0, f($0)) }
        var roots: [Double] = []
        for ((a, fa), (b, fb)) in zip(samples, samples.dropFirst()) where fa.isFinite && fb.isFinite {
            if fa == 0 {
                roots.append(a)
                continue
            }
            guard (fa < 0) != (fb < 0), fb != 0 else { continue }
            var low = a, high = b, fLow = fa
            for _ in 0..<200 {
                let mid = (low + high) / 2
                guard mid > low, mid < high else { break }
                let fMid = f(mid)
                guard fMid.isFinite else { break }
                if fMid == 0 {
                    low = mid
                    high = mid
                    break
                }
                if (fMid < 0) == (fLow < 0) {
                    low = mid
                    fLow = fMid
                } else {
                    high = mid
                }
            }
            let root = (low + high) / 2
            let value = f(root)
            if value.isFinite, abs(value) <= 1e-6 * max(abs(fa), abs(fb)) { roots.append(root) }
        }
        var distinct: [Double] = []
        for root in roots where !distinct.contains(where: { abs($0 - root) <= 1e-9 * max(1, abs(root)) }) {
            distinct.append(root)
        }
        return distinct
    }

    // MARK: - Derivatives and antiderivatives

    private static func checkDerivative(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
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

    private static func checkIndefiniteIntegral(_ reading: MathReading, _ answer: MathReading.Answer,
                                                _ display: [String]) throws {
        let integrand = try parse(reading.expression, "expression")
        let antiderivative = try parse(answer.expression, "answer.expression")
        let variable = try resolveVariable(reading.variable, integrand.variables.union(antiderivative.variables))
        try requireIntegrationVariable(reading.variable, integrand, variable)
        try compareDerivative(of: antiderivative, with: integrand, variable: variable,
                              label: "the derivative of the antiderivative")
        try checkExpressionDisplay(display, matches: antiderivative, withConstant: true)
    }

    private static func compareDerivative(of function: MathExpression, with target: MathExpression, variable: String,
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
    private static func samplePoint(_ attempt: Int, _ generator: inout SplitMix64) -> Double {
        switch attempt % 4 {
        case 0: generator.uniform(-1, 1)
        case 1: generator.uniform(0.05, 4)
        case 2: generator.uniform(-4, 4)
        default: generator.uniform(-10, 10)
        }
    }

    // MARK: - Definite integrals

    private static func checkDefiniteIntegral(_ reading: MathReading, _ answer: MathReading.Answer,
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
        let pieces = Quadrature.integrateSplitting(from: lower, to: upper, f)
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

    // MARK: - Simplify

    private static func checkSimplify(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let original = try parse(reading.expression, "expression")
        let simplified = try parse(answer.expression, "answer.expression")
        try compareExpressions(original, simplified, labels: ("the expression", "the answer"), seed: 0x51A9)
        try checkExpressionDisplay(display, matches: simplified, withConstant: false)
    }

    // Equal values at seeded sample points wherever both sides are defined.
    private static func compareExpressions(_ first: MathExpression, _ second: MathExpression,
                                           labels: (String, String), seed: UInt64) throws {
        let variables = first.variables.union(second.variables).sorted()
        var generator = SplitMix64(seed: seed)
        let needed = variables.isEmpty ? 1 : 8
        var agreed = 0
        var oneSided = 0
        var attempt = 0
        while agreed < needed, attempt < 400 {
            attempt += 1
            let binding = Dictionary(uniqueKeysWithValues: variables.map { ($0, samplePoint(attempt, &generator)) })
            let a = try evaluateDetailed(first, binding, labels.0)
            let b = try evaluateDetailed(second, binding, labels.1)
            guard a.value.isFinite, b.value.isFinite else {
                if a.value.isFinite != b.value.isFinite { oneSided += 1 }
                continue
            }
            let tolerance = 1e-9 * max(abs(a.value), abs(b.value)) + 4 * (a.roundingError + b.roundingError)
            guard abs(a.value - b.value) <= tolerance else {
                let point = binding.sorted { $0.key < $1.key }.map { "\($0.key) = \(format($0.value))" }
                throw Stop.rejected("at \(point.joined(separator: ", ")) \(labels.0) is \(format(a.value)) but "
                    + "\(labels.1) is \(format(b.value))")
            }
            agreed += 1
        }
        logger.debug("\(labels.0) and \(labels.1) agreed at \(agreed) points; \(oneSided) defined on only one side")
        guard agreed >= min(needed, 4) else {
            throw Stop.unverifiable("only \(agreed) sample points were defined for both \(labels.0) and \(labels.1)")
        }
    }

    // MARK: - Systems

    // Linear systems with rational coefficients are solved exactly and the answer must be that solution (or "no
    // solution" when the equations contradict). A dependent system, or any nonlinear one, can at best be checked by
    // substitution, which can't rule out other solutions, so it is never verified.
    private static func checkSystem(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let equations = reading.equations, !equations.isEmpty else {
            throw Stop.rejected("the system reading has no equations")
        }
        var sides: [(MathExpression, MathExpression)] = []
        for (index, equation) in equations.enumerated() {
            sides.append((try parse(equation.left, "equations[\(index)].left"), try parse(equation.right, "equations[\(index)].right")))
        }
        guard let variables = reading.systemVariables else {
            throw Stop.rejected("the system's variables are missing, repeated or not variable names")
        }
        let mentioned = sides.reduce(Set<String>()) { $0.union($1.0.variables).union($1.1.variables) }
        let parameters = mentioned.subtracting(variables)
        guard parameters.isEmpty else {
            throw Stop.unverifiable("the system has other variables: \(parameters.sorted().joined(separator: ", "))")
        }
        logger.debug("System of \(equations.count) equation(s) in \(variables)")

        guard let system = LinearSystem(equations: equations, variables: variables) else {
            try checkNonlinearSystem(sides, variables: variables, answer: answer)
            return
        }
        switch system.solve() {
        case nil:
            throw Stop.unverifiable("the system's numbers grow too large to solve exactly")
        case .underdetermined:
            throw Stop.unverifiable("the system has infinitely many solutions")
        case .inconsistent:
            guard answer.values.isEmpty else { throw Stop.rejected("the equations contradict each other; there is no solution") }
            guard display.count == 1, ["no solution", "no solutions"].contains(display[0].lowercased()) else {
                throw Stop.rejected("there is no solution but the display says \"\(display.joined(separator: " / "))\"")
            }
        case .unique(let solution):
            logger.debug("System solved exactly: \(solution.map(\.description))")
            guard answer.values.count == variables.count else {
                throw Stop.rejected("the system has one solution, \(solution.map(\.description).joined(separator: ", ")), "
                    + "but the answer gives \(answer.values.count) value(s)")
            }
            for (index, text) in answer.values.enumerated() {
                let claim = try parse(text, "answer.values[\(index)]")
                let label = "\(variables[index]) = \(text)"
                if DecimalLiteral(text)?.isApproximation != true, let claimedExact = claim.exactValue() {
                    guard claimedExact == solution[index] else {
                        throw Stop.rejected("\(variables[index]) is \(solution[index]), not \(claimedExact)")
                    }
                } else {
                    let claimed = try constant(claim, label)
                    try require(agreement(claimText: text, claimed: claimed.value, computed: solution[index].double,
                                          uncertainty: 4 * claimed.roundingError), what: label)
                }
            }
            try checkSystemDisplay(display, variables: variables, solution: solution)
        }
    }

    private static func checkNonlinearSystem(_ sides: [(MathExpression, MathExpression)], variables: [String],
                                             answer: MathReading.Answer) throws {
        guard answer.values.count == variables.count else {
            throw Stop.unverifiable("a nonlinear system's solution count can't be confirmed")
        }
        var binding: [String: Double] = [:]
        for (index, text) in answer.values.enumerated() {
            let value = try constant(try parse(text, "answer.values[\(index)]"), "answer.values[\(index)]").value
            guard value.isFinite else { throw Stop.rejected("\(variables[index]) = \(text) isn't a real number") }
            binding[variables[index]] = value
        }
        for (index, (left, right)) in sides.enumerated() {
            let difference = MathExpression(source: "(\(left.source)) - (\(right.source))",
                                            root: .binary(.subtract, left.root, right.root))
            let r = try evaluateDetailed(difference, binding, "equation \(index + 1)")
            guard r.value.isFinite, abs(r.value) <= 1e-9 * max(r.magnitude, 1e-300) || abs(r.value) <= 4 * r.roundingError else {
                throw Stop.rejected("the values leave equation \(index + 1) off by \(format(r.value))")
            }
        }
        throw Stop.unverifiable("the values satisfy the nonlinear system, but other solutions can't be ruled out")
    }

    // One "v = value" line per unknown (any order), each matching the exact solution.
    private static func checkSystemDisplay(_ display: [String], variables: [String], solution: [Rational]) throws {
        guard display.count == variables.count else {
            throw Stop.rejected("the display shows \(display.count) line(s) for \(variables.count) unknown(s)")
        }
        var shown = Set<String>()
        for line in display {
            guard let relation = line.firstIndex(where: { $0 == "=" || $0 == "≈" }),
                  let named = try? MathExpression(line[..<relation].trimmingCharacters(in: .whitespaces)),
                  case .variable(let name) = named.root, let index = variables.firstIndex(of: name),
                  shown.insert(name).inserted else {
                throw Stop.rejected("the display line \"\(line)\" should read \"v = value\" for a new unknown")
            }
            let parts = try valueParts(String(line[line.index(after: relation)...]), firstIsApproximate: line[relation] == "≈")
            for part in parts {
                try require(try displayedAgreement(part, line: line, computed: solution[index].double, uncertainty: 0,
                                                   exact: solution[index]), what: "the display \"\(line)\"")
            }
        }
    }

    // MARK: - Matrices

    private struct Matrix {
        var rows: [[Double]]
        var rowCount: Int { rows.count }
        var columnCount: Int { rows.first?.count ?? 0 }
        var shape: String { "\(rowCount)x\(columnCount)" }
    }

    private static func checkMatrix(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let operation = reading.matrixOperation else { throw Stop.rejected("the matrix reading has no operation") }
        guard let operandTexts = reading.matrices, !operandTexts.isEmpty else {
            throw Stop.rejected("the matrix reading has no matrices")
        }
        let operands = try operandTexts.enumerated().map { try matrix($1, "matrices[\($0)]") }
        let arity = operands.count
        switch operation {
        case .multiply, .add, .subtract:
            guard arity >= 2 else { throw Stop.rejected("\(operation.rawValue) needs at least two matrices, got \(arity)") }
        case .scale, .power, .dot, .cross:
            guard arity == 2 else { throw Stop.rejected("\(operation.rawValue) takes two operands, got \(arity)") }
        case .determinant, .inverse, .transpose, .trace, .rank, .eigenvalues:
            guard arity == 1 else { throw Stop.rejected("\(operation.rawValue) takes one matrix, got \(arity)") }
        }
        logger.debug("Matrix \(operation.rawValue, privacy: .public) of \(operands.map(\.shape))")
        try checkRowsAgainstLatex(reading.latex, operands)
        if operation == .eigenvalues {
            try checkEigenvalues(operandTexts[0], answer, display)
            return
        }

        let expected: Matrix, uncertainty: Matrix
        if operation == .rank {
            // Rank is a count of exact pivots; rounding could invent or hide one.
            guard let exact = ExactMatrix.operands(operandTexts), let rank = ExactMatrix.rank(exact[0]) else {
                throw Stop.unverifiable("rank needs entries the device can hold exactly")
            }
            (expected, uncertainty) = (Matrix(rows: [[Double(rank)]]), Matrix(rows: [[0]]))
        } else {
            (expected, uncertainty) = try compute(operation, operands)
        }
        var claimTexts = answer.matrix
        if claimTexts == nil, [.determinant, .trace, .rank, .dot].contains(operation), answer.values.count == 1 {
            claimTexts = [[answer.values[0]]]
        }
        if claimTexts == nil, operation == .cross, answer.values.count == 3 { claimTexts = [answer.values] }
        guard let claimTexts else { throw Stop.rejected("the answer has no matrix") }
        let claimed = try matrix(claimTexts, "answer.matrix")
        guard claimed.rowCount == expected.rowCount, claimed.columnCount == expected.columnCount else {
            throw Stop.rejected("the answer is \(claimed.shape) but the result is \(expected.shape)")
        }
        for i in 0..<expected.rowCount {
            for j in 0..<expected.columnCount {
                let text = claimTexts[i][j].trimmingCharacters(in: .whitespacesAndNewlines)
                try require(agreement(claimText: text, claimed: claimed.rows[i][j], computed: expected.rows[i][j],
                                      uncertainty: uncertainty.rows[i][j]), what: "entry (\(i + 1), \(j + 1))")
            }
        }
        try checkMatrixDisplay(display, operation: operation, expected: expected, uncertainty: uncertainty)
    }

    // The result, and a bound on each entry's rounding error.
    private static func compute(_ operation: MathReading.MatrixOperation, _ operands: [Matrix]) throws
        -> (Matrix, Matrix) {
        let first = operands[0]
        switch operation {
        case .transpose:
            let rows = (0..<first.columnCount).map { j in first.rows.map { $0[j] } }
            return (Matrix(rows: rows), Matrix(rows: rows.map { $0.map { _ in 0 } }))
        case .scale:
            let isNumber = { (m: Matrix) in m.rowCount == 1 && m.columnCount == 1 }
            guard isNumber(operands[0]) || isNumber(operands[1]) else {
                throw Stop.rejected("scale needs a number (a 1x1 operand) and a matrix")
            }
            let (factor, matrix) = isNumber(operands[0]) ? (operands[0].rows[0][0], operands[1]) : (operands[1].rows[0][0], operands[0])
            let rows = matrix.rows.map { $0.map { factor * $0 } }
            return (Matrix(rows: rows), Matrix(rows: rows.map { $0.map { 1e-15 * abs($0) } }))
        case .power:
            let exponent = operands[1].rows.first?.first ?? .nan
            guard operands[1].rowCount == 1, operands[1].columnCount == 1, exponent == exponent.rounded(), abs(exponent) <= 64 else {
                throw Stop.rejected("a matrix power needs a whole-number exponent up to 64")
            }
            guard first.rowCount == first.columnCount else { throw Stop.rejected("a \(first.shape) matrix has no powers") }
            var base = first
            if exponent < 0 {
                guard let inverted = inverse(first) else { throw Stop.rejected("the matrix is singular, so it has no negative powers") }
                base = inverted
            }
            let n = first.rowCount
            var result = Matrix(rows: (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } })
            var bound = result
            let absolute = Matrix(rows: base.rows.map { $0.map(abs) })
            for _ in 0..<Int(abs(exponent)) {
                result = product(result, base)
                bound = product(bound, absolute)
            }
            let steps = Double(n) * abs(exponent) * (exponent < 0 ? 1e6 : 1)
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-15 * steps * $0 } }))
        case .trace:
            guard first.rowCount == first.columnCount else { throw Stop.rejected("a \(first.shape) matrix has no trace") }
            let diagonal = (0..<first.rowCount).map { first.rows[$0][$0] }
            return (Matrix(rows: [[diagonal.reduce(0, +)]]), Matrix(rows: [[1e-15 * Double(diagonal.count) * diagonal.map(abs).reduce(0, +)]]))
        case .dot:
            guard let u = ExactMatrix.vector(operands[0].rows), let v = ExactMatrix.vector(operands[1].rows), u.count == v.count else {
                throw Stop.rejected("a dot product needs two vectors of the same length")
            }
            let terms = zip(u, v).map(*)
            return (Matrix(rows: [[terms.reduce(0, +)]]), Matrix(rows: [[1e-15 * Double(u.count) * terms.map(abs).reduce(0, +)]]))
        case .cross:
            guard let u = ExactMatrix.vector(operands[0].rows), let v = ExactMatrix.vector(operands[1].rows), u.count == 3, v.count == 3 else {
                throw Stop.rejected("a cross product needs two vectors of length 3")
            }
            let pairs = [(1, 2), (2, 0), (0, 1)]
            let row = pairs.map { u[$0.0] * v[$0.1] - u[$0.1] * v[$0.0] }
            let bound = pairs.map { 1e-15 * (abs(u[$0.0] * v[$0.1]) + abs(u[$0.1] * v[$0.0])) }
            return (Matrix(rows: [row]), Matrix(rows: [bound]))
        case .rank, .eigenvalues:
            throw Stop.unverifiable("\(operation.rawValue) isn't an entrywise result")
        case .add, .subtract:
            var result = first
            var bound = Matrix(rows: first.rows.map { $0.map(abs) })
            for operand in operands.dropFirst() {
                guard operand.rowCount == result.rowCount, operand.columnCount == result.columnCount else {
                    throw Stop.rejected("can't \(operation.rawValue) a \(result.shape) and a \(operand.shape) matrix")
                }
                for i in 0..<result.rowCount {
                    for j in 0..<result.columnCount {
                        let entry = operand.rows[i][j]
                        result.rows[i][j] += operation == .add ? entry : -entry
                        bound.rows[i][j] += abs(entry)
                    }
                }
            }
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-14 * $0 } }))
        case .multiply:
            var result = first
            var bound = Matrix(rows: first.rows.map { $0.map(abs) })
            for operand in operands.dropFirst() {
                guard result.columnCount == operand.rowCount else {
                    throw Stop.rejected("can't multiply a \(result.shape) by a \(operand.shape) matrix")
                }
                let absolute = Matrix(rows: operand.rows.map { $0.map(abs) })
                result = product(result, operand)
                bound = product(bound, absolute)
            }
            let inner = Double(operands.map(\.rowCount).max() ?? 1)
            return (result, Matrix(rows: bound.rows.map { $0.map { 1e-14 * inner * $0 } }))
        case .determinant:
            guard first.rowCount == first.columnCount else {
                throw Stop.rejected("a \(first.shape) matrix has no determinant")
            }
            let determinant = determinant(first)
            // Hadamard's bound on |det| scales the rounding error of elimination.
            let hadamard = first.rows.reduce(1.0) { $0 * sqrt($1.reduce(0) { $0 + $1 * $1 }) }
            let error = 1e-13 * Double(first.rowCount) * hadamard
            return (Matrix(rows: [[determinant]]), Matrix(rows: [[error]]))
        case .inverse:
            guard first.rowCount == first.columnCount else {
                throw Stop.rejected("a \(first.shape) matrix has no inverse")
            }
            guard let inverse = inverse(first) else { throw Stop.rejected("the matrix is singular, so it has no inverse") }
            let norm = infinityNorm(first) * infinityNorm(inverse)
            logger.debug("Inverse condition number estimate \(norm)")
            guard norm < 1e10 else { throw Stop.unverifiable("the matrix is too ill-conditioned to check its inverse") }
            let largest = inverse.rows.flatMap { $0 }.map(abs).max() ?? 0
            let error = 1e-14 * Double(first.rowCount) * norm * largest
            return (inverse, Matrix(rows: inverse.rows.map { $0.map { _ in error } }))
        }
    }

    private static func product(_ a: Matrix, _ b: Matrix) -> Matrix {
        Matrix(rows: (0..<a.rowCount).map { i in
            (0..<b.columnCount).map { j in (0..<a.columnCount).reduce(0.0) { $0 + a.rows[i][$1] * b.rows[$1][j] } }
        })
    }

    private static func determinant(_ matrix: Matrix) -> Double {
        var rows = matrix.rows
        let n = rows.count
        var determinant = 1.0
        for column in 0..<n {
            let pivot = (column..<n).max { abs(rows[$0][column]) < abs(rows[$1][column]) } ?? column
            guard rows[pivot][column] != 0 else { return 0 }
            if pivot != column {
                rows.swapAt(pivot, column)
                determinant = -determinant
            }
            determinant *= rows[column][column]
            for row in (column + 1)..<n {
                let factor = rows[row][column] / rows[column][column]
                for k in column..<n { rows[row][k] -= factor * rows[column][k] }
            }
        }
        return determinant
    }

    private static func inverse(_ matrix: Matrix) -> Matrix? {
        let n = matrix.rowCount
        var rows = matrix.rows.enumerated().map { i, row in row + (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        let scale = infinityNorm(matrix)
        for column in 0..<n {
            let pivot = (column..<n).max { abs(rows[$0][column]) < abs(rows[$1][column]) } ?? column
            guard abs(rows[pivot][column]) > 1e-12 * scale else { return nil }
            rows.swapAt(pivot, column)
            let divisor = rows[column][column]
            rows[column] = rows[column].map { $0 / divisor }
            for row in 0..<n where row != column {
                let factor = rows[row][column]
                guard factor != 0 else { continue }
                for k in 0..<(2 * n) { rows[row][k] -= factor * rows[column][k] }
            }
        }
        return Matrix(rows: rows.map { Array($0[n...]) })
    }

    private static func infinityNorm(_ matrix: Matrix) -> Double {
        matrix.rows.map { $0.reduce(0) { $0 + abs($1) } }.max() ?? 0
    }

    private static func matrix(_ texts: [[String]], _ field: String) throws -> Matrix {
        guard let width = texts.first?.count, width > 0, texts.allSatisfy({ $0.count == width }) else {
            throw Stop.rejected("\(field) isn't a rectangular, non-empty matrix")
        }
        let rows = try texts.enumerated().map { i, row in
            try row.enumerated().map { j, text in
                let entry = "\(field)[\(i)][\(j)]"
                let value = try constant(try parse(text, entry), entry).value
                guard value.isFinite else { throw Stop.rejected("\(entry) = \(text) isn't a finite number") }
                return value
            }
        }
        return Matrix(rows: rows)
    }

    // MARK: - Display lines

    // Display lines are what gets written on the page, so each one must say what the verified fields say.

    private static let undefinedWords: Set<String> = ["undefined", "does not exist"]
    private static let noSolutionWords: Set<String> = ["no real solution", "no real solutions"]

    private static func isUndefinedLine(_ line: String) -> Bool { undefinedWords.contains(line.lowercased()) }

    private static func requireUndefinedDisplay(_ display: [String]) throws {
        guard display.count == 1, isUndefinedLine(display[0]) else {
            throw Stop.rejected("no value was given, so the display should say undefined, but it says "
                + "\"\(display.joined(separator: " / "))\"")
        }
    }

    // "exact", "exact ≈ decimal" or, after a relation, "≈ decimal": every part after the first "≈" is approximate.
    private static func valueParts(_ text: String, firstIsApproximate: Bool = false) throws
        -> [(text: String, approximate: Bool)] {
        let parts = text.components(separatedBy: "≈").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.allSatisfy({ !$0.isEmpty }) else { throw Stop.rejected("the display \"\(text)\" has an empty part") }
        return parts.enumerated().map { ($1, $0 > 0 || firstIsApproximate) }
    }

    private static func parseDisplay(_ text: String, line: String) throws -> MathExpression {
        do {
            return try MathExpression(text)
        } catch {
            throw Stop.rejected("the display \"\(line)\" doesn't read as math: \(error)")
        }
    }

    // How one displayed part compares with a verified value; a part that's malformed for its role is rejected.
    private static func displayedAgreement(_ part: (text: String, approximate: Bool), line: String, computed: Double,
                                           uncertainty: Double, binding: [String: Double] = [:],
                                           exact: Rational? = nil) throws -> Agreement {
        if part.approximate {
            guard let literal = DecimalLiteral(part.text), literal.significantDigits >= 3, let value = Double(part.text) else {
                throw Stop.rejected("\"\(part.text)\" after ≈ in \"\(line)\" isn't a decimal to 3 or more significant figures")
            }
            return agreement(claimText: part.text, claimed: value, computed: computed, uncertainty: uncertainty,
                             approximate: true)
        }
        let shown = try parseDisplay(part.text, line: line)
        if let exact, DecimalLiteral(part.text)?.isApproximation != true, let shownExact = shown.exactValue() {
            return shownExact == exact ? .agrees : .disagrees
        }
        let unknown = shown.variables.subtracting(binding.keys)
        guard unknown.isEmpty else {
            throw Stop.rejected("the display \"\(line)\" uses \(unknown.sorted().joined(separator: ", ")), which the answer doesn't")
        }
        guard let value = try? shown.evaluateDetailed(binding), value.value.isFinite else {
            throw Stop.rejected("the display \"\(line)\" isn't a finite number")
        }
        return agreement(claimText: part.text, claimed: value.value, computed: computed,
                         uncertainty: uncertainty + 4 * value.roundingError)
    }

    private static func checkDisplayedValue(_ line: String, computed: Double, uncertainty: Double,
                                            exact: Rational? = nil) throws {
        guard !isUndefinedLine(line) else { throw Stop.rejected("the display says undefined but the value is \(format(computed))") }
        for part in try valueParts(line) {
            try require(try displayedAgreement(part, line: line, computed: computed, uncertainty: uncertainty, exact: exact),
                        what: "the display \"\(line)\"")
        }
        logger.debug("Display \"\(line)\" matches \(computed)")
    }

    // One line per solution ("x = 2", "x = ln(3)/2 ≈ 0.5493", "x ≈ 0.7391"), as a set equal to the verified values.
    private static func checkSolveDisplay(_ display: [String], variable: String, texts: [String], values: [MathExpression],
                                          bindings: [[String: Double]]) throws {
        if values.isEmpty {
            guard display.count == 1, noSolutionWords.contains(display[0].lowercased()) else {
                throw Stop.rejected("there is no real solution but the display says \"\(display.joined(separator: " / "))\"")
            }
            return
        }
        guard display.count == values.count else {
            throw Stop.rejected("the display shows \(display.count) line(s) for \(values.count) solution(s)")
        }
        var unmatched = Array(values.indices)
        for line in display {
            let parts = try solutionParts(line, variable: variable)
            let match = try unmatched.first { index in
                try bindings.allSatisfy { binding in
                    guard let target = try? values[index].evaluateDetailed(binding), target.value.isFinite else { return true }
                    var full = binding
                    full[variable] = nil
                    return try parts.allSatisfy {
                        try displayedAgreement($0, line: line, computed: target.value,
                                               uncertainty: 4 * target.roundingError, binding: full) == .agrees
                    }
                }
            }
            guard let match else {
                throw Stop.rejected("the display \"\(line)\" isn't one of the solutions \(texts.joined(separator: ", "))")
            }
            unmatched.removeAll { $0 == match }
            logger.debug("Display \"\(line)\" matches the solution \(texts[match])")
        }
    }

    private static func solutionParts(_ line: String, variable: String) throws -> [(text: String, approximate: Bool)] {
        guard !isUndefinedLine(line), !noSolutionWords.contains(line.lowercased()) else {
            throw Stop.rejected("the display says \"\(line)\" but solutions were given")
        }
        let equals = line.firstIndex(of: "=")
        let approx = line.firstIndex(of: "≈")
        guard let relation = [equals, approx].compactMap({ $0 }).min() else {
            throw Stop.rejected("the display \"\(line)\" should read \"\(variable) = value\"")
        }
        let left = line[..<relation].trimmingCharacters(in: .whitespaces)
        guard let named = try? MathExpression(left), case .variable(let name) = named.root, name == variable else {
            throw Stop.rejected("the display \"\(line)\" doesn't solve for \(variable)")
        }
        let right = String(line[line.index(after: relation)...])
        return try valueParts(right, firstIsApproximate: relation == approx)
    }

    // Derivatives, antiderivatives and simplified forms: continuation lines start with + or -, and an antiderivative's
    // display may end in "+ C".
    private static func checkExpressionDisplay(_ display: [String], matches answer: MathExpression,
                                               withConstant: Bool) throws {
        guard !display.contains(where: isUndefinedLine) else {
            throw Stop.rejected("the display says undefined but the answer is \(answer.source)")
        }
        for line in display.dropFirst() where line.first != "+" && line.first != "-" {
            throw Stop.rejected("the continued display line \"\(line)\" doesn't start with + or -")
        }
        var text = display.joined(separator: " ")
        guard !text.contains("≈") else { throw Stop.rejected("the display \"\(text)\" is approximate, not the answer") }
        if withConstant, let constant = text.range(of: #"\+\s*C\s*$"#, options: .regularExpression) {
            text.removeSubrange(constant)
        }
        let shown = try parseDisplay(text, line: text)
        let unknown = shown.variables.subtracting(answer.variables)
        guard unknown.isEmpty else {
            throw Stop.rejected("the display \"\(text)\" uses \(unknown.sorted().joined(separator: ", ")), which the answer doesn't")
        }
        try compareExpressions(answer, shown, labels: ("the answer", "the display"), seed: 0xD15A)
    }

    // One "[a b c]" line per row; a determinant may show its value alone.
    private static func checkMatrixDisplay(_ display: [String], operation: MathReading.MatrixOperation,
                                           expected: Matrix, uncertainty: Matrix) throws {
        if [.determinant, .trace, .rank, .dot].contains(operation), display.count == 1, !display[0].hasPrefix("[") {
            try checkDisplayedValue(display[0], computed: expected.rows[0][0], uncertainty: uncertainty.rows[0][0])
            return
        }
        if expected.rowCount == 1, display.count == 1, let entries = tupleComponents(display[0]) {
            guard entries.count == expected.columnCount else {
                throw Stop.rejected("the display \"\(display[0])\" has \(entries.count) entries, not \(expected.columnCount)")
            }
            for (j, entry) in entries.enumerated() {
                try require(try displayedAgreement((entry, false), line: display[0], computed: expected.rows[0][j],
                                                   uncertainty: uncertainty.rows[0][j]),
                            what: "the displayed entry \(j + 1) \"\(entry)\"")
            }
            return
        }
        guard display.count == expected.rowCount else {
            throw Stop.rejected("the display has \(display.count) row(s) but the result has \(expected.rowCount)")
        }
        for (i, line) in display.enumerated() {
            guard line.hasPrefix("["), line.hasSuffix("]"), !line.contains("≈") else {
                throw Stop.rejected("the display row \"\(line)\" should read [a b c]")
            }
            let entries = line.dropFirst().dropLast().split(whereSeparator: \.isWhitespace).map(String.init)
            guard entries.count == expected.columnCount else {
                throw Stop.rejected("the display row \"\(line)\" has \(entries.count) entries, not \(expected.columnCount)")
            }
            for (j, entry) in entries.enumerated() {
                try require(try displayedAgreement((entry, false), line: line, computed: expected.rows[i][j],
                                                   uncertainty: uncertainty.rows[i][j]),
                            what: "the displayed entry (\(i + 1), \(j + 1)) \"\(entry)\"")
            }
        }
    }

    // MARK: - Quantities with units

    private static func checkQuantity(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let text = reading.expression, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw Stop.rejected("expression is missing")
        }
        let truth: Quantity
        do {
            truth = try MathQuantity.evaluate(text)
        } catch {
            throw Stop.unverifiable("the problem can't be evaluated with its units: \(error)")
        }
        guard truth.value.isFinite else { throw Stop.unverifiable("the problem's value isn't finite") }
        logger.debug("Quantity \(text) = \(truth.value) \(truth.dimension.description, privacy: .public)")
        guard answer.values.count == 1 else { throw Stop.rejected("expected one answer value, got \(answer.values.count)") }
        // Only a problem with measured numbers (a decimal or an exponent) has an answer that may be rounded.
        let measured = text.range(of: #"\d\.\d|\d[eE][+\-]?\d"#, options: .regularExpression) != nil
        try requireQuantity(answer.values[0], matches: truth, what: "the answer", measured: measured)
        guard display.count == 1 else { throw Stop.rejected("expected one display line, got \(display.count)") }
        try requireQuantity(display[0], matches: truth, what: "the display", measured: measured)
    }

    // Same dimension, and the same value to the precision written: half a unit in the last place of a decimal (converted
    // to SI by the unit written), plus 0.05% for constants and atomic weights that tables give to different digits.
    private static func requireQuantity(_ text: String, matches truth: Quantity, what: String, measured: Bool) throws {
        let claimed: Quantity
        do {
            claimed = try MathQuantity.evaluate(text)
        } catch {
            throw Stop.rejected("\(what) \"\(text)\": \(error)")
        }
        guard claimed.dimension.matches(truth.dimension) else {
            throw Stop.rejected("\(what) \"\(text)\" is in \(claimed.dimension) but the problem works out in \(truth.dimension)")
        }
        var slack = 1e-9 * abs(truth.value)
        if let prepared = try? MathQuantity.prepare(text),
           let match = prepared.trimmingCharacters(in: .whitespaces).firstMatch(of: try! Regex(#"^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?"#)),
           let written = SignificantNumber(String(match.output[0].substring ?? "")),
           let number = Double(String(match.output[0].substring ?? "")), number != 0,
           // A whole number ("3 km/h") claims to be exact; only a decimal or an exponent states its rounding.
           String(match.output[0].substring ?? "").contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
            slack = written.halfUnit * abs(claimed.value / number)
        } else if measured, let prepared = try? MathQuantity.prepare(text),
                  let match = prepared.trimmingCharacters(in: .whitespaces).firstMatch(of: /^[+-]?(\d+)(?![\d.eE])/),
                  let number = Double(match.output.1), number >= 100 {
            // "360 V" for 359.6 V: a whole number of three or more digits is rounded to its last place, under 0.5%.
            slack = 0.5 * abs(claimed.value / number)
        }
        let tolerance = slack + 5e-4 * abs(truth.value)
        guard abs(claimed.value - truth.value) <= tolerance else {
            throw Stop.rejected("\(what) \"\(text)\" doesn't match the computed \(format(truth.value)) \(truth.dimension) (SI)")
        }
    }

    // MARK: - Limits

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
        func side(_ place: (Double) -> Double) -> Side {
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

    private static func checkLimit(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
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

    // MARK: - Differential equations

    // y', y'' and dy/dx written into calculator syntax as the variables y_1 and y_2 (y the dependent variable).
    static func derivativeNames(_ text: String, dependent: String = "y") -> String {
        var out = text.replacingOccurrences(of: "′", with: "'").replacingOccurrences(of: "″", with: "''")
        let d = NSRegularExpression.escapedPattern(for: dependent)
        out = out.replacingOccurrences(of: #"d\^?2\s*"# + d + #"\s*/\s*d[a-z]\s*\^?\s*2"#, with: dependent + "''",
                                       options: .regularExpression)
        out = out.replacingOccurrences(of: #"d\s*"# + d + #"\s*/\s*d[a-z]"#, with: dependent + "'", options: .regularExpression)
        for (marks, order) in [("'''", 3), ("''", 2), ("'", 1)] {
            out = out.replacingOccurrences(of: dependent + marks, with: "\(dependent)_\(order)")
        }
        return out
    }

    // The proposed solution, substituted with its derivatives (central differences) into the equation at sample points
    // and random values of its constants, must leave it at 0. With no initial conditions the answer must be the general
    // solution: as many constants as the order, independent of each other. With conditions it must meet them and have no
    // constants left; a particular solution with no conditions is never verified.
    private static func checkDifferentialEquation(_ reading: MathReading, _ answer: MathReading.Answer,
                                                  _ display: [String]) throws {
        guard let equation = reading.equation else { throw Stop.rejected("the differential equation is missing") }
        let y = reading.variables?.first ?? "y"
        let left = try parse(derivativeNames(equation.left, dependent: y), "equation.left")
        let right = try parse(derivativeNames(equation.right, dependent: y), "equation.right")
        let ode = MathExpression(source: "(\(left.source)) - (\(right.source))", root: .binary(.subtract, left.root, right.root))
        let names = (1...3).map { "\(y)_\($0)" }
        guard let order = (1...3).reversed().first(where: { ode.variables.contains(names[$0 - 1]) }) else {
            throw Stop.rejected("the equation has no derivative of \(y), so it isn't a differential equation")
        }
        guard order <= 2 else { throw Stop.unverifiable("third-order and higher equations aren't checked on the device") }
        let solution = try parse(answer.expression.map(numberedConstants), "answer.expression")
        // The independent variable: the one named unless that's y itself (readers often name y), else x, else t.
        let x = reading.variable.flatMap { $0.isEmpty || $0 == y ? nil : $0 }
            ?? (solution.variables.contains("x") || !solution.variables.contains("t") ? "x" : "t")
        guard !solution.variables.contains(y) else { throw Stop.rejected("the solution still contains \(y)") }
        let known = Set([x, y] + names)
        let parameters = ode.variables.subtracting(known)
        let constants = solution.variables.subtracting([x]).subtracting(parameters).sorted()
        let conditions = reading.equations ?? []
        logger.debug("ODE \(ode.description) of order \(order); solution \(solution.description); constants \(constants)")

        func derivatives(_ point: Double, _ binding: [String: Double]) -> [Double]? {
            func f(_ t: Double) -> Double? {
                var full = binding
                full[x] = t
                guard let value = try? solution.evaluate(full), value.isFinite else { return nil }
                return value
            }
            let h = 1e-2 * max(1, abs(point))
            guard let y0 = f(point), let p1 = f(point + h), let m1 = f(point - h), let p2 = f(point + 2 * h),
                  let m2 = f(point - 2 * h) else { return nil }
            let first = (m2 - 8 * m1 + 8 * p1 - p2) / (12 * h)
            let second = (-p2 + 16 * p1 - 30 * y0 + 16 * m1 - m2) / (12 * h * h)
            return [y0, first, second]
        }

        var generator = SplitMix64(seed: 0x0DE5)
        var checked = 0
        for attempt in 0..<200 where checked < 8 {
            var binding: [String: Double] = [:]
            for name in constants + parameters.sorted() {
                binding[name] = generator.uniform(0.5, 2.5) * (attempt % 2 == 0 ? 1 : -1)
            }
            let point = samplePoint(attempt, &generator)
            guard let values = derivatives(point, binding) else { continue }
            var full = binding
            full[x] = point
            full[y] = values[0]
            full[names[0]] = values[1]
            full[names[1]] = values[2]
            guard let residual = try? ode.evaluateDetailed(full), residual.value.isFinite else { continue }
            let scale = max(residual.magnitude, values.map(abs).max() ?? 0, 1e-300)
            guard abs(residual.value) <= 1e-6 * scale else {
                throw Stop.rejected("at \(x) = \(format(point)) the solution leaves the equation off by \(format(residual.value))")
            }
            checked += 1
        }
        guard checked >= 4 else { throw Stop.unverifiable("the solution was defined at only \(checked) sample points") }

        if conditions.isEmpty {
            guard !constants.isEmpty else {
                throw Stop.unverifiable("a particular solution can't be checked without initial conditions")
            }
            guard constants.count == order else {
                throw Stop.rejected("an order-\(order) equation's general solution has \(order) constant(s), not \(constants.count)")
            }
            try requireIndependentConstants(constants, order: order, derivatives: derivatives)
        } else {
            guard constants.isEmpty else {
                throw Stop.rejected("initial conditions were given but \(constants.joined(separator: ", ")) is left free")
            }
            for condition in conditions {
                try checkInitialCondition(condition, dependent: y, x: x, derivatives: derivatives)
            }
        }
        try checkSolutionDisplay(display, dependent: y, solution: solution)
    }

    // The constants must move (y, y', ...) at a point independently, or the family is smaller than it claims.
    private static func requireIndependentConstants(_ constants: [String], order: Int,
                                                    derivatives: (Double, [String: Double]) -> [Double]?) throws {
        let point = 0.37
        let base = Dictionary(uniqueKeysWithValues: constants.map { ($0, 1.3) })
        guard let center = derivatives(point, base) else { throw Stop.unverifiable("the solution isn't defined at the test point") }
        var columns: [[Double]] = []
        for name in constants {
            var moved = base
            moved[name] = 1.3 + 1e-3
            guard let shifted = derivatives(point, moved) else { throw Stop.unverifiable("the solution isn't defined at the test point") }
            columns.append((0..<order).map { (shifted[$0] - center[$0]) / 1e-3 })
        }
        let scale = columns.flatMap { $0 }.map(abs).max() ?? 0
        let determinant = order == 1 ? columns[0][0] : columns[0][0] * columns[1][1] - columns[1][0] * columns[0][1]
        guard scale > 0, abs(determinant) > 1e-6 * pow(scale, Double(order)) else {
            throw Stop.rejected("the constants \(constants.joined(separator: ", ")) aren't independent, so this isn't the general solution")
        }
    }

    private static func checkInitialCondition(_ condition: MathReading.Equation, dependent y: String, x: String,
                                              derivatives: (Double, [String: Double]) -> [Double]?) throws {
        let text = condition.left.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "′", with: "'")
        guard text.hasPrefix(y), text.hasSuffix(")"), let open = text.firstIndex(of: "(") else {
            throw Stop.rejected("the condition \(condition.left) = \(condition.right) should read \(y)(a) = b")
        }
        let marks = text[text.index(text.startIndex, offsetBy: y.count)..<open]
        guard marks.allSatisfy({ $0 == "'" }), marks.count <= 1 else {
            throw Stop.unverifiable("the condition \(condition.left) can't be checked")
        }
        let inside = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
        let at = try constant(try parse(inside, "the condition point"), "the condition point").value
        let wanted = try constant(try parse(condition.right, "the condition value"), "the condition value").value
        guard let values = derivatives(at, [:]) else { throw Stop.rejected("the solution isn't defined at \(x) = \(format(at))") }
        let tolerance = (marks.isEmpty ? 1e-9 : 1e-6) * max(1, abs(wanted))
        guard abs(values[marks.count] - wanted) <= tolerance else {
            throw Stop.rejected("the solution gives \(condition.left) = \(format(values[marks.count])), not \(condition.right)")
        }
    }

    // "C1" and "C2" as the calculator names C_1 and C_2.
    static func numberedConstants(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b([A-Z])(\d+)\b"#, with: "$1_$2", options: .regularExpression)
    }

    // "y = C*e^(2x)" (or the expression alone), equal to the answer at sample points with its constants.
    private static func checkSolutionDisplay(_ display: [String], dependent y: String, solution: MathExpression) throws {
        var text = numberedConstants(display.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
        if let equals = text.firstIndex(of: "="), text[..<equals].trimmingCharacters(in: .whitespaces) == y {
            text = String(text[text.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        }
        let shown = try parseDisplay(text, line: display.joined(separator: " "))
        let unknown = shown.variables.subtracting(solution.variables)
        guard unknown.isEmpty else {
            throw Stop.rejected("the display uses \(unknown.sorted().joined(separator: ", ")), which the answer doesn't")
        }
        try compareExpressions(solution, shown, labels: ("the answer", "the display"), seed: 0x0DE6)
    }

    // MARK: - Eigenvalues, gradients and tuples

    // Every real eigenvalue, each once; complex eigenvalues (fewer real roots than the size, counted with
    // multiplicity) are unverifiable since the answer format can't hold them.
    private static func checkEigenvalues(_ texts: [[String]], _ answer: MathReading.Answer, _ display: [String]) throws {
        guard let exact = ExactMatrix.operands([texts]), exact[0].count == exact[0][0].count else {
            throw Stop.unverifiable("eigenvalues need a square matrix the device can hold exactly")
        }
        guard let roots = ExactMatrix.realEigenvalues(exact[0]) else {
            throw Stop.unverifiable("the matrix has complex eigenvalues, or they couldn't be found exactly")
        }
        logger.debug("Eigenvalues found on the device: \(roots)")
        func matches(_ text: String, _ root: Double) -> Bool {
            guard let shown = try? MathExpression(text), let value = try? shown.evaluate(), value.isFinite else { return false }
            let literal = DecimalLiteral(text)
            let tolerance = max(1e-8 * max(1, abs(root)), literal?.isApproximation == true ? literal!.halfUnit : 0)
            return abs(value - root) <= tolerance
        }
        func requireSameSet(_ items: [String], _ what: String) throws {
            for item in items where !roots.contains(where: { matches(item, $0) }) {
                throw Stop.rejected("\(what) \(item) isn't an eigenvalue; they are \(roots.map(format).joined(separator: ", "))")
            }
            for root in roots where !items.contains(where: { matches($0, root) }) {
                throw Stop.rejected("\(what) misses the eigenvalue \(format(root))")
            }
        }
        try requireSameSet(answer.values.map { $0.trimmingCharacters(in: .whitespaces) }, "the answer")
        let shown = display.flatMap { $0.components(separatedBy: ",") }.map { item -> String in
            var item = item.trimmingCharacters(in: .whitespaces)
            for prefix in ["λ =", "lambda =", "λ=", "lambda="] where item.hasPrefix(prefix) {
                item = String(item.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            return item
        }
        guard shown.count == roots.count else {
            throw Stop.rejected("the display shows \(shown.count) eigenvalue(s) for \(roots.count)")
        }
        try requireSameSet(shown, "the display")
    }

    // One partial derivative per variable, in the order of `variables` (alphabetical when absent), displayed as a
    // tuple "(2x, 2y)".
    private static func checkGradient(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let function = try parse(reading.expression, "expression")
        var names = function.variables.sorted()
        if let listed = reading.variables, !listed.isEmpty {
            names = []
            for text in listed {
                guard let parsed = try? MathExpression(text), case .variable(let name) = parsed.root else {
                    throw Stop.rejected("\"\(text)\" in variables isn't a variable name")
                }
                names.append(name)
            }
        }
        guard !names.isEmpty else { throw Stop.unverifiable("the function has no variables") }
        guard answer.values.count == names.count else {
            throw Stop.rejected("the gradient has \(names.count) component(s) but the answer gives \(answer.values.count)")
        }
        let components = try answer.values.enumerated().map { try parse($1, "answer.values[\($0)]") }
        for (name, component) in zip(names, components) {
            try compareDerivative(of: function, with: component, variable: name, label: "the partial derivative in \(name)")
        }
        let shown = display.joined(separator: " ")
        guard let entries = tupleComponents(shown), entries.count == names.count else {
            throw Stop.rejected("the display \"\(shown)\" should read (\(names.map { "d/d\($0)" }.joined(separator: ", ")))")
        }
        for (entry, component) in zip(entries, components) {
            let parsed = try parseDisplay(entry, line: shown)
            try compareExpressions(component, parsed, labels: ("the answer", "the display"), seed: 0x6AAD)
        }
    }

    // "(2x, 2y, int(t, t, 0, 1))" split at its top-level commas; nil unless it's one bracketed tuple of two or more.
    static func tupleComponents(_ text: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("("), trimmed.hasSuffix(")") else { return nil }
        var parts: [String] = []
        var current = ""
        var depth = 0
        for (index, character) in trimmed.enumerated() {
            switch character {
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            default: break
            }
            if depth == 0, index < trimmed.count - 1 { return nil }
            if index == 0 { continue }
            if depth == 1, character == "," {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else if depth >= 1 {
                current.append(character)
            }
        }
        parts.append(current.trimmingCharacters(in: .whitespaces))
        return parts.count >= 2 && parts.allSatisfy({ !$0.isEmpty }) ? parts : nil
    }

    // A small model reads a block of stacked bracket rows as one row ("transpose [1 2 3]" for a 2x3). When the LaTeX it
    // wrote shows each matrix's rows, every operand must have that many.
    private static func checkRowsAgainstLatex(_ latex: String, _ operands: [Matrix]) throws {
        let written = latexMatrixRows(latex)
        guard written.count == operands.count else { return }
        for (index, (rows, operand)) in zip(written, operands).enumerated() where rows != operand.rowCount {
            throw Stop.rejected("matrix \(index + 1) was read with \(operand.rowCount) row(s) but the LaTeX shows \(rows)")
        }
    }

    // Rows of each \begin{...matrix} ... \end{...} block, in order.
    static func latexMatrixRows(_ latex: String) -> [Int] {
        var counts: [Int] = []
        var rest = Substring(latex)
        while let begin = rest.range(of: "\\begin{"), let end = rest.range(of: "\\end{", range: begin.upperBound..<rest.endIndex) {
            guard let open = rest[begin.upperBound...].firstIndex(of: "}") else { break }
            var body = String(rest[rest.index(after: open)..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
            while body.hasSuffix("\\\\") { body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces) }
            if !body.isEmpty { counts.append(body.components(separatedBy: "\\\\").count) }
            rest = rest[end.upperBound...]
        }
        return counts
    }

    // MARK: - Shared pieces

    enum Agreement: Equatable, Sendable {
        case agrees, disagrees, undecidable
    }

    // A decimal with four significant figures ("12.35") or three places and three figures ("0.739") is an approximation and
    // passes when the exact value rounds to it. Anything else is exact: a plain integer or short decimal must match to
    // its last digit, an expression ("sqrt(2)/2") to about 1e-9. `uncertainty` bounds the computed value's own
    // rounding error; once it's large enough to blur the claim's last digit, the answer is undecidable, not right.
    // `approximate` is for a decimal after "≈", which is a rounding whatever its length.
    static func agreement(claimText: String, claimed: Double, computed: Double, uncertainty: Double,
                          approximate: Bool = false) -> Agreement {
        let difference = abs(claimed - computed)
        let literal = DecimalLiteral(claimText)
        if let literal, literal.isApproximation || approximate {
            let tolerance = literal.halfUnit * (1 + 1e-9)
            if difference + uncertainty <= tolerance { return .agrees }
            if difference - uncertainty > tolerance { return .disagrees }
            return .undecidable
        }
        // No absolute floor: one of 1e-12 let "0" and "4.2e-19" both pass for 3.978e-19. Rounding near zero (sin(pi)) is
        // what `uncertainty` covers.
        let relative = 1e-9 * max(abs(claimed), abs(computed))
        let window = min(relative, literal?.halfUnit ?? relative)
        if difference > window + uncertainty { return .disagrees }
        let resolution = literal?.halfUnit ?? 1e-6 * max(1, abs(claimed), abs(computed))
        return uncertainty < 0.1 * resolution ? .agrees : .undecidable
    }

    private static func require(_ agreement: Agreement, what: String) throws {
        switch agreement {
        case .agrees: return
        case .disagrees: throw Stop.rejected("\(what) doesn't match the computed value")
        case .undecidable: throw Stop.unverifiable("\(what) is beyond what Double precision can confirm")
        }
    }

    private static func singleValue(_ answer: MathReading.Answer) throws -> (String, MathExpression) {
        guard answer.values.count == 1 else {
            throw Stop.rejected("expected one answer value, got \(answer.values.count)")
        }
        let text = answer.values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, try parse(text, "answer value"))
    }

    private static func parse(_ text: String?, _ field: String) throws -> MathExpression {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Stop.rejected("\(field) is missing")
        }
        do {
            let expression = try MathExpression(text)
            logger.debug("Parsed \(field, privacy: .public) \"\(text)\" as \(expression.description)")
            return expression
        } catch {
            logger.notice("\(field, privacy: .public) \"\(text)\" doesn't parse: \(String(describing: error))")
            throw Stop.rejected("\(field) \"\(text)\" doesn't parse: \(error)")
        }
    }

    private static func constant(_ expression: MathExpression, _ field: String) throws -> MathExpression.Evaluation {
        guard expression.variables.isEmpty else {
            throw Stop.unverifiable("\(field) has unknown variables: \(expression.variables.sorted().joined(separator: ", "))")
        }
        return try evaluateDetailed(expression, [:], field)
    }

    private static func evaluate(_ expression: MathExpression, _ binding: [String: Double], _ field: String) throws
        -> Double {
        try evaluateDetailed(expression, binding, field).value
    }

    private static func evaluateDetailed(_ expression: MathExpression, _ binding: [String: Double], _ field: String)
        throws -> MathExpression.Evaluation {
        do {
            return try expression.evaluateDetailed(binding)
        } catch {
            throw Stop.unverifiable("\(field) can't be evaluated: \(error)")
        }
    }

    private static func resolveVariable(_ named: String?, _ variables: Set<String>) throws -> String {
        if let named = named?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty {
            // "θ" in the reading names the same variable the parser calls "theta".
            if let parsed = try? MathExpression(named), case .variable(let name) = parsed.root { return name }
            throw Stop.rejected("the variable \"\(named)\" isn't a variable name")
        }
        if variables.count == 1, let only = variables.first { return only }
        if variables.isEmpty { return "x" }
        throw Stop.unverifiable("no variable was named and the problem has several: \(variables.sorted().joined(separator: ", "))")
    }

    private static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.10g", value)
    }
}

// A plain decimal numeral ("3", "-0.25", "2.4142"), which says how precisely it was written.
struct DecimalLiteral: Equatable, Sendable {
    let decimals: Int
    let significantDigits: Int

    init?(_ text: String) {
        var body = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if body.first == "-" || body.first == "+" || body.first == "−" { body = body.dropFirst() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard parts.count == 1 || !fraction.isEmpty else { return nil }
        decimals = fraction.count
        significantDigits = (parts[0] + fraction).drop { $0 == "0" }.count
    }

    var halfUnit: Double { 0.5 * Foundation.pow(10, -Double(decimals)) }
    // Four significant figures with a point (the prompt's rounding), or three after at least three places ("0.739").
    var isApproximation: Bool { decimals >= 1 && (significantDigits >= 4 || (decimals >= 3 && significantDigits >= 3)) }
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
    static func integrateSplitting(from a: Double, to b: Double, depth: Int = 0, _ f: (Double) -> Double) -> [Piece] {
        let result = integrate(from: a, to: b, f)
        if case .nonFinite(let x) = result, depth < 4, x > min(a, b), x < max(a, b) {
            return integrateSplitting(from: a, to: x, depth: depth + 1, f)
                + integrateSplitting(from: x, to: b, depth: depth + 1, f)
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

    private static func integrate(from a: Double, to b: Double, maximumIntervals: Int, worst: inout (Double, Double)?,
                                  _ f: (Double) -> Double) -> Result {
        if a == b { return .converged(value: 0, error: 0) }
        if a > b {
            switch integrate(from: b, to: a, maximumIntervals: maximumIntervals, worst: &worst, f) {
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
        while true {
            let value = pieces.reduce(0) { $0 + $1.value }
            let error = pieces.reduce(0) { $0 + $1.error }
            if error <= max(1e-12 * abs(value), 1e-14) { return .converged(value: value, error: error) }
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
