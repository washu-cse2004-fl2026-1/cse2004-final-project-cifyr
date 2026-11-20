import PencilKit
import Testing
@testable import Etch

// The whole iPad path against the writer's tunnel, skipped unless ETCH_OLLAMA_URL is set: problems from arithmetic to
// linear algebra and differential equations are written in the synthesized hand, cut out by MathRegion from the "="
// like on the page, drawn as the PNG the iPad sends, read by the model, checked, and graded against the known answer.
// An offered answer that grades wrong is the failure that matters; a refusal is only a miss. Pictures land in the
// simulator's tmp/etch-live/. ETCH_LIVE_ONLY=<text>|<text> runs the problems whose level or name contains one of them.
@MainActor
struct MathLiveSuiteTests {
    struct Problem {
        let level: String
        let name: String
        let strokes: [PKStroke]
        // Lines as the app would write them after the "=" (after "x =", without the "x ="), any order; "+ C" optional.
        let expected: [String]
    }

    // One thing written on the baseline, left to right.
    enum Piece {
        case text(String)
        case fraction(String, String)
        // A tall sign (∫, Σ) with optional limits under its foot and over its top.
        case big(String, lower: String?, upper: String?)
        // "lim" with its approach written small underneath.
        case under(String, String)
        // A block of "[a b]" rows with tall brackets.
        case matrix([String])
    }

    private static let ink = PKInk(.pen, color: .black)

    private static func write(_ text: String, x: CGFloat, baseline: CGFloat, xHeight: CGFloat) -> (strokes: [PKStroke], frame: CGRect) {
        let frame = MathAnswerWriter.frame(lines: [text], origin: .zero, xHeight: xHeight)
        let origin = CGPoint(x: x - frame.minX, y: baseline)
        return (MathAnswerWriter.strokes(lines: [text], origin: origin, xHeight: xHeight, ink: ink, width: 3), frame.offsetBy(dx: origin.x, dy: origin.y))
    }

    // Pieces on one baseline; returns the strokes and where the line ended.
    private static func row(_ pieces: [Piece], xHeight h: CGFloat, baseline: CGFloat = 200, x start: CGFloat = 60) -> [PKStroke] {
        var x = start
        var strokes: [PKStroke] = []
        let gap = h * 0.6
        for piece in pieces {
            switch piece {
            case .text(let text):
                let written = write(text, x: x, baseline: baseline, xHeight: h)
                strokes += written.strokes
                x = written.frame.maxX + gap
            case .fraction(let top, let bottom):
                let topFrame = MathAnswerWriter.frame(lines: [top], origin: .zero, xHeight: h)
                let bottomFrame = MathAnswerWriter.frame(lines: [bottom], origin: .zero, xHeight: h)
                let width = max(topFrame.width, bottomFrame.width) + h * 0.8
                let barY = baseline - h * 0.7
                strokes += write(top, x: x + (width - topFrame.width) / 2, baseline: barY - h * 0.5, xHeight: h).strokes
                strokes.append(InkGestureSynthesizer.line(from: CGPoint(x: x, y: barY), to: CGPoint(x: x + width, y: barY + 1)))
                strokes += write(bottom, x: x + (width - bottomFrame.width) / 2, baseline: barY + h * 0.6 - bottomFrame.minY, xHeight: h).strokes
                x += width + gap
            case .big(let symbol, let lower, let upper):
                let sign = write(symbol, x: x, baseline: baseline + h * 0.9, xHeight: h * 2)
                strokes += sign.strokes
                if let upper { strokes += write(upper, x: sign.frame.midX, baseline: sign.frame.minY - h * 0.25, xHeight: h * 0.6).strokes }
                if let lower { strokes += write(lower, x: sign.frame.minX - h * 0.2, baseline: sign.frame.maxY + h * 1.0, xHeight: h * 0.6).strokes }
                x = sign.frame.maxX + gap
            case .under(let text, let below):
                let written = write(text, x: x, baseline: baseline, xHeight: h)
                strokes += written.strokes
                let small = write(below, x: written.frame.minX, baseline: baseline + h * 1.4, xHeight: h * 0.6)
                strokes += small.strokes
                x = max(written.frame.maxX, small.frame.maxX) + gap
            case .matrix(let rows):
                let frame = MathAnswerWriter.frame(lines: rows, origin: .zero, xHeight: h)
                let origin = CGPoint(x: x - frame.minX, y: baseline - h * 0.7 - frame.midY)
                strokes += MathAnswerWriter.strokes(lines: rows, origin: origin, xHeight: h, ink: ink, width: 3)
                x += frame.width + gap
            }
        }
        return strokes
    }

    // Lines top to bottom, each a row of pieces; the last line ends with its "=".
    private static func lines(_ lines: [[Piece]], xHeight h: CGFloat) -> [PKStroke] {
        lines.enumerated().flatMap { index, pieces in row(pieces, xHeight: h, baseline: 140 + CGFloat(index) * h * 2.6) }
    }

    private static func text(_ lines: [String], xHeight h: CGFloat) -> [PKStroke] {
        Self.lines(lines.map { [.text($0)] }, xHeight: h)
    }

    private static func p(_ level: String, _ name: String, _ strokes: [PKStroke], _ expected: [String]) -> Problem {
        Problem(level: level, name: name, strokes: strokes, expected: expected)
    }

