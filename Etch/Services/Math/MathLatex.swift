import Foundation

// Small models write LaTeX into fields that ask for calculator syntax ("\frac{3}{4} + \frac{1}{6}"). The common forms
// convert exactly; anything left over still fails to parse in MathVerifier, which rejects it.
enum MathLatex {
    static func calculatorSyntax(_ text: String) -> String {
        var out = functionArguments(fractionCalls(text))
        guard out.contains("\\") || out.contains("{") else { return out }
        for (latex, plain) in [("\\left", ""), ("\\right", ""), ("\\cdot", "*"), ("\\times", "*"), ("\\div", "/"),
                               ("\\,", ""), ("\\;", ""), ("\\!", ""), ("\\ ", " "), ("\\infty", "inf"), ("\\pi", "pi"),
                               ("\\lvert", "|"), ("\\rvert", "|"), ("\\vert", "|")] {
            out = out.replacingOccurrences(of: latex, with: plain)
        }
        out = replacingCommand("text", arguments: 1, in: out) { " \($0[0]) " }
        out = replacingCommand("mathrm", arguments: 1, in: out) { " \($0[0]) " }
        out = replacingCommand("frac", arguments: 2, in: out) { "(\($0[0]))/(\($0[1]))" }
        out = replacingCommand("dfrac", arguments: 2, in: out) { "(\($0[0]))/(\($0[1]))" }
        out = replacingCommand("sqrt", arguments: 1, in: out) { "sqrt(\($0[0]))" }
        // \sin, \ln, \theta: the name without its backslash.
        out = out.replacingOccurrences(of: #"\\([A-Za-z]+)"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
        // "\sin \theta" only becomes "sin theta" once the backslashes are gone.
        return functionArguments(out)
    }

    // "frac(x^2 - 1, x - 1)", LaTeX's \frac with its braces already turned into a call, as "(x^2 - 1)/(x - 1)".
    private static func fractionCalls(_ text: String) -> String {
        var out = text
        while let start = out.range(of: #"(?<![A-Za-z\\])frac\("#, options: .regularExpression) {
            let open = out.index(before: start.upperBound)
            var depth = 0
            var close: String.Index?
            var index = open
            while index < out.endIndex {
                if out[index] == "(" { depth += 1 }
                if out[index] == ")" { depth -= 1; if depth == 0 { close = index; break } }
                index = out.index(after: index)
            }
            guard let close, let parts = MathVerifier.tupleComponents(String(out[open...close])), parts.count == 2 else { return out }
            out.replaceSubrange(start.lowerBound...close, with: "(\(parts[0]))/(\(parts[1]))")
        }
        return out
    }

    // "sin theta", "cos x": a function name followed by a bare name or number takes it as its argument.
    private static func functionArguments(_ text: String) -> String {
        text.replacingOccurrences(of: #"\b(sin|cos|tan|sec|csc|cot|ln|log|exp)\s+([A-Za-z0-9.]+|θ)"#, with: "$1($2)",
                                  options: .regularExpression)
    }

    // Replaces \name{a}{b} (braced arguments, nested braces allowed) innermost-first until none are left.
    private static func replacingCommand(_ name: String, arguments: Int, in text: String, with build: ([String]) -> String) -> String {
        var text = text
        let marker = "\\" + name + "{"
        while let start = text.range(of: marker, options: .backwards) {
            var index = text.index(before: start.upperBound)
            var parts: [String] = []
            for _ in 0..<arguments {
                guard index < text.endIndex, text[index] == "{", let close = matchingBrace(in: text, from: index) else { return text }
                parts.append(String(text[text.index(after: index)..<close]))
                index = text.index(after: close)
            }
            text.replaceSubrange(start.lowerBound..<index, with: build(parts))
        }
        return text
    }

    private static func matchingBrace(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var index = open
        while index < text.endIndex {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1; if depth == 0 { return index } }
            index = text.index(after: index)
        }
        return nil
    }
}

extension MathReading {
    // Every calculator-syntax field passed through MathLatex; latex itself is left alone.
    func normalizingLatex() -> MathReading {
        let fix = MathLatex.calculatorSyntax
        return MathReading(
            readable: readable, kind: kind, latex: latex, variable: variable.map(fix), variables: variables,
            expression: expression.map(fix), equation: equation.map { Equation(left: fix($0.left), right: fix($0.right)) },
            equations: equations?.map { Equation(left: fix($0.left), right: fix($0.right)) },
            lower: lower.map(fix), upper: upper.map(fix), matrixOperation: matrixOperation,
            matrices: matrices?.map { $0.map { $0.map(fix) } },
            answer: answer.map {
                Answer(displayLines: $0.displayLines.map(fix), values: $0.values.map(fix), expression: $0.expression.map(fix),
                       matrix: $0.matrix?.map { $0.map(fix) }, work: $0.work)
            },
            skills: skills
        )
    }
}
