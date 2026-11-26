import Foundation
import OSLog

// Small vision models read handwriting well but slip in arithmetic, so wherever the device can work a problem out from
// the reading it does, and the reader's answer is kept only when MathVerifier already confirms it (it may be a nicer
// exact form, such as sqrt(2) or pi/4). The result still goes through MathVerifier like any other answer.
extension MathReading {
    func recomputingOnDevice() -> MathReading { recomputed().reading }

    // The reading with the device's answer, and MathVerifier's verdict on it. Keeping the reader's answer has already
    // verified it, so that verdict is reused rather than worked out a second time.
    func recomputedAndVerified() -> (reading: MathReading, verdict: MathVerifier.Verdict) {
        let result = recomputed()
        return (result.reading, result.verdict ?? MathVerifier.verify(result.reading))
    }

    private func recomputed() -> (reading: MathReading, verdict: MathVerifier.Verdict?) {
        guard readable, let device = deviceAnswer() else { return (self, nil) }
        if let answer {
            if answer == device { return (self, nil) }
            let verdict = MathVerifier.verify(self)
            if case .verified = verdict, !(kind == .quantity && Self.leftoverUnit(in: answer)) {
                MathReadingLog.logger.debug("Kept the reader's verified \(kind.rawValue, privacy: .public) answer over the device's \(device.displayLines.joined(separator: " | "))")
                return (self, verdict)
            }
        }
        let had = answer.map { $0.displayLines.isEmpty ? $0.values.joined(separator: ", ") : $0.displayLines.joined(separator: " | ") }
        MathReadingLog.logger.info("Recomputed \(kind.rawValue, privacy: .public) on the device: \(device.displayLines.joined(separator: " | ")) (reader had \(had ?? "no answer"))")
        return (replacingAnswer(device), nil)
    }

    // A unit the arithmetic left behind ("m*Hz" for a wave's speed, "N*m/C" for a potential): the named unit (m/s, V)
    // is written instead. A plain product ("N*m" of torque) or quotient ("km/h") stays as written.
    static func isLeftover(_ unit: String) -> Bool {
        (unit.contains("Hz") && unit.count > 3) || (unit.contains("*") && unit.contains("/"))
    }

    static func leftoverUnit(in answer: Answer) -> Bool {
        (answer.displayLines + answer.values).contains { MathQuantity.unit(of: $0).map(isLeftover) ?? false }
    }

    // The reader's worked steps and skills stay with a reading whose answer the device rewrote.
    func replacingAnswer(_ answer: Answer?) -> MathReading {
        var replacement = answer
        if replacement != nil, replacement?.work == nil { replacement?.work = self.answer?.work }
        return MathReading(
            readable: readable, kind: kind, latex: latex, variable: variable, variables: variables, expression: expression,
            equation: equation, equations: equations, lower: lower, upper: upper, matrixOperation: matrixOperation,
            matrices: matrices, answer: replacement, skills: skills
        )
    }

    // The answer worked out on the device, or nil when the device can't do this problem exactly enough.
    func deviceAnswer() -> Answer? {
        switch kind {
        case .arithmetic, .evaluate: return deviceValue()
        case .definiteIntegral: return deviceIntegral()
        case .solve: return deviceSolve()
        case .matrix: return deviceMatrix()
        case .system: return deviceSystem()
        case .quantity: return deviceQuantity()
        case .simplify: return deviceSimplify()
        case .derivative: return deviceConstantDerivative()
        case .gradient, .indefiniteIntegral, .differentialEquation, .limit, .other, .question: return nil
        }
    }

    // "d/dx 7": only a constant's derivative is worked out here; the rest are the reader's, checked by MathVerifier.
    private func deviceConstantDerivative() -> Answer? {
        guard let text = expression, let parsed = try? MathExpression(text), parsed.variables.isEmpty else { return nil }
        return Answer(displayLines: ["0"], values: ["0"], expression: "0", matrix: nil)
    }

    private func deviceValue() -> Answer? {
        guard let text = expression, let parsed = try? MathExpression(text), parsed.variables.isEmpty else { return nil }
        if let exact = parsed.exactValue() {
            let shown = MathFormat.rational(exact)
            return Answer(displayLines: [shown], values: [shown], expression: nil, matrix: nil)
        }
        guard let evaluation = try? parsed.evaluateDetailed() else { return nil }
        if !evaluation.value.isFinite {
            // Overflow is a limit of Double, and an integral or series that didn't settle proves nothing.
            guard !evaluation.overflowed, !evaluation.inconclusive else { return nil }
            return Answer(displayLines: ["undefined"], values: [], expression: nil, matrix: nil)
        }
        guard let shown = MathFormat.number(evaluation.value, noise: 4 * evaluation.roundingError) else { return nil }
        return Answer(displayLines: [shown], values: [shown], expression: nil, matrix: nil)
    }

