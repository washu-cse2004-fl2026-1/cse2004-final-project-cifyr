import PencilKit
import Testing
@testable import Etch

struct InkShapeRecognizerTests {
    private func wobble(_ points: [CGPoint], amount: CGFloat = 3) -> [CGPoint] {
        var dense: [CGPoint] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = max(1, Int(a.distance(to: b) / 3))
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                let jitter = sin(CGFloat(dense.count) * 0.7) * amount
                dense.append(CGPoint(x: a.x + (b.x - a.x) * t + jitter, y: a.y + (b.y - a.y) * t - jitter))
            }
        }
        return dense + [points.last!]
    }

    @Test func roughSquareBecomesAnAxisAlignedRectangle() throws {
        let points = wobble([
            CGPoint(x: 102, y: 98), CGPoint(x: 205, y: 104), CGPoint(x: 199, y: 202), CGPoint(x: 96, y: 196), CGPoint(x: 104, y: 106)
        ])
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .polygon(let corners) = shape else { Issue.record("got \(shape)"); return }
        #expect(corners.count == 4)
        let xs = Set(corners.map { Int($0.x.rounded()) })
        let ys = Set(corners.map { Int($0.y.rounded()) })
        #expect(xs.count == 2 && ys.count == 2, "corners share two x and two y values: \(corners)")
    }

    @Test func roughCircleBecomesACircle() throws {
        let points = (0...60).map { index -> CGPoint in
            let angle = CGFloat(index) / 60 * 2 * .pi * 1.02
            let radius = 60 + sin(angle * 5) * 4
            return CGPoint(x: 300 + cos(angle) * radius * 1.06, y: 300 + sin(angle) * radius)
        }
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .ellipse(_, let rx, let ry) = shape else { Issue.record("got \(shape)"); return }
        #expect(rx == ry)
    }

    @Test func tallOvalStaysAnOval() throws {
        let points = (0...60).map { index -> CGPoint in
            let angle = CGFloat(index) / 60 * 2 * .pi
            return CGPoint(x: 300 + cos(angle) * 40, y: 300 + sin(angle) * 80)
        }
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .ellipse(_, let rx, let ry) = shape else { Issue.record("got \(shape)"); return }
        #expect(ry > rx * 1.5)
    }

    @Test func roughTriangleKeepsThreeCorners() throws {
        let points = wobble([CGPoint(x: 150, y: 80), CGPoint(x: 230, y: 220), CGPoint(x: 70, y: 216), CGPoint(x: 146, y: 86)])
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        #expect(shape.name == "triangle", "got \(shape)")
    }

    @Test func shakyLineBecomesStraight() throws {
        let points = (0...100).map { index -> CGPoint in
            let t = CGFloat(index) / 100
            return CGPoint(x: 100 + 300 * t, y: 300 + 12 * t + sin(t * 9) * 4)
        }
        #expect(InkShapeRecognizer.shape(for: points) == .line(points.first!, points.last!))
    }

    @Test func letterSizedMarksAreNotShapes() {
        let points = wobble([CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 12), CGPoint(x: 28, y: 32), CGPoint(x: 9, y: 30), CGPoint(x: 11, y: 12)], amount: 1)
        #expect(InkShapeRecognizer.shape(for: points) == nil)
    }

    @Test func zigzagIsAScribbleButALoopIsNot() {
        let zigzag = (0...12).map { CGPoint(x: 100 + CGFloat($0) * 14, y: $0 % 2 == 0 ? 100 : 170) }
        #expect(InkShapeRecognizer.isScribble(wobble(zigzag, amount: 1)))
        let loop = (0...40).map { CGPoint(x: 200 + cos(CGFloat($0) / 40 * 2 * .pi) * 60, y: 200 + sin(CGFloat($0) / 40 * 2 * .pi) * 40) }
        #expect(!InkShapeRecognizer.isScribble(loop))
    }
}

