import Foundation

// Calculator syntax ("2x^2 - 3sin(theta)/4", "sqrt(2)", "(x+1)(x-1)", "2pi r"), parsed once into a tree and evaluated
// with variable bindings. MathVerifier checks Claude's answers with it, so anything ambiguous is an error, not a guess.
struct MathExpression: Equatable, Sendable, CustomStringConvertible {
    indirect enum Node: Equatable, Sendable {
        case number(Double)
        case constant(Constant)
        case variable(String)
        case negate(Node)
        case factorial(Node)
        case binary(BinaryOperator, Node, Node)
        case function(Function, Node)
        // int(f, x, a, b), diff(f, x), sum(f, n, a, b), prod(f, n, a, b): the body, the variable they bind, and the
        // bounds (nil for diff, which is taken at the variable's current value).
        case calculus(Calculus, Node, String, Node?, Node?)
    }

    enum Calculus: String, Sendable, CaseIterable {
        case integral = "int", derivative = "diff", sum, product = "prod"
    }

    enum Constant: String, Sendable {
        case pi, e, infinity

        var value: Double {
            switch self {
            case .pi: Double.pi
            case .e: M_E
            case .infinity: Double.infinity
            }
        }
    }

    enum BinaryOperator: String, Sendable {
        case add = "+", subtract = "-", multiply = "*", divide = "/", power = "^"
    }

    enum Function: String, Sendable, CaseIterable {
        case sin, cos, tan, sec, csc, cot
        case asin, acos, atan
        case sinh, cosh, tanh
        case exp, ln, log, log2, log10, sqrt, cbrt, abs
        // -log10 of a concentration in mol/L: pH(0.001) is 3.
        case pH, pOH

        static func named(_ name: String) -> Function? {
            switch name {
            case "arcsin": .asin
            case "arccos": .acos
            case "arctan": .atan
            default: Function(rawValue: name)
            }
        }
    }

    // How one evaluation went, beyond its value.
    struct Evaluation: Equatable, Sendable {
        let value: Double
        // The largest magnitude of any intermediate value: the scale that rounding error is relative to.
        let magnitude: Double
        // A first-order bound on how far rounding may have moved `value` from the exact result.
        let roundingError: Double
        // Some operation on finite inputs exceeded Double's range, as opposed to a division by zero or a domain error.
        let overflowed: Bool
        // An integral, series or derivative couldn't be computed to its tolerance, or a negative number was raised to a
        // fractional power, so a NaN here proves nothing.
        let inconclusive: Bool
    }

    // Parsing, evaluation and even freeing a tree recurse once per level, and tests and tasks run on 512 KB stacks, so
    // depth is capped well below what overflows a Debug build. Handwritten problems never come close.
    static let maximumLength = 1000
    static let maximumNesting = 64
    static let maximumDepth = 128
    static let constantNames: [String: Constant] = ["pi": .pi, "e": .e, "inf": .infinity, "infinity": .infinity]
    static let greekNames: Set<String> = [
        "alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu",
        "xi", "omicron", "rho", "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega",
    ]

    let source: String
    let root: Node
    let variables: Set<String>

    init(_ source: String) throws(MathExpressionError) {
        guard source.count <= Self.maximumLength else { throw .tooLong(source.count) }
        let tokens = try Lexer.tokens(in: source)
        var parser = Parser(tokens: tokens)
        let root = try parser.parse()
        guard Self.depth(of: root) <= Self.maximumDepth else { throw .tooDeep }
        self.init(source: source, root: root)
    }

    init(source: String, root: Node) {
        self.source = source
        self.root = root
        var names = Set<String>()
        Self.collectVariables(root, into: &names)
        variables = names
    }

    static func parse(_ source: String) throws(MathExpressionError) -> MathExpression {
        try MathExpression(source)
    }

    // The fully parenthesized tree, so precedence is visible: "-x^2" is "(-(x ^ 2))".
    var description: String { Self.describe(root) }

    func evaluate(_ bindings: [String: Double] = [:]) throws(MathExpressionError) -> Double {
        try evaluateDetailed(bindings).value
    }

    func evaluateDetailed(_ bindings: [String: Double] = [:]) throws(MathExpressionError) -> Evaluation {
        var state = EvaluationState()
        let result = try Self.evaluate(root, bindings, &state)
        return Evaluation(value: result.value, magnitude: state.magnitude, roundingError: result.error,
                          overflowed: state.overflowed, inconclusive: state.inconclusive)
    }

    // Ascending coefficients when the expression is a polynomial in `variable` of degree at most `maximumDegree`, with
    // every other variable taken from `bindings`; nil otherwise (a function of the variable, a division by it, a
    // non-integer power, an unbound variable).
    func polynomialCoefficients(in variable: String, bindings: [String: Double] = [:], maximumDegree: Int = 64)
        -> [Double]? {
        guard let coefficients = Self.coefficients(root, variable, bindings, maximumDegree) else { return nil }
        return coefficients.allSatisfy(\.isFinite) ? coefficients : nil
    }

    // How large each coefficient's terms were before they cancelled: the coefficients with every sign made positive.
    // Rounding dust is tiny against this, while a coefficient small in its own right ("1e-20x = 1") is not.
    func polynomialScales(in variable: String, bindings: [String: Double] = [:], maximumDegree: Int = 64) -> [Double]? {
        guard let absolute = Self.absolute(root, variable, bindings),
              let scales = Self.coefficients(absolute, variable, bindings, maximumDegree) else { return nil }
        return scales.allSatisfy(\.isFinite) ? scales : nil
    }
}