    // Written in the reader's unit when it has the right dimension, else a standard one, to the problem's significant
    // figures (at least 3).
    private func deviceQuantity() -> Answer? {
        guard let text = expression, let truth = try? MathQuantity.evaluate(text), truth.value.isFinite else { return nil }
        let figures = max(3, MathQuantity.significantFigures(of: text))
        var chosen: (unit: String, factor: Double)?
        for candidate in [answer?.values.first, answer?.displayLines.first].compactMap({ $0 }) {
            // A unit the arithmetic left behind ("m*Hz" for a wave's speed) gives way to the named one (m/s).
            if let unit = MathQuantity.unit(of: candidate), !Self.isLeftover(unit),
               let one = try? MathQuantity.evaluate("1 " + unit), one.dimension.matches(truth.dimension), one.value > 0 {
                chosen = (unit, one.value)
                break
            }
        }
        if chosen == nil {
            if truth.dimension.isNone {
                chosen = ("", 1)
            } else if let unit = MathQuantity.defaultUnits.first(where: { $0.1.matches(truth.dimension) })?.0,
                      let one = try? MathQuantity.evaluate("1 " + unit) {
                chosen = (unit, one.value)
            }
        }
        guard let chosen else { return nil }
        let number = MathQuantity.format(truth.value / chosen.factor, figures: figures)
        let shown = chosen.unit.isEmpty ? number : number + " " + chosen.unit
        return Answer(displayLines: [shown], values: [shown], expression: nil, matrix: nil)
    }

    // Only integrals, derivatives, sums and products that have a number value are worked out; the rest of the
    // expression is kept as written ("int(x^3, x, 0, 3)/x" becomes "81/4/x" written "81/(4x)" by the reader's style).
    private func deviceSimplify() -> Answer? {
        guard let text = expression, let parsed = try? MathExpression(text) else { return nil }
        let shown: String
        if parsed.containsCalculus {
            guard let folded = parsed.foldingCalculus() else { return nil }
            shown = folded.calculatorText
        } else {
            guard let polynomial = Self.simplifiedPolynomial(parsed) else { return nil }
            shown = polynomial
        }
        return Answer(displayLines: [shown], values: [], expression: shown, matrix: nil)
    }

    // A polynomial in one variable expanded ("(x + 2)^2" is "x^2 + 4x + 4"), or a quotient of two that divides exactly
    // ("(x^2 - 1)/(x - 1)" is "x + 1"); nil otherwise, or when a coefficient isn't a small fraction.
    static func simplifiedPolynomial(_ expression: MathExpression) -> String? {
        guard expression.variables.count == 1, let name = expression.variables.first else { return nil }
        if let coefficients = expression.polynomialCoefficients(in: name) {
            return polynomialText(coefficients, name)
        }
        guard case .binary(.divide, let top, let bottom) = expression.root,
              let numerator = MathExpression(source: "", root: top).polynomialCoefficients(in: name),
              let denominator = MathExpression(source: "", root: bottom).polynomialCoefficients(in: name) else { return nil }
        let d = Polynomial(coefficients: denominator)
        guard d.degree >= 1 else { return nil }
        var remainder = Polynomial(coefficients: numerator).coefficients
        guard remainder.count > d.degree else { return nil }
        var quotient = Array(repeating: 0.0, count: remainder.count - d.degree)
        for k in stride(from: remainder.count - 1, through: d.degree, by: -1) {
            let factor = remainder[k] / d.coefficients[d.degree]
            quotient[k - d.degree] = factor
            for (i, c) in d.coefficients.enumerated() { remainder[k - d.degree + i] -= factor * c }
        }
        let scale = numerator.map(abs).max() ?? 1
        guard remainder.prefix(d.degree).allSatisfy({ abs($0) <= 1e-12 * scale }) else { return nil }
        return polynomialText(quotient, name)
    }

    private static func polynomialText(_ coefficients: [Double], _ name: String) -> String? {
        var terms: [String] = []
        for power in stride(from: coefficients.count - 1, through: 0, by: -1) {
            let c = coefficients[power]
            guard let exact = MathFormat.fraction(c, tolerance: 1e-12 * max(1, abs(c))) else { return nil }
            if exact.isZero { continue }
            let magnitude = Rational(abs(exact.numerator), exact.denominator)!
            let variable = power == 0 ? "" : power == 1 ? name : "\(name)^\(power)"
            var number = magnitude.description
            if power > 0, magnitude == .one { number = "" }
            if magnitude.denominator != 1, power > 0 { number = "(\(number))" }
            let term = number + variable
            if terms.isEmpty {
                terms.append(exact.numerator < 0 ? "-" + term : term)
            } else {
                terms.append((exact.numerator < 0 ? "- " : "+ ") + term)
            }
        }
        return terms.isEmpty ? "0" : terms.joined(separator: " ")
    }

    private func deviceIntegral() -> Answer? {
        guard let text = expression, let integrand = try? MathExpression(text),
              let lowerText = lower, let upperText = upper,
              let low = try? MathExpression(lowerText).evaluate(), let high = try? MathExpression(upperText).evaluate(),
              !low.isNaN, !high.isNaN else { return nil }
        let name = Self.variableName(variable, among: integrand.variables)
        guard integrand.variables.isSubset(of: [name]) else { return nil }
        var unsettled = false
        let f: (Double) -> Double = { x in
            guard let evaluation = try? integrand.evaluateDetailed([name: x]) else { return .nan }
            if evaluation.inconclusive { unsettled = true }
            return evaluation.value
        }
        let scan = integrand.containsCalculus ? 0 : Quadrature.peakScan
        switch Quadrature.combine(Quadrature.integrateSplitting(from: low, to: high, scan: scan, f)) {
        case .converged(let value, _):
            guard let shown = MathFormat.number(value) else { return nil }
            return Answer(displayLines: [shown], values: [shown], expression: nil, matrix: nil)
        case .notConverged, .nonFinite:
            guard !unsettled, MathVerifier.undefinedIntegral(from: low, to: high, f), !unsettled else { return nil }
            return Answer(displayLines: ["does not exist"], values: [], expression: nil, matrix: nil)
        }
    }

