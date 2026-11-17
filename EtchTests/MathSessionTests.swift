import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import Etch

// The "=" path when the device can't do the math: the picture goes to a stubbed reader, and only verified answers are
// offered.
@MainActor
struct MathSessionTests {
    private actor Calls {
        var hints: [MathHint] = []
        var pictures: [Data] = []
        func record(_ picture: Data, _ hint: MathHint) {
            pictures.append(picture)
            hints.append(hint)
        }
    }

    private nonisolated static func reading(
        kind: MathReading.Kind,
        variable: String? = "x",
        expression: String? = nil,
        equation: MathReading.Equation? = nil,
        display: [String],
        values: [String] = [],
        answerExpression: String? = nil,
        readable: Bool = true
    ) -> MathReading {
        MathReading(
            readable: readable, kind: kind, latex: "test", variable: variable, expression: expression,
            equation: equation, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
            answer: MathReading.Answer(displayLines: display, values: values, expression: answerExpression, matrix: nil)
        )
    }

    private func harness(
        recognized: String,
        calls: Calls,
        statuses: StatusLog? = nil,
        answer: @escaping @Sendable (MathHint) throws -> MathReading
    ) -> GestureHarness {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: recognized, delay: .milliseconds(5)))
        harness.session.remoteMathPause = .zero
        harness.session.environment.mathReader = {
            { picture, hint in
                await calls.record(picture, hint)
                try await Task.sleep(for: .milliseconds(60))
                return try answer(hint)
            }
        }
        if let statuses { harness.session.environment.showStatus = { statuses.messages.append($0) } }
        return harness
    }

    final class StatusLog { var messages: [String] = [] }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func offeredLines(_ harness: GestureHarness) -> [String]? {
        guard let current = harness.session.proposal, !current.isReading,
              case .writeAnswer(let lines, _, _) = current.proposal.kind else { return nil }
        return lines
    }

    @Test func aDerivativeIsReadVerifiedAndWritten() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)

        await waitUntil { harness.session.proposal?.isReading == true }
        #expect(harness.session.proposal?.label == "Working it out…")
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == written.count, "a tap while it's being worked out writes nothing")

        await waitUntil { offeredLines(harness) != nil }
        #expect(offeredLines(harness) == ["2x"])
        #expect(harness.session.proposal?.label == "Read d/dx x^2 · tap for 2x", "the label names the problem as read")
        #expect(await calls.hints == [.equals])
        let picture = try #require(await calls.pictures.first)
        #expect(Array(picture.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "sent as a PNG")

        await harness.tapProposal()
        #expect(harness.drawing.strokes.count > written.count, "the answer is written on the page")
        let answerBounds = PKDrawing(strokes: Array(harness.drawing.strokes.dropFirst(written.count))).bounds
        #expect(answerBounds.minX > InkGestureSynthesizer.bounds(of: written).maxX, "written right of the =")
    }

    @Test func aWrongAnswerIsNeverOffered() async {
        let calls = Calls()
        let statuses = StatusLog()
        let harness = harness(recognized: "ab", calls: calls, statuses: statuses) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["3x"], answerExpression: "3*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil { harness.session.proposal?.isReading == true }
        await waitUntil { harness.session.proposal == nil }
        #expect(harness.session.proposal == nil)
        #expect(statuses.messages == ["No answer I could check"])
    }

    @Test func proseBeforeAnEqualsStepsBackQuietly() async {
        let calls = Calls()
        let statuses = StatusLog()
        let harness = harness(recognized: "cats", calls: calls, statuses: statuses) { _ in
            Self.reading(kind: .other, display: [], readable: false)
        }
        harness.pencil(InkGestureSynthesizer.handwriting("cats=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil { harness.session.proposal?.isReading == true }
        await waitUntil { harness.session.proposal == nil }
        #expect(await calls.hints.count == 1)
        #expect(statuses.messages.isEmpty)
    }

    @Test func aRejectedKeySaysSo() async {
        let calls = Calls()
        let statuses = StatusLog()
        let harness = harness(recognized: "ab", calls: calls, statuses: statuses) { _ in
            throw ClaudeMathError.badKey(.init(status: 401, type: "authentication_error", message: "invalid x-api-key", requestID: nil))
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil { !statuses.messages.isEmpty }
        #expect(statuses.messages == ["Math: API key rejected"])
        #expect(harness.session.proposal == nil)
    }

    @Test func withoutAKeyNothingIsSent() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ab", delay: .milliseconds(5)))
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal == nil)
    }

    @Test func sumsStayOnTheDevice() async {
        let calls = Calls()
        let harness = harness(recognized: "12+7", calls: calls) { _ in
            Self.reading(kind: .arithmetic, display: ["20"], values: ["20"])
        }
        harness.pencil(InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil { offeredLines(harness) != nil }
        #expect(offeredLines(harness) == ["19"])
        #expect(await calls.hints.isEmpty)
    }

    @Test func xEqualsUnderAnEquationSolvesIt() async {
        let calls = Calls()
        let harness = harness(recognized: "x", calls: calls) { hint in
            guard case .solveFor = hint else { return Self.reading(kind: .other, display: [], readable: false) }
            return Self.reading(kind: .solve, equation: .init(left: "2*x+3", right: "7"), display: ["x = 2"], values: ["2"])
        }
        let style = InkGestureSynthesizer.Style(xHeight: 26)
        harness.pencil(InkGestureSynthesizer.handwriting("2x+3=7", origin: CGPoint(x: 100, y: 300), style: style))
        // Synthesized strokes are stamped seconds ahead; the request line must come after the equation's.
        harness.pencil(InkGestureSynthesizer.handwriting("x=", origin: CGPoint(x: 100, y: 360), style: style, start: Date().addingTimeInterval(60)))
        await waitUntil { offeredLines(harness) != nil }
        #expect(offeredLines(harness) == ["2"], "the writer already wrote \"x =\"")
        #expect(await calls.hints.last == .solveFor(variable: nil))
    }

    @Test func labelsNameTheProblemAsReadAndStayShort() {
        #expect(InkGestureSession.answerLabel(["7a^2 + C"], problem: "∫ 14a da") == "Read ∫ 14a da · tap for 7a^2 + C")
        #expect(InkGestureSession.answerLabel(["19"], problem: nil) == "Tap for 19")
        let long = InkGestureSession.answerLabel(["x^5/5 + x^4/4 + x^3/3 + x^2/2 + x + C"], problem: "∫ x^4 + x^3 + x^2 + x + 1 dx")
        #expect(long == "Read ∫ x^4 + x^3 + x^2 + x… · tap for x^5/5 + x^4/4 + x^3/3 + x^…")
    }

    @Test func plainProblemsReadLikeTheWriting() {
        func reading(_ kind: MathReading.Kind, expression: String? = "x^2", lower: String? = nil, upper: String? = nil,
                     equation: MathReading.Equation? = nil) -> MathReading {
            MathReading(readable: true, kind: kind, latex: "", variable: "x", expression: expression, equation: equation,
                        lower: lower, upper: upper, matrixOperation: nil, matrices: nil, answer: nil)
        }
        #expect(reading(.definiteIntegral, lower: "0", upper: "1").plainProblem == "∫(0→1) x^2 dx")
        #expect(reading(.indefiniteIntegral).plainProblem == "∫ x^2 dx")
        #expect(reading(.derivative).plainProblem == "d/dx x^2")
        #expect(reading(.solve, expression: nil, equation: .init(left: "2x + 3", right: "7")).plainProblem == "2x + 3 = 7")
        #expect(reading(.definiteIntegral).plainProblem == nil, "no limits, nothing to name")
    }

    // The writer's limits are on the page; a reader that calls it indefinite is answering a different problem.
    @Test func anIntegralReadWithoutItsWrittenLimitsIsNotOffered() async {
        let calls = Calls()
        let statuses = StatusLog()
        let harness = harness(recognized: "ab", calls: calls, statuses: statuses) { _ in
            Self.reading(kind: .indefiniteIntegral, expression: "14*a", display: ["7a^2 + C"], answerExpression: "7*a^2")
        }
        let style = InkGestureSynthesizer.Style(xHeight: 26)
        let integrand = InkGestureSynthesizer.handwriting("x+1", origin: CGPoint(x: 180, y: 300), style: style)
        let sign = InkGestureSynthesizer.polyline([
            CGPoint(x: 166, y: 252), CGPoint(x: 160, y: 250), CGPoint(x: 155, y: 270),
            CGPoint(x: 150, y: 320), CGPoint(x: 145, y: 336), CGPoint(x: 138, y: 334)
        ])
        let upper = InkGestureSynthesizer.handwriting("1", origin: CGPoint(x: 168, y: 240), style: .init(xHeight: 12))
        let lower = InkGestureSynthesizer.handwriting("0", origin: CGPoint(x: 128, y: 356), style: .init(xHeight: 12))
        let later = Date().addingTimeInterval(60)
        harness.pencil(integrand + [sign] + upper + lower)
        harness.pencil(InkGestureSynthesizer.handwriting("=", origin: CGPoint(x: 250, y: 300), style: style, start: later))
        await waitUntil { harness.session.proposal?.isReading == true }
        await waitUntil { harness.session.proposal == nil }
        #expect(await calls.hints.count == 1)
        #expect(statuses.messages == ["No answer I could check"])
    }

    @Test func solveLinesDropTheVariableTheWriterAlreadyWrote() {
        #expect(MathRegion.answerLines(["x = 2", "x = -3"], request: .solveFor) == ["2, -3"])
        #expect(MathRegion.answerLines(["no real solution"], request: .solveFor) == ["no real solution"])
        #expect(MathRegion.answerLines(["x = 3", "y = 1"], request: .solveFor) == ["3, y = 1"], "a system keeps the names after the first")
        #expect(MathRegion.answerLines(["x = 2"], request: .equals) == ["x = 2"])
        let long = ["x = (-1 + sqrt(17))/4", "x = (-1 - sqrt(17))/4"]
        #expect(MathRegion.answerLines(long, request: .solveFor) == ["(-1 + sqrt(17))/4", "(-1 - sqrt(17))/4"])
    }
}
