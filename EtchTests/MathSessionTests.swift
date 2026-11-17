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
        #expect(harness.session.proposal?.label == "Tap for 2x")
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

    @Test func solveLinesDropTheVariableTheWriterAlreadyWrote() {
        #expect(MathRegion.answerLines(["x = 2", "x = -3"], request: .solveFor) == ["2, -3"])
        #expect(MathRegion.answerLines(["no real solution"], request: .solveFor) == ["no real solution"])
        #expect(MathRegion.answerLines(["x = 2"], request: .equals) == ["x = 2"])
        let long = ["x = (-1 + sqrt(17))/4", "x = (-1 - sqrt(17))/4"]
        #expect(MathRegion.answerLines(long, request: .solveFor) == ["(-1 + sqrt(17))/4", "(-1 - sqrt(17))/4"])
    }
}
