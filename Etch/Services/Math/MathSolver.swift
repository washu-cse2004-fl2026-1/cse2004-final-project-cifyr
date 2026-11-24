import OSLog
import PencilKit

private let solverLog = Logger(subsystem: "com.cadenwarren.etch", category: "math-solver")

// Reads the strokes of a problem with a remote reader and decides what, if anything, may be offered: the device works
// out what it can, MathVerifier checks the rest, and with a second look two readings of different renderings must reach
// the same answer. The notebook and the live tests both run this, so the tests measure what the writer sees. Runs off
// the main actor: checking a nested integral can take a while.
enum MathSolver {
    typealias Reader = @Sendable (Data, MathHint) async throws -> MathReading
    // A trace event and its fields, for the gesture trace.
    typealias Note = @Sendable (String, [String: String]) -> Void
    // The device's own handwriting recognizer, a reader independent of the model.
    typealias Transcriber = @Sendable ([PKStroke]) async -> String?

    enum Result: Sendable {
        case answer(lines: [String], reading: MathReading)
        // nil status: nothing worth telling the writer (prose before an "=", a cancelled read).
        case noAnswer(status: String?, reading: MathReading?)
    }

    static func solve(
        strokes: [PKStroke],
        region: MathRegion.Region,
        reader: @escaping Reader,
        secondLook: Bool,
        transcribe: Transcriber? = nil,
        note: @escaping Note = { _, _ in }
    ) async -> Result {
        let problemIDs = Set(region.problem.map(\.id))
        let problemStrokes = strokes.filter { problemIDs.contains($0.id) }
        // The recognizer runs on its own actor while the model reads, rather than after it.
        let recognizing = transcribe.map { transcribe in Task { await transcribe(problemStrokes) } }
        let asking = Task { await read(strokes: strokes, region: region, reader: reader, note: note) }
        // "1053/140 to decimal", "60 mph to m/s", or an answer asked for again ("... = 1053/140 ="): worked out here
        // from what's written. With a character for every mark it's answered at once; words often draw more marks than
        // letters ("fraction" did), so otherwise the reader's reading of the same digits has to agree.
        // Both run as their own tasks, which a cancelled solve (the "=" dismissed) must cancel too, or the read goes
        // on spending the reader's quota for an answer nobody will see.
        let page = await withTaskCancellationHandler { await recognizing?.value } onCancel: {
            recognizing?.cancel()
            asking.cancel()
        }.map(Self.decimalCommas)
        let local = page.flatMap { Self.localAnswer(for: $0, request: region.request) }
        if let page, let local, InkMath.accountsForMarks(page, strokes: region.problem) {
            asking.cancel()
            solverLog.info("The page's \(page, privacy: .public) is worked out on the iPad: \(local.lines.joined(separator: " | "), privacy: .public)")
            note("math-local", ["recognized": page, "answer": local.lines.joined(separator: " | ")])
            return .answer(lines: local.lines, reading: local.reading)
        }
        let (result, checked) = await withTaskCancellationHandler { await asking.value } onCancel: {
            recognizing?.cancel()
            asking.cancel()
        }
        if let local, let page {
            let latex = Self.reading(of: result)?.latex ?? ""
            if !digits(page).isEmpty, digits(page) == digits(Self.plain(latex)) {
                solverLog.info("The reader's \(latex, privacy: .public) has the page's digits; working \(page, privacy: .public) out on the iPad")
                note("math-local", ["recognized": page, "latex": latex, "answer": local.lines.joined(separator: " | "), "via": "digits agree"])
                return .answer(lines: local.lines, reading: local.reading)
            }
        }
        // The reader saw a conversion or a request for another form that the page's recognizer misread: worked out
        // from the reader's reading, marked, as only it read it this way.
        if let latex = Self.reading(of: result)?.latex, let other = Self.localAnswer(for: Self.plain(latex), request: region.request) {
            solverLog.notice("The reader's \(latex, privacy: .public) is worked out on the iPad, unsure: only the reader read it so")
            note("math-local", ["latex": latex, "answer": other.lines.joined(separator: " | "), "written": "unsure"])
            return .answer(lines: marked(other.lines), reading: other.reading)
        }
        // A question in words: the reader's answer, as the writer chose; there are no digits or roots to hold it to.
        if case .answer(let lines, let reading) = result, reading.kind == .question {
            recognizing?.cancel()
            return .answer(lines: lines, reading: reading)
        }
        guard case .answer(var display, var reading) = result else {
            // The reader couldn't read it, but the device's own recognizer sees a plain sum: worked out here, marked,
            // since only one reader saw it (Gemini read the writer's "13+2" as "(3+2" and gave up).
            if case .noAnswer(_, let unread) = result, unread?.readable == false || unread == nil,
               let page, let sum = InkGestureSession.deviceArithmetic(page) {
                solverLog.notice("The reader couldn't read it; the page's \(page, privacy: .public) is \(sum.answer, privacy: .public), written unsure")
                note("math-local-fallback", ["recognized": page, "answer": sum.answer])
                let reading = MathReading(readable: true, kind: .arithmetic, latex: page, variable: nil, expression: sum.expression,
                                          equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                          answer: MathReading.Answer(displayLines: [sum.answer], values: [sum.answer], expression: nil, matrix: nil))
                return .answer(lines: marked([sum.answer]), reading: reading)
            }
            recognizing?.cancel()
            return result
        }
        let recognized = page
        solverLog.debug("The page's own recognizer read \(recognized ?? "nothing", privacy: .public)")
        // Asked for on the iPad: the AI's answer is written even when the page's digits or a second look disagree, with
        // a "?" after it, rather than nothing. Answers the device's own math contradicts are still never written.
        // An answer the device couldn't check (a kind it can't work out, units it doesn't know) is only the reader's word.
        var unsure = !checked
        // Whether the device's own recognizer vouches for every digit, in which case a second look adds nothing: on
        // real handwriting the misreadings the looks shared were exactly the ones the digit check catches.
        var vouched = false, doubted = false
        if reading.kind != .matrix, let page = recognized {
            let raisedDots = dotsRaised(region.problem) ?? false
            // Sums, integrals and the like are laid out in two dimensions, where the recognizer misses digits but
            // rarely invents them: there, every digit it saw must be in the reading.
            func judged(_ reading: MathReading) -> DigitJudgement {
                judgeDigits(page: page, reading: reading, linear: digitChecked.contains(reading.kind) && !hasCalculus(reading), raisedDots: raisedDots)
            }
            var judgement = judged(reading), readAgain = false
            // A reading that only lost digits the recognizer saw (a "/2" under a fraction bar) is read once more with
            // the recognizer's text, and replaced only when the new reading accounts for every digit and keeps every
            // digit it had. Not when the two read a digit differently: the recognizer's 140 for a written 100 was
            // copied into the reread and written as if checked.
            if case .veto(let why) = judgement, Self.onlyDropped(page: page, reading: reading.latex) {
                note("math-digits", ["recognized": page, "latex": reading.latex, "issue": why, "settled by": "reading with the page's text"])
                let second = await read(strokes: strokes, region: region, reader: reader, note: note, recognized: page)
                if case .answer(let again, let reread) = second.result {
                    let rejudged = judged(reread)
                    if !Self.contains(digits(reread.latex), digits(reading.latex)) {
                        solverLog.notice("The reread \(reread.latex, privacy: .public) lost digits of \(reading.latex, privacy: .public); keeping the first")
                    } else if case .veto = rejudged {
                        solverLog.notice("The reread \(reread.latex, privacy: .public) still disagrees with the page's \(page, privacy: .public)")
                    } else {
                        solverLog.info("The reread with the page's text \(page, privacy: .public) fixed \(reading.latex, privacy: .public) to \(reread.latex, privacy: .public)")
                        note("math-reread", ["recognized": page, "first": reading.latex, "latex": reread.latex, "answer": again.joined(separator: " | ")])
                        display = again
                        reading = reread
                        judgement = rejudged
                        unsure = !second.checked
                        readAgain = true
                    }
                }
            }
            let linear = digitChecked.contains(reading.kind) && !hasCalculus(reading)
            // Still short of digits the recognizer saw, on a plain sum it reads cleanly: its sum, not the model's (Gemini
            // read the writer's "13+2" as "3+2" twice). Still written unsure: only one reader saw it this way.
            if case .veto = judgement, linear, Self.onlyDropped(page: page, reading: reading.latex),
               Self.operators(in: page) == Self.operators(in: reading.latex), let sum = InkGestureSession.deviceArithmetic(page) {
                solverLog.notice("The reading \(reading.latex, privacy: .public) dropped digits of the page's \(page, privacy: .public); writing its sum \(sum.answer, privacy: .public) unsure")
                note("math-local-fallback", ["recognized": page, "latex": reading.latex, "answer": sum.answer])
                display = [sum.answer]
                reading = MathReading(readable: true, kind: .arithmetic, latex: page, variable: nil, expression: sum.expression,
                                      equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                      answer: MathReading.Answer(displayLines: [sum.answer], values: [sum.answer], expression: nil, matrix: nil))
            }
            if case .veto(let why) = judgement, let transcribe,
               await raisedMarksSettle(page: page, reading: reading, problem: region.problem, strokes: strokes, transcribe: transcribe) {
                note("math-digits", ["recognized": page, "latex": reading.latex, "issue": why, "settled by": "raised marks read alone"])
                judgement = .pass
            }
            switch judgement {
            case .veto(let why):
                note("math-digits", ["recognized": page, "latex": reading.latex, "issue": why, "written": "unsure"])
                unsure = true
            case .doubt(let why):
                // A disagreement the recognizer often causes itself: the model has to read it the same way twice.
                note("math-digits", ["recognized": page, "latex": reading.latex, "issue": why, "settled by": "second look"])
                doubted = true
            case .pass:
                // A reread that now has every digit the recognizer saw was read twice already; a plain second look
                // without the page's text would only lose the same part again.
                vouched = (linear || readAgain) && !digits(page).isEmpty
            }
        }
        // The whole crop: after "x =" the problem is that line, and the equation with its root stands above it.
        if let veto = rootVeto(problem: region.strokes, reading: reading) {
            // Read once more, told where the bar ends; kept only if the new reading's root covers what the bar does.
            let told = (recognized.map { $0 + ". " } ?? "") + "The square root's bar is drawn over several symbols: everything under the bar is inside the root."
            let again = await read(strokes: strokes, region: region, reader: reader, note: note, recognized: told)
            if case .answer(let lines, let reread) = again.result, again.checked, rootVeto(problem: region.strokes, reading: reread) == nil {
                solverLog.info("Read again with the root's bar pointed out: \(reading.latex, privacy: .public) became \(reread.latex, privacy: .public)")
                note("math-root", ["first": reading.latex, "latex": reread.latex, "settled by": "reading again"])
                display = lines
                reading = reread
            } else {
                note("math-root", ["latex": reading.latex, "issue": veto, "written": "unsure"])
                unsure = true
            }
        }
        if let veto = dotVeto(problem: region.problem, reading: reading) {
            note("math-digits", ["latex": reading.latex, "issue": veto, "written": "unsure"])
            unsure = true
        }
        // Already marked unsure, a second look would only cost another read.
        if !unsure, (secondLook && !vouched) || doubted,
           !(await confirmed(display, strokes: strokes, region: region, reader: reader, note: note)) {
            unsure = true
        }
        display = NumberForm.handwritten(NumberForm.preferringDecimal(display, problem: reading.latex))
        // After "x =" the answer continues the writer's line, so it must be the letter they wrote. The device's
        // recognizer reads that letter itself; a digit there ("4 =" under an equation) asks for nothing.
        var written = reading.variable
        if region.request == .solveFor, let text = recognized {
            let mark = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "×", with: "x")
            if !mark.isEmpty, mark.allSatisfy(\.isNumber) {
                solverLog.notice("The mark before the = reads as \(mark, privacy: .public), a number, not a letter to solve for")
                return .noAnswer(status: "Not sure I read that right", reading: reading)
            }
            if (1...2).contains(mark.count), mark.allSatisfy(\.isLetter) { written = mark }
        }
        guard let lines = MathRegion.answerLines(display, request: region.request, written: written) else {
            solverLog.notice("The answer names \(display.joined(separator: " | "), privacy: .public) but the writer asked for \(written ?? "?", privacy: .public)")
            note("math-variable", ["display": display.joined(separator: " | "), "written": written ?? "?"])
            return .noAnswer(status: "Not sure I read that right", reading: reading)
        }
        if unsure { solverLog.notice("Writing \(lines.joined(separator: " | "), privacy: .public) marked unsure") }
        return .answer(lines: unsure ? marked(lines) : lines, reading: reading)
    }

    // Every digit of the reading is on the page and the page has more: the reading dropped digits and changed none.
    static func onlyDropped(page: String, reading: String) -> Bool {
        let seen = digits(page), read = digits(reading)
        return contains(seen, read) && seen.values.reduce(0, +) > read.values.reduce(0, +)
    }

    // The arithmetic signs in order, with LaTeX's and the recognizer's spellings made one: "3 \\times 2" and "3x2" are
    // both ["×"]. A recognizer that read "/" as a 1 has fewer signs than the model's reading, so its sum isn't used.
    static func operators(in text: String) -> [Character] {
        let plain = text.replacingOccurrences(of: "\\times", with: "×").replacingOccurrences(of: "\\cdot", with: "×")
            .replacingOccurrences(of: "\\div", with: "÷").replacingOccurrences(of: "\\frac", with: "÷")
            .replacingOccurrences(of: #"(\d)\s*[x*]\s*(?=\d)"#, with: "$1×", options: .regularExpression)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ":", with: "÷")
        return plain.compactMap { character -> Character? in
            switch character {
            case "+", "-", "×": character
            case "÷", "/": "÷"
            default: nil
            }
        }
    }

    static func contains(_ larger: [Character: Int], _ smaller: [Character: Int]) -> Bool {
        smaller.allSatisfy { digit, count in larger[digit, default: 0] >= count }
    }

    static let unsureMark = "?"

    // Conversions the iPad does exactly: units ("60 mph to m/s") and number forms ("1053/140 to decimal"). After a
    // circle there's no "=" written, so the answer brings its own.
    static func localAnswer(for text: String, request: MathRegion.Region.Request) -> (lines: [String], reading: MathReading)? {
        guard request != .solveFor else { return nil }
        let shown: String, expression: String
        if let asked = NumberForm.requested(in: text), let written = NumberForm.write(asked.value, as: asked.form) {
            (shown, expression) = (written, asked.value.text)
        } else if let conversion = UnitConversion.parse(text) {
            (shown, expression) = ("\(conversion.result) \(conversion.to)", conversion.result)
        } else {
            return nil
        }
        let line = request == .circled ? "= " + shown : shown
        let answer = MathReading.Answer(displayLines: [line], values: [expression], expression: nil, matrix: nil)
        return ([line], MathReading(readable: true, kind: .arithmetic, latex: text, variable: nil, expression: expression, equation: nil,
                                    lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: answer))
    }

    static func reading(of result: Result) -> MathReading? {
        switch result {
        case .answer(_, let reading): reading
        case .noAnswer(_, let reading): reading
        }
    }

    // The reader's LaTeX as the words and numbers written: "1053/140 \\text{ to decimal}" is "1053/140 to decimal".
    static func plain(_ latex: String) -> String {
        var text = latex.replacingOccurrences(of: #"\\text\{([^}]*)\}"#, with: " $1 ", options: .regularExpression)
            .replacingOccurrences(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "($1)/($2)", options: .regularExpression)
            .replacingOccurrences(of: #"\\(?:times|cdot)"#, with: "×", options: .regularExpression)
            .replacingOccurrences(of: #"\^\{?\\circ\}?"#, with: "°", options: .regularExpression)
            .replacingOccurrences(of: "\\%", with: "%")
            .replacingOccurrences(of: #"\\operatorname\{([a-zA-Z]+)\}"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\\binom\{([^{}]*)\}\{([^{}]*)\}"#, with: "C($1, $2)", options: .regularExpression)
            .replacingOccurrences(of: #"\\lfloor\s*(.*?)\s*\\rfloor"#, with: "floor($1)", options: .regularExpression)
            .replacingOccurrences(of: #"\\lceil\s*(.*?)\s*\\rceil"#, with: "ceil($1)", options: .regularExpression)
            .replacingOccurrences(of: #"\\[bp]?mod\b"#, with: " mod ", options: .regularExpression)
            .replacingOccurrences(of: #"\\(gcd|lcm|min|max|sin|cos|tan|ln|log|exp)\b"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\\[a-zA-Z]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("=") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        return text
    }

    // The recognizer writes a decimal point as a comma at times ("2,5E-3"); one that doesn't group thousands is a point.
    static func decimalCommas(_ text: String) -> String {
        text.replacingOccurrences(of: #"(\d),(?!\d{3}(?!\d))(?=\d)"#, with: "$1.", options: .regularExpression)
    }

    // The lines without the "?" that `marked` added.
    static func unmarked(_ lines: [String]) -> [String] {
        guard let last = lines.last, last.hasSuffix(" " + unsureMark) else { return lines }
        return lines.dropLast() + [String(last.dropLast(unsureMark.count + 1))]
    }

    // The "?" goes after the last line, where the answer ends.
    static func marked(_ lines: [String]) -> [String] {
        guard let last = lines.last else { return lines }
        return lines.dropLast() + [last + " " + unsureMark]
    }

    // Both looks come from one model and can share a misreading (a 0 taken for a 6, a times dot for a decimal point).
    // The device's recognizer reads the same strokes on its own: the digits on the page must be the reading's digits,
    // in any order (so stacked fractions and exponents still compare), in its LaTeX and in the fields the device
    // computes from. Returns why it vetoes, or nil.
    static func digitVeto(page: String, reading: MathReading) -> String? {
        let seen = digits(page)
        guard !seen.isEmpty else { return nil }
        let slack = standIns(in: page, reading: reading.latex)
        let fields = [reading.latex, reading.expression, reading.equation.map { "\($0.left)=\($0.right)" }]
            + (reading.equations ?? []).map { "\($0.left)=\($0.right)" }
        for field in fields.compactMap({ $0 }) where !field.isEmpty {
            let read = digits(field)
            if !agree(page: seen, standIns: slack, reading: read) {
                solverLog.notice("The page's digits \(describe(seen), privacy: .public) (\(page, privacy: .public)) aren't the reading's \(describe(read), privacy: .public) (\(field, privacy: .public))")
                return "digits"
            }
        }
        if dottedProduct(page: page, latex: reading.latex) {
            solverLog.notice("The reading has a decimal point the page's recognizer didn't see: \(page, privacy: .public) vs \(reading.latex, privacy: .public)")
            return "decimal point added"
        }
        if dottedProduct(page: reading.latex, latex: page) {
            solverLog.notice("The page has a decimal point the reading lost: \(page, privacy: .public) vs \(reading.latex, privacy: .public)")
            return "decimal point lost"
        }
        return nil
    }

    enum DigitJudgement: Equatable {
        case pass
        // The disagreement is one the recognizer makes on its own (a 4 for a 9, a "/" for a 1, scientific notation),
        // so a second reading by the model decides.
        case doubt(String)
        case veto(String)
    }

    static func judgeDigits(page: String, reading: MathReading, linear: Bool, raisedDots: Bool = false) -> DigitJudgement {
        // A concentration or length written as a decimal must be on the page as written: letters in chemical formulas
        // ("Na0H") can balance a zero the reading added (the catalog's pOH of 0.0001 M read as 0.00001).
        if reading.kind == .quantity {
            let compact = page.replacingOccurrences(of: " ", with: "")
            for token in reading.latex.matches(of: /\d*\.\d+(?![\d.eE])/).map({ String($0.output) }) where !compact.contains(token) {
                solverLog.notice("The reading's \(token, privacy: .public) isn't on the page: \(page, privacy: .public)")
                return .veto("decimal number")
            }
        }
        guard let issue = linear ? digitVeto(page: page, reading: reading) : missingDigits(page: page, reading: reading) else {
            solverLog.debug("The page's digits agree with the reading: \(page, privacy: .public) vs \(reading.latex, privacy: .public)")
            return .pass
        }
        // The recognizer writes a times dot as "."; when every dot on the page stands halfway up, the reading's product
        // may be right, and the model has to read it that way twice.
        if issue == "decimal point lost", raisedDots, reading.latex.range(of: #"\\cdot|\\times|\*"#, options: .regularExpression) != nil {
            return .doubt(issue)
        }
        if issue.hasPrefix("decimal") { return .veto(issue) }
        let fractions = reading.latex.filter { $0 == "/" }.count + reading.latex.components(separatedBy: "\\frac").count - 1
        // Signs the recognizer reads as a digit of their own, as seen on real pages: a sigma as a 9, a ∂ as a 2, a plus
        // as a 4 (the iPad read "3+3" as "343"). Only when the page shows no other mark for that sign, or a 9 the
        // reading dropped would hide behind it.
        var signs: [Set<Character>] = []
        for (sign, lookalikes, drawn) in [("\\sum", "9", "Σ∑E"), ("\\partial", "2", "∂"), ("+", "4", "+")] where !page.contains(where: drawn.contains) {
            signs += Array(repeating: Set(lookalikes), count: reading.latex.components(separatedBy: sign).count - 1)
        }
        return confusable(page: digits(page), reading: digits(reading.latex), slashes: fractions,
                          standIns: standIns(in: page, reading: reading.latex), signs: signs, exponents: exponentDigits(in: reading.latex))
            ? .doubt(issue) : .veto(issue)
    }

    // The recognizer drops or garbles raised digits ("1^3+2^3" as "P°+23"): the reading's exponent digits may be
    // missing from its text.
    // A sum's or integral's bounds are not exponents: a misread bound must still be caught.
    static func exponentDigits(in latex: String) -> [Character: Int] {
        let unbounded = latex.replacing(/\\(?:sum|prod|int)\s*_\s*(?:\{[^}]*\}|\S)\s*\^\s*(?:\{[^}]*\}|\S)/, with: "")
        var counts: [Character: Int] = [:]
        for match in unbounded.matches(of: /\^(\{[^}]*\}|\d)/) {
            for digit in match.output.1 where digit.isNumber { counts[digit, default: 0] += 1 }
        }
        return counts
    }


    // Whether the page's extra digits are all the recognizer's usual swaps for the reading's (4 and 9, 1 and 7) or a
    // fraction slash read as a 1, with whatever the reading has beyond that covered by stand-ins. A 6 where the page has
    // a 0 is not among them: that was a real misreading (1000000 as 1600000).
    static func confusable(page: [Character: Int], reading: [Character: Int], slashes: Int, standIns: Int, signs: [Set<Character>] = [],
                           exponents: [Character: Int] = [:]) -> Bool {
        var pageExtra: [Character] = [], readingExtra: [Character] = []
        for digit in Set(page.keys).union(reading.keys).sorted() {
            let difference = page[digit, default: 0] - reading[digit, default: 0]
            if difference > 0 { pageExtra += Array(repeating: digit, count: difference) }
            if difference < 0 { readingExtra += Array(repeating: digit, count: -difference) }
        }
        var slashOnes = slashes
        pageExtra.removeAll { digit in
            guard digit == "1", slashOnes > 0 else { return false }
            slashOnes -= 1
            return true
        }
        for lookalikes in signs {
            if let index = pageExtra.firstIndex(where: lookalikes.contains) { pageExtra.remove(at: index) }
        }
        let swaps: [Character: Character] = ["4": "9", "9": "4", "1": "7", "7": "1"]
        for digit in pageExtra {
            guard let partner = swaps[digit], let index = readingExtra.firstIndex(of: partner) else { return false }
            readingExtra.remove(at: index)
        }
        // A digit the page lacks is excused as a dropped exponent only if the reading has that digit in an exponent.
        var raised = exponents
        readingExtra.removeAll { digit in
            guard raised[digit, default: 0] > 0 else { return false }
            raised[digit, default: 0] -= 1
            return true
        }
        return readingExtra.count <= standIns
    }

    static func missingDigits(page: String, reading: MathReading) -> String? {
        let seen = digits(page), read = digits(reading.latex)
        guard seen.contains(where: { digit, count in read[digit, default: 0] < count }) else { return nil }
        solverLog.notice("The page has digits the reading lacks: \(describe(seen), privacy: .public) (\(page, privacy: .public)) vs \(describe(read), privacy: .public) (\(reading.latex, privacy: .public))")
        return "digits missing"
    }

    // A decimal point sits on the baseline, a times dot halfway up the digits. The strokes say which the page has; a
    // reading with a decimal point where the page has only raised dots read a product as a decimal.
    static func dotVeto(problem: [InkGestureStrokeRecord], reading: MathReading) -> String? {
        guard reading.latex.range(of: #"\d\.\d"#, options: .regularExpression) != nil, dotsRaised(problem) == true else { return nil }
        solverLog.notice("The reading has a decimal point but every dot on the page stands halfway up: \(reading.latex, privacy: .public)")
        return "times dot read as a decimal point"
    }

    // A root sign drawn with its bar over "x + 3" read as sqrt(x) + 3 (Gemini, 2026-11-19): every digit matched, so
    // only the bar's reach shows it. The marks under each bar must all be inside the reading's roots.
    static func rootVeto(problem: [InkGestureStrokeRecord], reading: MathReading) -> String? {
        let bars = problem.compactMap { stroke in rootBar(stroke).map { (stroke.id, $0) } }
        guard !bars.isEmpty else { return nil }
        let fields = [reading.expression, reading.equation.map { "\($0.left)=\($0.right)" }].compactMap { $0 }
        let widest = fields.flatMap(rootArguments).map { $0.filter { !$0.isWhitespace && $0 != "*" }.count }.max() ?? 0
        for (id, bar) in bars {
            // Within the sign's own height: a line written below it ("x =") isn't under the bar.
            let under = problem.filter { $0.id != id && $0.bounds.midX > bar.minX && $0.bounds.midX < bar.maxX
                && $0.bounds.minY >= bar.minY - 2 && $0.bounds.midY <= bar.maxY }
            let marks = InkMath.markCount(of: under)
            if marks > widest {
                solverLog.notice("A root's bar covers \(marks) marks, but the reading's widest root holds \(widest) characters: \(reading.latex, privacy: .public)")
                return "root bar covers more than the reading's root"
            }
        }
        return nil
    }

    // The bar of a root sign drawn in one stroke: its last stretch runs level along the stroke's top for at least half
    // its width, after the tick has come up from below. Nil for any other stroke.
    static func rootBar(_ stroke: InkGestureStrokeRecord) -> CGRect? {
        let bounds = stroke.bounds
        guard stroke.points.count >= 4, bounds.width > bounds.height * 1.2, bounds.height > 8 else { return nil }
        let top = bounds.minY + bounds.height * 0.18
        var start = stroke.points.count
        while start > 0, stroke.points[start - 1].y <= top { start -= 1 }
        guard start < stroke.points.count - 1, start > 0 else { return nil }
        let level = stroke.points[start...]
        guard let left = level.map(\.x).min(), let right = level.map(\.x).max(), right - left >= bounds.width * 0.5,
              right >= bounds.maxX - 2, stroke.points[..<start].contains(where: { $0.y >= bounds.minY + bounds.height * 0.7 }) else { return nil }
        return CGRect(x: left, y: bounds.minY, width: right - left, height: bounds.height)
    }

    // What's inside each sqrt( ... ) or cbrt( ... ).
    static func rootArguments(_ text: String) -> [String] {
        var found: [String] = []
        var search = text.startIndex
        while let open = text.range(of: #"(?:sqrt|cbrt)\("#, options: .regularExpression, range: search..<text.endIndex) {
            var depth = 1, index = open.upperBound
            while index < text.endIndex, depth > 0 {
                if text[index] == "(" { depth += 1 } else if text[index] == ")" { depth -= 1 }
                if depth > 0 { index = text.index(after: index) }
            }
            found.append(String(text[open.upperBound..<index]))
            search = index < text.endIndex ? text.index(after: index) : text.endIndex
        }
        return found
    }

    // Whether every dot on the page stands halfway up the digits; nil when there are no dots to judge.
    static func dotsRaised(_ problem: [InkGestureStrokeRecord]) -> Bool? {
        let heights = problem.map(\.bounds.height).sorted()
        guard !heights.isEmpty else { return nil }
        let typical = heights[heights.count / 2]
        guard typical > 0 else { return nil }
        let digits = problem.filter { $0.bounds.height >= typical * 0.6 }
        let feet = digits.map(\.bounds.maxY).sorted()
        guard !feet.isEmpty else { return nil }
        let baseline = feet[feet.count / 2]
        let dots = problem.filter { max($0.bounds.width, $0.bounds.height) <= typical * 0.25 }
        guard !dots.isEmpty else { return nil }
        return dots.allSatisfy { baseline - $0.bounds.midY > typical * 0.3 }
    }

    // The recognizer reads a raised digit badly in its line ("cos(x^2)" as "cos(x3)"). Read alone, the raised marks are
    // the device's second opinion: when they show every digit the reading has beyond the page's, in its exponents, and
    // no more of the page's odd digits than the reading's exponents hold, the odd digit was the recognizer's.
    static func raisedMarksSettle(page: String, reading: MathReading, problem: [InkGestureStrokeRecord], strokes: [PKStroke],
                                  transcribe: Transcriber) async -> Bool {
        let seen = digits(page), read = digits(reading.latex), exponents = exponentDigits(in: reading.latex)
        var pageExtra: [Character: Int] = [:], readingExtra: [Character: Int] = [:]
        for digit in Set(seen.keys).union(read.keys) {
            let difference = seen[digit, default: 0] - read[digit, default: 0]
            if difference > 0 { pageExtra[digit] = difference }
            if difference < 0 { readingExtra[digit] = -difference }
        }
        guard !pageExtra.isEmpty, !readingExtra.isEmpty, pageExtra.values.reduce(0, +) <= 2,
              readingExtra.allSatisfy({ exponents[$0.key, default: 0] >= $0.value }) else { return false }
        let groups = raisedMarks(problem)
        guard !groups.isEmpty else { return false }
        var alone: [Character: Int] = [:], texts: [String] = []
        for group in groups {
            let ids = Set(group.map(\.id))
            let text = await transcribe(strokes.filter { ids.contains($0.id) }) ?? ""
            texts.append(text)
            // Alone, a raised 1 or 0 reads as a letter.
            for character in text {
                let digit: Character? = character.isNumber ? character : "lI|".contains(character) ? "1" : "Oo".contains(character) ? "0" : nil
                if let digit, let ascii = digit.wholeNumberValue.map({ Character(String($0)) }) { alone[ascii, default: 0] += 1 }
            }
        }
        let settled = readingExtra.allSatisfy { alone[$0.key, default: 0] >= $0.value }
            && pageExtra.allSatisfy { alone[$0.key, default: 0] <= exponents[$0.key, default: 0] }
        solverLog.info("Raised marks read alone as \(texts, privacy: .public): \(settled ? "they agree with" : "they don't settle", privacy: .public) \(reading.latex, privacy: .public) against the page's \(page, privacy: .public)")
        return settled
    }

    // Small marks whose foot stands well above the line's: exponents, in groups a gap apart ("x^2" and "e^10" give two).
    // Tall signs (∫, Σ) and their bounds aren't counted: a bound is small but sits under or over the sign, not raised
    // off a baseline of ordinary symbols.
    static func raisedMarks(_ problem: [InkGestureStrokeRecord]) -> [[InkGestureStrokeRecord]] {
        let heights = problem.map(\.bounds.height).sorted()
        guard heights.count >= 3 else { return [] }
        let typical = heights[heights.count / 2]
        guard typical > 0 else { return [] }
        let ordinary = problem.filter { $0.bounds.height >= typical * 0.75 && $0.bounds.height <= typical * 1.8 }
        let feet = ordinary.map(\.bounds.maxY).sorted()
        guard !feet.isEmpty else { return [] }
        let baseline = feet[feet.count / 2]
        let tall = problem.filter { $0.bounds.height > typical * 2.2 }.map(\.bounds)
        // A plus's or minus's bar is small and above the baseline too, but flat; a raised digit isn't.
        let raised = problem.filter { record in
            record.bounds.height < typical * 0.85 && baseline - record.bounds.maxY > typical * 0.35
                && record.bounds.height >= max(record.bounds.width * 0.5, typical * 0.2)
                && !tall.contains { $0.insetBy(dx: -typical, dy: -typical).intersects(record.bounds) }
        }.sorted { $0.bounds.minX < $1.bounds.minX }
        let small = raised.map(\.bounds.height).sorted()
        let raisedHeight = small.isEmpty ? typical : small[small.count / 2]
        var groups: [[InkGestureStrokeRecord]] = []
        for record in raised {
            if let last = groups.last?.last, record.bounds.minX - last.bounds.maxX < max(typical * 0.5, raisedHeight * 0.9) {
                groups[groups.count - 1].append(record)
            } else {
                groups.append([record])
            }
        }
        return groups
    }

    // Problems written as one run of symbols, where the recognizer reads digits well; not integrals or matrices.
    static let digitChecked: Set<MathReading.Kind> = [.arithmetic, .evaluate, .simplify, .quantity]

    private static func describe(_ counts: [Character: Int]) -> String {
        counts.keys.sorted().map { "\($0)x\(counts[$0] ?? 0)" }.joined(separator: " ")
    }

    // Raised and lowered digits count as digits: the recognizer writes an exponent 2 as "²".
    static func digits(_ text: String) -> [Character: Int] {
        text.reduce(into: [:]) { counts, character in
            if character.isASCII, character.isNumber {
                counts[character, default: 0] += 1
            } else if let plain = Self.raised[character] {
                counts[plain, default: 0] += 1
            }
        }
    }

    private static let raised: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (index, character) in "⁰¹²³⁴⁵⁶⁷⁸⁹".enumerated() { map[character] = Character(String(index)) }
        for (index, character) in "₀₁₂₃₄₅₆₇₈₉".enumerated() { map[character] = Character(String(index)) }
        return map
    }()

    // Letters the recognizer puts where a handwritten digit is ("lon" for "10n", "U" for "0"): each may be any digit.
    static func standIns(in page: String, reading: String = "") -> Int {
        // Function names are letters the writer meant as letters, not digits the recognizer missed.
        var text = page
        for name in ["sqrt", "sin", "cos", "tan", "log", "exp", "ln"] { text = text.replacingOccurrences(of: name, with: "") }
        // So is a word the reading has too: the O's of "pOH of NaOH" don't excuse a zero the reading added.
        for word in Set(page.matches(of: /[A-Za-z]{2,}/).map { String($0.output) }) where reading.contains(word) {
            text = text.replacingOccurrences(of: word, with: "")
        }
        // "°", "?" and "'" are how it writes a raised digit it couldn't read.
        return text.filter { "OoUuDIlZzSsbGBgq|°?'".contains($0) }.count
    }


    // Every digit the recognizer saw is in the reading, and the reading's other digits are no more than its stand-ins.
    static func agree(page: [Character: Int], standIns: Int, reading: [Character: Int]) -> Bool {
        var unexplained = 0
        for (digit, count) in reading { unexplained += max(0, count - page[digit, default: 0]) }
        let missing = page.contains { digit, count in reading[digit, default: 0] < count }
        return !missing && unexplained <= standIns
    }

    // Sums, integrals, limits and derivatives are laid out in two dimensions, where the recognizer's reading of the
    // digits (limits as exponents, a sigma as a letter) says little.
    static func hasCalculus(_ reading: MathReading) -> Bool {
        let text = reading.latex + " " + (reading.expression ?? "")
        return ["\\sum", "\\int", "\\lim", "\\frac{d", "sum(", "int(", "diff(", "prod("].contains { text.contains($0) }
    }

    // A reading with a decimal point between digits where the recognizer saw none: a times dot read as a point.
    static func dottedProduct(page: String, latex: String) -> Bool {
        let decimal = #"\d\.\d"#
        return latex.range(of: decimal, options: .regularExpression) != nil && page.range(of: decimal, options: .regularExpression) == nil
            && page.contains(where: { $0.isNumber })
    }

    private static func read(strokes: [PKStroke], region: MathRegion.Region, reader: Reader, note: Note, recognized: String? = nil) async -> Checked {
        guard let picture = await MathRegion.picture(of: strokes) else {
            solverLog.error("Couldn't draw \(strokes.count) strokes of math as a PNG")
            return (.noAnswer(status: "Couldn't read that", reading: nil), false)
        }
        let request = hint(for: region.request)
        let hint = recognized.map { MathHint.recheck(request, recognized: $0) } ?? request
        return await readAndCheck(picture, hint: hint, region: region, reader: reader, note: note)
    }

    // A small model can misread a symbol and the device then answers that other problem faithfully. A second look at a
    // slightly different rendering has to reach the same answer; a third, at another, settles a second look that failed.
    private static func confirmed(_ lines: [String], strokes: [PKStroke], region: MathRegion.Region, reader: Reader, note: Note) async -> Bool {
        let hint = hint(for: region.request)
        for (attempt, margin, side) in [(2, CGFloat(44), CGFloat(1000)), (3, CGFloat(64), CGFloat(1300))] {
            guard let other = await MathRegion.picture(of: strokes, margin: margin, longestSide: side) else { continue }
            switch await readAndCheck(other, hint: hint, region: region, reader: reader, note: note).result {
            case .answer(let other, _):
                if MathEquivalence.same(lines, other) {
                    solverLog.info("Look \(attempt) agrees: \(other.joined(separator: " | "), privacy: .public)")
                    return true
                }
                solverLog.notice("Two readings disagree: \(lines.joined(separator: " | "), privacy: .public) vs \(other.joined(separator: " | "), privacy: .public)")
                note("math-disagree", ["first": lines.joined(separator: " | "), "second": other.joined(separator: " | ")])
                return false
            case .noAnswer:
                solverLog.info("Look \(attempt) gave no answer\(attempt == 2 ? "; one more look" : "")")
            }
        }
        return false
    }

    static func hint(for request: MathRegion.Region.Request) -> MathHint {
        switch request {
        case .equals: .equals
        case .solveFor: .solveFor(variable: nil)
        case .circled: .circled
        case .question: .question
        case .define: .define
        }
    }

    // The result, and whether the device's own math checked the answer.
    typealias Checked = (result: Result, checked: Bool)

    static func readAndCheck(_ picture: Data, hint: MathHint, region: MathRegion.Region, reader: Reader, note: Note) async -> Checked {
        solverLog.info("Sending a \(picture.count)-byte PNG to the reader as \(String(describing: hint), privacy: .public)")
        note("math-remote", ["bytes": "\(picture.count)", "hint": String(describing: hint)])
        var reading: MathReading
        do {
            reading = try await reader(picture, hint)
        } catch is CancellationError {
            solverLog.debug("Math read cancelled")
            return (.noAnswer(status: nil, reading: nil), false)
        } catch let error as ClaudeMathError {
            solverLog.error("Claude couldn't read the math: \(error.localizedDescription, privacy: .public)")
            note("math-remote", ["error": String(describing: error)])
            return (.noAnswer(status: status(for: error), reading: nil), false)
        } catch let error as GeminiMathError {
            solverLog.error("Gemini couldn't read the math: \(error.localizedDescription, privacy: .public)")
            note("math-remote", ["error": String(describing: error)])
            return (.noAnswer(status: status(for: error), reading: nil), false)
        } catch let error as OllamaMathError {
            solverLog.error("Ollama couldn't read the math: \(error.localizedDescription, privacy: .public)")
            note("math-remote", ["error": String(describing: error)])
            return (.noAnswer(status: status(for: error), reading: nil), false)
        } catch {
            solverLog.error("Math read failed unexpectedly: \(String(reflecting: error), privacy: .public)")
            note("math-remote", ["error": String(reflecting: error)])
            return (.noAnswer(status: "Couldn't read that math", reading: nil), false)
        }
        if reading.kind == .question {
            let display = (reading.answer?.displayLines ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard reading.readable, !display.isEmpty else {
                solverLog.notice("The reader took \(reading.latex, privacy: .public) for a question but gave no answer")
                return (.noAnswer(status: reading.readable ? "No answer to that" : nil, reading: reading), false)
            }
            solverLog.info("Answering the question \(reading.latex, privacy: .public): \(display.joined(separator: " | "), privacy: .public)")
            note("math-remote", ["latex": reading.latex, "answer": display.joined(separator: " | "), "kind": "question"])
            return (.answer(lines: display, reading: reading), true)
        }
        reading = reading.repairingCopiedIntegrand()
        let verdict = MathRegion.conflict(between: reading, and: region).map { MathVerifier.Verdict.rejected(reason: $0) }
            ?? MathVerifier.verify(reading.recomputingOnDevice())
        switch verdict {
        case .verified(let display):
            solverLog.info("Verified \(reading.latex, privacy: .public): \(display.joined(separator: " | "), privacy: .public)")
            note("math-remote", ["latex": reading.latex, "answer": display.joined(separator: " | ")])
            return (.answer(lines: display, reading: reading), true)
        case .unverifiable(let reason) where reading.readable && !(reading.answer?.displayLines.isEmpty ?? true):
            // Asked for on the iPad: any math the AI can answer, not only the kinds the device can check.
            let display = reading.answer?.displayLines ?? []
            // mod, gcd, a list's mean and the like: worked out here from the reading, and that answer is written.
            if reading.kind == .other, let device = MathListFunctions.value(of: plain(reading.latex)),
               let shown = MathFormat.number(device) {
                let agrees = display.count == 1 && (try? MathExpression(display[0]).evaluate()).map { abs($0 - device) <= 1e-9 * max(1, abs(device)) } == true
                solverLog.info("Worked \(reading.latex, privacy: .public) out on the iPad: \(shown, privacy: .public) (the reader said \(display.joined(separator: " | "), privacy: .public))")
                note("math-remote", ["latex": reading.latex, "answer": shown, "reader": display.joined(separator: " | "), "agrees": agrees ? "yes" : "no"])
                let answer = MathReading.Answer(displayLines: [shown], values: [shown], expression: nil, matrix: nil)
                return (.answer(lines: [shown], reading: reading.replacingAnswer(answer)), true)
            }
            solverLog.info("Writing the reader's unchecked answer to \(reading.latex, privacy: .public) (\(reason, privacy: .public)): \(display.joined(separator: " | "), privacy: .public)")
            note("math-remote", ["latex": reading.latex, "answer": display.joined(separator: " | "), "unchecked": reason])
            return (.answer(lines: display, reading: reading), false)
        case .rejected(let reason), .unverifiable(let reason):
            solverLog.notice("Not offering the reader's answer to \(reading.latex, privacy: .public): \(reason, privacy: .public)")
            note("math-remote", ["latex": reading.latex, "unchecked": reason])
            // An unreadable picture is usually an "=" in prose, not a problem.
            return (.noAnswer(status: reading.readable ? "No answer I could check" : nil, reading: reading), false)
        }
    }

    static func status(for error: ClaudeMathError) -> String {
        switch error {
        case .missingKey, .badKey: "Math: API key rejected"
        case .billing: "Math: check Anthropic billing"
        case .network(let code, _) where code == URLError.timedOut.rawValue: "Claude didn't answer in time; try again"
        case .network: "Math needs a connection"
        case .rateLimited, .overloaded, .server: "Claude is busy; try again"
        default: "Couldn't read that math"
        }
    }

    static func status(for error: GeminiMathError) -> String {
        switch error {
        case .missingKey, .badKey: "Math: Gemini key rejected"
        case .rateLimited(let message) where message.localizedCaseInsensitiveContains("per day") || message.contains("PerDay"):
            "Gemini's free limit is used up for today"
        // The free tier allows 15 reads a minute per model; most 429s clear within that minute.
        case .rateLimited: "Gemini's free limit is reached; try again in a minute"
        case .http(let status, _, _) where status >= 500: "Gemini is busy; try again in a moment"
        case .network(let code, _) where code == URLError.timedOut.rawValue: "Gemini didn't answer in time; try again"
        case .network: "Math needs a connection"
        default: "Couldn't read that math"
        }
    }

    static func status(for error: OllamaMathError) -> String {
        switch error {
        case .offline, .network: MathEngine.unreachableHint()
        case .unauthorized: "Ollama token rejected"
        case .modelMissing(let model, _): "Ollama needs \(model)"
        default: "Couldn't read that math"
        }
    }
}
