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
        guard case .ellipse(_, let rx, let ry, _) = shape else { Issue.record("got \(shape)"); return }
        #expect(rx == ry)
    }

    @Test func tallOvalStaysAnOval() throws {
        let points = (0...60).map { index -> CGPoint in
            let angle = CGFloat(index) / 60 * 2 * .pi
            return CGPoint(x: 300 + cos(angle) * 40, y: 300 + sin(angle) * 80)
        }
        let shape = try #require(InkShapeRecognizer.shape(for: points))
        guard case .ellipse(_, let rx, let ry, _) = shape else { Issue.record("got \(shape)"); return }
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
        // It slopes under 3 degrees, so it also settles level, keeping its length.
        guard case .line(let start, let end) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a line"); return }
        #expect(start == points.first!)
        #expect(end.y == start.y)
        #expect(abs(start.distance(to: end) - points.first!.distance(to: points.last!)) < 0.001)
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

    // Asked for on the iPad (2026-11-22): a quick few-pass zigzag (a "W") over a word erases it with no hold. It used to
    // be kept as shading until the Pencil rested; shading inside a drawn outline still stays (below).
    @Test func aQuickZigzagOverAWordErasesIt() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        let zigzag = (0...5).map { CGPoint(x: 96 + CGFloat($0) * 18, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag)])
        harness.session.flushDeferred()
        #expect(harness.drawing.strokes.isEmpty)
    }

    // The same zigzag drawn slowly is shading.
    @Test func aSlowZigzagOverAWordIsShading() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        let before = harness.drawing.strokes.count
        let zigzag = (0...5).map { CGPoint(x: 96 + CGFloat($0) * 18, y: $0 % 2 == 0 ? 560 : 610) }
        harness.pencil([InkGestureSynthesizer.polyline(zigzag, pointsPerSecond: 150)])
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
        let box = word.renderBounds.insetBy(dx: -24, dy: -24)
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

// Strokes from the iPad's gesture trace with the ink that lay under them: piled-loop scratch-outs that failed on the
// device, loops drawn around an equation to select it, and writing beside ink, some of which the old rule erased.
struct TraceScratchCase: Decodable, CustomTestStringConvertible, Sendable {
    let name: String
    let expect: String
    let hold: Double
    let note: String
    let scribble: [[Double]]
    let ink: [[[Double]]]

    var testDescription: String { "\(name): \(note)" }

    static let all: [TraceScratchCase] = {
        guard let url = Bundle(for: ShapeFixtureMarker.self).url(forResource: "ipad-trace-scratch-outs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let cases = try? JSONDecoder().decode([TraceScratchCase].self, from: data) else { return [] }
        return cases
    }()

    static func points(_ raw: [[Double]]) -> [CGPoint] { raw.map { CGPoint(x: $0[0], y: $0[1]) } }
}

@MainActor
struct TraceScratchOutTests {
    @Test func fixtureLoaded() {
        #expect(TraceScratchCase.all.count == 24)
    }

    @Test(arguments: TraceScratchCase.all)
    func replay(_ trace: TraceScratchCase) async throws {
        let harness = GestureHarness()
        let ink = trace.ink.map { InkGestureSynthesizer.polyline(TraceScratchCase.points($0)) }
        harness.drawing = PKDrawing(strokes: ink)
        let scribble = InkGestureSynthesizer.polyline(TraceScratchCase.points(trace.scribble), hold: trace.hold)
        harness.pencil([scribble])
        harness.session.flushDeferred()
        let remaining = Set(harness.drawing.strokes.map(\.id))
        if trace.expect == "erase" {
            #expect(!remaining.contains(scribble.id), "the scratch-out is gone")
            #expect(remaining.count < ink.count, "the ink under it is erased")
        } else {
            #expect(Set(ink.map(\.id)).isSubset(of: remaining), "every stroke already on the page stays")
        }
    }

