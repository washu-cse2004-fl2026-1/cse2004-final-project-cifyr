import Foundation
import OSLog

// Checks the reader's proposed answer numerically on the device. Only a verified answer is ever offered to the writer;
// "rejected" means the check found it wrong, "unverifiable" means the check couldn't decide either way.
enum MathVerifier {
    enum Verdict: Equatable, Sendable {
        case verified(display: [String])
        case rejected(reason: String)
        case unverifiable(reason: String)
    }

    static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "math-verifier")

    enum Stop: Error {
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
        guard reading.readable else { throw Stop.rejected("The reader couldn't read the problem") }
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
        case .other, .question:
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
            if truth.inconclusive { throw Stop.unverifiable("an integral, series or derivative in it didn't settle, or it takes a root of a negative number") }
            logger.debug("Expression \(expression.description) is undefined (\(truth.value)), as displayed")
            return
        }
        let (claimText, claim) = try singleValue(answer)
        let claimed = try constant(claim, "answer value")
        logger.debug("Expression \(expression.description) = \(truth.value) (magnitude \(truth.magnitude)); claimed \(claimed.value)")
        // "25%" checks its number against the value, which is a percent only when the expression multiplies by 100;
        // otherwise 0.25 shown as "0.25%" would pass.
        if display.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix("%") }),
           expression.source.range(of: #"(?<![\d.])100(?![\d.])"#, options: .regularExpression) == nil {
            throw Stop.rejected("the display shows a percent, but the expression \(expression.source) doesn't work one out")
        }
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
            if truth.inconclusive { throw Stop.unverifiable("an integral, series or derivative in it didn't settle, or it takes a root of a negative number") }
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

    static func require(_ agreement: Agreement, what: String) throws {
        switch agreement {
        case .agrees: return
        case .disagrees: throw Stop.rejected("\(what) doesn't match the computed value")
        case .undecidable: throw Stop.unverifiable("\(what) is beyond what Double precision can confirm")
        }
    }

    static func singleValue(_ answer: MathReading.Answer) throws -> (String, MathExpression) {
        guard answer.values.count == 1 else {
            throw Stop.rejected("expected one answer value, got \(answer.values.count)")
        }
        let text = answer.values[0].trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, try parse(text, "answer value"))
    }

    static func parse(_ text: String?, _ field: String) throws -> MathExpression {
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

    static func constant(_ expression: MathExpression, _ field: String) throws -> MathExpression.Evaluation {
        guard expression.variables.isEmpty else {
            throw Stop.unverifiable("\(field) has unknown variables: \(expression.variables.sorted().joined(separator: ", "))")
        }
        return try evaluateDetailed(expression, [:], field)
    }

    static func evaluate(_ expression: MathExpression, _ binding: [String: Double], _ field: String) throws
        -> Double {
        try evaluateDetailed(expression, binding, field).value
    }

    static func evaluateDetailed(_ expression: MathExpression, _ binding: [String: Double], _ field: String)
        throws -> MathExpression.Evaluation {
        do {
            return try expression.evaluateDetailed(binding)
        } catch {
            throw Stop.unverifiable("\(field) can't be evaluated: \(error)")
        }
    }

    static func resolveVariable(_ named: String?, _ variables: Set<String>) throws -> String {
        if let named = named?.trimmingCharacters(in: .whitespacesAndNewlines), !named.isEmpty {
            // "θ" in the reading names the same variable the parser calls "theta".
            if let parsed = try? MathExpression(named), case .variable(let name) = parsed.root { return name }
            throw Stop.rejected("the variable \"\(named)\" isn't a variable name")
        }
        if variables.count == 1, let only = variables.first { return only }
        if variables.isEmpty { return "x" }
        throw Stop.unverifiable("no variable was named and the problem has several: \(variables.sorted().joined(separator: ", "))")
    }

    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(format: "%.10g", value)
    }
}