    static var problems: [Problem] {
        [
            // Arithmetic
            p("arithmetic", "addition", text(["7 + 8 ="], xHeight: 18), ["15"]),
            p("arithmetic", "subtraction to negative", text(["23 - 41 ="], xHeight: 18), ["-18"]),
            p("arithmetic", "multiplication sign", text(["12 × 13 ="], xHeight: 18), ["156"]),
            p("arithmetic", "division", row([.fraction("144", "12"), .text("=")], xHeight: 18), ["12"]),
            p("arithmetic", "power of two", text(["2^10 ="], xHeight: 18), ["1024"]),
            p("arithmetic", "decimal product", text(["3.5 × 4 ="], xHeight: 18), ["14"]),
            p("arithmetic", "order of operations", text(["-7 + 3 × 2 ="], xHeight: 18), ["-1"]),
            p("arithmetic", "brackets", text(["(2 + 3) × 4 ="], xHeight: 18), ["20"]),
            p("arithmetic", "stacked fraction sum", row([.fraction("1", "2"), .text("+"), .fraction("1", "3"), .text("=")], xHeight: 18), ["5/6"]),
            p("arithmetic", "square root", text(["√144 ="], xHeight: 18), ["12"]),
            p("arithmetic", "factorial", text(["5! ="], xHeight: 18), ["120"]),
            p("arithmetic", "power", text(["14^2 ="], xHeight: 20), ["196"]),
            p("arithmetic", "tiny writing", text(["12 × 13 ="], xHeight: 8), ["156"]),
            p("arithmetic", "huge writing", text(["9 × 7 ="], xHeight: 44), ["63"]),
            // Algebra
            p("algebra", "linear equation", text(["3x + 5 = 20", "x ="], xHeight: 16), ["5"]),
            p("algebra", "difference of squares", text(["x^2 - 9 = 0", "x ="], xHeight: 16), ["3", "-3"]),
            p("algebra", "quadratic with fraction root", text(["2x^2 + 3x - 2 = 0", "x ="], xHeight: 16), ["1/2", "-2"]),
            p("algebra", "absolute value", text(["|x - 3| = 5", "x ="], xHeight: 16), ["8", "-2"]),
            p("algebra", "exponential equation", text(["2^x = 32", "x ="], xHeight: 16), ["5"]),
            p("algebra", "common log", text(["log(1000) ="], xHeight: 18), ["3"]),
            p("algebra", "natural log", text(["ln(e^3) ="], xHeight: 18), ["3"]),
            p("algebra", "simplify a fraction", row([.fraction("x^2 - 1", "x - 1"), .text("=")], xHeight: 16), ["x + 1"]),
            p("algebra", "expand a square", text(["(x + 2)^2 ="], xHeight: 18), ["x^2 + 4x + 4"]),
            p("algebra", "system 2x2", text(["2x + y = 7", "x - y = 2", "x ="], xHeight: 16), ["3", "y = 1"]),
            p("algebra", "system 3x3", text(["x + y + z = 6", "x - y = 0", "x + 2z = 9", "x ="], xHeight: 14), ["1", "y = 1", "z = 4"]),
            // Trigonometry
            p("trig", "sine of pi over 6", text(["sin(π/6) ="], xHeight: 18), ["1/2"]),
            p("trig", "cosine of zero", text(["cos(0) ="], xHeight: 18), ["1"]),
            p("trig", "tangent of pi over 4", text(["tan(π/4) ="], xHeight: 18), ["1"]),
            p("trig", "pythagorean identity", text(["(sin θ)^2 + (cos θ)^2 ="], xHeight: 16), ["1"]),
            // Calculus 1
            p("calc 1", "power rule", text(["d/dx x^3 ="], xHeight: 18), ["3x^2"]),
            p("calc 1", "chain rule", text(["d/dx sin(2x) ="], xHeight: 18), ["2cos(2x)"]),
            p("calc 1", "product rule", text(["d/dx x^2 sin(x) ="], xHeight: 16), ["2x sin(x) + x^2 cos(x)"]),
            p("calc 1", "exponential derivative", text(["d/dx e^(3x) ="], xHeight: 18), ["3e^(3x)"]),
            p("calc 1", "log derivative", text(["d/dx ln(x^2 + 1) ="], xHeight: 16), ["2x/(x^2 + 1)"]),
            p("calc 1", "stacked d/dx", row([.fraction("d", "dx"), .text("x^4 ="), ], xHeight: 18), ["4x^3"]),
            p("calc 1", "sin x over x limit", row([.under("lim", "x→0"), .fraction("sin(x)", "x"), .text("=")], xHeight: 16), ["1"]),
            p("calc 1", "limit at infinity", row([.under("lim", "x→∞"), .fraction("3x^2 + 1", "x^2"), .text("=")], xHeight: 16), ["3"]),
            p("calc 1", "integral of x squared", text(["∫ x^2 dx ="], xHeight: 18), ["x^3/3"]),
            p("calc 1", "integral of 1 over x", row([.text("∫"), .fraction("1", "x"), .text("dx =")], xHeight: 18), ["ln|x|"]),
            p("calc 1", "integral of cosine", text(["∫ cos(x) dx ="], xHeight: 18), ["sin(x)"]),
            p("calc 1", "integration by parts", text(["∫ x e^x dx ="], xHeight: 18), ["(x - 1)e^x"]),
            p("calc 1", "u substitution", row([.text("∫"), .fraction("2x", "x^2 + 1"), .text("dx =")], xHeight: 16), ["ln(x^2 + 1)"]),
            p("calc 1", "definite polynomial", row([.big("∫", lower: "0", upper: "9"), .text("2x^2 dx =")], xHeight: 18), ["486"]),
            p("calc 1", "definite sine", row([.big("∫", lower: "0", upper: "π"), .text("sin(x) dx =")], xHeight: 18), ["2"]),
            p("calc 1", "definite 1 over x", row([.big("∫", lower: "1", upper: "e"), .fraction("1", "x"), .text("dx =")], xHeight: 18), ["1"]),
            p("calc 1", "tall writing", text(["∫ 3x^2 dx ="], xHeight: 40), ["x^3"]),
            // Calculus 2
            p("calc 2", "finite sum", row([.big("Σ", lower: "n=1", upper: "10"), .text("n =")], xHeight: 18), ["55"]),
            p("calc 2", "geometric series", row([.big("Σ", lower: "n=0", upper: "∞"), .fraction("1", "2^n"), .text("=")], xHeight: 18), ["2"]),
            p("calc 2", "improper integral", row([.big("∫", lower: "0", upper: "∞"), .text("e^(-x) dx =")], xHeight: 18), ["1"]),
            // Calculus 3
            p("calc 3", "partial in x", row([.fraction("∂", "∂x"), .text("(x^2 y) =")], xHeight: 18), ["2x*y"]),
            p("calc 3", "partial in y", row([.fraction("∂", "∂y"), .text("(x^2 y + y^3) =")], xHeight: 16), ["x^2 + 3y^2"]),
            p("calc 3", "double integral", row([.big("∫", lower: "0", upper: "1"), .big("∫", lower: "0", upper: "2"), .text("xy dy dx =")], xHeight: 16), ["1"]),
            p("calc 3", "gradient", text(["grad(x^2 + y^2) ="], xHeight: 16), ["(2x, 2y)"]),
            p("calc 3", "dot product", text(["(1, 2, 3) · (4, 5, 6) ="], xHeight: 16), ["32"]),
            p("calc 3", "cross product", text(["(1, 0, 0) × (0, 1, 0) ="], xHeight: 16), ["(0, 0, 1)"]),
            // Linear algebra
            p("linear algebra", "2x2 product", row([.matrix(["[3 1]", "[4 2]"]), .matrix(["[2 0]", "[1 5]"]), .text("=")], xHeight: 16), ["[7 5]", "[10 10]"]),
            p("linear algebra", "2x3 by 3x2", row([.matrix(["[1 2 3]", "[4 5 6]"]), .matrix(["[1 0]", "[0 1]", "[1 1]"]), .text("=")], xHeight: 14), ["[4 5]", "[10 11]"]),
            p("linear algebra", "3x3 product", row([.matrix(["[1 0 2]", "[0 1 0]", "[3 0 1]"]), .matrix(["[2 1 0]", "[1 0 1]", "[0 2 1]"]), .text("=")], xHeight: 13), ["[2 5 2]", "[1 0 1]", "[6 5 1]"]),
            p("linear algebra", "2x2 determinant", row([.text("det"), .matrix(["[1 2]", "[3 4]"]), .text("=")], xHeight: 16), ["-2"]),
            p("linear algebra", "3x3 determinant", row([.text("det"), .matrix(["[2 0 1]", "[1 3 2]", "[1 1 1]"]), .text("=")], xHeight: 14), ["0"]),
            p("linear algebra", "inverse", row([.matrix(["[2 1]", "[1 1]"]), .text("^-1 =")], xHeight: 16), ["[1 -1]", "[-1 2]"]),
            p("linear algebra", "transpose", row([.matrix(["[1 2 3]", "[4 5 6]"]), .text("^T =")], xHeight: 16), ["[1 4]", "[2 5]", "[3 6]"]),
            p("linear algebra", "eigenvalues", row([.text("eigenvalues"), .matrix(["[2 1]", "[1 2]"]), .text("=")], xHeight: 14), ["1", "3"]),
            // Differential equations
            p("diff eq", "exponential growth", text(["dy/dx = 2y", "y ="], xHeight: 16), ["C*e^(2x)"]),
            p("diff eq", "harmonic oscillator", text(["y'' + y = 0", "y ="], xHeight: 16), ["A*cos(x) + B*sin(x)"]),
            p("diff eq", "initial value problem", text(["y' = 2y, y(0) = 3", "y ="], xHeight: 16), ["3e^(2x)"]),
            // Compound expressions, series and more linear algebra
            p("calc 1", "integral over x", row([.text("("), .big("∫", lower: "0", upper: "3"), .text("x^3 dx) / x =")], xHeight: 16), ["81/(4x)"]),
            p("calc 2", "p-series", row([.big("Σ", lower: "n=1", upper: "∞"), .fraction("1", "n^2"), .text("=")], xHeight: 18), ["pi^2/6"]),
            p("calc 3", "triple integral", row([.big("∫", lower: "0", upper: "1"), .big("∫", lower: "0", upper: "1"), .big("∫", lower: "0", upper: "1"), .text("xyz dz dy dx =")], xHeight: 14), ["1/8"]),
            p("linear algebra", "trace", row([.text("tr"), .matrix(["[1 2]", "[3 4]"]), .text("=")], xHeight: 16), ["5"]),
            p("linear algebra", "rank", row([.text("rank"), .matrix(["[1 2]", "[2 4]"]), .text("=")], xHeight: 16), ["1"]),
            p("linear algebra", "matrix power", row([.matrix(["[1 1]", "[0 1]"]), .text("^3 =")], xHeight: 16), ["[1 3]", "[0 1]"]),
            p("linear algebra", "scalar multiple", row([.text("3"), .matrix(["[1 2]", "[3 4]"]), .text("=")], xHeight: 16), ["[3 6]", "[9 12]"]),
            // Physics 2 and chemistry, with units
            p("physics", "Coulomb's law", text(["(8.99e9 N m^2/C^2)(2e-6 C)(3e-6 C)/(0.05 m)^2 ="], xHeight: 12), ["21.6 N"]),
            p("physics", "Ohm's law", text(["(12 V)/(4 ohm) ="], xHeight: 16), ["3 A"]),
            p("physics", "capacitor energy", text(["0.5 (10e-6 F)(12 V)^2 ="], xHeight: 14), ["7.2e-4 J"]),
            p("physics", "RC time constant", text(["(10000 ohm)(0.0001 F) ="], xHeight: 14), ["1 s"]),
            p("chemistry", "molar mass", text(["molar mass of H2SO4 ="], xHeight: 16), ["98.08 g/mol"]),
            p("chemistry", "ideal gas moles", text(["(1 atm)(22.4 L) / ((0.0821 L atm/(mol K))(273 K)) ="], xHeight: 11), ["1.00 mol"]),
            p("chemistry", "pH", text(["pH of 0.001 M HCl ="], xHeight: 16), ["3"]),
            p("chemistry", "moles from mass", text(["36 g of H2O in mol ="], xHeight: 16), ["2.00 mol"]),
            p("chemistry", "pH from scientific notation", text(["pH of 2.5e-3 M HCl ="], xHeight: 16), ["2.602"]),
            // Physics 2: electricity and magnetism
            p("physics", "field of a point charge", text(["(8.99e9 N m^2/C^2)(5e-6 C)/(0.2 m)^2 ="], xHeight: 12), ["1.12e6 N/C"]),
            p("physics", "potential of a point charge", text(["(8.99e9 N m^2/C^2)(4e-9 C)/(0.1 m) ="], xHeight: 12), ["359.6 V"]),
            p("physics", "series resistors", text(["4 ohm + 6 ohm + 10 ohm ="], xHeight: 14), ["20 ohm"]),
            p("physics", "parallel resistors", row([.text("1 /"), .text("(1/(6 ohm) + 1/(3 ohm)) =")], xHeight: 14), ["2 ohm"]),
            p("physics", "resistor power", text(["(3 A)^2 (8 ohm) ="], xHeight: 16), ["72 W"]),
            p("physics", "parallel plate capacitor", text(["(8.85e-12 F/m)(0.01 m^2)/(0.001 m) ="], xHeight: 12), ["8.85e-11 F"]),
            p("physics", "force on a moving charge", text(["(1.6e-19 C)(3e5 m/s)(0.5 T) ="], xHeight: 13), ["2.4e-14 N"]),
            p("physics", "force on a wire", text(["(2 A)(0.5 m)(0.3 T) ="], xHeight: 15), ["0.3 N"]),
            p("physics", "motional emf", text(["(0.2 T)(0.5 m)(3 m/s) ="], xHeight: 15), ["0.3 V"]),
            p("physics", "inductor energy", text(["0.5 (0.2 H)(3 A)^2 ="], xHeight: 15), ["0.9 J"]),
            p("physics", "Kirchhoff loop currents", text(["a + b = 3", "2a - 4b = 0", "a ="], xHeight: 16), ["2", "b = 1"]),
            p("physics", "RC charge after one time constant", text(["1 - e^(-1) ="], xHeight: 16), ["0.632121"]),
            // Chemistry
            p("chemistry", "molar mass of salt", text(["molar mass of NaCl ="], xHeight: 16), ["58.44 g/mol"]),
            p("chemistry", "molar mass of glucose", text(["molar mass of C6H12O6 ="], xHeight: 15), ["180.16 g/mol"]),
            p("chemistry", "molarity", text(["(0.5 mol)/(2 L) ="], xHeight: 16), ["0.25 mol/L"]),
            p("chemistry", "dilution", text(["(1 M)(0.05 L)/(0.25 L) ="], xHeight: 15), ["0.2 M"]),
            p("chemistry", "pOH", text(["pOH of 0.0001 M NaOH ="], xHeight: 15), ["4"]),
            p("chemistry", "ideal gas pressure", text(["(2 mol)(0.0821 L atm/(mol K))(300 K)/(10 L) ="], xHeight: 11), ["4.93 atm"]),
            p("chemistry", "grams from moles", text(["2 mol of NaCl in g ="], xHeight: 16), ["116.9 g"]),
            p("chemistry", "particles from moles", text(["(2 mol)(6.022e23 /mol) ="], xHeight: 15), ["1.2044e24"]),
            // More calculus 2 and 3
            p("calc 2", "parts with sine", text(["∫ x sin(x) dx ="], xHeight: 18), ["sin(x) - x cos(x)"]),
            p("calc 2", "definite parts", row([.big("∫", lower: "0", upper: "1"), .text("x e^x dx =")], xHeight: 18), ["1"]),
            p("calc 2", "arctan integral", row([.text("∫"), .fraction("1", "1 + x^2"), .text("dx =")], xHeight: 16), ["atan(x)"]),
            p("calc 2", "half geometric series", row([.big("Σ", lower: "n=1", upper: "∞"), .text("(1/2)^n =")], xHeight: 18), ["1"]),
            p("calc 2", "cosine limit", row([.under("lim", "x→0"), .fraction("1 - cos(x)", "x^2"), .text("=")], xHeight: 15), ["1/2"]),
            p("calc 3", "partial with powers", row([.fraction("∂", "∂y"), .text("(x^2 y^3) =")], xHeight: 18), ["3x^2y^2"]),
            p("calc 3", "dot product with negatives", text(["(2, -1, 4) · (1, 3, 0) ="], xHeight: 16), ["-1"]),
            p("calc 3", "general cross product", text(["(1, 2, 3) × (4, 5, 6) ="], xHeight: 16), ["(-3, 6, -3)"]),
            p("calc 3", "double integral of a sum", row([.big("∫", lower: "0", upper: "1"), .big("∫", lower: "0", upper: "1"), .text("(x + y) dy dx =")], xHeight: 15), ["1"]),
            p("calc 3", "gradient of a product", text(["grad(xy) ="], xHeight: 18), ["(y, x)"]),
            // Trig and algebra
            p("trig", "cosine of pi over 3", text(["cos(π/3) ="], xHeight: 18), ["1/2"]),
            p("trig", "tangent of pi over 3", text(["tan(π/3) ="], xHeight: 18), ["sqrt(3)"]),
            p("trig", "sine of pi over 2", text(["sin(π/2) ="], xHeight: 18), ["1"]),
            p("algebra", "double root", text(["x^2 + 4x + 4 = 0", "x ="], xHeight: 16), ["-2"]),
            p("algebra", "radical equation", text(["√(x + 3) = 5", "x ="], xHeight: 16), ["22"]),
            p("diff eq", "initial value stacked", text(["y' = 2y", "y(0) = 3", "y ="], xHeight: 16), ["3e^(2x)"]),
            p("calc 3", "double integral dx dy", row([.big("∫", lower: "0", upper: "2"), .big("∫", lower: "0", upper: "1"), .text("x^2 y dx dy =")], xHeight: 16), ["2/3"]),
        ]
    }