enum MathExpressionError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    case tooLong(Int)
    case tooDeep
    case unexpectedCharacter(Character, at: Int)
    case invalidNumber(String, at: Int)
    case unexpectedToken(String, at: Int)
    case unexpectedEnd
    case mismatchedParenthesis(String, at: Int)
    case unknownFunction(String, at: Int)
    case functionNeedsParentheses(String, at: Int)
    case ambiguous(String, at: Int)
    case unboundVariable(String)
    case calculusArguments(String, at: Int)
    case tooExpensive

    var description: String {
        switch self {
        case .empty: "the expression is empty"
        case .tooLong(let count): "the expression is \(count) characters, over the \(MathExpression.maximumLength) limit"
        case .tooDeep: "the expression nests too deeply to check safely"
        case .unexpectedCharacter(let character, let at): "unexpected character \"\(character)\" at \(at)"
        case .invalidNumber(let text, let at): "\"\(text)\" at \(at) isn't a number"
        case .unexpectedToken(let text, let at): "unexpected \"\(text)\" at \(at)"
        case .unexpectedEnd: "the expression ends too early"
        case .mismatchedParenthesis(let detail, let at): "mismatched parenthesis at \(at): \(detail)"
        case .unknownFunction(let name, let at): "unknown function \"\(name)\" at \(at)"
        case .functionNeedsParentheses(let name, let at): "\(name) at \(at) needs its argument in parentheses"
        case .ambiguous(let detail, let at): "ambiguous at \(at): \(detail)"
        case .unboundVariable(let name): "no value for the variable \"\(name)\""
        case .calculusArguments(let usage, let at): "at \(at), write \(usage)"
        case .tooExpensive: "the expression takes too long to evaluate on the device"
        }
    }
}

// MARK: - Lexing

private enum TokenKind: Equatable {
    case number(Double)
    case identifier(String)
    case symbol(Character)
    case open(Character)
    case close(Character)
    case bar
    case comma
    case end
}

private struct Token {
    let kind: TokenKind
    let text: String
    let position: Int
}

private enum Lexer {
    static let symbolAliases: [Character: Character] = [
        "+": "+", "-": "-", "−": "-", "–": "-", "—": "-", "*": "*", "×": "*", "·": "*", "⋅": "*", "∙": "*",
        "/": "/", "÷": "/", "^": "^", "!": "!",
    ]
    static let letterAliases: [Character: String] = [
        "π": "pi", "∞": "infinity", "√": "sqrt", "α": "alpha", "β": "beta", "γ": "gamma", "δ": "delta",
        "ε": "epsilon", "θ": "theta", "λ": "lambda", "μ": "mu", "ρ": "rho", "σ": "sigma", "τ": "tau", "φ": "phi",
        "ϕ": "phi", "χ": "chi", "ψ": "psi", "ω": "omega",
    ]
    static let superscripts: [Character: Double] = ["²": 2, "³": 3]

    static func tokens(in source: String) throws(MathExpressionError) -> [Token] {
        let characters = Array(source)
        var tokens: [Token] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let start = index
            if character.isWhitespace {
                index += 1
            } else if character.isASCII, character.isNumber || character == "." {
                let text = scanNumber(characters, &index)
                guard let value = Double(text), value.isFinite else { throw .invalidNumber(text, at: start) }
                tokens.append(Token(kind: .number(value), text: text, position: start))
            } else if character.isASCII, character.isLetter || character == "_" {
                let name = scanIdentifier(characters, &index)
                tokens.append(Token(kind: .identifier(name), text: name, position: start))
            } else if let name = letterAliases[character] {
                index += 1
                tokens.append(Token(kind: .identifier(name), text: String(character), position: start))
            } else if let power = superscripts[character] {
                index += 1
                tokens.append(Token(kind: .symbol("^"), text: "^", position: start))
                tokens.append(Token(kind: .number(power), text: String(character), position: start))
            } else if character == "*", index + 1 < characters.count, characters[index + 1] == "*" {
                index += 2
                tokens.append(Token(kind: .symbol("^"), text: "**", position: start))
            } else if let symbol = symbolAliases[character] {
                index += 1
                tokens.append(Token(kind: .symbol(symbol), text: String(character), position: start))
            } else if character == "(" || character == "[" || character == "{" {
                index += 1
                tokens.append(Token(kind: .open(character), text: String(character), position: start))
            } else if character == ")" || character == "]" || character == "}" {
                index += 1
                tokens.append(Token(kind: .close(character), text: String(character), position: start))
            } else if character == "|" {
                index += 1
                tokens.append(Token(kind: .bar, text: "|", position: start))
            } else if character == "," {
                index += 1
                tokens.append(Token(kind: .comma, text: ",", position: start))
            } else {
                throw .unexpectedCharacter(character, at: start)
            }
        }
        tokens.append(Token(kind: .end, text: "", position: characters.count))
        return tokens
    }

    // Digits with at most one point, then an exponent only when "e" is followed by digits ("2e3" is 2000; "2e" and
    // "2e^x" are 2 times e).
    private static func scanNumber(_ characters: [Character], _ index: inout Int) -> String {
        let start = index
        while index < characters.count, characters[index].isASCII,
              characters[index].isNumber || characters[index] == "." {
            index += 1
        }
        if index < characters.count, characters[index] == "e" || characters[index] == "E" {
            var lookahead = index + 1
            if lookahead < characters.count, characters[lookahead] == "+" || characters[lookahead] == "-" {
                lookahead += 1
            }
            if lookahead < characters.count, characters[lookahead].isASCII, characters[lookahead].isNumber {
                index = lookahead
                while index < characters.count, characters[index].isASCII, characters[index].isNumber { index += 1 }
            }
        }
        return String(characters[start..<index])
    }

    // Letters, plus digits only after "_" (x_1) or as log2/log10, so "x2" is an error instead of a silent variable.
    private static func scanIdentifier(_ characters: [Character], _ index: inout Int) -> String {
        let start = index
        while index < characters.count, characters[index].isASCII, characters[index].isLetter { index += 1 }
        if index < characters.count, characters[index] == "_" {
            index += 1
            while index < characters.count, characters[index].isASCII,
                  characters[index].isLetter || characters[index].isNumber {
                index += 1
            }
        }
        var name = String(characters[start..<index])
        if name == "log" {
            for suffix in ["10", "2"] {
                let digits = Array(suffix)
                let end = index + digits.count
                guard end <= characters.count, Array(characters[index..<end]) == digits else { continue }
                let followedByDigit = end < characters.count && characters[end].isASCII && characters[end].isNumber
                if !followedByDigit {
                    name += suffix
                    index = end
                    break
                }
            }
        }
        return name
    }
}