    // Polynomial equations in one variable only; anything else stays with the reader and its verified answer.
    private func deviceSolve() -> Answer? {
        guard let equation, let left = try? MathExpression(equation.left), let right = try? MathExpression(equation.right)
        else { return nil }
        let name = Self.variableName(variable, among: left.variables.union(right.variables))
        guard left.variables.union(right.variables).isSubset(of: [name]),
              let leftCoefficients = left.polynomialCoefficients(in: name),
              let rightCoefficients = right.polynomialCoefficients(in: name),
              let leftScales = left.polynomialScales(in: name), let rightScales = right.polynomialScales(in: name)
        else { return nil }
        let polynomial = Polynomial(subtracting: rightCoefficients, from: leftCoefficients,
                                    scales: Polynomial.scales(leftScales, rightScales))
        guard !polynomial.isZero else { return nil }
        let roots = polynomial.realRoots().map(\.value).sorted()
        guard roots.isEmpty || roots.allSatisfy(\.isFinite) else { return nil }
        if roots.isEmpty { return Answer(displayLines: ["no real solution"], values: [], expression: nil, matrix: nil) }
        let values = roots.compactMap { MathFormat.number($0) }
        guard values.count == roots.count else { return nil }
        return Answer(displayLines: values.map { "\(name) = \($0)" }, values: values, expression: nil, matrix: nil)
    }

    private func deviceMatrix() -> Answer? {
        guard let operation = matrixOperation, let texts = matrices, let operands = ExactMatrix.operands(texts) else {
            return nil
        }
        if operation == .eigenvalues {
            guard operands.count == 1, let eigenvalues = ExactMatrix.realEigenvalues(operands[0]) else { return nil }
            let values = eigenvalues.compactMap { MathFormat.number($0) }
            guard values.count == eigenvalues.count else { return nil }
            return Answer(displayLines: [values.joined(separator: ", ")], values: values, expression: nil, matrix: nil)
        }
        guard let result = ExactMatrix.result(operation, operands) else { return nil }
        let matrix = result.map { $0.map(MathFormat.rational) }
        switch operation {
        case .determinant, .trace, .rank, .dot:
            return Answer(displayLines: [matrix[0][0]], values: [], expression: nil, matrix: matrix)
        case .cross:
            return Answer(displayLines: ["(" + matrix[0].joined(separator: ", ") + ")"], values: [], expression: nil, matrix: matrix)
        default:
            return Answer(displayLines: matrix.map { "[" + $0.joined(separator: " ") + "]" }, values: [], expression: nil,
                          matrix: matrix)
        }
    }

    // Linear systems with rational coefficients are solved exactly; a dependent system and every nonlinear one stay
    // with the reader, and MathVerifier won't confirm those.
    private func deviceSystem() -> Answer? {
        guard let names = systemVariables, let equations, !equations.isEmpty,
              let system = LinearSystem(equations: equations, variables: names) else { return nil }
        switch system.solve() {
        case .unique(let solution):
            let values = solution.map(MathFormat.rational)
            return Answer(displayLines: zip(names, values).map { "\($0) = \($1)" }, values: values, expression: nil, matrix: nil)
        case .inconsistent:
            return Answer(displayLines: ["no solution"], values: [], expression: nil, matrix: nil)
        case .underdetermined, nil:
            return nil
        }
    }

    // The unknowns of a system in the order the reader listed them, as the calculator names them ("θ" is "theta");
    // without a list, every variable in the equations in alphabetical order.
    var systemVariables: [String]? {
        if let variables, !variables.isEmpty {
            var names: [String] = []
            for text in variables {
                guard let parsed = try? MathExpression(text), case .variable(let name) = parsed.root else { return nil }
                names.append(name)
            }
            return Set(names).count == names.count ? names : nil
        }
        var all = Set<String>()
        for equation in equations ?? [] {
            guard let left = try? MathExpression(equation.left), let right = try? MathExpression(equation.right) else {
                return nil
            }
            all.formUnion(left.variables.union(right.variables))
        }
        return all.isEmpty ? nil : all.sorted()
    }

    static func variableName(_ named: String?, among variables: Set<String>) -> String {
        if let named, let parsed = try? MathExpression(named), case .variable(let name) = parsed.root { return name }
        return variables.count == 1 ? variables.first! : "x"
    }
}

// MARK: - Exact rationals

// A fraction in lowest terms with a positive denominator. Every operation returns nil instead of overflowing, and the
// caller falls back to the reader's answer.
struct Rational: Hashable, Sendable, CustomStringConvertible {
    let numerator: Int
    let denominator: Int

