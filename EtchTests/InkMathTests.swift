import PencilKit
import Testing
@testable import Etch

struct InkMathParserTests {
    @Test(arguments: [
        ("12+7", "19"), ("12 + 7 =", "19"), ("3x4", "12"), ("3 × 4", "12"), ("10/4", "2.5"),
        ("(2+3)*4", "20"), ("2^10", "1024"), ("7-10", "-3"), ("l2+o5", "17"), ("1/3", "0.3333")
    ])
    func solvesHandwrittenArithmetic(text: String, answer: String) {
        #expect(InkMath.solve(text)?.answer == answer, "\(text)")
    }

    @Test(arguments: ["hello", "12", "", "4/0", "2++", "(3+4", "red"])
    func ignoresWhatIsNotArithmetic(text: String) {
        #expect(InkMath.solve(text) == nil, "\(text)")
    }

    // "1,000 + 1" was read as 1.000 + 1 and offered as 2; "2 1/2 + 1 3/4" as 21/2 + 13/4, 13.75.
    @Test(arguments: [("1,000+1", "1001"), ("12,345 x 2", "24690"), ("2,5+1", "3.5"), ("2 1/2+1 3/4", "4.25"), ("3 1/2 x 2", "7")])
    func aCommaGroupsThousandsOrMarksDecimals(text: String, answer: String) {
        #expect(InkMath.solve(text)?.answer == answer, "\(text)")
    }

    // A Double rounds past 2^53 (the true product ends ...269) and four decimals round 1/30000 to 0: the reader's exact
    // math answers these instead.
    @Test(arguments: ["123456789x987654321", "1/30000"])
    func leavesWhatADoubleWouldWriteWrong(text: String) {
        #expect(InkMath.solve(text) == nil, "\(text)")
    }
}

// The writer's iPad, zoomed in to 3x: a pair of bars 6 page points wide looks 18 wide on screen and is an "=".
struct InkMathEqualsSizeTests {
    private func bar(x: CGFloat, y: CGFloat, width: CGFloat, at time: TimeInterval) -> InkGestureStrokeRecord {
        InkGestureStrokeRecord(points: [CGPoint(x: x, y: y), CGPoint(x: x + width / 2, y: y + 0.3), CGPoint(x: x + width, y: y)],
                               beganAt: time, endedAt: time + 0.1)
    }

    @Test func aSmallEqualsCountsWhenItLooksBigOnScreen() {
        let top = bar(x: 100, y: 100, width: 6.2, at: 0), bottom = bar(x: 100.5, y: 104.7, width: 5.3, at: 0.3)
        #expect(InkMath.isEqualsSign(top, bottom, zoom: 3), "18 screen points wide at 3x")
        #expect(!InkMath.isEqualsSign(top, bottom, zoom: 1), "at 1x it's two specks")
    }

    @Test func zoomedOutTheLimitsDontLoosen() {
        let top = bar(x: 100, y: 100, width: 7, at: 0), bottom = bar(x: 100, y: 106, width: 7, at: 0.3)
        #expect(!InkMath.isEqualsSign(top, bottom, zoom: 0.5))
        let wide = bar(x: 100, y: 100, width: 20, at: 0), under = bar(x: 101, y: 108, width: 19, at: 0.3)
        #expect(InkMath.isEqualsSign(wide, under, zoom: 0.5))
    }

    @Test func dotsAreStillNotAnEqualsZoomedIn() {
        let top = bar(x: 100, y: 100, width: 1.5, at: 0), bottom = bar(x: 100, y: 104, width: 1.5, at: 0.3)
        #expect(!InkMath.isEqualsSign(top, bottom, zoom: 3), "a colon's dots are 4.5 screen points")
    }
}

@MainActor
struct InkMathSessionTests {
    private func waitForProposal(_ harness: GestureHarness) async {
        await harness.askForAnswer()
    }

