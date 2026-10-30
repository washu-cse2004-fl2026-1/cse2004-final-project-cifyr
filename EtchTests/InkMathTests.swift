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
}

@MainActor
struct InkMathSessionTests {
    private func waitForProposal(_ harness: GestureHarness) async {
        for _ in 0..<80 where harness.session.proposal == nil {
            try? await Task.sleep(for: .milliseconds(25))
        }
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
        #expect(answer == "19")
        #expect(harness.drawing.strokes.count == written.count, "the = stays on the page while the answer waits")
        #expect(origin.x > InkGestureSynthesizer.bounds(of: written).maxX)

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

    @Test func equalsAfterWordsOffersNothing() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "cats", delay: .milliseconds(10)))
        harness.pencil(InkGestureSynthesizer.handwriting("cats=", origin: CGPoint(x: 100, y: 300)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.session.proposal == nil)
    }
}

@MainActor
struct InkMathRecognitionTests {
    @Test(arguments: [("12+7=", "19"), ("6*4=", "24"), ("9-5=", "4")])
    func realHandwritingReaderSolvesWrittenSums(text: String, answer: String) async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: 100, y: 300), style: InkGestureSynthesizer.Style(xHeight: 30)))
        for _ in 0..<160 where harness.session.proposal == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard case .writeAnswer(let offered, _, _) = harness.session.proposal?.proposal.kind else {
            Issue.record("\(text) offered nothing")
            return
        }
        #expect(offered == answer, "\(text)")
    }
}