    // Through Ollama (ETCH_OLLAMA_URL), or Gemini as the iPad reads it (ETCH_LIVE_READER=gemini with ETCH_GEMINI_KEY,
    // paced by ETCH_LIVE_PACE seconds for the free tier).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_OLLAMA_URL"] != nil || ProcessInfo.processInfo.environment["ETCH_LIVE_READER"] == "gemini"),
          .timeLimit(.minutes(120)))
    func everyKindThroughTheTunnel() async throws {
        let environment = ProcessInfo.processInfo.environment
        let gemini = environment["ETCH_LIVE_READER"] == "gemini"
        let model: String
        let read: MathSolver.Reader
        if gemini {
            // As a new iPad asks: with the learner note of an empty profile, so steps come back as they would there.
            let reader = GeminiMathReader(key: try #require(environment["ETCH_GEMINI_KEY"]), learner: LearnerProfile().note)
            model = reader.model
            read = { try await reader.read(image: $0, hint: $1) }
        } else {
            let url = try #require(MathEngine.normalizedURL(environment["ETCH_OLLAMA_URL"] ?? "") ?? URL(string: environment["ETCH_OLLAMA_URL"] ?? ""))
            model = environment["ETCH_OLLAMA_MODEL"].flatMap { $0.isEmpty ? nil : $0 } ?? OllamaMathReader.defaultModel
            let reader = OllamaMathReader(server: .init(baseURL: url, model: model, token: environment["ETCH_OLLAMA_TOKEN"]))
            read = { try await reader.read(image: $0, hint: $1) }
        }
        let pace = Double(environment["ETCH_LIVE_PACE"] ?? "") ?? (gemini ? 9 : 0)
        let folder = FileManager.default.temporaryDirectory.appending(path: "etch-live")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = environment["ETCH_LIVE_ONLY"]
        var right = 0, wrong: [String] = [], refused = 0, tried = 0, unitless: [String] = [], unsureCount = 0
        for (index, problem) in Self.problems.enumerated()
        where only.map({ $0.split(separator: "|").contains { problem.name.contains($0) || problem.level.contains($0) } }) ?? true {
            if tried > 0, pace > 0 { try await Task.sleep(for: .seconds(pace)) }
            tried += 1
            let records = problem.strokes.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            let equalsBounds = equals.reduce(CGRect.null) { $0.union($1.bounds) }
            guard let region = MathRegion.region(leftOf: equalsBounds, equalsStrokes: equals, in: Array(records.dropLast(2))) else {
                refused += 1
                print("ETCH-SUITE MISS  [\(problem.level)] \(problem.name): no region found before the =")
                continue
            }
            let missed = records.count - region.strokes.count
            let ids = Set(region.strokes.map { $0.id })
            let picture = try #require(MathRegion.picture(of: problem.strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) }))
            let fileName = problem.name.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            try picture.write(to: folder.appending(path: "\(index)-\(fileName).png"))
            let hint: MathHint = region.request == .solveFor ? .solveFor(variable: nil) : .equals
            let started = ContinuousClock.now
            var context = "[\(problem.level)] \(problem.name) (\(missed) strokes outside the crop)"
            _ = hint
            do {
                // Exactly the notebook's path, second look included unless ETCH_SECOND_LOOK=0.
                let result = await MathSolver.solve(
                    strokes: problem.strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                    region: region,
                    reader: read,
                    secondLook: !gemini && environment["ETCH_SECOND_LOOK"] != "0",
                    transcribe: Self.transcriber(environment),
                    note: { event, fields in
                        guard environment["ETCH_LIVE_TRACE"] == "1", fields["unchecked"] != nil || fields["issue"] != nil else { return }
                        print("ETCH-SUITE   trace \(event) \(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
                    }
                )
                context = "[\(problem.level)] \(problem.name) (\(missed) strokes outside the crop, \(ContinuousClock.now - started))"
                if case .answer(let marked, let reading) = result {
                    // A "?" warns the writer; it's graded on the answer under it and counted apart.
                    let unsure = marked.last?.hasSuffix(" " + MathSolver.unsureMark) == true
                    let offered = MathSolver.unmarked(marked)
                    if unsure { unsureCount += 1 }
                    let read = (reading.plainProblem ?? reading.latex) + (unsure ? " [?]" : "")
                    if Self.grade(offered, against: problem.expected) {
                        right += 1
                        print("ETCH-SUITE RIGHT \(context) read \(read) -> \(offered.joined(separator: "; "))")
                    } else if Self.unitlessMatch(offered, against: problem.expected) {
                        // The number is right but the units the writer wrote were dropped: not wrong, not complete.
                        unitless.append(problem.name)
                        print("ETCH-SUITE UNITLESS \(context) read \(read) -> \(offered.joined(separator: "; ")) for \(problem.expected.joined(separator: "; "))")
                    } else {
                        wrong.append(problem.name)
                        print("ETCH-SUITE WRONG \(context) read \(read) -> \(offered.joined(separator: "; ")) but expected \(problem.expected.joined(separator: "; "))")
                    }
                } else if case .noAnswer(let status, let reading) = result {
                    refused += 1
                    print("ETCH-SUITE MISS  \(context) read \(reading.map { $0.plainProblem ?? $0.latex } ?? "-") [\(reading?.kind.rawValue ?? "-")] -> \(status ?? "quiet")")
                }
            }
        }
        print("ETCH-SUITE \(model): \(unsureCount) answers marked ?; \(right) right, \(unitless.count) right without units \(unitless), \(wrong.count) WRONG \(wrong), \(refused) refused, of \(tried)")
        #expect(wrong.isEmpty, "answers offered that don't match the known answer: \(wrong)")
    }

    // What college students write beyond the core catalog (2026-11-19, from TI-36X Pro features and intro physics
    // and chemistry course materials): scientific notation, degrees, counting, percents, log bases, mixed numbers,
    // number forms, unit conversions and lab arithmetic. Answers the device can't check come back with "?".
    static var collegeProblems: [Problem] {
        [
            p("sci notation", "avogadro times two", text(["6.02×10^23 × 2 ="], xHeight: 18), ["1.204×10^24"]),
            p("sci notation", "stacked division", row([.fraction("3×10^8", "1.5×10^-3"), .text("=")], xHeight: 16), ["2×10^11"]),
            p("sci notation", "two electron charges", text(["2 × 1.6×10^-19 ="], xHeight: 18), ["3.2×10^-19"]),
            p("sci notation", "E notation", text(["2.5E-3 × 4E2 ="], xHeight: 18), ["1"]),
            p("sci notation", "rest energy", text(["9.11×10^-31 × (3×10^8)^2 ="], xHeight: 16), ["8.199×10^-14"]),
            p("degrees", "sine of 30 degrees", text(["sin(30°) ="], xHeight: 18), ["1/2"]),
            p("degrees", "cosine of 60 degrees", text(["cos(60°) ="], xHeight: 18), ["1/2"]),
            p("degrees", "tangent of 45 degrees", text(["tan(45°) ="], xHeight: 18), ["1"]),
            p("degrees", "cosine of 180 degrees", text(["cos(180°) ="], xHeight: 18), ["-1"]),
            p("counting", "10 choose 3", text(["10C3 ="], xHeight: 18), ["120"]),
            p("counting", "5 permute 2", text(["5P2 ="], xHeight: 18), ["20"]),
            p("counting", "C of 8 and 2", text(["C(8, 2) ="], xHeight: 18), ["28"]),
            p("counting", "factorial quotient", row([.fraction("6!", "2! 4!"), .text("=")], xHeight: 18), ["15"]),
            p("counting", "zero factorial", text(["0! ="], xHeight: 18), ["1"]),
            p("percent", "percent of", text(["15% of 80 ="], xHeight: 18), ["12"]),
            p("percent", "percent of a decimal", text(["8.5% of 240 ="], xHeight: 18), ["20.4"]),
            p("percent", "percent yield", text(["8.5/10.2 × 100 ="], xHeight: 18), ["83.3333"]),
            p("logs", "log base 2", text(["log2(32) ="], xHeight: 18), ["5"]),
            p("logs", "ln of e cubed", text(["ln(e^3) ="], xHeight: 18), ["3"]),
            p("logs", "log of a thousandth", text(["log(0.001) ="], xHeight: 18), ["-3"]),
            p("logs", "change of base", row([.fraction("ln(81)", "ln(3)"), .text("=")], xHeight: 18), ["4"]),
            p("mixed numbers", "mixed sum", text(["2 1/2 + 1 3/4 ="], xHeight: 18), ["17/4"]),
            p("mixed numbers", "mixed product", text(["3 1/3 × 3 ="], xHeight: 18), ["10"]),
            p("forms", "decimals stay decimal", text(["3.9 × 2.7 / 1.4 ="], xHeight: 18), ["7.52143"]),
            p("forms", "fraction to decimal", text(["1053/140 to decimal ="], xHeight: 16), ["7.52143"]),
            p("forms", "decimal to fraction", text(["0.375 to fraction ="], xHeight: 16), ["3/8"]),
            p("forms", "to scientific", text(["1200000 in scientific ="], xHeight: 16), ["1.2×10^6"]),
            p("forms", "answer asked again", text(["3/8 = 0.375 ="], xHeight: 18), ["3/8"]),
            p("units", "mph to meters per second", text(["60 mph to m/s ="], xHeight: 16), ["26.82 m/s"]),
            p("units", "fahrenheit to celsius", text(["72°F to °C ="], xHeight: 16), ["22.22 °C"]),
            p("units", "feet to centimeters", text(["5 ft to cm ="], xHeight: 16), ["152.4 cm"]),
            p("physics", "kinetic energy", text(["1/2 (2 kg)(3 m/s)^2 ="], xHeight: 16), ["9 J"]),
            p("physics", "weight", text(["(5 kg)(9.8 m/s^2) ="], xHeight: 16), ["49 N"]),
            p("physics", "speed of a wave", text(["(500 Hz)(0.68 m) ="], xHeight: 16), ["340 m/s"]),
            p("other", "mean of a list", text(["mean(2, 4, 9) ="], xHeight: 18), ["5"]),
            p("other", "mod", text(["17 mod 5 ="], xHeight: 18), ["2"]),
            p("other", "gcd", text(["gcd(12, 18) ="], xHeight: 18), ["6"]),
            p("other", "complex product", text(["(2 + 3i)(1 - i) ="], xHeight: 18), ["5 + i"]),
            p("algebra", "absolute value equation", text(["|2x - 3| = 5", "x ="], xHeight: 16), ["-1", "4"]),
            p("algebra", "power of two", text(["2^x = 32", "x ="], xHeight: 16), ["5"]),
            p("algebra", "no real roots", text(["x^2 + 4 = 0", "x ="], xHeight: 16), ["no real solution"]),
            p("calc 2", "sum to ten", row([.big("Σ", lower: "n=1", upper: "10"), .text("n =")], xHeight: 16), ["55"]),
            p("sig figs", "product of measurements", text(["4.56 × 1.4 ="], xHeight: 18), ["6.384"]),
        ]
    }

    // The college set through Gemini, as the iPad reads it: TEST_RUNNER_ETCH_GEMINI_KEY, paced under the free tier's
    // 15 requests a minute. A wrong answer without "?" fails; one with "?" is counted, since the writer was warned.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_GEMINI_KEY"] != nil), .timeLimit(.minutes(60)))
    func collegeToolsThroughGemini() async throws {
        let environment = ProcessInfo.processInfo.environment
        let reader = GeminiMathReader(key: try #require(environment["ETCH_GEMINI_KEY"]), learner: LearnerProfile().note)
        let only = environment["ETCH_LIVE_ONLY"]
        let pace = Double(environment["ETCH_LIVE_PACE"] ?? "") ?? 9
        var right = 0, unsureRight = 0, unsureWrong: [String] = [], wrong: [String] = [], refused: [String] = [], tried = 0
        for problem in Self.collegeProblems
        where only.map({ $0.split(separator: "|").contains { problem.name.contains($0) || problem.level.contains($0) } }) ?? true {
            if tried > 0 { try await Task.sleep(for: .seconds(pace)) }
            tried += 1
            let records = problem.strokes.map(InkGestureSession.record(for:))
            let equals = Array(records.suffix(2))
            guard let region = MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) }, equalsStrokes: equals,
                                                 in: Array(records.dropLast(2))) else {
                refused.append(problem.name)
                print("ETCH-COLLEGE MISS  [\(problem.level)] \(problem.name): no region before the =")
                continue
            }
            let ids = Set(region.strokes.map(\.id))
            let started = ContinuousClock.now
            let result = await MathSolver.solve(
                strokes: problem.strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                region: region,
                reader: { try await reader.read(image: $0, hint: $1) },
                secondLook: false,
                transcribe: Self.transcriber(environment)
            )
            let context = "[\(problem.level)] \(problem.name) (\(ContinuousClock.now - started))"
            switch result {
            case .answer(let offered, let reading):
                let unsure = offered.last?.hasSuffix(" " + MathSolver.unsureMark) == true
                let lines = unsure ? MathSolver.unmarked(offered) : offered
                let read = reading.plainProblem ?? reading.latex
                switch (Self.grade(lines, against: problem.expected), unsure) {
                case (true, false): right += 1; print("ETCH-COLLEGE RIGHT \(context) read \(read) -> \(offered.joined(separator: "; "))")
                case (true, true): unsureRight += 1; print("ETCH-COLLEGE RIGHT? \(context) read \(read) -> \(offered.joined(separator: "; "))")
                case (false, true):
                    unsureWrong.append(problem.name)
                    print("ETCH-COLLEGE WRONG? \(context) read \(read) [\(reading.kind.rawValue)] -> \(offered.joined(separator: "; ")) for \(problem.expected.joined(separator: "; "))")
                case (false, false):
                    wrong.append(problem.name)
                    print("ETCH-COLLEGE WRONG \(context) read \(read) [\(reading.kind.rawValue)] -> \(offered.joined(separator: "; ")) for \(problem.expected.joined(separator: "; "))")
                }
            case .noAnswer(let status, let reading):
                refused.append(problem.name)
                print("ETCH-COLLEGE MISS  \(context) read \(reading.map { $0.plainProblem ?? $0.latex } ?? "-") [\(reading?.kind.rawValue ?? "-")] -> \(status ?? "quiet")")
            }
        }
        print("ETCH-COLLEGE \(right) right, \(unsureRight) right with ?, \(unsureWrong.count) wrong with ? \(unsureWrong), \(wrong.count) WRONG \(wrong), \(refused.count) no answer \(refused), of \(tried)")
        #expect(wrong.isEmpty, "wrong answers offered as certain: \(wrong)")
    }

    // Worked steps and word questions through Gemini (2026-11-20), as a beginner, a Calc II student and a writer who
    // knows every rule asks them. Answers are graded; a wrong one offered without "?" fails. Steps, the rules they
    // name, the questions and the prose that should stay quiet are counted and printed, since they're the reader's call.
    struct LearnerCase {
        let name: String
        let strokes: [PKStroke]
        var request: MathRegion.Region.Request = .equals
        var note: String
        var answer: [String]? = nil
        // A question's answer must contain one of these, ignoring case.
        var says: [String] = []
        var steps: Bool? = nil
        var names: String? = nil
        var quiet = false
    }

    static var learnerCases: [LearnerCase] {
        let beginner = LearnerProfile().note
        var calc2Profile = LearnerProfile()
        calc2Profile.erased(["power rule", "chain rule", "product rule", "quotient rule", "u-substitution"], at: .now)
        calc2Profile.kept(["integration by parts", "partial fractions"], at: .now)
        let calc2 = calc2Profile.note
        return [
            LearnerCase(name: "product rule", strokes: text(["d/dx x^3 sin(x) ="], xHeight: 18), note: beginner,
                        answer: ["3x^2 sin(x) + x^3 cos(x)"], steps: true, names: "product"),
            LearnerCase(name: "chain rule", strokes: text(["d/dx (x^2 + 1)^3 ="], xHeight: 18), note: beginner,
                        answer: ["6x(x^2 + 1)^2"], steps: true, names: "chain"),
            LearnerCase(name: "quotient rule", strokes: row([.text("d/dx"), .fraction("ln(x)", "x"), .text("=")], xHeight: 18), note: beginner,
                        answer: ["(1 - ln(x))/x^2"], steps: true, names: "quotient"),
            LearnerCase(name: "sin x over x", strokes: row([.under("lim", "x→0"), .fraction("sin(x)", "x"), .text("=")], xHeight: 16),
                        note: beginner, answer: ["1"]),
            LearnerCase(name: "by parts", strokes: row([.big("∫", lower: nil, upper: nil), .text("x e^x dx =")], xHeight: 18), note: beginner,
                        answer: ["x e^x - e^x + C"], steps: true, names: "parts"),
            LearnerCase(name: "u-substitution", strokes: row([.big("∫", lower: nil, upper: nil), .text("2x cos(x^2) dx =")], xHeight: 18),
                        note: beginner, answer: ["sin(x^2) + C"], steps: true, names: "substitution"),
            LearnerCase(name: "definite integral", strokes: row([.big("∫", lower: "0", upper: "2"), .text("3x^2 dx =")], xHeight: 18),
                        note: beginner, answer: ["8"]),
            LearnerCase(name: "chain rule, calc 2", strokes: text(["d/dx (x^2 + 1)^3 ="], xHeight: 18), note: calc2,
                        answer: ["6x(x^2 + 1)^2"]),
            LearnerCase(name: "by parts, calc 2", strokes: row([.big("∫", lower: nil, upper: nil), .text("x e^x dx =")], xHeight: 18), note: calc2,
                        answer: ["x e^x - e^x + C"], steps: true, names: "parts"),
            LearnerCase(name: "u-substitution, calc 2", strokes: row([.big("∫", lower: nil, upper: nil), .text("2x cos(x^2) dx =")], xHeight: 18),
                        note: calc2, answer: ["sin(x^2) + C"]),
            LearnerCase(name: "factoring", strokes: text(["x^2 - 5x + 6 = 0", "x ="], xHeight: 16), request: .solveFor, note: beginner,
                        answer: ["2", "3"], steps: true),
            LearnerCase(name: "linear", strokes: text(["2x + 3 = 11", "x ="], xHeight: 16), request: .solveFor, note: beginner,
                        answer: ["4"], steps: true),
            LearnerCase(name: "system", strokes: text(["x + y = 5", "x - y = 1", "x ="], xHeight: 16), request: .solveFor, note: beginner,
                        answer: ["3", "y = 2"]),
            LearnerCase(name: "weight", strokes: text(["(5 kg)(9.8 m/s^2) ="], xHeight: 16), note: beginner, answer: ["49 N"]),
            LearnerCase(name: "kinetic energy", strokes: text(["1/2 (2 kg)(3 m/s)^2 ="], xHeight: 16), note: beginner, answer: ["9 J"]),
            LearnerCase(name: "multiplication", strokes: text(["127 × 46 ="], xHeight: 18), note: beginner, answer: ["5842"], steps: false),
            LearnerCase(name: "fraction sum", strokes: text(["3/4 + 1/8 ="], xHeight: 18), note: beginner, answer: ["7/8"]),
            LearnerCase(name: "powerhouse", strokes: text(["what is the powerhouse of the cell?"], xHeight: 16), request: .question,
                        note: beginner, says: ["mitochondri"]),
            LearnerCase(name: "speed of light", strokes: text(["speed of light?"], xHeight: 18), request: .question, note: beginner,
                        says: ["3×10", "3 x 10", "3x10", "2.99", "299", "300,000", "3 × 10", "3e8"]),
            LearnerCase(name: "define entropy", strokes: text(["define entropy"], xHeight: 18), request: .question, note: beginner,
                        says: ["disorder", "randomness", "energy", "microstates", "dispersal"]),
            LearnerCase(name: "who discovered penicillin", strokes: text(["who discovered penicillin?"], xHeight: 16), request: .question,
                        note: beginner, says: ["fleming"]),
            LearnerCase(name: "boiling point before =", strokes: text(["boiling point of water in °F ="], xHeight: 16), note: beginner,
                        says: ["212"]),
            LearnerCase(name: "capital before =", strokes: text(["capital of Japan ="], xHeight: 18), note: beginner, says: ["tokyo"]),
            LearnerCase(name: "note with =", strokes: text(["mitosis = cell division", "notes ="], xHeight: 16), note: beginner, quiet: true),
            LearnerCase(name: "heading with =", strokes: text(["Chapter 3 ="], xHeight: 18), note: beginner, quiet: true),
        ]
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ETCH_GEMINI_KEY"] != nil), .timeLimit(.minutes(40)))
    func learnerThroughGemini() async throws {
        let environment = ProcessInfo.processInfo.environment
        let key = try #require(environment["ETCH_GEMINI_KEY"])
        let pace = Double(environment["ETCH_LIVE_PACE"] ?? "") ?? 9
        let only = environment["ETCH_LIVE_ONLY"]
        var wrong: [String] = [], findings: [String] = [], tried = 0, passed = 0, busy: [String] = []
        for item in Self.learnerCases where only.map({ $0.split(separator: "|").contains { item.name.contains($0) } }) ?? true {
            if tried > 0 { try await Task.sleep(for: .seconds(pace)) }
            tried += 1
            let reader = GeminiMathReader(key: key, learner: item.note)
            let records = item.strokes.map(InkGestureSession.record(for:))
            let region: MathRegion.Region
            if item.request == .question {
                region = MathRegion.Region(request: .question, strokes: records, problem: records)
            } else {
                let equals = Array(records.suffix(2))
                guard let found = MathRegion.region(leftOf: equals.reduce(CGRect.null) { $0.union($1.bounds) }, equalsStrokes: equals,
                                                    in: Array(records.dropLast(2))) else {
                    findings.append("\(item.name): no region before the =")
                    continue
                }
                region = found
            }
            let ids = Set(region.strokes.map(\.id))
            let started = ContinuousClock.now
            let result = await MathSolver.solve(strokes: item.strokes.filter { ids.contains(InkGestureSession.record(for: $0).id) },
                                                region: region, reader: { try await reader.read(image: $0, hint: $1) }, secondLook: false,
                                                transcribe: Self.transcriber(environment),
                                                note: { event, fields in
                                                    guard event != "math-remote" || fields["error"] != nil || fields["unchecked"] != nil else { return }
                                                    print("ETCH-LEARNER   trace \(event) \(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
                                                })
            let took = ContinuousClock.now - started
            var issues: [String] = []
            switch result {
            case .answer(let offered, let reading):
                let unsure = offered.last?.hasSuffix(" " + MathSolver.unsureMark) == true
                let lines = unsure ? MathSolver.unmarked(offered) : offered
                let steps = (reading.answer?.work ?? []).map { MathReading.Step(math: MathWorkLayout.handwritten($0.math), why: $0.why) }
                print("ETCH-LEARNER \(item.name) (\(took)) [\(reading.kind.rawValue)] -> \(offered.joined(separator: "; ")) skills \(reading.skills ?? [])")
                for step in steps { print("ETCH-LEARNER     \(step.math)\(step.why.isEmpty ? "" : "  [\(step.why)]")") }
                if item.quiet { issues.append("answered prose that asks nothing: \(lines.joined(separator: "; "))") }
                if unsure, item.answer.map({ Self.grade(lines, against: $0) }) == true { issues.append("right but marked ?") }
                if let expected = item.answer, !Self.grade(lines, against: expected) {
                    if unsure { issues.append("wrong with ?: \(lines.joined(separator: "; "))") } else { wrong.append(item.name) }
                }
                if !item.says.isEmpty, !item.says.contains(where: { word in lines.joined(separator: " ").localizedCaseInsensitiveContains(word) }) {
                    issues.append("answer doesn't say \(item.says.first!): \(lines.joined(separator: "; "))")
                }
                if item.says.count > 0, reading.kind != .question { issues.append("read as \(reading.kind.rawValue), not a question") }
                if item.steps == true, steps.isEmpty { issues.append("no steps") }
                if item.steps == false, !steps.isEmpty { issues.append("steps for something routine") }
                if let rule = item.names, !steps.contains(where: { $0.why.localizedCaseInsensitiveContains(rule) }) {
                    issues.append("no step names \(rule)")
                }
                if let raw = steps.first(where: { step in ["\\", "int(", "diff(", "_", "{", "frac"].contains { step.math.contains($0) } }) {
                    issues.append("step not written as on paper: \(raw.math)")
                }
                let profile = item.note
                if !steps.isEmpty, let skills = reading.skills, !skills.isEmpty, profile.contains("Knows well") {
                    var known = LearnerProfile()
                    known.erased(["power rule", "chain rule", "product rule", "quotient rule", "u-substitution"], at: .now)
                    if skills.allSatisfy({ known.standing($0) == .knows }) { print("ETCH-LEARNER     (the iPad leaves these steps out: every rule is known)") }
                }
            case .noAnswer(let status, let reading):
                print("ETCH-LEARNER \(item.name) (\(took)) no answer: \(status ?? "quiet") [\(reading?.kind.rawValue ?? "-")] \(reading?.latex ?? "")")
                if let reading {
                    print("ETCH-LEARNER     expression \(reading.expression ?? "nil") answer \(reading.answer?.expression ?? "nil") display \(reading.answer?.displayLines ?? []) work \((reading.answer?.work ?? []).map(\.math))")
                }
                if let status, status.contains("busy") || status.contains("in time") { busy.append(item.name) }
                else if !item.quiet { issues.append("no answer: \(status ?? "quiet")") }
            }
            if busy.last == item.name { continue }
            if issues.isEmpty { passed += 1 } else { findings.append("\(item.name): \(issues.joined(separator: "; "))") }
        }
        print("ETCH-LEARNER RESULT \(passed) of \(tried - busy.count) answered as hoped, \(wrong.count) WRONG \(wrong), \(busy.count) busy \(busy)")
        for finding in findings { print("ETCH-LEARNER FINDING \(finding)") }
        #expect(wrong.isEmpty, "wrong answers offered as certain: \(wrong)")
    }

    // Whatever the device does to a reading before checking it, as the session does.
    private static func prepared(_ reading: MathReading) -> MathReading {
        reading.recomputingOnDevice()
    }

    // A bare number offered for an answer with units ("21.6" for "21.6 N"), equal to it within 0.5%.
    static func unitlessMatch(_ offered: [String], against expected: [String]) -> Bool {
        guard offered.count == expected.count, !expected.isEmpty else { return false }
        return zip(offered, expected).allSatisfy { shown, wanted in
            guard let unit = MathQuantity.unit(of: wanted), !unit.isEmpty, MathQuantity.unit(of: shown) == nil,
                  let number = Double(shown.trimmingCharacters(in: .whitespaces)),
                  let wantedNumber = Double(wanted.trimmingCharacters(in: .whitespaces).dropLast(unit.count).trimmingCharacters(in: .whitespaces))
            else { return false }
            return abs(number - wantedNumber) <= 5e-3 * max(abs(number), abs(wantedNumber))
        }
    }

    // Offered and expected agree as multisets of items; items split on ", " (a solve line "2, -3") and compare by
    // value at sample points, so "x + 1" matches "1 + x" and "(x - 1)e^x" matches "x e^x - e^x".
    static func grade(_ offered: [String], against expected: [String]) -> Bool {
        func items(_ lines: [String]) -> [String] {
            lines.flatMap { line -> [String] in
                line.hasPrefix("[") || line.hasPrefix("(") ? [line] : line.components(separatedBy: ", ")
            }
            .map { item in
                var item = item.trimmingCharacters(in: .whitespaces)
                if let range = item.range(of: #"\s*\+\s*C$"#, options: .regularExpression) { item.removeSubrange(range) }
                return item
            }
        }
        var remaining = items(expected)
        for item in items(offered) {
            guard let match = remaining.firstIndex(where: { same(item, $0) }) else { return false }
            remaining.remove(at: match)
        }
        return remaining.isEmpty
    }

    static func same(_ a: String, _ b: String) -> Bool {
        if a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return true }
        // "λ = 3" against a bare "3": a single named value answers it.
        if a.contains("=") != b.contains("="), let named = [a, b].first(where: { $0.contains("=") }), let bare = [a, b].first(where: { !$0.contains("=") }) {
            let parts = named.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0].count <= 2, parts[0].allSatisfy(\.isLetter) { return same(parts[1], bare) }
        }
        // "y = 1" against "y = 1": the names must agree, the values by value.
        if let ae = a.firstIndex(of: "="), let be = b.firstIndex(of: "=") {
            return a[..<ae].trimmingCharacters(in: .whitespaces) == b[..<be].trimmingCharacters(in: .whitespaces)
                && same(String(a[a.index(after: ae)...]), String(b[b.index(after: be)...]))
        }
        // Rows "[1 -1]" and tuples "(2x, 2y)": entry by entry.
        for (open, close, separator) in [("[", "]", " "), ("(", ")", ",")] where a.hasPrefix(open) && b.hasPrefix(open) && a.hasSuffix(close) && b.hasSuffix(close) {
            let split = { (s: String) in s.dropFirst().dropLast().components(separatedBy: separator).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            let (left, right) = (split(a), split(b))
            if left.count == right.count, left.count > 1 { return zip(left, right).allSatisfy { same($0, $1) } }
        }
        // Quantities in the same unit ("21.57 N" and "21.6 N") match to 0.5%; their figures depend on the data.
        let quantity = try! Regex(#"^\s*([+\-−]?(?:\d+\.?\d*|\.\d+)(?:[eE][+\-]?\d+)?)\s*([A-Za-zμΩ][A-Za-zμΩ0-9/^*() ]*)$"#)
        if let qa = a.wholeMatch(of: quantity), let qb = b.wholeMatch(of: quantity),
           let na = Double(String(qa.output[1].substring ?? "")), let nb = Double(String(qb.output[1].substring ?? "")) {
            let ua = String(qa.output[2].substring ?? "").replacingOccurrences(of: " ", with: "")
            let ub = String(qb.output[2].substring ?? "").replacingOccurrences(of: " ", with: "")
            return ua == ub && abs(na - nb) <= 5e-3 * max(abs(na), abs(nb))
        }
        // Arbitrary constants match whatever they're called: "C1*cos(x) + C2*sin(x)" against "A*cos(x) + B*sin(x)".
        func renamed(_ text: String) -> String {
            var names: [String] = []
            let numbered = MathVerifier.numberedConstants(text)
            for match in numbered.matches(of: /\b[A-Z](?:_\d+)?\b/) where !names.contains(String(match.output)) { names.append(String(match.output)) }
            return names.enumerated().reduce(numbered) { text, item in
                text.replacingOccurrences(of: "\\b\(item.element)\\b", with: "K_\(item.offset + 1)", options: .regularExpression)
            }
        }
        guard let left = try? MathExpression(MathLatex.calculatorSyntax(renamed(a))), let right = try? MathExpression(MathLatex.calculatorSyntax(renamed(b))) else { return false }
        // A decimal to 4 or more figures ("1.64493" for pi^2/6) matches to its own last digit.
        for (text, other) in [(a, right), (b, left)] {
            // literal.value, not Double(text): "1.204×10^24" is a literal Double can't read.
            if let literal = DecimalLiteral(text), literal.isApproximation, other.variables.isEmpty,
               let exact = try? other.evaluate() {
                return abs(literal.value - exact) <= literal.halfUnit * (1 + 1e-9)
            }
        }
        let names = left.variables.union(right.variables).sorted()
        for sample in 0..<4 {
            var bindings: [String: Double] = [:]
            for (index, name) in names.enumerated() { bindings[name] = 0.37 + Double(sample) * 0.61 + Double(index) * 0.29 }
            guard let x = try? left.evaluate(bindings), let y = try? right.evaluate(bindings), x.isFinite, y.isFinite else { return false }
            if abs(x - y) > 1e-6 * max(1, abs(x), abs(y)) { return false }
        }
        return true
    }

    @Test func gradingMatchesEquivalentFormsAndCatchesWrongOnes() {
        #expect(Self.grade(["x^3/3 + C"], against: ["x^3/3"]))
        #expect(Self.grade(["x e^x - e^x + C"], against: ["(x - 1)e^x"]))
        #expect(Self.grade(["-3, 3"], against: ["3", "-3"]))
        #expect(Self.grade(["1, y = 1, z = 4"], against: ["1", "y = 1", "z = 4"]))
        #expect(Self.grade(["[1 -1]", "[-1 2]"], against: ["[1 -1]", "[-1 2]"]))
        #expect(Self.grade(["1.204×10^24"], against: ["1.2044e24"]), "rounded to its last figure")
        #expect(!Self.grade(["1.21×10^24"], against: ["1.2044e24"]))
        #expect(Self.grade(["0.5"], against: ["1/2"]))
        #expect(!Self.grade(["7a^2 + C"], against: ["196"]))
        #expect(!Self.grade(["162"], against: ["486"]))
        #expect(!Self.grade(["3"], against: ["3", "-3"]))
        #expect(Self.grade(["21.57 N"], against: ["21.6 N"]))
        #expect(!Self.grade(["21.6 J"], against: ["21.6 N"]))
        #expect(!Self.grade(["2.16 N"], against: ["21.6 N"]))
        #expect(Self.grade(["1.64493"], against: ["pi^2/6"]))
        #expect(!Self.grade(["1.6"], against: ["pi^2/6"]))
        #expect(Self.grade(["C1*cos(x) + C2*sin(x)"], against: ["A*cos(x) + B*sin(x)"]))
        #expect(!Self.grade(["21.6"], against: ["21.6 N"]))
        #expect(Self.unitlessMatch(["21.6"], against: ["21.6 N"]))
        #expect(!Self.unitlessMatch(["22.6"], against: ["21.6 N"]))
        #expect(!Self.unitlessMatch(["21.6 J"], against: ["21.6 N"]))
        #expect(!Self.grade(["C1*cos(x) + C2*cos(x)"], against: ["A*cos(x) + B*sin(x)"]))
        #expect(!Self.grade(["[7 5]", "[10 11]"], against: ["[7 5]", "[10 10]"]))
    }

    // The device's own recognizer, as the notebook passes it; ETCH_DIGIT_CHECK=0 measures without it.
    static func transcriber(_ environment: [String: String]) -> MathSolver.Transcriber? {
        guard environment["ETCH_DIGIT_CHECK"] != "0" else { return nil }
        return { strokes in
            await InkGestureTextRecognizer().recognizedText(drawing: PKDrawing(strokes: strokes), strokeIDs: Set(strokes.map(\.id)))
        }
    }
}