    @Test func writingAnEquationOffersTheAnswerAndTappingWritesIt() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(10)))
        let written = InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        await waitForProposal(harness)
        guard case .writeAnswer(let answer, let origin, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("no answer offered: \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        #expect(answer == ["19"])
        #expect(harness.drawing.strokes.count == written.count, "the = stays on the page while the answer waits")
        #expect(origin.x > written.renderBounds.maxX)

        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == written.count + InkGestureSynthesizer.handwriting("19", origin: .zero).count)
        let answerWidth = harness.drawing.strokes.last?.path.first?.size.width
        #expect(answerWidth == written.last?.path.first?.size.width, "the answer is written at the width of the =")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == written.count)
    }

    @Test func writingOnLeavesTheEquationAlone() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(10)))
        let written = InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        await waitForProposal(harness)
        harness.pencil(InkGestureSynthesizer.handwriting("19", origin: CGPoint(x: 260, y: 300)))
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == written.count + InkGestureSynthesizer.handwriting("19", origin: .zero).count)
    }

    // Undo during the read used to be followed by the answer to the sum it took apart.
    @Test func undoWhileTheSumIsReadOffersNoAnswer() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "12+7", delay: .milliseconds(150)))
        let written = InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.undo()
        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == written.count - 1)
    }

    @Test func equalsAfterWordsOffersNothing() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "cats", delay: .milliseconds(10)))
        harness.pencil(InkGestureSynthesizer.handwriting("cats=", origin: CGPoint(x: 100, y: 300)))
        // The "=" is marked until its read finds words; a fixed 200 ms could end before a loaded machine read it.
        await waitUntil { harness.session.proposal == nil }
        #expect(harness.session.proposal == nil)
    }
}

@MainActor
struct InkMathRecognitionTests {
    @Test(arguments: [("12+7=", "19"), ("6*4=", "24"), ("9-5=", "4")])
    func realHandwritingReaderSolvesWrittenSums(text: String, answer: String) async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300), style: InkGestureSynthesizer.Style(xHeight: 30)))
        await harness.askForAnswer()
        guard case .writeAnswer(let offered, _, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("\(text) offered nothing")
            return
        }
        #expect(offered == [answer], "\(text)")
    }
}

// Builds the pages the iPad reports came from: arithmetic on lines, and fractions stacked over a bar.
@MainActor
enum MathPage {
    static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // Each line written 10 s after the one above it, so the last "=" is the newest ink.
    static func lines(_ lines: [String], spacing: CGFloat, style: InkGestureSynthesizer.Style) -> [[PKStroke]] {
        lines.enumerated().map { index, line in
            InkGestureSynthesizer.handwriting(
                line,
                origin: CGPoint(x: 100, y: 200 + CGFloat(index) * spacing),
                style: style,
                start: start.addingTimeInterval(TimeInterval(index) * 10)
            )
        }
    }

    struct Fraction {
        let numerator: [PKStroke]
        let bar: PKStroke
        let denominator: [PKStroke]
        let equals: [PKStroke]
        var all: [PKStroke] { numerator + [bar] + denominator + equals }
    }

    // The "=" sits right of the bar, level with it.
    static func fraction(_ top: String, over bottom: String, style: InkGestureSynthesizer.Style = .init(xHeight: 26)) -> Fraction {
        let numerator = InkGestureSynthesizer.handwriting(top, origin: CGPoint(x: 100, y: 300), style: style, start: start)
        let above = numerator.renderBounds
        let barY = above.maxY + 10
        let bar = InkGestureSynthesizer.line(
            from: CGPoint(x: above.minX - 8, y: barY),
            to: CGPoint(x: above.maxX + 8, y: barY),
            start: start.addingTimeInterval(10)
        )
        let width = InkGestureSynthesizer.handwriting(bottom, origin: .zero, style: style).renderBounds.width
        let denominator = InkGestureSynthesizer.handwriting(
            bottom,
            origin: CGPoint(x: above.midX - width / 2, y: barY + 12 + style.xHeight * 1.4),
            style: style,
            start: start.addingTimeInterval(20)
        )
        let equals = InkGestureSynthesizer.handwriting(
            "=",
            origin: CGPoint(x: above.maxX + 24, y: barY + style.xHeight * 0.5),
            style: style,
            start: start.addingTimeInterval(30)
        )
        return Fraction(numerator: numerator, bar: bar, denominator: denominator, equals: equals)
    }

