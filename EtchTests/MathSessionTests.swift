import PencilKit
import Synchronization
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
        prefetch: Bool = false,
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
        harness.session.environment.prefetchesMath = { prefetch }
        return harness
    }

    // A loaded machine (UI tests running alongside) once took past 4 s to show a failure.
    private static let patience: Duration = .seconds(8)

    private func stage(_ harness: GestureHarness) -> MathStage? { harness.session.proposal?.mathStage }

    private func readyLines(_ harness: GestureHarness) -> [String]? {
        guard let current = harness.session.proposal, current.mathStage == .ready,
              case .writeAnswer(let lines, _, _) = current.proposal.kind else { return nil }
        return lines
    }

    private func failure(_ harness: GestureHarness) -> String? {
        if case .failed(let reason) = stage(harness) { return reason }
        return nil
    }

    // Waits for the "=" to be offered, then taps it and "Tap to solve" to ask for the answer.
    private func ask(_ harness: GestureHarness) async {
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await harness.solveOfferedEquals()
    }

    @Test func anEqualsIsOfferedThenAskedThenPreviewedThenWritten() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)

        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        #expect(harness.session.proposal?.label == "Tap to solve")
        try await Task.sleep(for: .milliseconds(150))
        #expect(await calls.hints.isEmpty, "nothing is sent before the writer asks")
        #expect(harness.session.proposal?.showsMathAsk == false, "the = is marked, nothing pops up")

        await harness.tapProposal()
        #expect(harness.session.proposal?.showsMathAsk == true, "tapping the = shows Tap to solve")
        #expect(stage(harness) == .offered)
        await harness.session.confirmProposal()
        #expect(stage(harness) == .working)
        #expect(harness.session.proposal?.label == "Working it out…")
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == written.count, "a tap while it's being worked out writes nothing")

        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["2x"])
        #expect(harness.session.proposal?.label == "Read d/dx x^2 · tap to write", "the label names the problem as read")
        #expect(harness.session.proposal?.ghost.isEmpty == false, "the answer shows faintly before it's ink")
        #expect(harness.drawing.strokes.count == written.count, "previewing writes nothing")
        #expect(await calls.hints == [.equals])
        let picture = try #require(await calls.pictures.first)
        #expect(Array(picture.prefix(4)) == [0x89, 0x50, 0x4E, 0x47], "sent as a PNG")

        let ghost = try #require(harness.session.proposal?.ghost)
        await harness.tapProposal()
        let answer = Array(harness.drawing.strokes.dropFirst(written.count))
        #expect(!answer.isEmpty, "the second tap writes the answer")
        let answerBounds = PKDrawing(strokes: answer).bounds
        #expect(answerBounds.minX > written.renderBounds.maxX, "written right of the =")
        let ghostBounds = ghost.flatMap { $0 }.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        #expect(abs(answerBounds.midX - ghostBounds.midX) < 6 && abs(answerBounds.midY - ghostBounds.midY) < 6,
                "the ink lands where the preview was")
    }

    // From the iPad (2026-11-30): "get rid of = popping that up. Only show it if I click = immediately".
    @Test func aWrittenEqualsShowsNothingUntilItIsTapped() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil(timeout: Self.patience) { harness.session.hasMathOutcome }
        try await Task.sleep(for: .milliseconds(300))
        let offered = try #require(harness.session.proposal)
        #expect(offered.mathStage == .offered && !offered.showsMathAsk, "read and waiting, with no chips: \(String(describing: offered.mathStage))")
        #expect(!offered.outline.isEmpty, "the = keeps its mark, so it reads as one to tap")

        await harness.tapProposal()
        #expect(harness.session.proposal?.showsMathAsk == true)
        #expect(stage(harness) == .offered, "the tap shows the chips; it doesn't solve")
        await harness.tapProposal()
        #expect(readyLines(harness) == ["2x"], "a second tap on the = solves, as Tap to solve does")
    }

    // The chips show on the tap itself, not after a read: a reader that waits to be asked is still idle then.
    @Test func tappingTheEqualsShowsItsChipsBeforeAnyRead() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await harness.tapProposal()
        #expect(harness.session.proposal?.showsMathAsk == true)
        #expect(await calls.hints.isEmpty, "shown without asking the reader")

        await harness.session.confirmProposal(explains: true)
        #expect(stage(harness) == .working, "steps asks for the answer")
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["2x"])
    }

    // A tap on the "=" before the pause ends doesn't wait out the pause or any read.
    @Test func aTapDuringThePauseShowsTheChipsAtOnce() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.session.remoteMathPause = .seconds(30)
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil, "still in the pause")
        let bars = written.suffix(2).reduce(CGRect.null) { $0.union($1.renderBounds) }
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: bars.midX, y: bars.midY))
        let offered = try #require(harness.session.proposal, "the tap offers it at once")
        #expect(offered.mathStage == .offered && offered.showsMathAsk)
        await waitUntil(timeout: Self.patience) { harness.session.hasMathOutcome }
        #expect(await calls.hints.count == 1, "the read begun at the = carries on under the chips")
        await harness.session.confirmProposal()
        #expect(readyLines(harness) == ["2x"])
    }

    // On the phone the tap is also a dot of ink, and the dot can commit before the tap is handled.
    @Test func aPhoneTapOnTheEqualsLeavesNoDotWhicheverComesFirst() async throws {
        for dotFirst in [true, false] {
            let calls = Calls()
            let harness = harness(recognized: "ab", calls: calls) { _ in
                Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
            }
            harness.session.fingerIsPen = true
            harness.session.remoteMathPause = .seconds(30)
            let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
            harness.pencil(written)
            harness.session.flushDeferred()
            #expect(harness.session.proposal == nil, "still in the pause")
            let bars = written.suffix(2).reduce(CGRect.null) { $0.union($1.renderBounds) }
            let point = CGPoint(x: bars.midX, y: bars.midY)
            if dotFirst { harness.pencil([InkGestureSynthesizer.tap(at: point)]) }
            await harness.session.fingerTap(pageID: harness.pageID, point: point)
            if !dotFirst { harness.pencil([InkGestureSynthesizer.tap(at: point)]) }
            #expect(harness.drawing.strokes.count == written.count, "dot first: \(dotFirst)")
            let offered = try #require(harness.session.proposal, "the tap offers it (dot first: \(dotFirst))")
            #expect(offered.mathStage == .offered && offered.showsMathAsk, "dot first: \(dotFirst)")
        }
    }

    // Found in review: the offer leaves the "=" on the page, so erasing it looked like the offer hiding it, and the
    // bars came straight back.
    @Test func erasingTheOfferedEqualsKeepsItErased() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .arithmetic, variable: nil, expression: "12+7", display: ["19"], values: ["19"])
        }
        let problem = InkGestureSynthesizer.handwriting("12+7", origin: CGPoint(x: 100, y: 300))
        let equals = InkGestureSynthesizer.handwriting("=", origin: CGPoint(x: problem.renderBounds.maxX + 12, y: 300))
        harness.pencil(problem + equals)
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        #expect(stage(harness) == .offered)

        harness.tools.tool = .eraser
        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: problem)
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing)
        #expect(harness.drawing.strokes.count == problem.count, "the erased bars stay erased")
        #expect(harness.session.persistableDrawing(for: harness.pageID, shown: harness.drawing).strokes.count == problem.count,
                "and aren't saved back either")
    }

    // Found in review: rereads and second looks each wait on the reader, with nothing bounding the whole; a stuck
    // local model kept "Working it out…" up for minutes.
    @Test func aSolveThatOutlastsItsDeadlineSaysSo() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        // A reader that never answers.
        harness.session.environment.mathReader = { { _, _ in try await Task.sleep(for: .seconds(60)); throw CancellationError() } }
        harness.session.mathSolveDeadline = .milliseconds(300)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { failure(harness) != nil }
        #expect(failure(harness) == "That took too long to work out")
    }

    // Found in review: an "=" written near the sheet's right edge got its answer placed past the edge.
    @Test func anAnswerThatWouldPassTheEdgeGoesUnderTheProblem() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .indefiniteIntegral, expression: "x^2", display: ["x^3/3 + C"], answerExpression: "x^3/3")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        let page = CGRect(x: 0, y: 0, width: written.renderBounds.maxX + 30, height: 2048)
        harness.session.environment.pageBounds = { _ in page }
        harness.pencil(written)
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        await harness.tapProposal()
        let answer = PKDrawing(strokes: Array(harness.drawing.strokes.dropFirst(written.count))).bounds
        #expect(!answer.isNull)
        #expect(answer.maxX <= page.maxX, "on the sheet: \(answer) in \(page)")
        #expect(answer.minY > written.renderBounds.maxY - 4, "under the problem")
    }

    @Test func theWritersOwnOllamaIsReadAheadSoTheTapShowsTheAnswerAtOnce() async {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await waitUntil(timeout: Self.patience) { harness.session.hasMathOutcome }
        #expect(stage(harness) == .offered, "read ahead, but not shown until asked")
        await harness.solveOfferedEquals()
        #expect(readyLines(harness) == ["2x"], "no wait after the tap")
    }

    // The read starts when the "=" is finished, not after the pause before it's offered, and the answer already read
    // carries over to the offer.
    @Test func aReadAheadStartsAtTheEqualsNotAfterThePause() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.session.remoteMathPause = .milliseconds(400)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        try await Task.sleep(for: .milliseconds(150))
        #expect(await calls.hints.count == 1, "the picture went out during the pause")
        #expect(harness.session.proposal == nil, "but nothing is offered yet")
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await waitUntil(timeout: Self.patience) { harness.session.hasMathOutcome }
        await harness.solveOfferedEquals()
        #expect(readyLines(harness) == ["2x"])
        #expect(await calls.hints.count == 1, "the early read is the one used, not repeated")
    }

    @Test func writingOnAfterTheEqualsDropsTheEarlyRead() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.session.remoteMathPause = .milliseconds(300)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        try await Task.sleep(for: .milliseconds(30))
        harness.pencil(InkGestureSynthesizer.handwriting("7", origin: CGPoint(x: 220, y: 300)))
        try await Task.sleep(for: .milliseconds(500))
        #expect(harness.session.proposal == nil, "no offer for an = the writer wrote past")
        #expect(harness.session.mathJob == nil, "and its read is dropped")
    }

    // An "=" whose offer went away (or was never caught) is asked about by circling the problem. Asked on the iPad
    // (2026-11-23): the circle alone never runs it, so the problem can still be dragged; "Tap to solve" waits on it.
    @Test func circlingAProblemWithAnEqualsWaitsToBeAsked() async throws {
        let calls = Calls()
        let harness = harness(recognized: "x=", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        harness.session.dismissProposal(reason: "the writer tapped away")
        #expect(harness.session.proposal == nil)

        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.selectionAsk == .solve)
        guard case .selection = harness.session.proposal?.proposal.kind else {
            Issue.record("expected a selection, got \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
        #expect(harness.session.pendingSelection != nil, "a finger can take it and drag it")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await calls.hints.isEmpty, "nothing is asked until the tap")

        harness.session.askSelection()
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["2x"])
        #expect(await calls.hints == [.equals], "asked about the =, as written")
        #expect(harness.drawing.strokes.count == written.count, "the loop leaves the page")
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count > written.count, "a tap writes the answer")
    }

    @Test func aCircledProblemCanBeDraggedWithoutSolvingIt() async throws {
        let calls = Calls()
        let harness = harness(recognized: "x=", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        harness.session.dismissProposal(reason: "the writer tapped away")
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()

        harness.session.grabPendingSelection()
        #expect(harness.session.adoptGrabbedSelection(draggedBy: 40))
        harness.session.moveSelection(by: CGPoint(x: 0, y: 120), finished: true)
        let moved = PKDrawing(strokes: harness.drawing.strokes).bounds
        #expect(abs(moved.minY - (written.renderBounds.minY + 120)) < 6, "dragged down the page")
        #expect(harness.drawing.strokes.count == written.count, "moved whole, loop gone")
        #expect(stage(harness) == nil, "dragging it asked nothing")
        #expect(await calls.hints.isEmpty)
        #expect(harness.session.selectionAsk == .solve, "still offered where it landed")
    }

    // Asked for on the iPad: circle any math, "3x^2 = x + 3" too, and Solve from the selection's bar. No "=" after it.
    @Test func solvingASelectedEquationWritesTheAnswerBesideIt() async throws {
        let calls = Calls()
        let harness = harness(recognized: "2x+1=7", calls: calls) { _ in
            MathReading(readable: true, kind: .solve, latex: "2x + 1 = 7", variable: "x", expression: nil,
                        equation: MathReading.Equation(left: "2x + 1", right: "7"), lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                        answer: MathReading.Answer(displayLines: ["x = 3"], values: ["3"], expression: nil, matrix: nil))
        }
        let written = InkGestureSynthesizer.handwriting("2x+1", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.adoptPendingSelection())
        let selected = try #require(harness.session.selection)

        harness.session.solveSelection()
        #expect(harness.session.selection == nil, "the selection gives way to the answer")
        #expect(stage(harness) == .working, "worked out at once, no second tap to ask")
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["x = 3"])
        #expect(await calls.hints == [.circled])

        await harness.tapProposal()
        let answer = Array(harness.drawing.strokes.dropFirst(written.count))
        #expect(!answer.isEmpty, "a tap writes it")
        #expect(PKDrawing(strokes: answer).bounds.minX > selected.bounds.maxX, "right of what was circled")
    }

    @Test func solveWithNoReaderSaysHowToSetOneUp() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ab", delay: .milliseconds(5)))
        var status: [String] = []
        harness.session.environment.showStatus = { status.append($0) }
        let written = InkGestureSynthesizer.handwriting("x2", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        harness.session.adoptPendingSelection()
        harness.session.solveSelection()
        #expect(status == ["Set up math in Settings to solve this"])
        #expect(harness.session.selection != nil, "the selection stays")
    }

    // On the iPad, Solve sent a circled "3+2" to Gemini, which was down; the iPad adds it itself now, at once.
    @Test func aCircledSumIsSolvedOnTheIPad() async throws {
        let calls = Calls()
        let harness = harness(recognized: "3+2", calls: calls) { _ in throw GeminiMathError.http(status: 503, code: "UNAVAILABLE", message: "busy") }
        let written = InkGestureSynthesizer.handwriting("3+2", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.selectionLooksLikeMath)
        #expect(harness.session.adoptPendingSelection())
        harness.session.solveSelection()
        #expect(readyLines(harness) == ["5"], "ready with no wait")
        #expect(await calls.hints.isEmpty, "nothing sent to the reader")
    }

    // Seen in a UI test: Explain on a sum the iPad worked out threw its answer away to ask a reader for steps.
    @Test func explainingACircledSumKeepsTheIPadsAnswer() async throws {
        let calls = Calls()
        let harness = harness(recognized: "3+2", calls: calls) { _ in throw GeminiMathError.http(status: 503, code: "UNAVAILABLE", message: "busy") }
        let written = InkGestureSynthesizer.handwriting("3+2", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.selectionAsk == .solve)
        harness.session.askSelection(explains: true)
        #expect(readyLines(harness) == ["5"], "ready with no wait")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await calls.hints.isEmpty, "a sum has no steps to ask for")
    }

    // "23 x 2" read as "3x2" has a character fewer than the marks written: 6 isn't offered, the reader is asked.
    @Test func aCircledSumMissingAMarkIsntWorkedOutOnTheIPad() async throws {
        let calls = Calls()
        let harness = harness(recognized: "3x2", calls: calls) { _ in throw GeminiMathError.http(status: 503, code: "UNAVAILABLE", message: "busy") }
        let written = InkGestureSynthesizer.handwriting("23x2", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.adoptPendingSelection())
        harness.session.solveSelection()
        #expect(readyLines(harness) != ["6"])
        for _ in 0..<200 where await calls.hints.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(await calls.hints == [.circled], "sent to the reader instead")
        await waitUntil(timeout: Self.patience) { stage(harness) != .working }
        #expect(readyLines(harness) == ["6 ?"], "the reader failed; the page's own sum is offered, marked")
    }

    @Test func tappingTheFaintAnswerWritesIt() async throws {
        let calls = Calls()
        let harness = harness(recognized: "1234+56789", calls: calls) { _ in throw GeminiMathError.http(status: 503, code: "UNAVAILABLE", message: "busy") }
        let written = InkGestureSynthesizer.handwriting("1234+56789", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(harness.session.adoptPendingSelection())
        harness.session.solveSelection()
        #expect(readyLines(harness) == ["58023"])
        let proposal = try #require(harness.session.proposal)
        let answer = proposal.ghost.joined().reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        try #require(!answer.isNull)
        let tap = CGPoint(x: answer.maxX, y: answer.midY)
        #expect(!proposal.proposal.bounds.insetBy(dx: -24, dy: -24).contains(tap), "the tap is on the answer, past the problem")
        await harness.session.fingerTap(pageID: harness.pageID, point: tap)
        #expect(harness.drawing.strokes.count > written.count, "written, not dismissed")
    }

    @Test func wordsDontOfferSolve() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ni", delay: .milliseconds(5)))
        let written = InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: written.renderBounds)])
        await harness.waitForRecognition()
        #expect(!harness.session.selectionLooksLikeMath, "the iPad read \"hi\" as \"ni\"")
    }

    @Test(arguments: [("3+2", "5"), ("12 x 7 =", "84"), ("10 ÷ 4", "2.5"), ("(2+3)*4", "20")])
    func sumsTheIPadDoesItself(text: String, answer: String) {
        #expect(InkGestureSession.deviceArithmetic(text)?.answer == answer)
    }

    @Test(arguments: ["3x+2=4", "2x", "3+", "x+1", "3 mph tokph", "hi", "∫x dx"])
    func notSumsForTheIPad(text: String) {
        #expect(InkGestureSession.deviceArithmetic(text) == nil, "\(text)")
    }

    @Test(arguments: [("hi", false), ("ni", false), ("3+4", true), ("x²", true), ("3x+2=4", true), ("∫x dx", true), ("notes", false)])
    func whatLooksLikeMath(text: String, math: Bool) {
        #expect(InkGestureSession.looksLikeMath(text) == math)
    }

    // Gemini read the writer's "13+2" as "(3+2" and gave up; the device's recognizer read it right.
    @Test func aSumTheReaderCantReadIsWorkedOutFromThePageMarkedUnsure() async throws {
        let strokes = InkGestureSynthesizer.handwriting("13+2=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let unreadable = MathReading(readable: false, kind: .arithmetic, latex: "(3+2", variable: nil, expression: nil, equation: nil,
                                     lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in unreadable }, secondLook: false,
                                            transcribe: { _ in "13+2" })
        guard case .answer(let lines, _) = result else { Issue.record("expected the page's sum: \(result)"); return }
        #expect(lines == ["15 ?"])

        let words = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in unreadable }, secondLook: false,
                                           transcribe: { _ in "hello" })
        guard case .noAnswer = words else { Issue.record("words aren't worked out: \(words)"); return }
    }

    // Gemini read the writer's "13+2" as "3+2", again on the reread; the recognizer's "13+2" is the sum written.
    @Test func aSumMissingADigitThePageHasUsesThePagesSum() async throws {
        let strokes = InkGestureSynthesizer.handwriting("13+2=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let short = MathReading(readable: true, kind: .arithmetic, latex: "3+2", variable: nil, expression: "3+2", equation: nil, lower: nil,
                                upper: nil, matrixOperation: nil, matrices: nil,
                                answer: MathReading.Answer(displayLines: ["5"], values: ["5"], expression: nil, matrix: nil))
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in short }, secondLook: false,
                                            transcribe: { _ in "13+2" })
        guard case .answer(let lines, _) = result else { Issue.record("\(result)"); return }
        #expect(lines == ["15 ?"])
    }

    @Test func theRecognizersSumIsUsedOnlyWhenItsSignsMatch() {
        #expect(MathSolver.operators(in: "13+2") == MathSolver.operators(in: "3+2"))
        #expect(MathSolver.operators(in: "3x2") == MathSolver.operators(in: "3 \\times 2"))
        #expect(MathSolver.operators(in: "61 2+1") != MathSolver.operators(in: "6/2+1"), "a slash read as a 1")
        #expect(MathSolver.operators(in: "12:4") == MathSolver.operators(in: "12 \\div 4"))
    }

    @Test func aCircledRequestAsksToSolveOrEvaluate() {
        let text = ClaudeMathPrompt.request(for: .circled)
        #expect(text.contains("solve it for its unknown") && text.contains("as if an \"=\" followed it"))
        #expect(MathRegion.answerLines(["x = 1", "x = -2/3"], request: .circled) == ["x = 1", "x = -2/3"], "named as the reader wrote them")
    }

    @Test func circlingAnAnsweredProblemSelectsIt() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        let written = InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300))
        harness.pencil(written)
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        harness.session.dismissProposal(reason: "the writer tapped away")
        let answer = InkGestureSynthesizer.handwriting("2x", origin: CGPoint(x: written.renderBounds.maxX + 12, y: 300))
        harness.pencil(answer)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.loop(around: (written + answer).renderBounds)])
        await harness.waitForRecognition()
        guard case .selection = harness.session.proposal?.proposal.kind else {
            Issue.record("expected a selection, got \(String(describing: harness.session.proposal?.proposal.kind))")
            return
        }
    }

    private actor Queue {
        var readings: [MathReading]
        init(_ readings: [MathReading]) { self.readings = readings }
        func next() -> MathReading { readings.count > 1 ? readings.removeFirst() : readings[0] }
    }

    private func secondLookHarness(_ readings: [MathReading], calls: Calls) -> GestureHarness {
        let queue = Queue(readings)
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ab", delay: .milliseconds(5)))
        harness.session.environment.mathReader = {
            { picture, hint in
                await calls.record(picture, hint)
                return await queue.next()
            }
        }
        harness.session.environment.mathSecondLook = { true }
        return harness
    }

    private static let integral = reading(kind: .indefiniteIntegral, expression: "2x", display: ["x^2 + C"], answerExpression: "x^2")
    private static let misread = reading(kind: .indefiniteIntegral, expression: "2", display: ["2x + C"], answerExpression: "2x")
    private static let unreadable = reading(kind: .other, display: [], readable: false)

    @Test func twoReadingsThatAgreeAreOffered() async {
        let calls = Calls()
        let harness = secondLookHarness([Self.integral, Self.integral], calls: calls)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["x^2 + C"])
        let pictures = await calls.pictures
        #expect(pictures.count == 2)
        #expect(pictures.count == 2 && pictures[0] != pictures[1], "the second look is a different rendering")
    }

    // Asked for on the iPad: readings that disagree still write the first one, marked unsure, instead of nothing.
    @Test func twoReadingsThatDisagreeAreWrittenMarkedUnsure() async {
        let calls = Calls()
        let harness = secondLookHarness([Self.integral, Self.misread], calls: calls)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["x^2 + C ?"])
    }

    @Test func aSecondLookThatFailsIsSettledByAThird() async {
        let calls = Calls()
        let harness = secondLookHarness([Self.integral, Self.unreadable, Self.integral], calls: calls)
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["x^2 + C"])
        #expect(await calls.pictures.count == 3)
    }

    // The model reads 1/1000000 as 1/1600000 twice; the device's own recognizer sees six zeros, so the answer is
    // written with a "?" after it (asked for on the iPad: marked, not withheld).
    @Test func theDevicesRecognizerMarksDigitsTheModelMisread() async throws {
        let strokes = InkGestureSynthesizer.handwriting("1/1000000=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let misread = Self.reading(kind: .arithmetic, display: ["1/1600000"], values: ["1/1600000"])
        let reading = MathReading(readable: true, kind: .arithmetic, latex: "\\frac{1}{1600000}", variable: nil, expression: "1/1600000",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: misread.answer)
        let vetoed = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: true,
                                            transcribe: { _ in "1/1000000" })
        guard case .answer(let lines, _) = vetoed else {
            Issue.record("a misread the recognizer contradicts should still be written, marked")
            return
        }
        #expect(lines.last?.hasSuffix(" ?") == true, "marked unsure: \(lines)")
        let agreed = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: true,
                                            transcribe: { _ in "1/1600000" })
        guard case .answer(let agreedLines, _) = agreed else {
            Issue.record("digits that agree should pass")
            return
        }
        #expect(agreedLines.allSatisfy { !$0.hasSuffix("?") }, "agreeing digits aren't marked")
        let unread = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: true,
                                            transcribe: { _ in nil })
        guard case .answer = unread else {
            Issue.record("no transcription means no veto")
            return
        }
    }

    // The writer's (3×4÷1)/2: the model read only the top line and answered 12. The recognizer saw the 2 under the bar,
    // so the picture is read once more with its text, and that reading's 6 is written.
    @Test func aReadingThatLostDigitsIsReadAgainWithThePagesText() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3x4/2=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let page = "3x4:1 / 2"
        let topOnly = MathReading(readable: true, kind: .arithmetic, latex: "3\\times 4\\div 1", variable: nil, expression: "3*4/1",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: Self.reading(kind: .arithmetic, display: ["12"], values: ["12"]).answer)
        let whole = MathReading(readable: true, kind: .arithmetic, latex: "\\frac{3\\times 4\\div 1}{2}", variable: nil, expression: "(3*4/1)/2",
                                equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                answer: Self.reading(kind: .arithmetic, display: ["6"], values: ["6"]).answer)
        let fixed = await MathSolver.solve(strokes: strokes, region: region, reader: { _, hint in
            if case .recheck(.equals, let recognized) = hint, recognized == page { return whole }
            return topOnly
        }, secondLook: true, transcribe: { _ in page })
        guard case .answer(let lines, _) = fixed else { Issue.record("the reread's answer should be written"); return }
        #expect(lines == ["6"])

        let stillShort = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in topOnly }, secondLook: true,
                                                transcribe: { _ in page })
        guard case .answer(let shortLines, _) = stillShort else { Issue.record("a reread that loses the 2 again is still written, marked"); return }
        #expect(shortLines == ["12 ?"])
    }

    actor Events {
        var order: [String] = []
        func add(_ event: String) { order.append(event) }
    }

    // The page's recognizer reads once, while the model does, not after it.
    @Test func theRecognizerReadsOnceWhileTheModelReads() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3x4=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let events = Events()
        let reading = MathReading(readable: true, kind: .arithmetic, latex: "3\\times 4", variable: nil, expression: "3*4",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: Self.reading(kind: .arithmetic, display: ["12"], values: ["12"]).answer)
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in
            await events.add("read started")
            try await Task.sleep(for: .milliseconds(300))
            await events.add("read finished")
            return reading
        }, secondLook: false, transcribe: { _ in
            await events.add("recognized")
            return "3x4"
        })
        guard case .answer(let lines, _) = result else { Issue.record("3×4 should be answered"); return }
        #expect(lines == ["12"])
        let order = await events.order
        #expect(order.filter { $0 == "recognized" }.count == 1)
        let recognized = try #require(order.firstIndex(of: "recognized")), finished = try #require(order.firstIndex(of: "read finished"))
        #expect(recognized < finished, "the recognizer waited for the model: \(order)")
    }

    // The MathWriting set's 3/4·100: the recognizer saw 140 and, given its text, the model wrote 140 too. A digit the
    // two read differently isn't a dropped one, so there's no reread and the first reading is written, marked.
    @Test func aDigitReadDifferentlyIsNotReadAgain() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3/4x100=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        func reading(_ latex: String, _ expression: String, _ answer: String) -> MathReading {
            MathReading(readable: true, kind: .arithmetic, latex: latex, variable: nil, expression: expression, equation: nil, lower: nil,
                        upper: nil, matrixOperation: nil, matrices: nil, answer: Self.reading(kind: .arithmetic, display: [answer], values: [answer]).answer)
        }
        let right = reading("\\frac{3}{4}\\cdot 100", "3/4*100", "75")
        let copied = reading("\\frac{3}{4}\\cdot 140", "3/4*140", "105")
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, hint in
            if case .recheck = hint { return copied }
            return right
        }, secondLook: false, transcribe: { _ in "3/4⋅140" })
        guard case .answer(let lines, _) = result else { Issue.record("the first reading is written, marked"); return }
        #expect(lines == ["75 ?"])
        #expect(MathSolver.onlyDropped(page: "3x4:1 / 2", reading: "3\\times 4\\div 1"))
        #expect(!MathSolver.onlyDropped(page: "3/4⋅140", reading: "\\frac{3}{4}\\cdot 100"))
        #expect(!MathSolver.onlyDropped(page: "3+3", reading: "3+3"))
    }

    // From the live run: Gemini read "√(x + 3) = 5" with the bar over x + 3 as sqrt(x) + 3 = 5 and offered 4.
    @Test func aRootReadNarrowerThanItsBarIsMarked() async throws {
        let strokes = MathAnswerWriter.strokes(lines: ["√(x + 3) = 5"], origin: CGPoint(x: 100, y: 300), xHeight: 20,
                                               ink: PKInk(.pen, color: .black), width: 3)
        let records = strokes.map(InkGestureSession.record(for:))
        #expect(records.contains { MathSolver.rootBar($0) != nil }, "the root sign's bar is found")
        let problem = Array(records.dropLast(3))
        let misread = MathReading(readable: true, kind: .solve, latex: "\\sqrt{x} + 3 = 5", variable: "x", expression: nil,
                                  equation: MathReading.Equation(left: "sqrt(x) + 3", right: "5"), lower: nil, upper: nil,
                                  matrixOperation: nil, matrices: nil, answer: nil)
        #expect(MathSolver.rootVeto(problem: problem, reading: misread) != nil)
        let right = MathReading(readable: true, kind: .solve, latex: "\\sqrt{x + 3} = 5", variable: "x", expression: nil,
                                equation: MathReading.Equation(left: "sqrt(x + 3)", right: "5"), lower: nil, upper: nil,
                                matrixOperation: nil, matrices: nil, answer: nil)
        #expect(MathSolver.rootVeto(problem: problem, reading: right) == nil)
        #expect(MathSolver.rootArguments("2*sqrt(x+(1))+cbrt(8)") == ["x+(1)", "8"])
    }

    @Test func aRootMisreadIsReadAgainWithItsBarPointedOut() async throws {
        let strokes = MathAnswerWriter.strokes(lines: ["√(9 + 7) ="], origin: CGPoint(x: 100, y: 300), xHeight: 20,
                                               ink: PKInk(.pen, color: .black), width: 3)
        let region = try #require(EqualsFixture.region(of: strokes))
        let misread = MathReading(readable: true, kind: .evaluate, latex: "sqrt(9) + 7", variable: nil, expression: "sqrt(9) + 7", equation: nil,
                                  lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                  answer: MathReading.Answer(displayLines: ["10"], values: ["10"], expression: nil, matrix: nil))
        let right = MathReading(readable: true, kind: .evaluate, latex: "sqrt(9 + 7)", variable: nil, expression: "sqrt(9 + 7)", equation: nil,
                                lower: nil, upper: nil, matrixOperation: nil, matrices: nil,
                                answer: MathReading.Answer(displayLines: ["4"], values: ["4"], expression: nil, matrix: nil))
        let calls = Calls()
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { picture, hint in
            await calls.record(picture, hint)
            if case .recheck(_, let told) = hint, told.contains("bar") { return right }
            return misread
        }, secondLook: false)
        guard case .answer(let lines, _) = result else { Issue.record("no answer"); return }
        #expect(lines == ["4"], "the second reading, whose root covers the bar")
        #expect(await calls.hints.count == 2)
    }

    @Test func aRecheckAsksWithTheRecognizersText() {
        let request = ClaudeMathPrompt.request(for: .recheck(.equals, recognized: "3x4:1 / 2"))
        #expect(request.hasPrefix(ClaudeMathPrompt.request(for: .equals)))
        #expect(request.contains("3x4:1 / 2"))
        #expect(MathHint.recheck(.solveFor(variable: "x"), recognized: "2x=4").base == .solveFor(variable: "x"))
    }

    // The device works 3^50 out to Double's 16 digits, enough to show 123 is wrong: it isn't written. It was, once the
    // device's own 24-digit answer turned out to be uncheckable; now the device's six figures are written instead.
    @Test func anAnswerTheDevicesMathContradictsIsNotWritten() async throws {
        let strokes = InkGestureSynthesizer.handwriting("3^50=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let wrong = Self.reading(kind: .arithmetic, display: ["123"], values: ["123"])
        let reading = MathReading(readable: true, kind: .arithmetic, latex: "3^{50}", variable: nil, expression: "3^50",
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: wrong.answer)
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: false)
        guard case .answer(let lines, _) = result else { Issue.record("no answer"); return }
        #expect(lines == ["7.17898×10^23"], "the device's value, not the reader's 123")
    }

    // Asked for on the iPad: math the device can't check (here a proof-style "other" reading) is still answered, with
    // a "?": only the reader vouches for it ("3 mph to kph" with units the device doesn't know was written as certain).
    @Test func anAnswerTheDeviceCantCheckIsWrittenMarked() async throws {
        let strokes = InkGestureSynthesizer.handwriting("2+2=", origin: CGPoint(x: 100, y: 300), style: .init(xHeight: 20))
        let region = try #require(EqualsFixture.region(of: strokes))
        let other = Self.reading(kind: .other, display: ["a pretty answer"], values: [])
        let reading = MathReading(readable: true, kind: .other, latex: "2+2", variable: nil, expression: nil,
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: other.answer)
        let result = await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in reading }, secondLook: false,
                                            transcribe: { _ in "2+2" })
        guard case .answer(let lines, _) = result else {
            Issue.record("an unchecked answer should be written")
            return
        }
        #expect(lines == ["a pretty answer ?"])
    }

    @Test func aDecimalPointTheRecognizerDidntSeeIsATimesDot() {
        #expect(MathSolver.dottedProduct(page: "8·9+(5-6-8)", latex: "8.9 + (5 - 6 - 8)"))
        #expect(MathSolver.dottedProduct(page: "8 9+(5-6-8)", latex: "8.9+(5-6-8)"))
        #expect(!MathSolver.dottedProduct(page: "3.5x4", latex: "3.5 \\times 4"))
        #expect(MathSolver.digits("\\frac{3}{4}+x^{2}") == ["3": 1, "4": 1, "2": 1])
        #expect(MathSolver.digits("(7/2)³") == ["7": 1, "2": 1, "3": 1], "raised digits count")
        // "lon" for "10n": two stand-ins cover the 1 and 0 the reading has.
        #expect(MathSolver.agree(page: MathSolver.digits("lon+24"), standIns: MathSolver.standIns(in: "lon+24"), reading: MathSolver.digits("10n+24")))
        #expect(MathSolver.agree(page: MathSolver.digits("1/10U"), standIns: MathSolver.standIns(in: "1/10U"), reading: MathSolver.digits("1/100")))
        #expect(!MathSolver.agree(page: MathSolver.digits("1/1000000"), standIns: 0, reading: MathSolver.digits("1/1600000")), "a 6 the page doesn't have")
        #expect(!MathSolver.agree(page: MathSolver.digits("10/5"), standIns: 0, reading: MathSolver.digits("16/5")))
    }

    @Test func aTimesDotIsntADecimalPoint() {
        func record(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> InkGestureStrokeRecord {
            InkGestureSession.record(for: InkGestureSynthesizer.polyline([CGPoint(x: x, y: y), CGPoint(x: x + w, y: y + h)]))
        }
        func reading(_ latex: String) -> MathReading {
            MathReading(readable: true, kind: .arithmetic, latex: latex, variable: nil, expression: latex, equation: nil,
                        lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        }
        // A 3, a dot halfway up, a 6: digits 30 tall standing on y = 330.
        let product = [record(100, 300, 18, 30), record(126, 313, 3, 3), record(136, 300, 18, 30)]
        #expect(MathSolver.dotVeto(problem: product, reading: reading("3.6")) != nil)
        #expect(MathSolver.dotVeto(problem: product, reading: reading("3 \\cdot 6")) == nil)
        // The same dot on the baseline is a decimal point.
        let decimal = [record(100, 300, 18, 30), record(126, 327, 3, 3), record(136, 300, 18, 30)]
        #expect(MathSolver.dotVeto(problem: decimal, reading: reading("3.6")) == nil)
    }

    @Test func inTwoDimensionsEveryDigitTheRecognizerSawMustBeRead() {
        let misread = MathReading(readable: true, kind: .evaluate, latex: "\\sum_{n=1}^{3} n^2+10n+2", variable: "n", expression: nil,
                                  equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        #expect(MathSolver.missingDigits(page: "En=1^j n²+lon+24", reading: misread) != nil, "the 4 of 24 isn't in the reading")
        let right = MathReading(readable: true, kind: .evaluate, latex: "\\sum_{n=1}^{5} n^2+10n+24", variable: "n", expression: nil,
                                equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        #expect(MathSolver.missingDigits(page: "En=1^j n²+lon+24", reading: right) == nil)
    }

    @Test func recognizerSwapsAskForASecondLookAndRealMisreadsAreRefused() {
        func reading(_ latex: String, kind: MathReading.Kind = .arithmetic) -> MathReading {
            MathReading(readable: true, kind: kind, latex: latex, variable: nil, expression: latex, equation: nil,
                        lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        }
        #expect(MathSolver.judgeDigits(page: "23-91", reading: reading("23 - 41"), linear: true) == .doubt("digits"), "the recognizer often reads a 4 as a 9")
        #expect(MathSolver.judgeDigits(page: "14°", reading: reading("14^2"), linear: true) == .pass, "° stands in for a raised digit")
        #expect(MathSolver.judgeDigits(page: "(12V)1(4 ohm)", reading: reading("(12 V)/(4 ohm)", kind: .quantity), linear: true) == .doubt("digits"))
        #expect(MathSolver.judgeDigits(page: "1/1000000", reading: reading("1/1600000"), linear: true) == .veto("digits"), "a 0 isn't a 6")
        #expect(MathSolver.judgeDigits(page: "3√3+√2", reading: reading("3\\sqrt{3}+5\\sqrt{2}"), linear: true) == .veto("digits"), "a 5 from nowhere")
        // Seen on real handwriting: raised digits the recognizer dropped, a sigma read as a 9, a times dot as a period.
        #expect(MathSolver.judgeDigits(page: "P°+23+3+4}", reading: reading("1^3+2^3+3^3+4^3"), linear: true) == .doubt("digits"))
        #expect(MathSolver.judgeDigits(page: "9_n=5⁹ n(n+2)", reading: reading("\\sum_{n=5}^{9} n(n+2)", kind: .evaluate), linear: false) == .doubt("digits missing"))
        #expect(MathSolver.judgeDigits(page: "23.3.5", reading: reading("2^3 \\cdot 3 \\cdot 5"), linear: true, raisedDots: true) == .doubt("decimal point lost"))
        // Seen on the iPad: the plus read as a 4. The model must read it the same way twice; it isn't refused outright.
        #expect(MathSolver.judgeDigits(page: "343", reading: reading("3+3"), linear: true) == .doubt("digits"))
        #expect(MathSolver.judgeDigits(page: "3+43", reading: reading("3+3"), linear: true) == .veto("digits"), "a plus on the page leaves no 4 to excuse")
        #expect(MathSolver.judgeDigits(page: "3443", reading: reading("3+3"), linear: true) == .veto("digits"), "one plus excuses one 4")
        #expect(MathSolver.judgeDigits(page: "23.3.5", reading: reading("2^3 \\cdot 3 \\cdot 5"), linear: true) == .veto("decimal point lost"), "a dot on the baseline is a decimal point")
        #expect(MathSolver.judgeDigits(page: "2^5", reading: reading("2^3"), linear: true) == .veto("digits"), "exponents excuse missing digits, not different ones")
        #expect(MathSolver.exponentDigits(in: "1^3+2^{10}") == ["3": 1, "1": 1, "0": 1])
        #expect(MathSolver.exponentDigits(in: "\\sum_{n=1}^{3} n^2") == ["2": 1], "the 3 is a bound, not an exponent")
        #expect(MathSolver.judgeDigits(page: "x2", reading: reading("x^{2}+5"), linear: true) == .veto("digits"), "a 5 isn't an exponent")
        // Read on the benchmark as 1 to 3 of n^2+10n+2, for 1 to 5 of n^2+10n+24: the lost 4 and the bound both count.
        #expect(MathSolver.judgeDigits(page: "En=1^j n²+lon+24", reading: reading("\\sum_{n=1}^{3} n^2+10n+2", kind: .evaluate), linear: false) == .veto("digits missing"))
    }

    @Test func answersThatOnlyLookAlikeDisagree() {
        #expect(!MathEquivalence.same(["[1 2]", "[3 4]"], ["[3 4]", "[1 2]"]), "matrix rows are ordered")
        #expect(!MathEquivalence.same(["sqrt(x^2)"], ["x"]), "they differ for negative x")
        #expect(!MathEquivalence.same(["ln|x|"], ["ln(x)"]), "one is undefined where the other isn't")
        #expect(!MathEquivalence.same(["ln(3)/2 ≈ 0.5"], ["ln(3)/2 ≈ 0.9"]), "the decimal has to agree too")
        #expect(MathEquivalence.same(["2, y = (1, 3)"], ["2, y = (1, 3)"]))
        #expect(!MathEquivalence.same(["2, y = (1, 3)"], ["2, y = (1, 4)"]))
    }

    // A solution with both an exact form and a decimal compared its "x = ..." as one expression, which never parses,
    // so two looks that agreed were marked unsure.
    @Test func solutionsWithExactAndDecimalFormsCompareBoth() {
        #expect(MathEquivalence.same(["x = ln(3)/2 ≈ 0.5493"], ["x = 0.5ln(3) ≈ 0.5493"]))
        #expect(MathEquivalence.same(["x = -sqrt(2) ≈ -1.414", "x = sqrt(2) ≈ 1.414"], ["x = sqrt(2) ≈ 1.414", "x = -sqrt(2) ≈ -1.414"]))
        #expect(!MathEquivalence.same(["x = ln(3)/2 ≈ 0.5493"], ["x = ln(4)/2 ≈ 0.5493"]))
        #expect(!MathEquivalence.same(["x = ln(3)/2 ≈ 0.5493"], ["y = ln(3)/2 ≈ 0.5493"]))
    }

    // Small answers were compared to within 1e-6 of each other, so a look that misread an exponent agreed.
    @Test func smallAnswersAgreeOnlyToTheirOwnSize() {
        #expect(!MathEquivalence.same(["3.978e-19"], ["3.978e-20"]))
        #expect(!MathEquivalence.same(["0"], ["0.0000001"]))
        #expect(MathEquivalence.same(["0.000000300000"], ["3e-7"]))
        #expect(MathEquivalence.same(["0"], ["0"]))
    }

    @Test func theAnswerAfterXEqualsIsForTheLetterWritten() {
        #expect(MathRegion.answerLines(["y = 1", "x = 3"], request: .solveFor, written: "x") == ["3, y = 1"], "the written letter's value comes first")
        #expect(MathRegion.answerLines(["y = 3"], request: .solveFor, written: "x") == nil, "an answer for y doesn't continue \"x =\"")
        #expect(MathRegion.answerLines(["X = 4"], request: .solveFor, written: "x") == ["4"])
        #expect(MathRegion.answerLines(["no real solution"], request: .solveFor, written: "x") == ["no real solution"])
    }

    @Test func theDigitCheckReadsEveryFieldTheDeviceComputesFrom() {
        func reading(latex: String, expression: String) -> MathReading {
            MathReading(readable: true, kind: .arithmetic, latex: latex, variable: nil, expression: expression, equation: nil,
                        lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        }
        #expect(MathSolver.digitVeto(page: "12+35", reading: reading(latex: "12+35", expression: "12+36")) != nil, "the expression the device computes has a 6")
        #expect(MathSolver.digitVeto(page: "2.5×4", reading: reading(latex: "25 \\times 4", expression: "25*4")) != nil, "a decimal point was lost")
        #expect(MathSolver.digitVeto(page: "12+35", reading: reading(latex: "12+35", expression: "12+35")) == nil)
        #expect(MathSolver.standIns(in: "ln(20)+sin(3)") == 0, "letters in function names stand in for no digit")
        #expect(MathSolver.standIns(in: "pOH of 0.0001 M NaOH", reading: "pOH\\ of\\ 0.00001\\ M\\ NaOH") == 0)
        // The live catalog offered 5 for this: the reading added a zero and the words' O's excused it.
        let pOH = MathReading(readable: true, kind: .quantity, latex: "pOH\\ of\\ 0.00001\\ M\\ NaOH", variable: nil,
                              expression: "pOH(0.00001)", equation: nil, lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        #expect(MathSolver.judgeDigits(page: "pOH of 0.0001 M NaOH", reading: pOH, linear: true) == .veto("decimal number"))
        #expect(MathSolver.judgeDigits(page: "pOH of 0.0001 M Na0H", reading: pOH, linear: true) == .veto("decimal number"), "the 0 in Na0H balanced the added zero")
    }

    // "5+2²=": the flat reader keeps one row and drops the raised 2, so it would answer 7. The crop sees the 2.
    @Test func aSumWithARaisedMarkIsntAnsweredAsFlatText() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "5+2", delay: .milliseconds(5)))
        let style = InkGestureSynthesizer.Style(xHeight: 26)
        let row = InkGestureSynthesizer.handwriting("5+2", origin: CGPoint(x: 100, y: 300), style: style)
        let exponent = InkGestureSynthesizer.handwriting("2", origin: CGPoint(x: 168, y: 268), style: .init(xHeight: 12))
        harness.pencil(row + exponent)
        harness.pencil(InkGestureSynthesizer.handwriting("=", origin: CGPoint(x: 200, y: 300), style: style, start: Date().addingTimeInterval(60)))
        await harness.askForAnswer(within: .seconds(1))
        #expect(readyLines(harness) == nil, "7 would answer a different problem")
    }

    @Test func equivalentAnswersAgree() {
        #expect(MathEquivalence.same(["x^3/3 + C"], ["(1/3)x^3"]))
        #expect(MathEquivalence.same(["-3, 3"], ["3, -3"]))
        #expect(MathEquivalence.same(["3, y = 1"], ["3, y = 1"]))
        #expect(MathEquivalence.same(["[7 5]", "[10 10]"], ["[7 5]", "[10 10]"]))
        #expect(MathEquivalence.same(["ln(3)/2 ≈ 0.5493"], ["0.549306"]))
        #expect(!MathEquivalence.same(["99/2"], ["55"]))
        #expect(!MathEquivalence.same(["[1]", "[2]", "[3]"], ["[1 4]", "[2 5]", "[3 6]"]))
    }

    @Test func aWrongAnswerIsNeverOffered() async {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            Self.reading(kind: .derivative, expression: "x^2", display: ["3x"], answerExpression: "3*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { failure(harness) != nil }
        #expect(failure(harness) == "No answer I could check")
        #expect(readyLines(harness) == nil)
        await waitUntil(timeout: Self.patience) { harness.session.proposal == nil }
        #expect(harness.session.proposal == nil, "the failure steps back on its own")
    }

    @Test func proseBeforeAnEqualsReadAheadIsWithdrawnQuietly() async {
        let calls = Calls()
        let harness = harness(recognized: "cats", calls: calls, prefetch: true) { _ in
            Self.reading(kind: .other, display: [], readable: false)
        }
        harness.pencil(InkGestureSynthesizer.handwriting("cats=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await waitUntil(timeout: Self.patience) { harness.session.proposal == nil }
        #expect(await calls.hints.count == 1)
        #expect(harness.session.proposal == nil)
    }

    // Reported on the iPad: with Ollama out of reach, "Tap to solve" flashed and vanished before it could be tapped.
    @Test func aFailedReadAheadKeepsTheOfferAndTheTapTriesAgain() async {
        let calls = Calls()
        let attempts = Mutex(0)
        let harness = harness(recognized: "ab", calls: calls, prefetch: true) { _ in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt == 1 { throw OllamaMathError.offline("connection refused") }
            return Self.reading(kind: .derivative, expression: "x^2", display: ["2x"], answerExpression: "2*x")
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await waitUntil(timeout: Self.patience) { stage(harness) == .offered }
        await waitUntil(timeout: Self.patience) { attempts.withLock { $0 } >= 1 }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(stage(harness) == .offered, "still offered after the read ahead failed")
        await harness.solveOfferedEquals()
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil || failure(harness) != nil }
        #expect(readyLines(harness) == ["2x"], "the tap read it again and got through")
        #expect(attempts.withLock { $0 } == 2)
    }

    @Test func aRejectedKeySaysSo() async {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in
            throw ClaudeMathError.badKey(.init(status: 401, type: "authentication_error", message: "invalid x-api-key", requestID: nil))
        }
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { failure(harness) != nil }
        #expect(failure(harness) == "Math: API key rejected")
    }

    @Test func withoutAKeyNothingIsOffered() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ab", delay: .milliseconds(5)))
        harness.session.remoteMathPause = .zero
        harness.pencil(InkGestureSynthesizer.handwriting("x2=", origin: CGPoint(x: 100, y: 300)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal == nil)
    }

    @Test func writingOnAfterTheEqualsOffersNothing() async throws {
        let calls = Calls()
        let harness = harness(recognized: "ab", calls: calls) { _ in Self.reading(kind: .other, display: [], readable: false) }
        harness.session.remoteMathPause = .milliseconds(200)
        let style = InkGestureSynthesizer.Style(xHeight: 26)
        harness.pencil(InkGestureSynthesizer.handwriting("2x+3=7", origin: CGPoint(x: 100, y: 300), style: style))
        try await Task.sleep(for: .milliseconds(400))
        #expect(harness.session.proposal == nil, "the 7 came before the pause, so the = was never offered")
    }

    @Test func sumsStayOnTheDevice() async {
        let calls = Calls()
        let harness = harness(recognized: "12+7", calls: calls) { _ in
            Self.reading(kind: .arithmetic, display: ["20"], values: ["20"])
        }
        harness.pencil(InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300)))
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["19"])
        #expect(harness.session.proposal?.label == "Tap to write")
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
        await ask(harness)
        await waitUntil(timeout: Self.patience) { readyLines(harness) != nil }
        #expect(readyLines(harness) == ["2"], "the writer already wrote \"x =\"")
        #expect(await calls.hints.last == .solveFor(variable: nil))
    }

    @Test func labelsNameTheProblemAsReadAndStayShort() {
        #expect(InkGestureSession.answerLabel(["7a^2 + C"], problem: "∫ 14a da") == "Read ∫ 14a da · tap to write")
        #expect(InkGestureSession.answerLabel(["19"], problem: nil) == "Tap to write")
        let long = InkGestureSession.answerLabel(["x^5/5 + C"], problem: "∫ x^4 + x^3 + x^2 + x + 1 + 2 dx")
        #expect(long.hasPrefix("Read ∫ x^4 + x^3 + x^2") && long.hasSuffix("… · tap to write") && long.count <= 50, "\(long)")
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
        let harness = harness(recognized: "ab", calls: calls) { _ in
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
        await ask(harness)
        await waitUntil(timeout: Self.patience) { failure(harness) != nil }
        #expect(await calls.hints.count == 1)
        #expect(failure(harness) == "No answer I could check")
    }


    @Test func solveLinesDropTheVariableTheWriterAlreadyWrote() {
        #expect(MathRegion.answerLines(["x = 2", "x = -3"], request: .solveFor) == ["2, -3"])
        #expect(MathRegion.answerLines(["no real solution"], request: .solveFor) == ["no real solution"])
        #expect(MathRegion.answerLines(["x = 3", "y = 1"], request: .solveFor) == ["3, y = 1"], "a system keeps the names after the first")
        #expect(MathRegion.answerLines(["x = 2"], request: .equals) == ["x = 2"])
        let long = ["x = (-1 + sqrt(17))/4", "x = (-1 - sqrt(17))/4"]
        #expect(MathRegion.answerLines(long, request: .solveFor) == ["(-1 + sqrt(17))/4", "(-1 - sqrt(17))/4"])
    }

    @Test func sigmasAndPartialsReadAsDigitsAskForASecondLook() {
        func reading(_ latex: String, kind: MathReading.Kind) -> MathReading {
            MathReading(readable: true, kind: kind, latex: latex, variable: nil, expression: latex, equation: nil,
                        lower: nil, upper: nil, matrixOperation: nil, matrices: nil, answer: nil)
        }
        #expect(MathSolver.judgeDigits(page: "9_n=1^10 n", reading: reading("\\sum_{n=1}^{10} n", kind: .evaluate), linear: false) == .doubt("digits missing"))
        #expect(MathSolver.judgeDigits(page: "2/2y(x²y³)", reading: reading("\\frac{\\partial}{\\partial y}(x^2 y^3)", kind: .derivative), linear: false) == .doubt("digits missing"))
        #expect(MathSolver.judgeDigits(page: "Σ_i=1^10 9i", reading: reading("\\sum_{i=1}^{10} i", kind: .evaluate), linear: false) == .veto("digits missing"),
                "the page drew its sigma, so the 9 is a coefficient the reading lost")
        #expect(MathSolver.judgeDigits(page: "9_n=1^10 5n", reading: reading("\\sum_{n=1}^{10} n", kind: .evaluate), linear: false) == .veto("digits missing"), "a 5 the reading lost")
    }

}

// Found in review: the read ran as its own task, so dismissing the "=" left it running and spending the reader's quota.
@MainActor
struct MathSolverCancellationTests {
    actor Seen {
        var cancelled = false
        func mark() { cancelled = true }
    }

    @Test func cancellingASolveCancelsTheRead() async throws {
        let seen = Seen()
        let strokes = InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: 300))
        let records = strokes.map(InkGestureSession.record(for:))
        let region = MathRegion.Region(request: .equals, strokes: records, problem: records)
        let solving = Task {
            await MathSolver.solve(strokes: strokes, region: region, reader: { _, _ in
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    await seen.mark()
                    throw error
                }
                throw CancellationError()
            }, secondLook: false, transcribe: { _ in
                try? await Task.sleep(for: .seconds(30))
                return nil
            })
        }
        try await Task.sleep(for: .milliseconds(200))
        let started = ContinuousClock.now
        solving.cancel()
        _ = await solving.value
        #expect(ContinuousClock.now - started < .seconds(5), "the solve ends when cancelled")
        #expect(await seen.cancelled, "and so does the read")
    }
}