    @Test func pilesOfLoopsAreAScratchButCursiveLoopsAreNot() {
        // Five loops drifting a little: a scratch-out over one letter.
        let pile = (0...200).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            return CGPoint(x: 300 + CGFloat(index) * 0.1 + cos(angle) * 18, y: 300 + sin(angle) * 26)
        }
        #expect(InkShapeRecognizer.isLoopScratch(pile))
        // "eeee": each loop moves on by most of its width.
        let cursive = (0...160).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            return CGPoint(x: 300 + CGFloat(index) * 0.75 + cos(angle) * 12, y: 300 + sin(angle) * 14)
        }
        #expect(!InkShapeRecognizer.isLoopScratch(cursive))
    }

    @Test func loopsDrawnOverAWordEraseItWithoutAHold() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)))
        harness.session.flushDeferred()
        harness.pencil(InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 100, y: 800)))
        harness.session.flushDeferred()
        let word = InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 600)).renderBounds
        let kept = harness.drawing.strokes.count - InkGestureSynthesizer.handwriting("note", origin: .zero).count
        let loops = (0...320).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            let x = word.minX + 10 + (word.width - 20) * CGFloat(index) / 320
            return CGPoint(x: x + cos(angle) * 18, y: word.midY + sin(angle) * (word.height / 2 + 6))
        }
        harness.pencil([InkGestureSynthesizer.polyline(loops)])
        #expect(harness.drawing.strokes.count == kept, "the word and the loops are gone, the other word stays")
        harness.history.undo()
        #expect(harness.drawing.strokes.count == kept + InkGestureSynthesizer.handwriting("note", origin: .zero).count)
    }

    @Test func writingBesideInkCrossesItOnceAtMost() {
        let bar = [CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 160)]
        let across = [CGPoint(x: 80, y: 130), CGPoint(x: 120, y: 130)]
        let zigzag = (0...6).map { CGPoint(x: $0 % 2 == 0 ? 80 : 120, y: 100 + CGFloat($0) * 10) }
        #expect(InkShapeRecognizer.crossings(of: across, with: bar) == 1)
        #expect(InkShapeRecognizer.crossings(of: zigzag, with: bar) == 6)
    }
}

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
        let right = writing.renderBounds.maxX + 12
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

// Scratch-outs of thin or small ink, and strokes that only look like scratch-outs or dials.
@MainActor
struct ScratchOutReachTests {
    // Eight passes: a held scribble, not one dense enough to erase without the hold.
    private func heldZigzag(from x: CGFloat, step: CGFloat, top: CGFloat, bottom: CGFloat, passes: Int = 8) -> PKStroke {
        InkGestureSynthesizer.polyline((0...passes).map { CGPoint(x: x + CGFloat($0) * step, y: $0 % 2 == 0 ? top : bottom) }, hold: 0.35)
    }