    static func records(_ strokes: [PKStroke]) -> [InkGestureStrokeRecord] {
        strokes.map(InkGestureSession.record(for:))
    }

    static func equalsBounds(_ equals: [PKStroke]) -> CGRect {
        records(equals).reduce(CGRect.null) { $0.union($1.bounds) }
    }
}

// Answers only for the exact strokes it was scripted with, and remembers every set it was asked to read.
actor ScriptedRecognizer: InkGestureTextRecognizing {
    private let script: [Set<UUID>: String]
    private let delay: Duration
    private(set) var asked: [Set<UUID>] = []
    // Reads finished: `asked` counts them as they start, which is before the answer is back.
    private(set) var answered = 0

    init(_ script: [Set<UUID>: String], delay: Duration = .zero) {
        self.script = script
        self.delay = delay
    }

    func recognizedText(drawing: PKDrawing, strokeIDs: Set<UUID>) async -> String? {
        asked.append(strokeIDs)
        if delay > .zero { try? await Task.sleep(for: delay) }
        answered += 1
        return script[strokeIDs]
    }
}

@MainActor
struct InkMathLayoutTests {
    @Test(arguments: [("23x2", 4), ("12+7", 4), ("2400+3960+5000+2800", 19), ("2+3/4", 5), ("2.5*4", 5)])
    func crossingStrokesCountAsOneMark(text: String, marks: Int) {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 26, slant: 0.2))
        #expect(InkMath.markCount(of: MathPage.records(strokes)) == marks, "\(text)")
    }

    // Seed 1 at 0.2 jitter writes the line above big enough that its strokes reach within the old 28 pt band.
    @Test func inkFromTheLineAboveIsLeftOut() {
        let style = InkGestureSynthesizer.Style(xHeight: 28, slant: 0.2, jitter: 0.2, letterSpacing: 0.3, seed: 1)
        let lines = MathPage.lines(["25x6=", "25 x 6 =", "24+2=26", "23 x 2 ="], spacing: 40, style: style)
        let last = lines[3]
        let equals = MathPage.equalsBounds(Array(last.suffix(2)))
        let content = MathPage.records(Array(lines.flatMap { $0 }.dropLast(2)))
        let picked = InkMath.expressionStrokes(leftOf: equals, in: content)
        #expect(Set(picked.map(\.id)) == Set(last.dropLast(2).map(\.id)))
    }

    @Test func stackedFractionIsReadAsTwoParts() throws {
        let fraction = MathPage.fraction("32+41", over: "16")
        let content = MathPage.records(fraction.numerator + [fraction.bar] + fraction.denominator)
        let expression = try #require(InkMath.expression(leftOf: MathPage.equalsBounds(fraction.equals), in: content))
        #expect(expression.bar?.id == fraction.bar.id)
        #expect(Set(expression.numerator.map(\.id)) == Set(fraction.numerator.map(\.id)))
        #expect(Set(expression.denominator.map(\.id)) == Set(fraction.denominator.map(\.id)))
    }

    @Test(arguments: ["12-7=", "100-1=", "9-5="])
    func subtractionIsNotAFraction(text: String) throws {
        let strokes = InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300))
        let content = MathPage.records(Array(strokes.dropLast(2)))
        let expression = try #require(InkMath.expression(leftOf: MathPage.equalsBounds(Array(strokes.suffix(2))), in: content))
        #expect(expression.bar == nil)
        #expect(expression.numerator.count == content.count)
    }
}