@MainActor
struct HeldStrokeSessionTests {
    @Test func heldRoughSquareIsRedrawnClean() async throws {
        let harness = GestureHarness()
        let rough = InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 398), CGPoint(x: 505, y: 404), CGPoint(x: 499, y: 502), CGPoint(x: 396, y: 496), CGPoint(x: 404, y: 406)
        ], hold: 0.4)
        harness.pencil([rough])
        harness.session.flushDeferred()
        let stroke = try #require(harness.drawing.strokes.first)
        #expect(harness.drawing.strokes.count == 1)
        #expect(stroke.id != rough.id, "the rough stroke was replaced")
        let points = InkGestureSession.finePoints(of: stroke)
        let xs = points.map(\.x), ys = points.map(\.y)
        let onEdge = points.filter { point in
            [abs(point.x - xs.min()!), abs(point.x - xs.max()!), abs(point.y - ys.min()!), abs(point.y - ys.max()!)].min()! < 1.5
        }
        #expect(Double(onEdge.count) / Double(points.count) > 0.95, "every point lies on the rectangle's edges")

        harness.history.undo()
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func roughSquareWithoutAHoldStaysAsDrawn() async throws {
        let harness = GestureHarness()
        let rough = InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 398), CGPoint(x: 505, y: 404), CGPoint(x: 499, y: 502), CGPoint(x: 396, y: 496), CGPoint(x: 404, y: 406)
        ])
        harness.pencil([rough])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.map(\.id) == [rough.id])
    }

    @Test func heldScribbleOverAWordErasesIt() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        harness.pencil(InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 100, y: 800)))
        harness.session.flushDeferred()
        let kept = harness.drawing.strokes.count - InkGestureSynthesizer.handwriting("note", origin: .zero).count
        let zigzag = (0...10).map { CGPoint(x: 96 + CGFloat($0) * 9, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag, hold: 0.35)])
        #expect(harness.drawing.strokes.count == kept, "the word and the scribble are gone, the other word stays")

        harness.history.undo()
        #expect(harness.drawing.strokes.count == kept + InkGestureSynthesizer.handwriting("note", origin: .zero).count)
    }

    // A quick few-pass zigzag is shading until the Pencil rests.
    @Test func scribbleWithoutAHoldIsShading() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        let zigzag = (0...5).map { CGPoint(x: 96 + CGFloat($0) * 18, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == before + 1)
    }

    // Asked for on the iPad: scratching out hard (like ////) deletes at once, no hold.
    @Test func denseScratchOutErasesWithoutAHold() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        harness.pencil(InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 100, y: 800)))
        harness.session.flushDeferred()
        let kept = harness.drawing.strokes.count - InkGestureSynthesizer.handwriting("note", origin: .zero).count
        let hatch = (0...14).map { CGPoint(x: 96 + CGFloat($0) * 7, y: $0 % 2 == 0 ? 556 : 612) }
        harness.pencil([InkGestureSynthesizer.polyline(hatch)])
        #expect(harness.drawing.strokes.count == kept, "the word and the scratch-out are gone at once")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == kept + InkGestureSynthesizer.handwriting("note", origin: .zero).count)
    }

    @Test func tightCursiveIsNotADenseScribble() {
        // "mmm" in cursive: humps a letter-width apart, about as tall as they are wide.
        let cursive = (0...24).map { CGPoint(x: 100 + CGFloat($0) * 9, y: $0 % 2 == 0 ? 220 : 200) }
        #expect(!InkShapeRecognizer.isDenseScribble(cursive))
        let hatch = (0...14).map { CGPoint(x: 96 + CGFloat($0) * 7, y: $0 % 2 == 0 ? 556 : 612) }
        #expect(InkShapeRecognizer.isDenseScribble(hatch))
    }

    @Test func denseScribbleAcrossAStrayDotKeepsBoth() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 130, y: 580))])
        harness.session.flushDeferred()
        let hatch = (0...14).map { CGPoint(x: 96 + CGFloat($0) * 7, y: $0 % 2 == 0 ? 556 : 612) }
        harness.pencil([InkGestureSynthesizer.polyline(hatch)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == 2, "a dot doesn't fill the scribble, so nothing is erased")
    }

    @Test func realScribbleFromTheIPadErasesTheWordUnderIt() async throws {
        let url = try #require(Bundle(for: ShapeFixtureMarker.self).url(forResource: "ipad-air-scribble", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: url)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        let harness = GestureHarness()
        harness.drawing = PKDrawing(strokes: Array(strokes[..<20]))
        let word = Set(strokes[10..<20].map(\.id))
        let elsewhere = Set(strokes[..<10].map(\.id))

        // Measured on the device the Pencil rested 0.27 s; the touch observer reports the same rest.
        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: before.strokes + [strokes[20]])
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing, penHold: 0.3)

        let remaining = Set(harness.drawing.strokes.map(\.id))
        #expect(remaining.isDisjoint(with: word.subtracting([strokes[19].id])), "the scribbled word is erased")
        #expect(elsewhere.isSubset(of: remaining), "the equation above it is untouched")
        #expect(!remaining.contains(strokes[20].id))
    }

    @Test func heldLoopAroundAWordStillOffersTheCommand() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        let box = InkGestureSynthesizer.bounds(of: word).insetBy(dx: -24, dy: -24)
        let loop = (0...48).map { index -> CGPoint in
            let angle = CGFloat(index) / 48 * 2 * .pi
            return CGPoint(x: box.midX + cos(angle) * box.width / 2, y: box.midY + sin(angle) * box.height / 2)
        }
        harness.pencil([InkGestureSynthesizer.polyline(loop, hold: 0.4)])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.color(.red)))
    }
}