    static let zero = Rational(0)
    static let one = Rational(1)

    init(_ integer: Int) {
        numerator = integer
        denominator = 1
    }

    init?(_ numerator: Int, _ denominator: Int) {
        guard denominator != 0, numerator != .min, denominator != .min else { return nil }
        let divisor = Self.gcd(numerator, denominator)
        let sign = denominator < 0 ? -1 : 1
        self.numerator = sign * numerator / divisor
        self.denominator = sign * denominator / divisor
    }

    var isZero: Bool { numerator == 0 }
    var double: Double { Double(numerator) / Double(denominator) }
    var description: String { denominator == 1 ? "\(numerator)" : "\(numerator)/\(denominator)" }

    // The decimal a Double literal was written as ("0.1" is 1/10, "2.5e-3" is 1/400), with up to 9 places; nil for
    // anything longer, since its exact value is no longer the one written.
    static func decimal(_ x: Double) -> Rational? {
        guard x.isFinite else { return nil }
        var scale = 1.0
        for places in 0...9 {
            let scaled = (x * scale).rounded()
            if abs(scaled) < 0x1p53, scaled / scale == x {
                return Rational(Int(scaled), Int(pow(10, Double(places))))
            }
            scale *= 10
        }
        return nil
    }

    // The simplest fraction with a denominator up to `maximumDenominator` within `tolerance` of x, by continued
    // fractions; nil when there's none.
    static func approximating(_ x: Double, maximumDenominator: Int, tolerance: Double) -> Rational? {
        guard x.isFinite else { return nil }
        let limit = tolerance
        if x == x.rounded(), abs(x) < 0x1p53 { return Rational(Int(x)) }
        var (h0, h1, k0, k1) = (0.0, 1.0, 1.0, 0.0)
        var remainder = x
        for _ in 0..<64 {
            let whole = remainder.rounded(.down)
            let h2 = whole * h1 + h0, k2 = whole * k1 + k0
            guard abs(h2) < 0x1p53, k2 <= Double(maximumDenominator) else { break }
            (h0, h1, k0, k1) = (h1, h2, k1, k2)
            if abs(h1 / k1 - x) <= limit { return Rational(Int(h1), Int(k1)) }
            let fraction = remainder - whole
            guard fraction > 0 else { break }
            remainder = 1 / fraction
        }
        return nil
    }

    func adding(_ other: Rational) -> Rational? {
        let divisor = Self.gcd(denominator, other.denominator)
        let (left, o1) = numerator.multipliedReportingOverflow(by: other.denominator / divisor)
        let (right, o2) = other.numerator.multipliedReportingOverflow(by: denominator / divisor)
        let (sum, o3) = left.addingReportingOverflow(right)
        let (bottom, o4) = denominator.multipliedReportingOverflow(by: other.denominator / divisor)
        guard !o1, !o2, !o3, !o4 else { return nil }
        return Rational(sum, bottom)
    }

    func negated() -> Rational? { numerator == .min ? nil : Rational(-numerator, denominator) }

    func subtracting(_ other: Rational) -> Rational? { other.negated().flatMap(adding) }

    func multiplying(_ other: Rational) -> Rational? {
        let g1 = Self.gcd(numerator, other.denominator), g2 = Self.gcd(other.numerator, denominator)
        let (top, o1) = (numerator / g1).multipliedReportingOverflow(by: other.numerator / g2)
        let (bottom, o2) = (denominator / g2).multipliedReportingOverflow(by: other.denominator / g1)
        guard !o1, !o2 else { return nil }
        return Rational(top, bottom)
    }

    func dividing(_ other: Rational) -> Rational? {
        guard !other.isZero, let reciprocal = Rational(other.denominator, other.numerator) else { return nil }
        return multiplying(reciprocal)
    }

    func power(_ exponent: Int) -> Rational? {
        // magnitude, not abs: abs(Int.min) traps.
        guard exponent.magnitude <= 64 else { return nil }
        var result = Rational.one
        for _ in 0..<abs(exponent) {
            guard let next = result.multiplying(self) else { return nil }
            result = next
        }
        return exponent < 0 ? Rational.one.dividing(result) : result
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var (x, y) = (a.magnitude, b.magnitude)
        while y != 0 { (x, y) = (y, x % y) }
        return x == 0 ? 1 : Int(x)
    }
}

// How the device writes numbers it worked out: integers plainly, small fractions as p/q, everything else as a decimal
// to 6 significant figures with at least one place, which MathVerifier reads as an approximation.
enum MathFormat {
    static let largestDenominator = 1000

    static func rational(_ value: Rational) -> String {
        value.denominator <= largestDenominator ? value.description : decimal(value.double)
    }

    // `noise` bounds how far rounding may have moved x (an Evaluation's roundingError): within it of zero is zero, and
    // past it nothing is. Without one, anything within 1e-12 of zero is zero, so 3.98e-19 was written "0".
    static func number(_ x: Double, noise: Double? = nil) -> String? {
        guard x.isFinite, noise?.isFinite ?? true else { return nil }
        if let noise, abs(x) <= noise { return "0" }
        if x == x.rounded(), abs(x) < 0x1p53 { return String(Int64(x)) }
        let tolerance = noise.map { max($0, 1e-12 * abs(x)) } ?? 1e-12 * max(1, abs(x))
        // Past 2^53 a Double no longer holds every digit: six figures in scientific notation claim only what it holds
        // (3^50 is 7.17898×10^23, not 717897987691852578422784).
        guard abs(x) < 0x1p53 else { return scientific(x) }
        if let fraction = fraction(x, tolerance: tolerance) { return fraction.description }
        return decimal(x)
    }