    // Regression: the scribble had to be mostly covered by the ink's box, which a line (no height) never is.
    @Test func heldScribbleOverALineErasesIt() async throws {
        let harness = GestureHarness()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 500), to: CGPoint(x: 450, y: 500))
        harness.pencil([line])
        harness.session.flushDeferred()
        let scribble = heldZigzag(from: 296, step: 19.5, top: 475, bottom: 525)
        #expect(!InkShapeRecognizer.isDenseScribble(InkGestureSession.finePoints(of: scribble)), "only the hold makes it a scratch-out")
        harness.pencil([scribble])
        #expect(harness.drawing.strokes.isEmpty, "the line and the scribble are both gone")
        harness.history.undo()
        #expect(harness.drawing.strokes.map(\.id) == [line.id])
    }

    @Test func heldScribbleOverASmallLetterErasesIt() async throws {
        let harness = GestureHarness()
        let letter = InkGestureSynthesizer.handwriting("i", origin: CGPoint(x: 300, y: 500))
        let other = InkGestureSynthesizer.handwriting("keep", origin: CGPoint(x: 300, y: 700))
        harness.pencil(letter + other)
        harness.session.flushDeferred()
        harness.pencil([heldZigzag(from: 290, step: 3.5, top: 462, bottom: 506)])
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(other.map(\.id)), "the i (stem and dot) and the scribble are gone")
    }

    // A cursive word that ends in a pause, written on a short line, sits on one side of it: both stay.
    @Test func heldCursiveWordOnAShortLineErasesNothing() async throws {
        let harness = GestureHarness()
        let line = InkGestureSynthesizer.line(from: CGPoint(x: 220, y: 404), to: CGPoint(x: 340, y: 404))
        harness.pencil([line])
        harness.session.flushDeferred()
        let word = WritingSurvivesTests.cursive(arches: 10, xHeight: 32, at: CGPoint(x: 200, y: 400))
        harness.pencil([word])
        harness.session.flushDeferred()
        #expect(Set(harness.drawing.strokes.map(\.id)) == [line.id, word.id])
    }

    // Shading fills a drawn outline: hard and fast (dense) or ending in a pause, the outline and the shading stay.
    @Test(arguments: [0.0, 0.35])
    func shadingInsideADrawnOutlineKeepsBoth(hold: Double) async throws {
        let harness = GestureHarness()
        let outline = InkGestureSynthesizer.loop(around: CGRect(x: 480, y: 480, width: 40, height: 40), padding: 16, gapFraction: 0.02)
        harness.pencil([outline])
        harness.session.flushDeferred()
        let passes = (0...14).map { index -> CGPoint in
            let x = 472 + CGFloat(index) * 4
            let reach = (31 * 31 - (x - 500) * (x - 500)).squareRoot() - 2
            return CGPoint(x: x, y: index % 2 == 0 ? 500 - reach : 500 + reach)
        }
        let shading = InkGestureSynthesizer.polyline(passes, hold: hold)
        #expect(InkShapeRecognizer.isDenseScribble(InkGestureSession.finePoints(of: shading)), "dense enough to scratch out")
        harness.pencil([shading])
        harness.session.flushDeferred()
        #expect(Set(harness.drawing.strokes.map(\.id)) == [outline.id, shading.id])
    }

    @Test func scratchAcrossADrawnOutlineStillErasesIt() async throws {
        let harness = GestureHarness()
        let outline = InkGestureSynthesizer.loop(around: CGRect(x: 480, y: 480, width: 40, height: 40), padding: 16, gapFraction: 0.02)
        harness.pencil([outline])
        harness.session.flushDeferred()
        let hatch = (0...16).map { CGPoint(x: 456 + CGFloat($0) * 5.5, y: $0 % 2 == 0 ? 452 : 548) }
        harness.pencil([InkGestureSynthesizer.polyline(hatch)])
        #expect(harness.drawing.strokes.isEmpty)
    }

    // Two tight turns around a word, held, read as a scribble and erased its letters.
    @Test func heldDoubleLoopAroundAWordSelectsIt() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "hello", delay: .milliseconds(10)))
        let word = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 120, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        let box = word.renderBounds.insetBy(dx: -14, dy: -14)
        let turns = (0...96).map { index -> CGPoint in
            let angle = CGFloat(index) / 48 * 2 * .pi
            let grow = CGFloat(index) / 96 * 4
            return CGPoint(x: box.midX + cos(angle) * (box.width / 2 + grow), y: box.midY + sin(angle) * (box.height / 2 + grow))
        }
        let loop = InkGestureSynthesizer.polyline(turns, hold: 0.4)
        #expect(!InkShapeRecognizer.isScribble(InkGestureSession.finePoints(of: loop)))
        harness.pencil([loop])
        await harness.waitForRecognition()
        #expect(harness.session.proposal?.proposal.kind == .selection(Set(word.map(\.id))))
        #expect(Set(word.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))), "every letter is still on the page")
    }

    @Test func zigzagScratchIsStillAScribble() {
        let zigzag = (0...10).map { CGPoint(x: 96 + CGFloat($0) * 9, y: $0 % 2 == 0 ? 560 : 610) }
        let points = InkGestureSession.finePoints(of: InkGestureSynthesizer.polyline(zigzag))
        #expect(InkShapeRecognizer.isScribble(points))
        #expect(abs(InkGestureEnclosureRecognizer.sweep(points)) < 300)
    }

    // A held rough circle labelled with writing beside it is a diagram shape and snaps clean.
    @Test func heldCircleBesideALabelSnaps() async throws {
        let harness = GestureHarness()
        let label = InkGestureSynthesizer.handwriting("lab", origin: CGPoint(x: 100, y: 400))
        harness.pencil(label)
        harness.session.flushDeferred()
        let center = CGPoint(x: label.renderBounds.maxX + 40, y: 382)
        let ring = (0...40).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            let wobble = 1 + 0.03 * sin(angle * 5)
            return CGPoint(x: center.x + cos(angle) * 30 * wobble, y: center.y + sin(angle) * 30 * wobble)
        }
        let circle = InkGestureSynthesizer.polyline(ring, hold: 0.4)
        harness.pencil([circle])
        harness.session.flushDeferred()
        #expect(!harness.drawing.strokes.contains { $0.id == circle.id }, "the rough circle was redrawn clean")
        #expect(harness.drawing.strokes.count == label.count + 1)
        #expect(Set(label.map(\.id)).isSubset(of: Set(harness.drawing.strokes.map(\.id))))
    }

    @Test func boxWithADiagonalIsNotADial() async throws {
        let harness = GestureHarness()
        let start = Date()
        let box = InkGestureSynthesizer.polyline([
            CGPoint(x: 402, y: 598), CGPoint(x: 501, y: 603), CGPoint(x: 498, y: 701), CGPoint(x: 399, y: 697), CGPoint(x: 403, y: 604)
        ], start: start)
        let diagonal = InkGestureSynthesizer.line(from: CGPoint(x: 410, y: 610), to: CGPoint(x: 490, y: 690), start: start.addingTimeInterval(0.5))
        #expect(!InkShapeRecognizer.isControlCircle(InkGestureSession.record(for: box).points))
        harness.pencil([box, diagonal])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.tools.tool == .pen)
        #expect(harness.drawing.strokes.map(\.id) == [box.id, diagonal.id])
    }
}