// MARK: - Parsing

// sum := term (("+" | "-") term)*
// term := unary (("*" | "/") unary | implicit power)*      implicit: "2x", "3(x+1)", "x(x+1)", "2sin(x)"
// unary := ("-" | "+") unary | power                      so -x^2 is -(x^2)
// power := postfix ("^" unary)?                           right-associative: 2^3^2 is 2^9
// postfix := primary "!"*
private struct Parser {
    let tokens: [Token]
    var index = 0
    var depth = 0
    // Bars opened and not yet closed outside any bracket: inside one, a "|" after a factor closes it; outside, it
    // opens an absolute value multiplied in ("2|x|", "x|x|").
    var openBars = 0

    init(tokens: [Token]) {
        self.tokens = tokens
    }

    var current: Token { tokens[index] }

    mutating func parse() throws(MathExpressionError) -> MathExpression.Node {
        if case .end = current.kind { throw .empty }
        let node = try parseSum()
        switch current.kind {
        case .end: return node
        case .close: throw .mismatchedParenthesis("\"\(current.text)\" has no opening partner", at: current.position)
        case .bar: throw .mismatchedParenthesis("\"|\" has no opening partner", at: current.position)
        default: throw .unexpectedToken(current.text, at: current.position)
        }
    }

    private mutating func advance() {
        if index < tokens.count - 1 { index += 1 }
    }

    private mutating func enter() throws(MathExpressionError) {
        depth += 1
        if depth > MathExpression.maximumNesting { throw .tooDeep }
    }

    private mutating func parseSum() throws(MathExpressionError) -> MathExpression.Node {
        var left = try parseTerm()
        while case .symbol(let symbol) = current.kind, symbol == "+" || symbol == "-" {
            advance()
            let right = try parseTerm()
            left = .binary(symbol == "+" ? .add : .subtract, left, right)
        }
        return left
    }

    private mutating func parseTerm() throws(MathExpressionError) -> MathExpression.Node {
        var left = try parseUnary()
        while true {
            if case .symbol(let symbol) = current.kind, symbol == "*" || symbol == "/" {
                advance()
                let right = try parseUnary()
                left = .binary(symbol == "*" ? .multiply : .divide, left, right)
                continue
            }
            switch current.kind {
            case .number:
                // "2 3" or "(x+1)2" is more likely a misread than a product.
                throw .ambiguous("a number directly after another factor", at: current.position)
            case .identifier, .open:
                let right = try parsePower()
                left = .binary(.multiply, left, right)
            case .bar where openBars == 0:
                let right = try parsePower()
                left = .binary(.multiply, left, right)
            default:
                return left
            }
        }
    }

    private mutating func parseUnary() throws(MathExpressionError) -> MathExpression.Node {
        try enter()
        defer { depth -= 1 }
        if case .symbol(let symbol) = current.kind, symbol == "-" || symbol == "+" {
            advance()
            let operand = try parseUnary()
            return symbol == "-" ? .negate(operand) : operand
        }
        return try parsePower()
    }

    private mutating func parsePower() throws(MathExpressionError) -> MathExpression.Node {
        let base = try parsePostfix()
        guard case .symbol("^") = current.kind else { return base }
        advance()
        let exponent = try parseUnary()
        return .binary(.power, base, exponent)
    }

    private mutating func parsePostfix() throws(MathExpressionError) -> MathExpression.Node {
        var node = try parsePrimary()
        while case .symbol("!") = current.kind {
            advance()
            node = .factorial(node)
        }
        return node
    }

    private mutating func parsePrimary() throws(MathExpressionError) -> MathExpression.Node {
        try enter()
        defer { depth -= 1 }
        let token = current
        switch token.kind {
        case .number(let value):
            advance()
            return .number(value)
        case .identifier(let name):
            advance()
            if let function = MathExpression.Function.named(name) {
                return try parseFunction(function, token)
            }
            if let calculus = MathExpression.Calculus(rawValue: name), case .open = current.kind {
                return try parseCalculus(calculus, token)
            }
            if let constant = MathExpression.constantNames[name] { return .constant(constant) }
            if name.count > 1, !MathExpression.greekNames.contains(name), case .open = current.kind {
                throw .unknownFunction(name, at: token.position)
            }
            return .variable(name)
        case .open(let opening):
            advance()
            let inner = try bracketed { parser throws(MathExpressionError) in try parser.parseSum() }
            try close(opening, openedAt: token.position)
            return inner
        case .bar:
            advance()
            openBars += 1
            let inner = try parseSum()
            openBars -= 1
            guard case .bar = current.kind else {
                throw .mismatchedParenthesis("\"|\" is never closed", at: token.position)
            }
            advance()
            return .function(.abs, inner)
        case .close:
            throw .mismatchedParenthesis("\"\(token.text)\" has no opening partner", at: token.position)
        case .end:
            throw .unexpectedEnd
        case .symbol, .comma:
            throw .unexpectedToken(token.text, at: token.position)
        }
    }

