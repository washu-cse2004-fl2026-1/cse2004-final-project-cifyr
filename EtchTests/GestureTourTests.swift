import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import Etch

struct GestureTourProgressTests {
    @Test func onlyTheMatchingGestureFinishesAStep() {
        var progress = GestureTourProgress()
        #expect(progress.step?.id == "loop", "the tour opens on the core gesture")
        let handled1 = progress.handle(.gesture(.shapeCleaned))
        #expect(!handled1, "another gesture isn't the step")
        let handled2 = progress.handle(.gesture(.command(.paper(.grid))))
        #expect(!handled2, "the loop step wants a color or size")
        let handled3 = progress.handle(.gesture(.command(.color(.red))))
        #expect(handled3)
        #expect(progress.completed)
        let handled4 = progress.handle(.gesture(.command(.color(.red))))
        #expect(!handled4, "a finished step only completes once")
        progress.advance()
        #expect(progress.step?.id == "eraser")
        let handled5 = progress.handle(.gesture(.toolSwitched(.eraser)))
        #expect(handled5)
    }

    @Test func backAndSkipMoveOneStepAndTheEndIsFinished() {
        var progress = GestureTourProgress()
        progress.back()
        #expect(progress.index == 0)
        for _ in GestureTour.steps { progress.advance() }
        #expect(progress.isFinished)
        #expect(progress.step == nil)
        let handled6 = progress.handle(.notebooksOpened)
        #expect(!handled6)
        progress.back()
        #expect(progress.step?.id == "notebooks")
        let handled7 = progress.handle(.notebooksOpened)
        #expect(handled7)
    }

    @Test func everyStepHasADemoThatPlays() {
        #expect(Set(GestureTour.steps.map(\.id)).count == GestureTour.steps.count)
        for step in GestureTour.steps {
            let line = step.demo.timeline
            #expect(!line.marks.isEmpty, "\(step.id)")
            #expect(line.duration > 1 && line.duration < 14, "\(step.id) lasts \(line.duration) s")
            #expect(step.demo.stillTime >= 0 && step.demo.stillTime < line.duration, "\(step.id)")
            for timed in line.marks {
                if case .ink(let points, _) = timed.mark {
                    #expect(points.allSatisfy { (-10...210).contains($0.x) && (-10...130).contains($0.y) }, "\(step.id) draws outside its box")
                }
            }
        }
    }

    @Test func missedLoopsGetPlainHints() {
        #expect(GestureTour.hint(for: "Loop: loop open (gap 80 > 40)")?.contains("open") == true)
        #expect(GestureTour.hint(for: "Loop: too small (10 < 30)") == "Draw the loop a little bigger.")
        #expect(GestureTour.hint(for: "Read \"rad\": not a command word")?.contains("rad") == true)
        #expect(GestureTour.hint(for: "something else") == nil)
    }
}

// The tour listens to these, so each gesture must report its milestone.
@MainActor
struct GestureMilestoneTests {
    @Test func confirmedColorWordReportsTheCommand() async {
        let harness = GestureHarness()
        await harness.writeAndCircle("red")
        await harness.tapProposal()
        #expect(harness.session.milestone?.milestone == .command(.color(.red)))
    }

    @Test func tipTapsReportToolSwitches() {
        let harness = GestureHarness()
        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 304, y: 302), start: start.addingTimeInterval(0.2))])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 302, y: 299), start: start.addingTimeInterval(0.4))])
        #expect(harness.session.milestone?.milestone == .toolSwitched(.eraser))
        harness.now += 1
        harness.session.eraserTap(at: 20, location: CGPoint(x: 300, y: 300))
        harness.session.eraserTap(at: 20.18, location: CGPoint(x: 302, y: 301))
        #expect(harness.session.milestone?.milestone == .toolSwitched(.pen))
    }

    @Test func heldBoxReportsACleanShapeAndUndoReportsUndone() {
        let harness = GestureHarness()
        let box = InkGestureSynthesizer.polyline([
            CGPoint(x: 100, y: 100), CGPoint(x: 260, y: 104), CGPoint(x: 256, y: 240), CGPoint(x: 98, y: 236), CGPoint(x: 101, y: 106)
        ])
        let before = harness.drawing
        harness.drawing = PKDrawing(strokes: [box])
        harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: harness.drawing, penHold: 0.4)
        #expect(harness.session.milestone?.milestone == .shapeCleaned)
        harness.session.undo()
        #expect(harness.session.milestone?.milestone == .undone)
    }

    @Test func writingReportsNothingAndEachEventIsNew() {
        let harness = GestureHarness()
        harness.pencil(InkGestureSynthesizer.handwriting("a", origin: CGPoint(x: 100, y: 200)))
        #expect(harness.session.milestone == nil, "plain writing isn't a milestone")
        harness.session.undo()
        let first = harness.session.milestone
        harness.session.undo()
        #expect(first?.milestone == .undone)
        #expect(harness.session.milestone != first, "a repeated milestone is still a new event")
    }

    // The first steps of the tour, played with real gestures.
    @Test func firstTourStepsCompleteFromRealGestures() async {
        let harness = GestureHarness()
        var progress = GestureTourProgress()
        func feed() -> Bool {
            guard let event = harness.session.milestone else { return false }
            return progress.handle(.gesture(event.milestone))
        }

        await harness.writeAndCircle("red")
        await harness.tapProposal()
        #expect(feed(), "loop step")
        progress.advance()

        let start = Date()
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300), start: start)])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 304, y: 302), start: start.addingTimeInterval(0.2))])
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 302, y: 299), start: start.addingTimeInterval(0.4))])
        #expect(feed(), "eraser step")
        progress.advance()
        #expect(progress.step?.id == "pen")
    }
}