struct InkShapeFollowTests {
    @Test func aLineDrawnNearlyLevelSnapsLevel() throws {
        let points = (0...60).map { CGPoint(x: 100 + CGFloat($0) * 4, y: 200 + CGFloat($0) * 0.25) }
        guard case .line(let start, let end) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a line"); return }
        #expect(abs(end.y - start.y) < 0.001, "a 3.6 degree slope settles level")
    }

    @Test func aLineKeepsItsSlopeOutsideTheMagnet() throws {
        let points = (0...60).map { CGPoint(x: 100 + CGFloat($0) * 4, y: 200 + CGFloat($0) * 1.2) }
        guard case .line(let start, let end) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a line"); return }
        #expect(abs((end.y - start.y) / (end.x - start.x) - 0.3) < 0.01)
    }

    @Test func movingOnMovesTheFarEndOfALine() {
        let follow = InkShapeFollow(base: .line(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)), anchor: CGPoint(x: 300, y: 100))
        let free = follow.shape(at: CGPoint(x: 260, y: 220))
        #expect(free.shape == .line(CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 220)))
        #expect(!free.magnetized)
        let diagonal = follow.shape(at: CGPoint(x: 300, y: 290))
        guard case .line(_, let end) = diagonal.shape else { Issue.record("not a line"); return }
        #expect(diagonal.magnetized)
        #expect(abs((end.x - 100) - (end.y - 100)) < 0.001, "pulled onto 45 degrees")
        #expect(abs(end.distance(to: CGPoint(x: 100, y: 100)) - CGPoint(x: 300, y: 290).distance(to: CGPoint(x: 100, y: 100))) < 0.001, "keeping its length")
    }

    @Test func movingOnMovesTheLastCornerOfAnAngle() {
        let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 120)]
        let follow = InkShapeFollow(base: .polyline(corners), anchor: corners[2])
        guard case .polyline(let moved) = follow.shape(at: CGPoint(x: 340, y: 60)).shape else { Issue.record("not an angle"); return }
        #expect(Array(moved.prefix(2)) == Array(corners.prefix(2)))
        #expect(moved[2] == CGPoint(x: 340, y: 60))
    }

    @Test func aClosedShapeGrowsAndTurnsWithTheTip() {
        let square = InkShape.polygon([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 200, y: 200), CGPoint(x: 100, y: 200)])
        let follow = InkShapeFollow(base: square, anchor: CGPoint(x: 200, y: 200))
        guard case .polygon(let doubled) = follow.shape(at: CGPoint(x: 250, y: 250)).shape else { Issue.record("not a polygon"); return }
        #expect(doubled[0] == CGPoint(x: 50, y: 50) && doubled[2] == CGPoint(x: 250, y: 250), "\(doubled)")

        let slightly = follow.shape(at: CGPoint(x: 200 + 50 * cos(0.05) - 50 * sin(0.05) - 50, y: 200))
        #expect(slightly.magnetized, "a small wobble doesn't turn it")

        let turned = follow.shape(at: CGPoint(x: 150, y: 150 + 50 * 2.squareRoot()))
        guard case .polygon(let corners) = turned.shape else { Issue.record("not a polygon"); return }
        #expect(!turned.magnetized)
        #expect(abs(corners[2].x - 150) < 0.001 && abs(corners[2].y - (150 + 50 * 2.squareRoot())) < 0.001, "the corner under the tip stays under it")
    }

    @Test func anOvalTurnsAndACircleOnlyGrows() {
        let oval = InkShape.ellipse(center: CGPoint(x: 200, y: 200), radiusX: 80, radiusY: 40, rotation: 0)
        let turned = InkShapeFollow(base: oval, anchor: CGPoint(x: 280, y: 200)).shape(at: CGPoint(x: 200, y: 360)).shape
        guard case .ellipse(_, let rx, let ry, let rotation) = turned else { Issue.record("not an ellipse"); return }
        #expect(abs(rx - 160) < 0.001 && abs(ry - 80) < 0.001)
        #expect(abs(rotation - .pi / 2) < 0.001)
        let outline = turned.outline()
        #expect(abs(outline.bounds.height - 320) < 2 && abs(outline.bounds.width - 160) < 2, "drawn turned: \(outline.bounds)")
    }

    @Test func nearlyEqualSidesMakeASquare() throws {
        let points = (0...4).flatMap { side -> [CGPoint] in
            let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 210, y: 100), CGPoint(x: 210, y: 202), CGPoint(x: 100, y: 202), CGPoint(x: 100, y: 104)]
            guard side < 4 else { return [] }
            let a = corners[side], b = corners[side + 1]
            return (0..<30).map { CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 30, y: a.y + (b.y - a.y) * CGFloat($0) / 30) }
        } + [CGPoint(x: 100, y: 104)]
        guard case .polygon(let corners) = try #require(InkShapeRecognizer.shape(for: points)) else { Issue.record("not a polygon"); return }
        let bounds = corners.bounds
        #expect(abs(bounds.width - bounds.height) < 0.001, "\(bounds)")
    }
}