    // Six significant figures as "m×10^n", trailing zeros dropped: 1.204×10^24, 3.978×10^-19. MathVerifier reads the
    // mantissa's figures as the rounding.
    static func scientific(_ x: Double, figures: Int = 6) -> String? {
        guard x.isFinite, x != 0 else { return x == 0 ? "0" : nil }
        var exponent = Int(Foundation.log10(abs(x)).rounded(.down))
        var mantissa = x / Foundation.pow(10, Double(exponent))
        let scale = Foundation.pow(10, Double(figures - 1))
        mantissa = (mantissa * scale).rounded() / scale
        if abs(mantissa) >= 10 {
            mantissa /= 10
            exponent += 1
        }
        var text = String(format: "%.\(figures - 1)f", mantissa)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return "\(text)×10^\(exponent)"
    }

    // A fraction with a denominator up to 1000 within `tolerance` of x, and closer than chance would put one: every x
    // lies within about 1/q^2 of some p/q, so for a large x the tolerance alone took sqrt(1e13) for 1135257680/359.
    static func fraction(_ x: Double, tolerance: Double) -> Rational? {
        guard let fraction = Rational.approximating(x, maximumDenominator: largestDenominator, tolerance: tolerance) else {
            return nil
        }
        // A whole number may also be a few roundings off: the root of 1.6e-19 x = 3.2e-7 comes out 2e12 + 2.4e-4.
        let q = Double(fraction.denominator), miss = abs(fraction.double - x)
        return fraction.isZero || miss * q * q <= 1e-6 || (q == 1 && miss <= 1e-15 * abs(x)) ? fraction : nil
    }

    static func decimal(_ x: Double) -> String {
        // Under 0.0001 the zeros before the digits are what a reader miscounts: 6.674×10^-11, not 0.0000000000667400.
        if x != 0, abs(x) < 1e-4 || abs(x) >= 1e15, let scientific = scientific(x) { return scientific }
        let exponent = Int((abs(x)).log10Floor)
        let places = min(30, max(1, 5 - exponent))
        return String(format: "%.\(places)f", x)
    }
}

private extension Double {
    var log10Floor: Double { self == 0 ? 0 : Foundation.log10(self).rounded(.down) }
}

// MARK: - Exact linear forms

// a1*x1 + ... + an*xn + c with rational coefficients.
struct LinearForm: Equatable, Sendable {
    var coefficients: [String: Rational]
    var constant: Rational

    var isConstant: Bool { coefficients.values.allSatisfy(\.isZero) }

    static func constant(_ value: Rational) -> LinearForm { LinearForm(coefficients: [:], constant: value) }

    func combined(with other: LinearForm, subtracting: Bool) -> LinearForm? {
        guard let constant = subtracting ? constant.subtracting(other.constant) : constant.adding(other.constant) else {
            return nil
        }
        var coefficients = self.coefficients
        for (name, value) in other.coefficients {
            let current = coefficients[name] ?? .zero
            guard let next = subtracting ? current.subtracting(value) : current.adding(value) else { return nil }
            coefficients[name] = next
        }
        return LinearForm(coefficients: coefficients, constant: constant)
    }

    func scaled(by factor: Rational) -> LinearForm? {
        guard let constant = constant.multiplying(factor) else { return nil }
        var coefficients: [String: Rational] = [:]
        for (name, value) in self.coefficients {
            guard let scaled = value.multiplying(factor) else { return nil }
            coefficients[name] = scaled
        }
        return LinearForm(coefficients: coefficients, constant: constant)
    }
}

extension MathExpression {
    // The exact value when the expression is rational arithmetic ("3/4 + 2^-1", "0.1*3"); nil for pi, roots that
    // aren't whole, functions of non-whole values, variables, division by zero or overflow.
    func exactValue() -> Rational? {
        // A whole number written out ("121932631112635269") is exact even past Double's 2^53.
        // Int.min is refused like any overflow: no Rational can be negated or divided from it.
        if let whole = Int(source.trimmingCharacters(in: .whitespaces)), whole != .min { return Rational(whole) }
        guard let form = Self.linearForm(root, variables: []), form.isConstant else { return nil }
        return form.constant
    }

    // The expression as an exact linear form in `variables`; nil when it isn't linear in them, mentions any other
    // variable, or needs an irrational number.
    func linearForm(in variables: Set<String>) -> LinearForm? {
        Self.linearForm(root, variables: variables)
    }