    // int(f, x, a, b), sum(f, n, a, b), prod(f, n, a, b) and diff(f, x); the second argument is a bare variable.
    private mutating func parseCalculus(_ calculus: MathExpression.Calculus, _ token: Token)
        throws(MathExpressionError) -> MathExpression.Node {
        let usage = calculus == .derivative ? "diff(f, x)" : "\(calculus.rawValue)(f, x, a, b)"
        guard case .open(let opening) = current.kind else { throw .calculusArguments(usage, at: token.position) }
        let openedAt = current.position
        advance()
        let saved = openBars
        openBars = 0
        defer { openBars = saved }
        let body = try parseSum()
        try comma(usage, token)
        guard case .identifier(let name) = current.kind, MathExpression.Function.named(name) == nil,
              MathExpression.Calculus(rawValue: name) == nil, MathExpression.constantNames[name] == nil else {
            throw .calculusArguments(usage, at: current.position)
        }
        advance()
        var lower: MathExpression.Node?
        var upper: MathExpression.Node?
        if calculus != .derivative {
            try comma(usage, token)
            lower = try parseSum()
            try comma(usage, token)
            upper = try parseSum()
        }
        if case .comma = current.kind { throw .calculusArguments(usage, at: current.position) }
        try close(opening, openedAt: openedAt)
        return .calculus(calculus, body, name, lower, upper)
    }

    private mutating func comma(_ usage: String, _ token: Token) throws(MathExpressionError) {
        guard case .comma = current.kind else { throw .calculusArguments(usage, at: current.position) }
        advance()
    }

    // "sin(x)", "sin[x]", and "sin^2(x)" for sin(x)^2; "sin^-1(x)" is refused since it may mean arcsin.
    private mutating func parseFunction(_ function: MathExpression.Function, _ token: Token)
        throws(MathExpressionError) -> MathExpression.Node {
        var exponent: MathExpression.Node?
        if case .symbol("^") = current.kind {
            advance()
            if case .symbol = current.kind {
                throw .ambiguous("\(token.text)^ with a signed power could mean an inverse", at: token.position)
            }
            exponent = try parsePrimary()
        }
        // "ln|x|": bars are brackets that take an absolute value.
        if case .bar = current.kind {
            let call = MathExpression.Node.function(function, try parsePrimary())
            return exponent.map { .binary(.power, call, $0) } ?? call
        }
        guard case .open(let opening) = current.kind else {
            throw .functionNeedsParentheses(token.text, at: token.position)
        }
        let openedAt = current.position
        advance()
        let argument = try bracketed { parser throws(MathExpressionError) in try parser.parseSum() }
        try close(opening, openedAt: openedAt)
        let call = MathExpression.Node.function(function, argument)
        return exponent.map { .binary(.power, call, $0) } ?? call
    }

    private mutating func bracketed(_ parse: (inout Parser) throws(MathExpressionError) -> MathExpression.Node)
        throws(MathExpressionError) -> MathExpression.Node {
        let saved = openBars
        openBars = 0
        defer { openBars = saved }
        return try parse(&self)
    }

    private mutating func close(_ opening: Character, openedAt: Int) throws(MathExpressionError) {
        let expected: Character = switch opening {
        case "[": "]"
        case "{": "}"
        default: ")"
        }
        switch current.kind {
        case .close(let closing) where closing == expected:
            advance()
        case .close(let closing):
            throw .mismatchedParenthesis("\"\(opening)\" at \(openedAt) closed by \"\(closing)\"", at: current.position)
        case .end:
            throw .mismatchedParenthesis("\"\(opening)\" is never closed", at: openedAt)
        default:
            throw .unexpectedToken(current.text, at: current.position)
        }
    }
}

// MARK: - Evaluation

private struct EvaluationState {
    var magnitude = 0.0
    var overflowed = false
    var inconclusive = false
    var integralDepth = 0
    // Nested integrals and series multiply their work, so one evaluation is capped rather than left to hang.
    var steps = 0
    static let maximumSteps = 4_000_000

    mutating func record(_ value: Double, from operands: Double...) -> Double {
        if value.isFinite {
            magnitude = max(magnitude, abs(value))
        } else if value.isInfinite, operands.allSatisfy(\.isFinite) {
            overflowed = true
        }
        return value
    }
}

// A value with a first-order bound on its accumulated rounding error.
private struct Bounded {
    let value: Double
    let error: Double
}

extension MathExpression {
    private static let unit = Double.ulpOfOne

    fileprivate static func evaluate(_ node: Node, _ bindings: [String: Double], _ state: inout EvaluationState)
        throws(MathExpressionError) -> Bounded {
        state.steps += 1
        if state.steps > EvaluationState.maximumSteps { throw .tooExpensive }
        switch node {
        case .calculus(let calculus, let body, let variable, let lower, let upper):
            return try evaluateCalculus(calculus, body, variable, lower, upper, bindings, &state)
        case .number(let value):
            state.magnitude = max(state.magnitude, abs(value))
            let exact = value == value.rounded() && abs(value) < 0x1p53
            return Bounded(value: value, error: exact ? 0 : unit * abs(value))
        case .constant(let constant):
            let value = constant.value
            return Bounded(value: value, error: value.isFinite ? unit * abs(value) : 0)
        case .variable(let name):
            guard let value = bindings[name] else { throw .unboundVariable(name) }
            state.magnitude = max(state.magnitude, abs(value))
            return Bounded(value: value, error: 0)
        case .negate(let operand):
            let x = try evaluate(operand, bindings, &state)
            return Bounded(value: -x.value, error: x.error)
        case .factorial(let operand):
            let n = try evaluate(operand, bindings, &state)
            let value = state.record(factorial(n.value), from: n.value)
            return Bounded(value: value, error: n.error == 0 ? unit * abs(value) * max(1, n.value) : .infinity)
        case .binary(let op, let lhs, let rhs):
            let a = try evaluate(lhs, bindings, &state)
            let b = try evaluate(rhs, bindings, &state)
            let (x, y, ex, ey) = (a.value, b.value, a.error, b.error)
            switch op {
            case .add:
                let value = state.record(x + y, from: x, y)
                return Bounded(value: value, error: ex + ey + unit * abs(value))
            case .subtract:
                let value = state.record(x - y, from: x, y)
                return Bounded(value: value, error: ex + ey + unit * abs(value))
            case .multiply:
                let value = state.record(x * y, from: x, y)
                return Bounded(value: value, error: abs(x) * ey + abs(y) * ex + ex * ey + unit * abs(value))
            case .divide:
                // A finite quotient blowing up is overflow; dividing by zero is undefined, not overflow.
                guard y != 0 else { return Bounded(value: x / y, error: .infinity) }
                let value = state.record(x / y, from: x, y)
                let error = abs(y) > ey ? (ex + abs(value) * ey) / (abs(y) - ey) : .infinity
                return Bounded(value: value, error: error + unit * abs(value))
            case .power:
                guard x != 0 else { return Bounded(value: Foundation.pow(x, y), error: ex) }
                // (-8)^(1/3) is -2 to many writers; its NaN is a branch left unchosen, not proof of "undefined".
                if x < 0, y.isFinite, y != y.rounded() { state.inconclusive = true }
                let value = state.record(power(x, y), from: x, y)
                let sensitivity = abs(y) * ex / abs(x) + (x > 0 ? abs(Foundation.log(x)) * ey : 0)
                return Bounded(value: value, error: abs(value) * (sensitivity + 2 * unit))
            }
        case .function(let function, let operand):
            let x = try evaluate(operand, bindings, &state)
            let value = apply(function, x.value)
            switch function {
            case .exp, .sinh, .cosh: _ = state.record(value, from: x.value)
            default: if value.isFinite { state.magnitude = max(state.magnitude, abs(value)) }
            }
            let slope = derivativeBound(function, x.value, value)
            let propagated = x.error == 0 ? 0 : slope * x.error
            return Bounded(value: value, error: propagated + 2 * unit * abs(value))
        }
    }