// Asked for on the iPad: a quick "W" scribbled over ink erases it. These are the writer's own tries from the iPad's
// gesture trace (2026-11-22): W's over a line drawn for the menu, W's over blank paper, and "12+7=" written by hand.
@MainActor
struct QuickWScratchTests {
    struct Fixture: Decodable {
        struct Stroke: Decodable {
            let id: String
            let role: String
            let duration: Double
            let zoom: Double
            let points: [[Double]]
        }
        let strokes: [Stroke]
    }

    private func fixture() throws -> [Fixture.Stroke] {
        let url = try #require(Bundle(for: ShapeFixtureMarker.self).url(forResource: "ipad-w-scratch", withExtension: "json"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).strokes
    }

    // Drawn at the speed it was on the iPad, so its duration matches.
    private func stroke(_ traced: Fixture.Stroke) -> PKStroke {
        let points = traced.points.map { CGPoint(x: $0[0], y: $0[1]) }
        let length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        return InkGestureSynthesizer.polyline(points, pointsPerSecond: max(1, length / traced.duration))
    }

    private func harness(zoom: Double) -> GestureHarness {
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: zoom) }
        return harness
    }

    @Test func aQuickWOverInkErasesIt() throws {
        let strokes = try fixture()
        let line = try #require(strokes.first { $0.role == "line" })
        let tries = strokes.filter { $0.role == "w-over-line" }
        #expect(tries.count == 3)
        for attempt in tries {
            let harness = harness(zoom: attempt.zoom)
            let ink = stroke(line)
            harness.drawing = PKDrawing(strokes: [ink])
            harness.pencil([stroke(attempt)])
            #expect(!harness.drawing.strokes.contains { $0.id == ink.id }, "the W at \(attempt.id.prefix(8)) erases the line")
            #expect(harness.drawing.strokes.isEmpty, "and goes itself")
        }
    }

    @Test func aWOverBlankPaperStaysInk() throws {
        for attempt in try fixture().filter({ $0.role == "w-over-paper" }) {
            let harness = harness(zoom: attempt.zoom)
            harness.pencil([stroke(attempt)])
            harness.session.flushDeferred()
            #expect(harness.drawing.strokes.count == 1, "nothing under it to erase: \(attempt.id.prefix(8))")
        }
    }

    @Test func writingBesideAWordErasesNothing() throws {
        let sum = try fixture().filter { $0.role == "sum" }
        let harness = harness(zoom: sum[0].zoom)
        harness.drawing = PKDrawing(strokes: sum.map(stroke))
        // "www" and "mum" written fast right after the sum, touching its last stroke.
        for word in ["www", "mum"] {
            let written = InkGestureSynthesizer.handwriting(word, origin: CGPoint(x: 990, y: 560), style: .init(xHeight: 18))
            let before = harness.drawing.strokes.count
            harness.pencil(written)
            harness.session.flushDeferred()
            #expect(harness.drawing.strokes.count == before + written.count, "\(word) stays writing")
        }
        #expect(harness.drawing.strokes.count >= sum.count, "the sum is untouched")
    }

    @Test func aQuickWAcrossWrittenWordsErasesThem() throws {
        let sum = try fixture().filter { $0.role == "sum" }
        let harness = harness(zoom: sum[0].zoom)
        let ink = sum.map(stroke)
        harness.drawing = PKDrawing(strokes: ink)
        let box = ink.renderBounds
        let (top, bottom) = (box.minY - 8, box.maxY + 8)
        let corners = stride(from: 0, through: 4, by: 1).map { index in
            CGPoint(x: box.minX - 6 + (box.width + 12) * CGFloat(index) / 4, y: index.isMultiple(of: 2) ? top : bottom)
        }
        let path = InkGestureSynthesizer.polyline(corners)
        let length = zip(corners, corners.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        harness.pencil([InkGestureSynthesizer.polyline(corners, pointsPerSecond: length / 0.45)])
        _ = path
        #expect(harness.drawing.strokes.isEmpty, "the sum and the W are gone; \(harness.drawing.strokes.count) left")
    }

    @Test func theRuleNeedsAFewQuickPasses() {
        let w = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 60), CGPoint(x: 60, y: 0), CGPoint(x: 90, y: 60), CGPoint(x: 120, y: 0)]
        let v = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 60), CGPoint(x: 60, y: 0)]
        func dense(_ points: [CGPoint]) -> [CGPoint] { InkGestureSynthesizer.polyline(points).path.map(\.location) }
        #expect(InkShapeRecognizer.isQuickZigzag(dense(w), duration: 0.45))
        #expect(!InkShapeRecognizer.isQuickZigzag(dense(w), duration: 1.4), "a slow W is a letter")
        #expect(!InkShapeRecognizer.isQuickZigzag(dense(v), duration: 0.3), "a V turns once")
    }
}

