import Foundation
import OSLog

extension MathVerifier {
    // y', y'' and dy/dx written into calculator syntax as the variables y_1 and y_2 (y the dependent variable).
    static func derivativeNames(_ text: String, dependent: String = "y") -> String {
        var out = text.replacingOccurrences(of: "′", with: "'").replacingOccurrences(of: "″", with: "''")
        let d = NSRegularExpression.escapedPattern(for: dependent)
        out = out.replacingOccurrences(of: #"d\^?2\s*"# + d + #"\s*/\s*d[a-z]\s*\^?\s*2"#, with: dependent + "''",
                                       options: .regularExpression)
        out = out.replacingOccurrences(of: #"d\s*"# + d + #"\s*/\s*d[a-z]"#, with: dependent + "'", options: .regularExpression)
        // The calculator syntax for the same thing (Gemini wrote "diff(y, x) = 2*y" on 2026-11-20).
        out = out.replacingOccurrences(of: #"diff\(\s*diff\(\s*"# + d + #"\s*,\s*[a-z]\s*\)\s*,\s*[a-z]\s*\)"#, with: dependent + "''",
                                       options: .regularExpression)
        out = out.replacingOccurrences(of: #"diff\(\s*"# + d + #"\s*,\s*[a-z]\s*,\s*2\s*\)"#, with: dependent + "''", options: .regularExpression)
        out = out.replacingOccurrences(of: #"diff\(\s*"# + d + #"\s*(?:,\s*[a-z]\s*)?\)"#, with: dependent + "'", options: .regularExpression)
        for (marks, order) in [("'''", 3), ("''", 2), ("'", 1)] {
            out = out.replacingOccurrences(of: dependent + marks, with: "\(dependent)_\(order)")
        }
        return out
    }

    // The proposed solution, substituted with its derivatives (central differences) into the equation at sample points
    // and random values of its constants, must leave it at 0. With no initial conditions the answer must be the general
    // solution: as many constants as the order, independent of each other. With conditions it must meet them and have no
    // constants left; a particular solution with no conditions is never verified.
    static func checkDifferentialEquation(_ reading: MathReading, _ answer: MathReading.Answer,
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
            // Fewer conditions than the order leave a family: y'' + y = 0 with y(0) = 0 is C*sin(x), not sin(x).
            let free = max(order - conditions.count, 0)
            guard constants.count == free else {
                throw Stop.rejected(free == 0
                    ? "initial conditions were given but \(constants.joined(separator: ", ")) is left free"
                    : "\(conditions.count) condition(s) on an order-\(order) equation leave \(free) constant(s), not \(constants.count)")
            }
            // The conditions hold whatever the constants left are.
            for attempt in 0..<(free == 0 ? 1 : 3) {
                let binding = Dictionary(uniqueKeysWithValues: constants.map { ($0, 0.7 + 0.9 * Double(attempt)) })
                for condition in conditions {
                    try checkInitialCondition(condition, dependent: y, x: x, binding: binding, derivatives: derivatives)
                }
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
                                              binding: [String: Double],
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
        guard let values = derivatives(at, binding) else { throw Stop.rejected("the solution isn't defined at \(x) = \(format(at))") }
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
}