    // |f'(x)|, the factor by which an input error reaches the output.
    private static func derivativeBound(_ function: Function, _ x: Double, _ fx: Double) -> Double {
        switch function {
        case .sin, .cos: 1
        case .tan, .cot: 1 + fx * fx
        case .sec: abs(fx * Foundation.tan(x))
        case .csc: abs(fx / Foundation.tan(x))
        case .asin, .acos: 1 / Foundation.sqrt(max(0, 1 - x * x))
        case .atan: 1 / (1 + x * x)
        case .sinh: Foundation.cosh(x)
        case .cosh: abs(Foundation.sinh(x))
        case .tanh: 1 - fx * fx
        case .exp: abs(fx)
        case .ln: 1 / abs(x)
        case .log, .log10: 1 / (abs(x) * M_LN10)
        case .log2: 1 / (abs(x) * M_LN2)
        case .sqrt: 1 / (2 * abs(fx))
        case .cbrt: 1 / (3 * fx * fx)
        case .abs: 1
        case .pH, .pOH: 1 / (abs(x) * M_LN10)
        }
    }

    // pow() gives NaN for a negative base with a fractional exponent; odd roots like (-8)^(1/3) stay NaN on purpose,
    // since the real cube root is cbrt and a branch choice here could disagree with the writer's.
    private static func power(_ base: Double, _ exponent: Double) -> Double {
        Foundation.pow(base, exponent)
    }

    private static func factorial(_ n: Double) -> Double {
        guard n.isFinite, n >= 0, n == n.rounded() else { return .nan }
        guard n <= 170 else { return .infinity }
        var product = 1.0
        var k = 2.0
        while k <= n {
            product *= k
            k += 1
        }
        return product
    }

    static func apply(_ function: Function, _ x: Double) -> Double {
        switch function {
        case .sin: Foundation.sin(x)
        case .cos: Foundation.cos(x)
        case .tan: Foundation.tan(x)
        case .sec: 1 / Foundation.cos(x)
        case .csc: 1 / Foundation.sin(x)
        case .cot: Foundation.cos(x) / Foundation.sin(x)
        case .asin: Foundation.asin(x)
        case .acos: Foundation.acos(x)
        case .atan: Foundation.atan(x)
        case .sinh: Foundation.sinh(x)
        case .cosh: Foundation.cosh(x)
        case .tanh: Foundation.tanh(x)
        case .exp: Foundation.exp(x)
        case .ln: Foundation.log(x)
        case .log, .log10: Foundation.log10(x)
        case .log2: Foundation.log2(x)
        case .sqrt: Foundation.sqrt(x)
        case .cbrt: Foundation.cbrt(x)
        case .abs: Swift.abs(x)
        case .pH, .pOH: -Foundation.log10(x)
        }
    }

    // Iterative, so measuring a deep tree can't overflow the stack the way recursing over it would.
    fileprivate static func depth(of root: Node) -> Int {
        var stack: [(Node, Int)] = [(root, 1)]
        var deepest = 0
        while let (node, level) = stack.popLast() {
            deepest = max(deepest, level)
            if deepest > maximumDepth { return deepest }
            switch node {
            case .number, .constant, .variable: break
            case .negate(let operand), .factorial(let operand), .function(_, let operand):
                stack.append((operand, level + 1))
            case .binary(_, let lhs, let rhs):
                stack.append((lhs, level + 1))
                stack.append((rhs, level + 1))
            case .calculus(_, let body, _, let lower, let upper):
                for child in [body, lower, upper].compactMap({ $0 }) { stack.append((child, level + 1)) }
            }
        }
        return deepest
    }

    fileprivate static func collectVariables(_ node: Node, into names: inout Set<String>) {
        switch node {
        case .number, .constant: break
        case .variable(let name): names.insert(name)
        case .negate(let operand), .factorial(let operand), .function(_, let operand):
            collectVariables(operand, into: &names)
        case .binary(_, let lhs, let rhs):
            collectVariables(lhs, into: &names)
            collectVariables(rhs, into: &names)
        case .calculus(let calculus, let body, let variable, let lower, let upper):
            // The bound variable is free only in diff, which is taken at its value.
            var inner = Set<String>()
            collectVariables(body, into: &inner)
            if calculus != .derivative { inner.remove(variable) } else { inner.insert(variable) }
            names.formUnion(inner)
            for bound in [lower, upper].compactMap({ $0 }) { collectVariables(bound, into: &names) }
        }
    }