// From the iPad (2026-11-22): "red" written as "r" then "ed", then a loop around it. The "ed" was taken as the loop's
// first half, so the loop held only the "r" and read "R"; the writer had to loop again.
@MainActor
struct LoopAfterWordTests {
    @Test func theWordJustWrittenIsInsideTheLoopNotPartOfIt() async throws {
        let url = try #require(Bundle(for: ShapeFixtureMarker.self).url(forResource: "ipad-loop-after-word", withExtension: "json"))
        let traced = try JSONDecoder().decode(QuickWScratchTests.Fixture.self, from: Data(contentsOf: url)).strokes
        let harness = GestureHarness()
        harness.session.environment.gestureScale = { InkGestureSession.gestureScale(forZoom: traced[0].zoom) }
        var written: [UUID] = []
        for stroke in traced {
            let points = stroke.points.map { CGPoint(x: $0[0], y: $0[1]) }
            let length = zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
            let ink = InkGestureSynthesizer.polyline(points, pointsPerSecond: max(1, length / stroke.duration))
            if stroke.role != "loop" { written.append(ink.id) }
            harness.pencil([ink])
        }
        await harness.waitForRecognition()
        let proposal = try #require(harness.session.proposal)
        #expect(proposal.selectedStrokeIDs == Set(written), "both the r and the ed are circled")
    }
}