@MainActor
struct InkMathSafetyTests {
    private func waitForProposal(_ harness: GestureHarness) async {
        await harness.askForAnswer()
    }

    // An answer the writer could put on the page. The "=" marked "Tap to solve", or failed, is a .writeAnswer with no
    // lines, and confirming it writes nothing: under load the test's tap could land before the read withdrew that
    // mark, and it was counted as an offer of "".
    private func offered(_ harness: GestureHarness) -> String? {
        guard case .writeAnswer(let answer, _, _) = harness.session.proposal?.proposal.kind, !answer.isEmpty else { return nil }
        return answer.joined(separator: "\n")
    }

    // The iPad offered "Tap for 6" for "23 x 2 =": a reading that lost the 2 of 23 still parsed as 3x2.
    @Test func readingThatDropsADigitOffersNothing() async {
        let lines = MathPage.lines(["25x6=", "25 x 6 =", "24+2=26", "23 x 2 ="], spacing: 54, style: .neat)
        let expressionIDs = Set(lines[3].dropLast(2).map(\.id))
        let recognizer = ScriptedRecognizer([expressionIDs: "3x2"])
        let harness = GestureHarness(recognizer: recognizer)
        harness.drawing = PKDrawing(strokes: lines.prefix(3).flatMap { $0 })
        harness.pencil(lines[3])
        await harness.askForAnswerExpectingNone(after: { await recognizer.answered >= 1 })
        #expect(await recognizer.asked == [expressionIDs], "the whole last line is read, and only it")
        #expect(offered(harness) == nil)
    }

    @Test func readingThatAccountsForEveryMarkStillAnswers() async {
        let lines = MathPage.lines(["24+2=26", "23 x 2 ="], spacing: 54, style: .neat)
        let recognizer = ScriptedRecognizer([Set(lines[1].dropLast(2).map(\.id)): "23 x 2"])
        let harness = GestureHarness(recognizer: recognizer)
        harness.drawing = PKDrawing(strokes: lines[0])
        harness.pencil(lines[1])
        await waitForProposal(harness)
        #expect(offered(harness) == "46")
    }

    // PencilKit reads this touching "23" as one "Z" and the 2 as a 7: "ZX7", which used to offer 14.
    @Test func realReaderMisreadOfTouchingDigitsOffersNoWrongAnswer() async throws {
        let style = InkGestureSynthesizer.Style(xHeight: 26, slant: 0.2, jitter: 0.15, letterSpacing: -0.1, seed: 6)
        let lines = MathPage.lines(["25x6=", "25 x 6 =", "24+2=26", "23 x 2 ="], spacing: 54, style: style)
        let harness = GestureHarness()
        harness.drawing = PKDrawing(strokes: lines.prefix(3).flatMap { $0 })
        harness.pencil(lines[3])
        // The "=" is offered, or not, when the pause after it ends; any offer is then taken up to see what it writes.
        await harness.session.mathOfferTask?.value
        await harness.askForAnswer(within: .milliseconds(300))
        let answer = offered(harness)
        #expect(answer == nil || answer == "46", "offered \(answer ?? "nil")")
    }