@MainActor
struct EraserTapTests {
    @Test func looserEraserTapsSwitchBack() async throws {
        let harness = GestureHarness()
        harness.tools.tool = .eraser
        harness.session.eraserTap(at: 10, location: CGPoint(x: 400, y: 400))
        harness.session.eraserTap(at: 10.42, location: CGPoint(x: 424, y: 410))
        #expect(harness.tools.tool == .pen)
    }

    @Test func inkErasedByTheDoubleTapComesBack() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 300))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.tools.tool = .eraser

        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: Array(before.strokes.dropFirst()))
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing)
        harness.session.eraserTap(at: 10, location: CGPoint(x: 104, y: 290))
        harness.now += 0.2
        harness.session.eraserTap(at: 10.2, location: CGPoint(x: 106, y: 292))

        #expect(harness.tools.tool == .pen)
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(word.map(\.id)))

        // The second tap's erase can land after the switch; it is put back too.
        let late = harness.drawing
        harness.drawing = PKDrawing(strokes: Array(late.strokes.dropLast()))
        harness.session.strokeCommitted(pageID: harness.pageID, before: late, after: harness.drawing)
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(word.map(\.id)))
    }

    @Test func ordinaryErasingIsKept() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 300)))
        harness.session.flushDeferred()
        harness.tools.tool = .eraser
        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: Array(before.strokes.dropFirst()))
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing)
        harness.now += 2
        #expect(harness.drawing.strokes.count == before.strokes.count - 1)
        #expect(harness.tools.tool == .eraser)
    }
}

@MainActor
struct ProposalOutlineTests {
    @Test func proposedLoopIsHiddenFromThePageAndDrawnAsAnOutline() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 120, y: 200))
        let proposal = await harness.writeAndCircle("hello")
        #expect(proposal?.outline.count == 1)
        #expect((proposal?.outline.first?.count ?? 0) > 20)
        #expect(harness.drawing.strokes.count == word.count, "only the word is on the page while the loop waits")
    }

    @Test func writingOnKeepsTheLoopAsInkAlongsideTheNewStroke() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 120, y: 200))
        await harness.writeAndCircle("hello")
        let next = InkGestureSynthesizer.handwriting("a", origin: CGPoint(x: 120, y: 500))
        harness.pencil(next)
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == word.count + 1 + next.count)
        #expect(Set(next.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))))
    }

    @Test func tappingElsewhereRestoresTheLoop() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 120, y: 200))
        await harness.writeAndCircle("hello")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 900, y: 1500))
        #expect(harness.drawing.strokes.count == word.count + 1)
    }
}

private final class ShapeFixtureMarker {}

// Undo should always take back ink the writer can see, never replay a tool switch or a consumed command mark.
@MainActor
struct UndoHistoryTests {
    @Test func undoAfterSwitchingToTheEraserTakesBackInk() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 300))
        harness.pencil(word)
        harness.session.flushDeferred()
        let start = Date()
        for index in 0..<3 {
            harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 600, y: 600), start: start.addingTimeInterval(Double(index) * 0.2))])
        }
        #expect(harness.tools.tool == .eraser)
        harness.history.undo()
        #expect(harness.tools.tool == .eraser, "undo leaves the tool alone")
        #expect(harness.drawing.strokes.count == word.count - 1)
    }

    @Test func undoAfterTappingBackToThePenDoesNotEraseTheRestoredInk() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 300))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.tools.tool = .eraser

        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: Array(before.strokes.dropFirst()))
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing)
        harness.session.eraserTap(at: 10, location: CGPoint(x: 104, y: 290))
        harness.now += 0.2
        harness.session.eraserTap(at: 10.2, location: CGPoint(x: 106, y: 292))
        #expect(harness.drawing.strokes.count == word.count)

        harness.history.undo()
        #expect(harness.drawing.strokes.count == word.count - 1, "undo takes back the last letter stroke")
        #expect(harness.drawing.strokes.contains { $0.id == word[0].id }, "the stroke the tap erased stays")
    }

    @Test func undoAfterOpeningTheMenuFromALineDoesNotBringTheLineBack() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 710, y: 702))])
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 706))
        #expect(harness.session.menu != nil)
        #expect(harness.drawing.strokes.count == word.count)

        let newest = harness.history.newestName
        harness.session.performMenuAction(.undo, pageID: harness.pageID)
        #expect(harness.drawing.strokes.count == word.count - 1, "\(harness.drawing.strokes.count) strokes after undoing \(newest ?? "nil")")
    }

    @Test func undoGlyphTakesBackTheLastWriting() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 100, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        let center = CGPoint(x: 500, y: 600)
        harness.pencil([InkGestureSynthesizer.loop(around: CGRect(x: center.x - 50, y: center.y - 50, width: 100, height: 100), padding: 0)])
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: center.x - 60, y: center.y + 60), to: CGPoint(x: center.x + 60, y: center.y - 60))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .undo)
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == word.count - 1)
        #expect(harness.history.canRedo)
    }
}