// Asked for 2026-11-26: the scratch classifiers ran four or five times per stroke. They now run once into a verdict,
// which a stroke no classifier could take (a path under half again its longest side) skips; neither changes a result.
struct ScratchVerdictTests {
    private static var shapes: [[CGPoint]] {
        let line = (0...40).map { CGPoint(x: CGFloat($0) * 5, y: 100 + CGFloat($0) * 0.3) }
        let zigzag = (0...60).map { CGPoint(x: 100 + CGFloat($0) * 3, y: $0.isMultiple(of: 2) ? 100 : 140) }
        let hatch = (0...80).map { CGPoint(x: 100 + CGFloat($0) * 1.2, y: $0.isMultiple(of: 2) ? 100 : 150) }
        let pile = (0...200).map { index -> CGPoint in
            let angle = CGFloat(index) / 40 * 2 * .pi
            return CGPoint(x: 300 + CGFloat(index) * 0.1 + cos(angle) * 18, y: 300 + sin(angle) * 26)
        }
        let arc = (0...30).map { CGPoint(x: 200 + cos(CGFloat($0) / 30 * .pi) * 60, y: 200 - sin(CGFloat($0) / 30 * .pi) * 60) }
        let writing = InkGestureSynthesizer.handwriting("mum wee", origin: CGPoint(x: 100, y: 300)).map { $0.points(spacing: 3) }
        let traced = TraceScratchCase.all.map { TraceScratchCase.points($0.scribble) }
        return [line, zigzag, hatch, pile, arc, [], [CGPoint(x: 4, y: 4)]] + writing + traced
    }

    @Test func theVerdictMatchesEveryClassifier() {
        var skipped = 0
        let durations: [TimeInterval] = [0, 0.3, 0.45, 0.8, 1.4]
        for hand in Self.shapes {
            guard let verdict = InkShapeRecognizer.Scratch(hand: hand) else {
                skipped += 1
                #expect(!InkShapeRecognizer.isLoopScratch(hand) && !InkShapeRecognizer.isScribble(hand) && !InkShapeRecognizer.isDenseScribble(hand))
                #expect(!InkShapeRecognizer.isSelfErasingScratch(hand))
                #expect(durations.allSatisfy { !InkShapeRecognizer.isQuickWiggle(hand, duration: $0) && !InkShapeRecognizer.isQuickZigzag(hand, duration: $0) })
                continue
            }
            #expect(verdict.loops == InkShapeRecognizer.isLoopScratch(hand))
            #expect(verdict.scribble == InkShapeRecognizer.isScribble(hand))
            #expect(verdict.dense == InkShapeRecognizer.isDenseScribble(hand))
            #expect(verdict.isSelfErasing == InkShapeRecognizer.isSelfErasingScratch(hand))
            for duration in durations {
                #expect(verdict.isQuickWiggle(duration: duration) == InkShapeRecognizer.isQuickWiggle(hand, duration: duration))
                #expect(verdict.isQuickZigzag(duration: duration) == InkShapeRecognizer.isQuickZigzag(hand, duration: duration))
            }
        }
        #expect(skipped >= 3, "a line, an arc and single letters skip the classifiers")
    }

    @Test func theVerdictErasesWhatTheClassifiersWould() {
        for trace in TraceScratchCase.all {
            let hand = TraceScratchCase.points(trace.scribble)
            let ink = trace.ink.map { InkGestureStrokeRecord(points: TraceScratchCase.points($0), beganAt: 0, endedAt: 0.2) }
            for held in [false, true] {
                let alone = InkShapeRecognizer.scratchOut(hand, hand: hand, held: held, content: ink)
                let verdict = InkShapeRecognizer.Scratch(hand: hand)
                let told = InkShapeRecognizer.scratchOut(hand, hand: hand, held: held, content: ink, shape: verdict)
                // A stroke too short for any classifier has no verdict and, worked out the long way, erases nothing.
                #expect(verdict == nil ? alone.isEmpty : alone == told, "\(trace.name)")
            }
        }
    }
}