    fileprivate static func linearForm(_ node: Node, variables: Set<String>) -> LinearForm? {
        switch node {
        case .number(let value):
            return Rational.decimal(value).map(LinearForm.constant)
        case .constant, .calculus:
            return nil
        case .variable(let name):
            guard variables.contains(name) else { return nil }
            return LinearForm(coefficients: [name: .one], constant: .zero)
        case .negate(let operand):
            return linearForm(operand, variables: variables)?.scaled(by: Rational(-1))
        case .factorial(let operand):
            guard let form = linearForm(operand, variables: variables), form.isConstant,
                  form.constant.denominator == 1, (0...20).contains(form.constant.numerator) else { return nil }
            return .constant(Rational((1...max(1, form.constant.numerator)).reduce(1, *)))
        case .function(let function, let operand):
            // Only whole results count as exact: sqrt(4), abs(-3), log(1000).
            guard let form = linearForm(operand, variables: variables), form.isConstant else { return nil }
            let value = apply(function, form.constant.double)
            guard value.isFinite, value == value.rounded(), abs(value) < 0x1p53 else { return nil }
            return .constant(Rational(Int(value)))
        case .binary(let op, let lhs, let rhs):
            guard let a = linearForm(lhs, variables: variables), let b = linearForm(rhs, variables: variables) else {
                return nil
            }
            switch op {
            case .add: return a.combined(with: b, subtracting: false)
            case .subtract: return a.combined(with: b, subtracting: true)
            case .multiply:
                if a.isConstant { return b.scaled(by: a.constant) }
                if b.isConstant { return a.scaled(by: b.constant) }
                return nil
            case .divide:
                guard b.isConstant, !b.constant.isZero, let reciprocal = Rational.one.dividing(b.constant) else { return nil }
                return a.scaled(by: reciprocal)
            case .power:
                guard b.isConstant, b.constant.denominator == 1 else { return nil }
                if a.isConstant { return a.constant.power(b.constant.numerator).map(LinearForm.constant) }
                switch b.constant.numerator {
                case 1: return a
                case 0: return .constant(.one)
                default: return nil
                }
            }
        }
    }
}

// MARK: - Exact linear systems and matrices

struct LinearSystem: Sendable {
    enum Solution: Equatable, Sendable {
        case unique([Rational])
        case inconsistent
        case underdetermined
    }

    let rows: [[Rational]]
    let constants: [Rational]

    // Each equation as left - right = 0; nil unless every one is linear in `variables` with rational coefficients and
    // mentions nothing else.
    init?(equations: [MathReading.Equation], variables: [String]) {
        let names = Set(variables)
        var rows: [[Rational]] = []
        var constants: [Rational] = []
        for equation in equations {
            guard let left = try? MathExpression(equation.left), let right = try? MathExpression(equation.right),
                  let l = left.linearForm(in: names), let r = right.linearForm(in: names),
                  let form = l.combined(with: r, subtracting: true), let constant = form.constant.negated() else {
                return nil
            }
            rows.append(variables.map { form.coefficients[$0] ?? .zero })
            constants.append(constant)
        }
        self.rows = rows
        self.constants = constants
    }

    // Gauss-Jordan elimination in exact arithmetic; nil if a number outgrows Int.
    func solve() -> Solution? {
        let unknowns = rows.first?.count ?? 0
        var matrix = zip(rows, constants).map { $0 + [$1] }
        var pivotRow = 0
        for column in 0..<unknowns where pivotRow < matrix.count {
            guard let pivot = (pivotRow..<matrix.count).first(where: { !matrix[$0][column].isZero }) else { continue }
            matrix.swapAt(pivot, pivotRow)
            guard let normalized = ExactMatrix.divide(matrix[pivotRow], by: matrix[pivotRow][column]) else { return nil }
            matrix[pivotRow] = normalized
            for row in matrix.indices where row != pivotRow && !matrix[row][column].isZero {
                guard let reduced = ExactMatrix.subtract(matrix[pivotRow], times: matrix[row][column], from: matrix[row]) else {
                    return nil
                }
                matrix[row] = reduced
            }
            pivotRow += 1
        }
        if matrix[pivotRow...].contains(where: { !$0[unknowns].isZero }) { return .inconsistent }
        guard pivotRow == unknowns else { return .underdetermined }
        return .unique((0..<unknowns).map { matrix[$0][unknowns] })
    }
}

enum ExactMatrix {
    // Every operand as exact rationals; nil if any entry isn't rational or a matrix is ragged or empty.
    static func operands(_ texts: [[[String]]]) -> [[[Rational]]]? {
        guard !texts.isEmpty else { return nil }
        var operands: [[[Rational]]] = []
        for operand in texts {
            guard let first = operand.first, !first.isEmpty, operand.allSatisfy({ $0.count == first.count }) else { return nil }
            var rows: [[Rational]] = []
            for row in operand {
                var entries: [Rational] = []
                for text in row {
                    guard let parsed = try? MathExpression(text), let value = parsed.exactValue() else { return nil }
                    entries.append(value)
                }
                rows.append(entries)
            }
            operands.append(rows)
        }
        return operands
    }

    // A 1xn or nx1 matrix as a list.
    static func vector<T>(_ matrix: [[T]]) -> [T]? {
        if matrix.count == 1 { return matrix[0] }
        if matrix.allSatisfy({ $0.count == 1 }) { return matrix.map { $0[0] } }
        return nil
    }

    static func identity(_ n: Int) -> [[Rational]] {
        (0..<n).map { i in (0..<n).map { $0 == i ? Rational.one : .zero } }
    }