    fileprivate static func mentions(_ node: Node, _ variable: String) -> Bool {
        switch node {
        case .number, .constant: false
        case .variable(let name): name == variable
        case .negate(let operand), .factorial(let operand), .function(_, let operand): mentions(operand, variable)
        case .binary(_, let lhs, let rhs): mentions(lhs, variable) || mentions(rhs, variable)
        case .calculus(let calculus, let body, let bound, let lower, let upper):
            [lower, upper].compactMap({ $0 }).contains { mentions($0, variable) }
                || (calculus == .derivative ? (bound == variable || mentions(body, variable))
                    : (bound != variable && mentions(body, variable)))
        }
    }

    fileprivate static func coefficients(_ node: Node, _ variable: String, _ bindings: [String: Double],
                                         _ maximumDegree: Int) -> [Double]? {
        guard mentions(node, variable) else {
            var state = EvaluationState()
            guard let value = try? evaluate(node, bindings, &state).value, value.isFinite else { return nil }
            return [value]
        }
        switch node {
        case .number, .constant, .factorial, .function, .calculus:
            return nil
        case .variable:
            return [0, 1]
        case .negate(let operand):
            return coefficients(operand, variable, bindings, maximumDegree)?.map { -$0 }
        case .binary(let op, let lhs, let rhs):
            switch op {
            case .add, .subtract:
                guard let a = coefficients(lhs, variable, bindings, maximumDegree),
                      let b = coefficients(rhs, variable, bindings, maximumDegree) else { return nil }
                var sum = Array(repeating: 0.0, count: max(a.count, b.count))
                for (i, c) in a.enumerated() { sum[i] += c }
                for (i, c) in b.enumerated() { sum[i] += op == .add ? c : -c }
                return sum
            case .multiply:
                guard let a = coefficients(lhs, variable, bindings, maximumDegree),
                      let b = coefficients(rhs, variable, bindings, maximumDegree) else { return nil }
                return multiply(a, b, maximumDegree)
            case .divide:
                guard !mentions(rhs, variable),
                      let a = coefficients(lhs, variable, bindings, maximumDegree),
                      let divisor = coefficients(rhs, variable, bindings, maximumDegree)?.first,
                      divisor != 0 else { return nil }
                return a.map { $0 / divisor }
            case .power:
                guard !mentions(rhs, variable),
                      let base = coefficients(lhs, variable, bindings, maximumDegree),
                      let exponent = coefficients(rhs, variable, bindings, maximumDegree)?.first,
                      exponent >= 0, exponent == exponent.rounded(),
                      Double(base.count - 1) * exponent <= Double(maximumDegree) else { return nil }
                var result: [Double] = [1]
                for _ in 0..<Int(exponent) {
                    guard let next = multiply(result, base, maximumDegree) else { return nil }
                    result = next
                }
                return result
            }
        }
    }

    // The tree with every sum's terms added as magnitudes; a constant part becomes the largest value met computing it,
    // so "x*(0.1 + 0.2 - 0.3)" keeps the scale of the 0.3 its dust came from.
    private static func absolute(_ node: Node, _ variable: String, _ bindings: [String: Double]) -> Node? {
        func constant(_ node: Node) -> (value: Double, magnitude: Double)? {
            var state = EvaluationState()
            guard let value = try? evaluate(node, bindings, &state).value, value.isFinite else { return nil }
            return (value, max(abs(value), state.magnitude))
        }
        guard mentions(node, variable) else { return constant(node).map { .number($0.magnitude) } }
        switch node {
        case .number, .constant, .factorial, .function, .calculus:
            return nil
        case .variable:
            return node
        case .negate(let operand):
            return absolute(operand, variable, bindings)
        case .binary(let op, let lhs, let rhs):
            switch op {
            case .add, .subtract, .multiply:
                guard let l = absolute(lhs, variable, bindings), let r = absolute(rhs, variable, bindings) else { return nil }
                return .binary(op == .multiply ? .multiply : .add, l, r)
            case .divide:
                // Dividing by the divisor's own value: its inflated magnitude would shrink the scale instead.
                guard !mentions(rhs, variable), let l = absolute(lhs, variable, bindings), let r = constant(rhs) else {
                    return nil
                }
                return .binary(.divide, l, .number(abs(r.value)))
            case .power:
                guard let l = absolute(lhs, variable, bindings) else { return nil }
                return .binary(.power, l, rhs)
            }
        }
    }

    private static func multiply(_ a: [Double], _ b: [Double], _ maximumDegree: Int) -> [Double]? {
        guard a.count + b.count - 2 <= maximumDegree else { return nil }
        var product = Array(repeating: 0.0, count: a.count + b.count - 1)
        for (i, x) in a.enumerated() where x != 0 {
            for (j, y) in b.enumerated() { product[i + j] += x * y }
        }
        return product
    }

    fileprivate static func describe(_ node: Node) -> String {
        switch node {
        case .number(let value):
            value == value.rounded() && Swift.abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case .constant(let constant): constant.rawValue
        case .variable(let name): name
        case .negate(let operand): "(-\(describe(operand)))"
        case .factorial(let operand): "(\(describe(operand))!)"
        case .binary(let op, let lhs, let rhs): "(\(describe(lhs)) \(op.rawValue) \(describe(rhs)))"
        case .function(let function, let operand): "\(function.rawValue)(\(describe(operand)))"
        case .calculus(let calculus, let body, let variable, let lower, let upper):
            "\(calculus.rawValue)(" + ([describe(body), variable] + [lower, upper].compactMap { $0.map(describe) })
                .joined(separator: ", ") + ")"
        }
    }
}

// MARK: - Integrals, derivatives, sums and products

