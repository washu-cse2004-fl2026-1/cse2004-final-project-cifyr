import Foundation
import OSLog

extension MathVerifier {
    static func checkSolve(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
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
        logger.debug("Scan found real roots \(roots.map(\.value)) (touching: \(roots.map(\.touching))) in [-1e6, 1e6]")
        for root in roots where !claims.contains(where: { matches($0, root.value, touching: root.touching) }) {
            throw Stop.rejected("missed the real solution \(variable) ≈ \(format(root.value))")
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

    // Sign changes on a grid, refined by bisection; a sign change across a pole doesn't shrink and is dropped. Past
    // 100 the grid spaces out geometrically to 1e6 (|x - 150| = 100 has 250 too), and a dip of |f| to 0 without a
    // sign change is a touching root (sin(x) = 1 at pi/2).
    private static func scanRoots(_ f: (Double) -> Double) -> [(value: Double, touching: Bool)] {
        let coarse = stride(from: -100.0, through: 100.0, by: 0.1).map { $0 + 0.000_123 }
        let fine = stride(from: -10.0, through: 10.0, by: 0.01).map { $0 + 0.000_037 }
        let far = (1...1500).map { 100 * pow(10, Double($0) / 375) + 0.000_071 }
        let grid = (coarse + fine + far + far.map { -$0 }).sorted()
        let samples = grid.map { ($0, f($0)) }
        var roots: [Double] = []
        var touching: [Double] = []
        for ((a, fa), ((_, fb), (c, fc))) in zip(samples, zip(samples.dropFirst(), samples.dropFirst(2)))
            where fa.isFinite && fb.isFinite && fc.isFinite && fb != 0 && (fa < 0) == (fb < 0) && (fb < 0) == (fc < 0)
            && abs(fb) < abs(fa) && abs(fb) <= abs(fc) {
            if let dip = lowestPoint(of: { abs(f($0)) }, from: a, to: c), abs(f(dip)) <= 1e-9 * max(abs(fa), abs(fc)) {
                touching.append(dip)
            }
        }
        for (index, ((a, fa), (b, fb))) in zip(samples, samples.dropFirst()).enumerated() where fa.isFinite && fb.isFinite {
            if fa == 0 {
                // A run of zeros is underflow (e^x far left), not a root.
                if fb != 0, index == 0 || samples[index - 1].1 != 0 { roots.append(a) }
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
        var distinct: [(value: Double, touching: Bool)] = []
        for root in roots where !distinct.contains(where: { abs($0.value - root) <= 1e-9 * max(1, abs(root)) }) {
            distinct.append((root, false))
        }
        for root in touching where !distinct.contains(where: { abs($0.value - root) <= 1e-6 * max(1, abs(root)) }) {
            distinct.append((root, true))
        }
        return distinct
    }

    // Golden-section search for the lowest point of g on [a, b], which holds one dip.
    private static func lowestPoint(of g: (Double) -> Double, from a: Double, to b: Double) -> Double? {
        let ratio = (5.0.squareRoot() - 1) / 2
        var (low, high) = (a, b)
        var left = high - ratio * (high - low), right = low + ratio * (high - low)
        var (gLeft, gRight) = (g(left), g(right))
        for _ in 0..<120 where high - low > 1e-15 * max(1, abs(low)) {
            guard gLeft.isFinite, gRight.isFinite else { return nil }
            if gLeft < gRight {
                high = right
                right = left
                gRight = gLeft
                left = high - ratio * (high - low)
                gLeft = g(left)
            } else {
                low = left
                left = right
                gLeft = gRight
                right = low + ratio * (high - low)
                gRight = g(right)
            }
        }
        return (low + high) / 2
    }

    static func checkSimplify(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
        let original = try parse(reading.expression, "expression")
        let simplified = try parse(answer.expression, "answer.expression")
        try compareExpressions(original, simplified, labels: ("the expression", "the answer"), seed: 0x51A9)
        try checkExpressionDisplay(display, matches: simplified, withConstant: false)
    }

    // Equal values at seeded sample points wherever both sides are defined.
    static func compareExpressions(_ first: MathExpression, _ second: MathExpression,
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

    // Linear systems with rational coefficients are solved exactly and the answer must be that solution (or "no
    // solution" when the equations contradict). A dependent system, or any nonlinear one, can at best be checked by
    // substitution, which can't rule out other solutions, so it is never verified.
    static func checkSystem(_ reading: MathReading, _ answer: MathReading.Answer, _ display: [String]) throws {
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
}