    static func product(_ a: [[Rational]], _ b: [[Rational]]) -> [[Rational]]? {
        guard let width = a.first?.count, width == b.count else { return nil }
        var rows: [[Rational]] = []
        for row in a {
            var out: [Rational] = []
            for column in 0..<b[0].count {
                var sum = Rational.zero
                for k in row.indices {
                    guard let term = row[k].multiplying(b[k][column]), let total = sum.adding(term) else { return nil }
                    sum = total
                }
                out.append(sum)
            }
            rows.append(out)
        }
        return rows
    }

    static func rank(_ matrix: [[Rational]]) -> Int? {
        var rows = matrix
        var rank = 0
        for column in 0..<(rows.first?.count ?? 0) where rank < rows.count {
            guard let pivot = (rank..<rows.count).first(where: { !rows[$0][column].isZero }) else { continue }
            rows.swapAt(pivot, rank)
            for row in (rank + 1)..<rows.count where !rows[row][column].isZero {
                guard let factor = rows[row][column].dividing(rows[rank][column]),
                      let reduced = subtract(rows[rank], times: factor, from: rows[row]) else { return nil }
                rows[row] = reduced
            }
            rank += 1
        }
        return rank
    }

    // det(λI - A), ascending, by Faddeev-LeVerrier in exact arithmetic.
    static func characteristicPolynomial(_ matrix: [[Rational]]) -> [Rational]? {
        let n = matrix.count
        guard n > 0, matrix.allSatisfy({ $0.count == n }) else { return nil }
        var coefficients = Array(repeating: Rational.zero, count: n + 1)
        coefficients[n] = .one
        var m = Array(repeating: Array(repeating: Rational.zero, count: n), count: n)
        for k in 1...n {
            guard var next = product(matrix, m) else { return nil }
            for i in 0..<n {
                guard let shifted = next[i][i].adding(coefficients[n - k + 1]) else { return nil }
                next[i][i] = shifted
            }
            m = next
            guard let am = product(matrix, m) else { return nil }
            var trace = Rational.zero
            for i in 0..<n {
                guard let total = trace.adding(am[i][i]) else { return nil }
                trace = total
            }
            guard let c = trace.dividing(Rational(-k)) else { return nil }
            coefficients[n - k] = c
        }
        return coefficients
    }

    // The distinct real eigenvalues in increasing order, or nil unless every eigenvalue is real (counted with
    // multiplicity: a rational root's multiplicity is found exactly, an irrational one counts 1, or 2 if it touches).
    static func realEigenvalues(_ matrix: [[Rational]]) -> [Double]? {
        guard let characteristic = characteristicPolynomial(matrix) else { return nil }
        let polynomial = Polynomial(coefficients: characteristic.map(\.double))
        let roots = polynomial.realRoots()
        var counted = 0
        for root in roots {
            if let exact = Rational.approximating(root.value, maximumDenominator: 1_000_000, tolerance: 1e-9 * max(1, abs(root.value))),
               let multiplicity = multiplicity(of: exact, in: characteristic) {
                counted += multiplicity
            } else {
                counted += root.touching ? 2 : 1
            }
        }
        guard counted == matrix.count else { return nil }
        return roots.map(\.value)
    }

    // How many times (λ - r) divides the polynomial exactly; nil if r isn't a root or a number overflows.
    static func multiplicity(of root: Rational, in coefficients: [Rational]) -> Int? {
        var current = coefficients
        var count = 0
        while current.count > 1 {
            // Synthetic division from the top coefficient down.
            var quotient: [Rational] = []
            var carry = Rational.zero
            for coefficient in current.reversed() {
                guard let product = carry.multiplying(root), let next = coefficient.adding(product) else { return nil }
                quotient.append(next)
                carry = next
            }
            guard let remainder = quotient.popLast(), remainder.isZero else { break }
            current = quotient.reversed()
            count += 1
        }
        return count == 0 ? nil : count
    }