@MainActor
struct ProposalExtensionTests {
    @Test func lineThroughACircledWordMakesItADial() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "ok", delay: .milliseconds(10)))
        let proposal = await harness.writeAndCircle("ok")
        guard case .selection = proposal?.proposal.kind, let bounds = proposal?.proposal.bounds else {
            Issue.record("expected the circled word to wait for a tap, got \(String(describing: proposal?.proposal.kind))")
            return
        }
        harness.pencil([InkGestureSynthesizer.line(
            from: CGPoint(x: bounds.minX - 6, y: bounds.midY),
            to: CGPoint(x: bounds.maxX + 6, y: bounds.midY + 3),
            start: Date().addingTimeInterval(1)
        )])
        #expect(harness.session.proposal?.proposal.kind == .semantic(.tool(.pen)))
        harness.tools.tool = .highlighter
        await harness.tapProposal()
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.count == InkGestureSynthesizer.handwriting("ok", origin: .zero).count, "the word stays, the dial goes")
    }

    // "|||" is the reverse of "||": one step back along black, red, blue, whatever was used before.
    @Test func thirdBarStepsBackThroughTheColors() async throws {
        let harness = GestureHarness()
        harness.tools.inkColor = .blue
        harness.tools.inkColor = .black
        let start = Date()
        for index in 0..<3 {
            let x = 400 + CGFloat(index) * 22
            harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: x, y: 600), to: CGPoint(x: x + 1, y: 660), start: start.addingTimeInterval(Double(index) * 0.4))])
        }
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .previousColor)
        #expect(harness.session.proposal?.label == "Tap for blue")
        await harness.tapProposal()
        #expect(harness.tools.inkColor == .blue, "black steps back to blue, the end of the cycle")
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func colorCycleWrapsBothWays() {
        let harness = GestureHarness()
        harness.tools.inkColor = .red
        #expect(harness.tools.cycledColor(by: 1) == .blue)
        #expect(harness.tools.cycledColor(by: -1) == .black)
        harness.tools.inkColor = InkColorCatalog.color(named: "forest green")!
        #expect(harness.tools.cycledColor(by: 1) == .black)
        #expect(harness.tools.cycledColor(by: -1) == .blue)
    }

    // A tight scratch packed closer than any handwriting; looser zigzags over empty paper stay (see WritingSurvivesTests).
    @Test func heldScribbleOverEmptyPaperRemovesItself() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 100, y: 200)))
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        let zigzag = (0...14).map { CGPoint(x: 400 + CGFloat($0) * 5, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag, hold: 0.35)])
        #expect(harness.drawing.strokes.count == before)
    }
}

@MainActor
struct TapSelectTests {
    private func square() -> PKStroke {
        InkGestureSynthesizer.polyline([
            CGPoint(x: 400, y: 400), CGPoint(x: 500, y: 400), CGPoint(x: 500, y: 500), CGPoint(x: 400, y: 500), CGPoint(x: 400, y: 402)
        ])
    }

    @Test func tappingInsideADrawnSquareSelectsIt() async throws {
        let harness = GestureHarness()
        let shape = square()
        harness.pencil([shape])
        harness.session.flushDeferred()
        harness.session.dismissProposal(reason: "test")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 450, y: 450))
        #expect(harness.session.selection?.strokeIDs == [shape.id])
    }

    @Test func tappingWritingSelectsNothing() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 300)))
        harness.session.flushDeferred()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 112, y: 292))
        #expect(harness.session.selection == nil)
    }

    @Test func pinchingResizesWithoutThickeningTheLine() async throws {
        let harness = GestureHarness()
        let shape = square()
        harness.pencil([shape])
        harness.session.flushDeferred()
        harness.session.dismissProposal(reason: "test")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 500, y: 450))
        let start = try #require(harness.session.selection?.bounds)

        let corner = CGPoint(x: start.minX, y: start.minY)
        harness.session.transformSelection(scale: 1.5, rotation: 0, anchor: corner, translation: .zero, finished: false)
        harness.session.transformSelection(scale: 1.5, rotation: 0, anchor: corner, translation: .zero, finished: true)
        let resized = try #require(harness.drawing.strokes.first)
        #expect(abs(resized.renderBounds.width - start.width * 1.5) <= 8)
        #expect(abs(resized.renderBounds.height - start.height * 1.5) <= 8)
        #expect(abs(resized.renderBounds.minX - start.minX) <= 4, "the point the fingers landed on stays put")
        #expect(resized.path.first?.size == shape.path.first?.size)

        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == [shape.id])
    }
}