extension MathExpression {
    fileprivate static func evaluateCalculus(_ calculus: Calculus, _ body: Node, _ variable: String, _ lower: Node?,
                                             _ upper: Node?, _ bindings: [String: Double],
                                             _ state: inout EvaluationState) throws(MathExpressionError) -> Bounded {
        var local = bindings
        var failure: MathExpressionError?
        var worstError = 0.0
        var largest = 0.0
        // The body at one value of the bound variable; the first error is kept and rethrown after the numerics.
        func at(_ t: Double) -> Double {
            guard failure == nil else { return .nan }
            local[variable] = t
            do throws(MathExpressionError) {
                let result = try evaluate(body, local, &state)
                if result.value.isFinite {
                    worstError = max(worstError, result.error)
                    largest = max(largest, abs(result.value))
                }
                return result.value
            } catch {
                failure = error
                return .nan
            }
        }
        func inconclusive() -> Bounded {
            state.inconclusive = true
            return Bounded(value: .nan, error: .infinity)
        }

        if calculus == .derivative {
            guard let x0 = bindings[variable] else { throw .unboundVariable(variable) }
            let h = 1e-3 * max(1, abs(x0))
            func fivePoint(_ h: Double) -> Double { (at(x0 - 2 * h) - 8 * at(x0 - h) + 8 * at(x0 + h) - at(x0 + 2 * h)) / (12 * h) }
            let coarse = fivePoint(h), fine = fivePoint(h / 2)
            if let failure { throw failure }
            guard coarse.isFinite, fine.isFinite else { return inconclusive() }
            let noise = 4 * (worstError + unit * largest) / (h / 2)
            // Disagreement between the two steps means a kink or singularity nearby, not a derivative.
            guard abs(coarse - fine) <= 1e-6 * max(abs(fine), 1e-3 * largest) + 100 * noise else { return inconclusive() }
            // A symmetric stencil reads a kink as smooth (|x| at 0 gives 0); one-sided slopes that stay apart as the
            // step halves show it.
            let center = at(x0)
            let gap = (at(x0 + h) - center) / h - (center - at(x0 - h)) / h
            let halfGap = (at(x0 + h / 2) - center) / (h / 2) - (center - at(x0 - h / 2)) / (h / 2)
            if let failure { throw failure }
            if abs(gap) > 100 * noise, abs(halfGap) > 0.75 * abs(gap) { return inconclusive() }
            let extrapolated = (16 * fine - coarse) / 15
            return Bounded(value: extrapolated, error: abs(extrapolated - fine) + noise)
        }

        guard let lower, let upper else { throw .calculusArguments("\(calculus.rawValue)(f, x, a, b)", at: 0) }
        let a = try evaluate(lower, bindings, &state)
        let b = try evaluate(upper, bindings, &state)
        guard !a.value.isNaN, !b.value.isNaN else { return Bounded(value: .nan, error: .infinity) }

        if calculus == .integral {
            // Only the outermost integral scans for peaks; inside another, the scan's cost would multiply.
            let scan = state.integralDepth == 0 && !containsCalculus(body) ? Quadrature.peakScan : 0
            state.integralDepth += 1
            let pieces = Quadrature.integrateSplitting(from: a.value, to: b.value, scan: scan, at)
            state.integralDepth -= 1
            if let failure { throw failure }
            guard case .converged(let value, let error) = Quadrature.combine(pieces) else { return inconclusive() }
            let width = a.value.isFinite && b.value.isFinite ? abs(b.value - a.value) : 1
            return Bounded(value: value, error: 2 * error + width * worstError + unit * abs(value))
        }

        // Sums and products run over whole numbers from a to b.
        guard a.value.isFinite, a.value == a.value.rounded(), abs(a.value) < 1e15,
              b.value == .infinity || (b.value.isFinite && b.value == b.value.rounded()) else { return inconclusive() }
        if b.value < a.value { return Bounded(value: calculus == .sum ? 0 : 1, error: 0) }
        if b.value == .infinity {
            guard calculus == .sum else { return inconclusive() }
            return try infiniteSum(from: a.value, at, failure: { failure }) ?? inconclusive()
        }
        guard b.value - a.value < 1_000_000 else { return inconclusive() }
        var total = calculus == .sum ? 0.0 : 1.0
        var compensation = 0.0
        var absolute = 0.0
        var relative = 0.0
        var n = a.value
        while n <= b.value {
            let term = at(n)
            if let failure { throw failure }
            guard term.isFinite else { return Bounded(value: .nan, error: .infinity) }
            if calculus == .sum {
                // Kahan summation keeps a thousand-term series accurate to the last digits.
                let y = term - compensation
                let t = total + y
                compensation = (t - total) - y
                total = t
                absolute += abs(term)
            } else {
                total *= term
                relative += term == 0 ? 0 : worstError / abs(term) + unit
            }
            n += 1
        }
        let count = b.value - a.value + 1
        let error = calculus == .sum ? count * worstError + 4 * unit * absolute : abs(total) * relative
        return Bounded(value: total, error: error)
    }

    // Partial sums to N plus the Euler-Maclaurin tail (the integral from N to infinity, less half the last term and a
    // twelfth of its slope), at N = 500 and 1000 past the start; the two must agree to 1e-9 or nothing is claimed.
    // Terms that only exist at whole numbers ((-1)^n) have no integral and stay inconclusive.
    private static func infiniteSum(from start: Double, _ at: (Double) -> Double, failure: () -> MathExpressionError?)
        throws(MathExpressionError) -> Bounded? {
        var partial = 0.0
        var compensation = 0.0
        var absolute = 0.0
        var estimates: [Double] = []
        var n = start
        for cutoff in [start + 500, start + 1000] {
            while n <= cutoff {
                let term = at(n)
                if let failure = failure() { throw failure }
                guard term.isFinite else { return nil }
                let y = term - compensation
                let t = partial + y
                compensation = (t - partial) - y
                partial = t
                absolute += abs(term)
                n += 1
            }
            let last = at(cutoff)
            var tail = 0.0
            if last != 0 || at(cutoff + 1) != 0 || at(cutoff + 2) != 0 {
                guard case .converged(let integral, _) = Quadrature.integrate(from: cutoff, to: .infinity, at) else {
                    if let failure = failure() { throw failure }
                    return nil
                }
                let h = max(1e-3, 1e-3 * cutoff)
                let slope = (at(cutoff - 2 * h) - 8 * at(cutoff - h) + 8 * at(cutoff + h) - at(cutoff + 2 * h)) / (12 * h)
                tail = integral - last / 2 - slope / 12
            }
            if let failure = failure() { throw failure }
            guard tail.isFinite else { return nil }
            estimates.append(partial + tail)
        }
        let spread = abs(estimates[1] - estimates[0])
        guard spread <= 1e-9 * max(1, abs(estimates[1])) else { return nil }
        return Bounded(value: estimates[1], error: 10 * spread + 4 * unit * absolute)
    }