    static func result(_ operation: MathReading.MatrixOperation, _ operands: [[[Rational]]]) -> [[Rational]]? {
        switch operation {
        case .scale:
            guard operands.count == 2 else { return nil }
            let isNumber = { (m: [[Rational]]) in m.count == 1 && m[0].count == 1 }
            let factor: Rational, matrix: [[Rational]]
            if isNumber(operands[0]) {
                (factor, matrix) = (operands[0][0][0], operands[1])
            } else if isNumber(operands[1]) {
                (factor, matrix) = (operands[1][0][0], operands[0])
            } else {
                return nil
            }
            var out: [[Rational]] = []
            for row in matrix {
                var scaled: [Rational] = []
                for entry in row {
                    guard let value = entry.multiplying(factor) else { return nil }
                    scaled.append(value)
                }
                out.append(scaled)
            }
            return out
        case .power:
            guard operands.count == 2, operands[1].count == 1, operands[1][0].count == 1,
                  operands[1][0][0].denominator == 1, operands[1][0][0].numerator.magnitude <= 64 else { return nil }
            let exponent = operands[1][0][0].numerator
            var base = operands[0]
            guard base.count == base[0].count else { return nil }
            if exponent < 0 {
                guard let inverted = inverse(base) else { return nil }
                base = inverted
            }
            var result = identity(base.count)
            for _ in 0..<abs(exponent) {
                guard let next = product(result, base) else { return nil }
                result = next
            }
            return result
        case .trace:
            guard operands.count == 1, let only = operands.first, only.count == only[0].count else { return nil }
            var total = Rational.zero
            for i in only.indices {
                guard let next = total.adding(only[i][i]) else { return nil }
                total = next
            }
            return [[total]]
        case .rank:
            guard operands.count == 1, let rank = rank(operands[0]) else { return nil }
            return [[Rational(rank)]]
        case .dot:
            guard operands.count == 2, let u = vector(operands[0]), let v = vector(operands[1]), u.count == v.count else {
                return nil
            }
            var total = Rational.zero
            for (a, b) in zip(u, v) {
                guard let term = a.multiplying(b), let next = total.adding(term) else { return nil }
                total = next
            }
            return [[total]]
        case .cross:
            guard operands.count == 2, let u = vector(operands[0]), let v = vector(operands[1]), u.count == 3, v.count == 3
            else { return nil }
            var out: [Rational] = []
            for (i, j) in [(1, 2), (2, 0), (0, 1)] {
                guard let a = u[i].multiplying(v[j]), let b = u[j].multiplying(v[i]), let c = a.subtracting(b) else { return nil }
                out.append(c)
            }
            return [out]
        case .eigenvalues:
            return nil
        case .transpose:
            guard operands.count == 1, let only = operands.first else { return nil }
            return (0..<only[0].count).map { column in only.map { $0[column] } }
        case .multiply:
            guard operands.count >= 2 else { return nil }
            var product = operands[0]
            for next in operands.dropFirst() {
                guard product[0].count == next.count else { return nil }
                var rows: [[Rational]] = []
                for row in product {
                    var out: [Rational] = []
                    for column in 0..<next[0].count {
                        var sum = Rational.zero
                        for k in row.indices {
                            guard let term = row[k].multiplying(next[k][column]), let total = sum.adding(term) else { return nil }
                            sum = total
                        }
                        out.append(sum)
                    }
                    rows.append(out)
                }
                product = rows
            }
            return product
        case .add, .subtract:
            guard operands.count >= 2 else { return nil }
            var total = operands[0]
            for next in operands.dropFirst() {
                guard next.count == total.count, next[0].count == total[0].count else { return nil }
                for r in total.indices {
                    for c in total[r].indices {
                        guard let value = operation == .add ? total[r][c].adding(next[r][c]) : total[r][c].subtracting(next[r][c])
                        else { return nil }
                        total[r][c] = value
                    }
                }
            }
            return total
        case .determinant:
            guard operands.count == 1, let only = operands.first, only.count == only[0].count,
                  let value = determinant(only) else { return nil }
            return [[value]]
        case .inverse:
            guard operands.count == 1, let only = operands.first, only.count == only[0].count else { return nil }
            return inverse(only)
        }
    }

    static func determinant(_ matrix: [[Rational]]) -> Rational? {
        var rows = matrix
        var result = Rational.one
        for column in rows.indices {
            guard let pivot = (column..<rows.count).first(where: { !rows[$0][column].isZero }) else { return .zero }
            if pivot != column {
                rows.swapAt(pivot, column)
                guard let flipped = result.negated() else { return nil }
                result = flipped
            }
            guard let next = result.multiplying(rows[column][column]) else { return nil }
            result = next
            for row in (column + 1)..<rows.count where !rows[row][column].isZero {
                guard let factor = rows[row][column].dividing(rows[column][column]),
                      let reduced = subtract(rows[column], times: factor, from: rows[row]) else { return nil }
                rows[row] = reduced
            }
        }
        return result
    }

    // Nil when the matrix is singular (it has no inverse) or a number outgrows Int.
    static func inverse(_ matrix: [[Rational]]) -> [[Rational]]? {
        let n = matrix.count
        var rows = matrix.enumerated().map { i, row in row + (0..<n).map { $0 == i ? Rational.one : .zero } }
        for column in 0..<n {
            guard let pivot = (column..<n).first(where: { !rows[$0][column].isZero }) else { return nil }
            rows.swapAt(pivot, column)
            guard let normalized = divide(rows[column], by: rows[column][column]) else { return nil }
            rows[column] = normalized
            for row in 0..<n where row != column && !rows[row][column].isZero {
                guard let reduced = subtract(rows[column], times: rows[row][column], from: rows[row]) else { return nil }
                rows[row] = reduced
            }
        }
        return rows.map { Array($0[n...]) }
    }

    static func divide(_ row: [Rational], by divisor: Rational) -> [Rational]? {
        var out: [Rational] = []
        for value in row {
            guard let quotient = value.dividing(divisor) else { return nil }
            out.append(quotient)
        }
        return out
    }

    // target - factor * source, entrywise.
    static func subtract(_ source: [Rational], times factor: Rational, from target: [Rational]) -> [Rational]? {
        var out: [Rational] = []
        for (s, t) in zip(source, target) {
            guard let product = s.multiplying(factor), let difference = t.subtracting(product) else { return nil }
            out.append(difference)
        }
        return out
    }
}