    @Test(arguments: [("32+41", "16", "4.5625"), ("2400+3960+5000+2800", "600", "23.6")])
    func stackedFractionOffersTheQuotient(top: String, bottom: String, answer: String) async throws {
        let fraction = MathPage.fraction(top, over: bottom)
        let recognizer = ScriptedRecognizer([
            Set(fraction.numerator.map(\.id)): top,
            Set(fraction.denominator.map(\.id)): bottom
        ])
        let harness = GestureHarness(recognizer: recognizer)
        harness.pencil(fraction.all)
        await waitForProposal(harness)
        guard case .writeAnswer(let offered, let origin, let xHeight) = harness.session.proposal?.proposal.kind else {
            Issue.record("no answer offered: \(String(describing: harness.session.proposal?.proposal.kind)), asked \(await recognizer.asked.count) sets")
            return
        }
        #expect(offered == [answer])
        let equals = MathPage.equalsBounds(fraction.equals)
        #expect(origin.x > equals.maxX)
        // Digits stand 1.4 x-heights over the baseline; centered on the "=" they straddle it.
        #expect(abs((origin.y - xHeight * 0.7) - equals.midY) < 4, "answer centered on the =")
        #expect(abs(xHeight - 26) < 6, "answer the size of the writing, not of the whole fraction")

        let before = harness.drawing.strokes.count
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == before + InkGestureSynthesizer.handwriting(answer, origin: .zero).count)
    }

    @Test func fractionWithAMisreadPartOffersNothing() async {
        let fraction = MathPage.fraction("32+41", over: "16")
        let recognizer = ScriptedRecognizer([
            Set(fraction.numerator.map(\.id)): "2+41",
            Set(fraction.denominator.map(\.id)): "16"
        ])
        let harness = GestureHarness(recognizer: recognizer)
        harness.pencil(fraction.all)
        await harness.askForAnswerExpectingNone(after: { await recognizer.answered >= 2 })
        #expect(await recognizer.asked.count == 2, "numerator and denominator are read separately")
        #expect(offered(harness) == nil)
    }

    // The timing a loaded machine gave (full run on 7122ded): the "=" tapped and solved while the misread fraction was
    // still being read. The read's rejection must still leave nothing to write, however late it lands.
    @Test func aTapDuringTheReadOfAMisreadFractionWritesNothing() async {
        let fraction = MathPage.fraction("32+41", over: "16")
        let recognizer = ScriptedRecognizer([
            Set(fraction.numerator.map(\.id)): "2+41",
            Set(fraction.denominator.map(\.id)): "16"
        ], delay: .milliseconds(150))
        let harness = GestureHarness(recognizer: recognizer)
        harness.pencil(fraction.all)
        await waitUntil { await !recognizer.asked.isEmpty }
        #expect(await recognizer.answered == 0, "the read is still out")
        #expect(harness.session.proposal?.mathStage == .offered)
        let before = harness.drawing.strokes.count
        await harness.solveOfferedEquals()
        #expect(harness.session.proposal?.mathStage == .working)
        await waitUntil { harness.session.proposal?.mathStage != .working }
        #expect(await recognizer.answered == 2)
        #expect(offered(harness) == nil, "stage \(String(describing: harness.session.proposal?.mathStage))")
        await harness.session.confirmProposal()
        #expect(harness.drawing.strokes.count == before, "nothing written")
    }

    // The synthesized 4 reads as a 9 ("32+41" comes back "32+97"), so this 73 is written as 23+50.
    @Test func realHandwritingReaderSolvesAStackedFraction() async {
        let fraction = MathPage.fraction("23+50", over: "16", style: .init(xHeight: 30))
        let harness = GestureHarness()
        harness.pencil(fraction.all)
        await harness.askForAnswer()
        #expect(offered(harness) == "4.5625")
    }
}

// The writer's own (3×4÷1)/2 from their iPad: the recognizer read the top line as "3x4:1", every character there, and
// the device still turned it away for having fewer characters than marks.
@MainActor
struct InkMathWriterFractionTests {
    @Test func theWritersDivisionSignIsOneMark() throws {
        let records = try Fixture.strokes("ipad-attempt-24").map(InkGestureSession.record(for:))
        let equals = Array(records.suffix(2)).reduce(CGRect.null) { $0.union($1.bounds) }
        let expression = try #require(InkMath.fraction(leftOf: equals, in: Array(records.dropLast(2))))
        #expect(InkMath.markCount(of: expression.numerator) == 5, "3, x, 4, ÷, 1")
        #expect(InkMath.markCount(of: expression.denominator) == 1)
    }
}
