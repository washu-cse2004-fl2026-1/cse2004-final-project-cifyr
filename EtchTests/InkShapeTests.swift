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

    @Test func scribbleWithoutAHoldIsShading() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        let zigzag = (0...10).map { CGPoint(x: 96 + CGFloat($0) * 9, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.count == before + 1)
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
