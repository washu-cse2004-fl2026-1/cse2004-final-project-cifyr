import PencilKit
import Testing
@testable import Etch

@MainActor
struct CircleControlTests {
    private let center = CGPoint(x: 500, y: 700)

    private func circle() -> PKStroke {
        InkGestureSynthesizer.loop(around: CGRect(x: center.x, y: center.y, width: 0, height: 0), padding: 42, gapFraction: 0.02)
    }

    private func line(degrees: CGFloat, start: Date = Date().addingTimeInterval(0.6)) -> PKStroke {
        let radians = degrees * .pi / 180
        let half: CGFloat = 46
        return InkGestureSynthesizer.line(
            from: CGPoint(x: center.x - cos(radians) * half, y: center.y - sin(radians) * half),
            to: CGPoint(x: center.x + cos(radians) * half, y: center.y + sin(radians) * half),
            start: start
        )
    }

    @Test(arguments: [
        (0.0, InkGestureProposalKind.semantic(.tool(.pen))),
        (45.0, .semantic(.tool(.eraser))),
        (90.0, .semantic(.tool(.marker))),
        (135.0, .undo),
        (-40.0, .undo),
        (8.0, .semantic(.tool(.pen)))
    ])
    func lineThroughACircleIsAControl(degrees: Double, kind: InkGestureProposalKind) async throws {
        let harness = GestureHarness()
        harness.pencil([circle()])
        harness.pencil([line(degrees: CGFloat(degrees))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == kind, "\(degrees) degrees")
        #expect(harness.session.proposal?.proposal.triggerStrokeIDs.count == 2)
    }

    @Test func lineFirstThenCircleWorksToo() async throws {
        let harness = GestureHarness()
        harness.pencil([line(degrees: 90, start: Date())])
        harness.pencil([circle()])
        harness.session.flushDeferred()
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.tool(.marker)))
    }

    @Test func tappingTheControlSwitchesAndRemovesIt() async throws {
        let harness = GestureHarness()
        harness.pencil([circle()])
        harness.pencil([line(degrees: 90)])
        harness.session.flushDeferred()
        await harness.tapProposal()
        #expect(harness.tools.tool == .highlighter)
        #expect(harness.drawing.strokes.isEmpty)
    }

    @Test func undoControlUndoesTheLastRealChangeNotTheCircle() async throws {
        let harness = GestureHarness()
        let word = InkGestureSynthesizer.handwriting("note", origin: CGPoint(x: 100, y: 200))
        harness.pencil(word)
        harness.session.flushDeferred()
        harness.pencil([circle()])
        harness.pencil([line(degrees: 135)])
        harness.session.flushDeferred()
        await harness.tapProposal()
        #expect(harness.drawing.strokes.count == word.count - 1, "undo takes back the last stroke of the word, not the circle")
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(word.dropLast().map(\.id)))
    }

    @Test func circleLeftAloneStaysInk() async throws {
        let harness = GestureHarness()
        harness.pencil([circle()])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
        #expect(harness.drawing.strokes.count == 1)
    }

    @Test func lineBesideACircleIsNotAControl() async throws {
        let harness = GestureHarness()
        harness.pencil([circle()])
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 700, y: 600), to: CGPoint(x: 700, y: 690))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil)
    }

    // Two attempts drawn on the iPad: a "\\" line then a circle, and a flat line then a circle.
    @Test func realAttemptsFromTheIPadAreRecognized() async throws {
        let url = try #require(Bundle(for: ControlFixtureMarker.self).url(forResource: "ipad-air-controls", withExtension: "drawing"))
        let strokes = try PKDrawing(data: Data(contentsOf: url)).strokes.sorted { $0.path.creationDate < $1.path.creationDate }
        for (lineIndex, expected) in [(85, InkShapeRecognizer.CircleControl.eraser), (87, .pen)] {
            let loop = InkGestureSession.record(for: strokes[lineIndex + 1]).points
            let line = InkGestureSession.record(for: strokes[lineIndex]).points
            #expect(InkShapeRecognizer.circleControl(loop: loop, line: line) == expected, "stroke #\(lineIndex)")
        }
    }
}

@MainActor
struct MenuLineTapTests {
    @Test func tappingALineDrawnNearWritingOpensTheMenu() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes here", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        let words = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 330), to: CGPoint(x: 420, y: 336))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal == nil, "near writing it stays quiet")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 260, y: 340))
        #expect(harness.session.menu != nil)
        #expect(harness.drawing.strokes.count == words, "the line was command ink")
    }

    @Test func tappingAnOldLineDoesNothing() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 330), to: CGPoint(x: 420, y: 336))])
        harness.session.flushDeferred()
        harness.now += 8
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 260, y: 340))
        #expect(harness.session.menu == nil)
    }

    @Test func tappingAwayFromTheLineDoesNothing() async throws {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("notes", origin: CGPoint(x: 120, y: 300)))
        harness.session.flushDeferred()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 120, y: 330), to: CGPoint(x: 420, y: 336))])
        harness.session.flushDeferred()
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 260, y: 700))
        #expect(harness.session.menu == nil)
    }

    @Test func slightlyTiltedLineInOpenSpaceStillOffersTheMenu() async throws {
        let harness = GestureHarness()
        harness.pencil([InkGestureSynthesizer.line(from: CGPoint(x: 300, y: 700), to: CGPoint(x: 590, y: 733))])
        harness.session.flushDeferred()
        #expect(harness.session.proposal?.proposal.kind == .semantic(.menu))
    }
}

@MainActor
struct NamedColorSessionTests {
    @Test func circledForestGreenSetsThatInk() async throws {
        let harness = GestureHarness(recognizer: DelayedRecognizer(text: "Forest green", delay: .milliseconds(10)))
        await harness.writeAndCircle("forest green")
        #expect(harness.session.proposal?.label == "Tap for forest green")
        await harness.tapProposal()
        #expect(harness.tools.inkColor.key == "forestgreen")
        #expect(harness.tools.colorName == "Forest green")
        harness.history.undo()
        #expect(harness.tools.inkColor == .black)
    }
}

private final class ControlFixtureMarker {}
