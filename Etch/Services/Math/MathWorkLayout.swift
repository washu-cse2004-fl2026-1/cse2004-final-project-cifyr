import OSLog
import PencilKit

private let workLog = Logger(subsystem: "com.cadenwarren.etch", category: "math-work")

// Worked steps written with an answer: each step's math in the writer's hand at the problem's size, under the problem
// and lined up with its left edge, and the rule that gets there ("chain rule") smaller and lighter to the right. When
// the space under the problem holds other ink, the steps stand right of the answer instead.
struct MathWorkLayout: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let math: String
        let why: String
        let mathOrigin: CGPoint
        let whyOrigin: CGPoint?
        // The reading's skills this line's rule names: erasing the line says the writer knows them.
        let skills: [String]
    }

    static let noteScale: CGFloat = 0.7
    static let maximumSteps = 8

    let lines: [Line]
    let xHeight: CGFloat
    // Every skill the solution used, as the reader named them.
    let skills: [String]
    let frame: CGRect

    var noteXHeight: CGFloat { xHeight * Self.noteScale }

    // `problem` and `answer` are the page rects of the problem's ink and the answer's; `ink` the rest of the page's;
    // `page` the sheet, when it has edges (an endless canvas has none).
    static func layout(steps: [MathReading.Step], skills: [String], problem: CGRect, answer: CGRect, xHeight: CGFloat,
                       hand: HandwritingHand?, avoiding ink: [CGRect], page: CGRect? = nil) -> MathWorkLayout? {
        let steps = steps.map { MathReading.Step(math: handwritten($0.math),
                                                 why: $0.why.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.math.isEmpty }
            .prefix(maximumSteps)
        guard !steps.isEmpty, xHeight > 0, !problem.isNull else { return nil }
        // Laid out from the first baseline at (0, 0), then moved into place.
        var mathOrigins: [CGPoint] = [], mathFrames: [CGRect] = []
        var baseline: CGFloat = 0
        for step in steps {
            let ascent = -MathAnswerWriter.frame(lines: [step.math], origin: .zero, xHeight: xHeight, hand: hand).minY
            if let last = mathFrames.last { baseline = last.maxY + MathAnswerWriter.lineGap * xHeight + ascent }
            let origin = CGPoint(x: 0, y: baseline)
            mathOrigins.append(origin)
            mathFrames.append(MathAnswerWriter.frame(lines: [step.math], origin: origin, xHeight: xHeight, hand: hand))
        }
        let noteX = (mathFrames.map(\.maxX).max() ?? 0) + xHeight * 1.5
        let noteXHeight = xHeight * noteScale
        var local = mathFrames.reduce(CGRect.null) { $0.union($1) }
        let whyOrigins: [CGPoint?] = zip(steps, mathOrigins).map { step, origin in
            guard !step.why.isEmpty else { return nil }
            let at = CGPoint(x: noteX, y: origin.y)
            local = local.union(MathAnswerWriter.frame(lines: [step.why], origin: at, xHeight: noteXHeight, hand: hand))
            return at
        }
        let below = CGPoint(x: problem.minX - local.minX, y: max(problem.maxY, answer.maxY) + xHeight * 1.2 - local.minY)
        let beside = CGPoint(x: answer.maxX + xHeight * 2 - local.minX, y: problem.minY - local.minY)
        func onPage(_ shift: CGPoint) -> Bool { page.map { $0.contains(local.offsetBy(dx: shift.x, dy: shift.y)) } ?? true }
        func clear(_ shift: CGPoint) -> Bool {
            let placed = local.offsetBy(dx: shift.x, dy: shift.y)
            return onPage(shift) && !ink.contains { $0.intersects(placed) }
        }
        // Off the sheet is worse than over other ink: steps past its foot can't be seen or written.
        let shift = clear(below) ? below : clear(beside) ? beside : !onPage(below) && onPage(beside) ? beside : below
        workLog.info("Laid out \(steps.count) steps \(shift == below ? "under the problem" : "right of the answer", privacy: .public) at x-height \(xHeight)\(clear(shift) ? "" : ", over other ink", privacy: .public)")
        let lower = skills.compactMap(LearnerProfile.name)
        let lines = steps.enumerated().map { index, step in
            let why = step.why.lowercased()
            let named = why.isEmpty ? [] : lower.filter { why.contains($0) || $0.contains(why) }
            return Line(
                math: step.math,
                why: step.why,
                mathOrigin: CGPoint(x: mathOrigins[index].x + shift.x, y: mathOrigins[index].y + shift.y),
                whyOrigin: whyOrigins[index].map { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) },
                skills: named
            )
        }
        return MathWorkLayout(lines: lines, xHeight: xHeight, skills: lower, frame: local.offsetBy(dx: shift.x, dy: shift.y))
    }

    // A step as it's written on paper, in marks the hand has (no "_"). Seen live: "= 3(x^2 + 1)^2 * diff(x^2 + 1)",
    // "= x*e^x - \\int e^x dx", "= x*e^x - int(e^x, x)", "= 3x = 15", "= lim_{x to 0} frac{cos(x)}{1}", "= [x^3]_0^2".
    static func handwritten(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (latex, plain) in [("\\int", "∫"), ("\\cdot", "*"), ("\\times", "×"), ("\\left", ""), ("\\right", ""), ("\\,", " "),
                               ("\\;", " "), ("\\infty", "∞"), ("\\sqrt", "sqrt")] {
            text = text.replacingOccurrences(of: latex, with: plain)
        }
        text = text.replacingOccurrences(of: #"\\to\b"#, with: "→", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\([A-Za-z]+)"#, with: "$1", options: .regularExpression)
        // frac{a}{b} and sqrt{a} by matching braces, last first so one inside another comes out too; a power's braces
        // inside ("frac{e^{2x}}{2}") kept a pattern without nesting from matching at all.
        text = braced(text, command: "frac", arguments: 2) { "(\($0[0]))/(\($0[1]))" }
        text = braced(text, command: "sqrt", arguments: 1) { "sqrt(\($0[0]))" }
        text = text.replacingOccurrences(of: #"lim_\{?\s*([A-Za-z])\s*(?:to|->|→)\s*([^}\s]+)\s*\}?"#, with: "lim $1→$2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\]_\{?([^}^\s]+)\}?\^\{?([^}\s]+)\}?"#, with: "] from $1 to $2", options: .regularExpression)
        text = text.replacingOccurrences(of: #"_\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "_", with: "")
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = rewriting(text, call: "int") { arguments in
            switch arguments.count {
            case 2: "∫ \(arguments[0]) d\(arguments[1])"
            case 4: "∫(\(arguments[2])→\(arguments[3])) \(arguments[0]) d\(arguments[1])"
            default: nil
            }
        }
        text = rewriting(text, call: "diff") { arguments in
            arguments.count <= 2 ? "d/d\(arguments.count == 2 ? arguments[1] : "x")(\(arguments[0]))" : nil
        }
        if text.hasPrefix("="), text.dropFirst().contains("=") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    // Each `command{a}{b}` (and "dfrac"), innermost and last first, as `build` writes it.
    private static func braced(_ text: String, command: String, arguments: Int, _ build: ([String]) -> String) -> String {
        var characters = Array(text)
        let name = Array(command + "{")
        var searchEnd = characters.count
        while let start = (0..<max(0, searchEnd - name.count + 1)).reversed().first(where: {
            Array(characters[$0..<($0 + name.count)]) == name
        }) {
            var index = start + name.count - 1
            var parts: [String] = []
            for _ in 0..<arguments {
                guard index < characters.count, characters[index] == "{" else { break }
                var depth = 0, close: Int?
                for position in index..<characters.count {
                    if characters[position] == "{" { depth += 1 }
                    if characters[position] == "}" { depth -= 1; if depth == 0 { close = position; break } }
                }
                guard let close else { break }
                parts.append(String(characters[(index + 1)..<close]))
                index = close + 1
            }
            guard parts.count == arguments else {
                searchEnd = start
                continue
            }
            let from = start > 0 && characters[start - 1] == "d" ? start - 1 : start
            characters.replaceSubrange(from..<index, with: Array(build(parts)))
            searchEnd = characters.count
        }
        return String(characters)
    }

    // Replaces each `name(a, b, ...)` not part of a longer name with what `replace` makes of its top-level arguments.
    private static func rewriting(_ text: String, call name: String, _ replace: ([String]) -> String?) -> String {
        var characters = Array(text), index = 0
        let opener = Array(name + "(")
        while index + opener.count <= characters.count {
            guard Array(characters[index..<(index + opener.count)]) == opener,
                  index == 0 || !characters[index - 1].isLetter else {
                index += 1
                continue
            }
            var depth = 0, end: Int?, arguments: [String] = [], current = ""
            for position in (index + opener.count - 1)..<characters.count {
                let character = characters[position]
                if character == "(" { depth += 1; if depth == 1 { continue } }
                if character == ")" { depth -= 1; if depth == 0 { end = position; break } }
                if character == ",", depth == 1 {
                    arguments.append(current.trimmingCharacters(in: .whitespaces))
                    current = ""
                } else {
                    current.append(character)
                }
            }
            guard let end else { break }
            arguments.append(current.trimmingCharacters(in: .whitespaces))
            guard let replacement = replace(arguments) else {
                index = end + 1
                continue
            }
            characters.replaceSubrange(index...end, with: Array(replacement))
            index += replacement.count
        }
        return String(characters)
    }

    // The pen paths, for showing the steps faintly before they're written.
    func paths(hand: HandwritingHand?) -> [[CGPoint]] {
        lines.flatMap { line in
            MathAnswerWriter.paths(lines: [line.math], origin: line.mathOrigin, xHeight: xHeight, hand: hand)
                + (line.whyOrigin.map { MathAnswerWriter.paths(lines: [line.why], origin: $0, xHeight: noteXHeight, hand: hand) } ?? [])
        }
    }

    // The steps as ink: each line's strokes, the rule's in `noteInk`, kept apart so erasing a line can be told.
    func strokes(ink: PKInk, noteInk: PKInk, width: CGFloat, hand: HandwritingHand?) -> [(line: Int, strokes: [PKStroke])] {
        lines.enumerated().map { index, line in
            let math = MathAnswerWriter.strokes(lines: [line.math], origin: line.mathOrigin, xHeight: xHeight, ink: ink, width: width, hand: hand)
            let why = line.whyOrigin.map {
                MathAnswerWriter.strokes(lines: [line.why], origin: $0, xHeight: noteXHeight, ink: noteInk, width: width * 0.8, hand: hand)
            } ?? []
            return (index, math + why)
        }
    }
}