    // Each integral, derivative, sum or product with no free variables replaced by its value, when that value is a
    // whole number or a fraction with a denominator up to 1000; nil when one can't be folded that way. The device
    // answers "(int(x^3, x, 0, 3))/x" with "81/(4x)".
    func foldingCalculus() -> MathExpression? {
        guard let folded = Self.fold(root) else { return nil }
        return MathExpression(source: Self.text(folded), root: folded)
    }

    var containsCalculus: Bool { Self.containsCalculus(root) }

    private static func containsCalculus(_ node: Node) -> Bool {
        switch node {
        case .calculus: true
        case .number, .constant, .variable: false
        case .negate(let operand), .factorial(let operand), .function(_, let operand): containsCalculus(operand)
        case .binary(_, let lhs, let rhs): containsCalculus(lhs) || containsCalculus(rhs)
        }
    }

    private static func fold(_ node: Node) -> Node? {
        switch node {
        case .number, .constant, .variable: return node
        case .negate(let operand): return fold(operand).map { .negate($0) }
        case .factorial(let operand): return fold(operand).map { .factorial($0) }
        case .function(let function, let operand): return fold(operand).map { .function(function, $0) }
        case .binary(let op, let lhs, let rhs):
            guard let l = fold(lhs), let r = fold(rhs) else { return nil }
            return .binary(op, l, r)
        case .calculus:
            var free = Set<String>()
            collectVariables(node, into: &free)
            var state = EvaluationState()
            guard free.isEmpty, let result = try? evaluate(node, [:], &state), result.value.isFinite, !state.inconclusive
            else { return nil }
            let scale = max(1, abs(result.value))
            guard result.error <= 1e-10 * scale,
                  let fraction = Rational.approximating(result.value, maximumDenominator: 1000,
                                                        tolerance: max(1e-12 * scale, 2 * result.error)) else { return nil }
            let magnitude: Node = fraction.denominator == 1
                ? .number(Double(abs(fraction.numerator)))
                : .binary(.divide, .number(Double(abs(fraction.numerator))), .number(Double(fraction.denominator)))
            return fraction.numerator < 0 ? .negate(magnitude) : magnitude
        }
    }

    // MARK: Writing an expression back out

    // Calculator syntax with only the parentheses precedence needs, in the display style: "81/(4x)", "x^2 + 1",
    // "2sin(x)", "x*y".
    var calculatorText: String { Self.text(root) }

    private static func precedence(_ node: Node) -> Int {
        switch node {
        case .binary(.add, _, _), .binary(.subtract, _, _): 1
        case .binary(.multiply, _, _), .binary(.divide, _, _): 2
        case .negate: 3
        case .binary(.power, _, _): 4
        case .factorial: 5
        default: 6
        }
    }

    private static func isDivision(_ node: Node) -> Bool {
        if case .binary(.divide, _, _) = node { return true }
        return false
    }

    private static func text(_ node: Node, wrappedBelow level: Int) -> String {
        precedence(node) < level ? "(\(text(node)))" : text(node)
    }

    fileprivate static func text(_ node: Node) -> String {
        switch node {
        case .number(let value):
            return value == value.rounded() && Swift.abs(value) < 1e15 ? String(Int64(value)) : "\(value)"
        case .constant(let constant): return constant == .infinity ? "inf" : constant.rawValue
        case .variable(let name): return name
        case .negate(let operand): return "-" + text(operand, wrappedBelow: 4)
        case .factorial(let operand): return text(operand, wrappedBelow: 6) + "!"
        case .function(let function, let operand): return "\(function.rawValue)(\(text(operand)))"
        case .calculus(let calculus, let body, let variable, let lower, let upper):
            return "\(calculus.rawValue)(" + ([text(body), variable] + [lower, upper].compactMap { $0.map(text) })
                .joined(separator: ", ") + ")"
        case .binary(let op, let lhs, let rhs):
            switch op {
            case .add:
                if case .negate(let inner) = rhs { return text(lhs) + " - " + text(inner, wrappedBelow: 2) }
                return text(lhs) + " + " + text(rhs, wrappedBelow: 1)
            case .subtract:
                return text(lhs) + " - " + text(rhs, wrappedBelow: 2)
            case .multiply:
                // A fraction before a product is bracketed so "81/4*x" can't be read as 81/(4x).
                let left = isDivision(lhs) ? "(\(text(lhs)))" : text(lhs, wrappedBelow: 2)
                let right = text(rhs, wrappedBelow: 3)
                // A number before a letter, function or bracket multiplies without a sign, as handwriting does.
                if case .number = lhs, let first = right.first, first.isLetter || first == "(" { return left + right }
                return left + "*" + right
            case .divide:
                let left = isDivision(lhs) ? "(\(text(lhs)))" : text(lhs, wrappedBelow: 2)
                return left + "/" + text(rhs, wrappedBelow: 3)
            case .power:
                let base = text(lhs, wrappedBelow: 5)
                let exponent: String
                switch rhs {
                case .number(let value) where value >= 0: exponent = text(rhs)
                case .variable, .constant, .function: exponent = text(rhs)
                default: exponent = "(\(text(rhs)))"
                }
                return base + "^" + exponent
            }
        }
    }
}