// Ordinary writing that happens to end in a pause, or to look like a gesture for a moment, stays on the page.
@MainActor
struct WritingSurvivesTests {
    // One cursive stroke of `arches` humps (m, n, u), each `xHeight` tall and half as wide, the way "minimum" is joined.
    static func cursive(arches: Int, xHeight: CGFloat, at origin: CGPoint, hold: TimeInterval = 0.3) -> PKStroke {
        var points: [CGPoint] = []
        for arch in 0..<arches {
            for step in 0...8 {
                let t = CGFloat(step) / 8
                points.append(CGPoint(x: origin.x + (CGFloat(arch) + t) * xHeight * 0.5, y: origin.y - sin(t * .pi) * xHeight))
            }
        }
        return InkGestureSynthesizer.polyline(points, hold: hold)
    }

    @Test(arguments: [24.0, 32.0, 48.0])
    func heldCursiveWordOnEmptyPaperStays(xHeight: Double) async throws {
        let harness = GestureHarness()
        let word = Self.cursive(arches: 12, xHeight: CGFloat(xHeight), at: CGPoint(x: 200, y: 400))
        #expect(InkShapeRecognizer.isScribble(InkGestureSession.finePoints(of: word)), "the word reads as a scribble, so the guard is what keeps it")
        harness.pencil([word])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.map(\.id) == [word.id])
    }

    @Test func heldCursiveWordBesideOtherInkErasesNothing() async throws {
        let harness = GestureHarness()
        let earlier = InkGestureSynthesizer.handwriting("so", origin: CGPoint(x: 100, y: 400), style: InkGestureSynthesizer.Style(xHeight: 32))
        let dot = InkGestureSynthesizer.tap(at: CGPoint(x: 250, y: 360))
        harness.pencil(earlier + [dot])
        harness.session.flushDeferred()
        let word = Self.cursive(arches: 10, xHeight: 32, at: CGPoint(x: 190, y: 400))
        harness.pencil([word])
        harness.session.flushDeferred()
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set((earlier + [dot, word]).map(\.id)))
    }

    @Test func highlighterPassesOverTextKeepTheText() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.tools.tool = .highlighter
        let hatch = (0...14).map { CGPoint(x: 96 + CGFloat($0) * 7, y: $0 % 2 == 0 ? 556 : 612) }
        let marker = InkGestureSynthesizer.polyline(hatch)
        harness.pencil([marker])
        harness.pencil([InkGestureSynthesizer.polyline(hatch.map { CGPoint(x: $0.x + 4, y: $0.y) }, hold: 0.4)])
        harness.session.flushDeferred()
        #expect(Set(word.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))))
        #expect(harness.drawing.strokes.contains { $0.id == marker.id })
    }

    // A capital "O" or "0" written beside letters of its size and held is a letter; a box drawn bigger than the writing
    // beside it still snaps.
    @Test func heldLetterBesideWritingIsNotRedrawn() async throws {
        let harness = GestureHarness()
        let writing = InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 100, y: 400), style: InkGestureSynthesizer.Style(xHeight: 30))
        harness.pencil(writing)
        harness.session.flushDeferred()
        let right = InkGestureSynthesizer.bounds(of: writing).maxX + 12
        let ring = (0...40).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            return CGPoint(x: right + 22 + cos(angle) * 22, y: 370 + sin(angle) * 30)
        }
        let letter = InkGestureSynthesizer.polyline(ring, hold: 0.4)
        harness.pencil([letter])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.contains { $0.id == letter.id }, "the O stays as written")

        let box = InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 598), CGPoint(x: 605, y: 604), CGPoint(x: 599, y: 752), CGPoint(x: 396, y: 746), CGPoint(x: 404, y: 606)
        ], hold: 0.4)
        harness.pencil([box])
        harness.session.flushDeferred()
        #expect(!harness.drawing.strokes.contains { $0.id == box.id }, "a box in clear space is still cleaned up")
    }
}
