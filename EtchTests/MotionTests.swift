import CoreGraphics
import Foundation
import PencilKit
import Testing
@testable import Etch

@MainActor
struct MotionTests {
    private func capturingDissolves(_ harness: GestureHarness) -> () -> [[PKStroke]] {
        var dissolved: [[PKStroke]] = []
        harness.session.environment.dissolveInk = { strokes, _ in dissolved.append(strokes) }
        return { dissolved }
    }

    @Test func confirmedWordAndLoopDissolveTogether() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        let proposal = await harness.writeAndCircle("red")
        let word = proposal?.selectedStrokeIDs ?? []
        let loop = proposal?.proposal.triggerStrokeIDs ?? []
        await harness.tapProposal()
        let strokes = dissolved().flatMap { $0 }
        // The loop is recolored for its exit, which makes new strokes; the written word leaves as itself.
        #expect(word.isSubset(of: Set(strokes.map(\.id))))
        #expect(strokes.count == word.count + loop.count)
        #expect(strokes.contains { $0.ink.color != .black }, "the loop leaves in the dashed line's color")
    }

    @Test func deletedSelectionDissolves() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        let selected = harness.session.selection?.strokeIDs ?? []
        #expect(!selected.isEmpty)
        harness.session.deleteSelection()
        #expect(Set(dissolved().last?.map(\.id) ?? []) == selected)
    }

    @Test func dismissedProposalsDoNotDissolve() async {
        let harness = GestureHarness()
        let dissolved = capturingDissolves(harness)
        await harness.writeAndCircle("red")
        harness.session.dismissProposal(reason: "test")
        #expect(dissolved().isEmpty, "ink kept as ink stays put")
    }

    @Test func resamplingKeepsEndsAndSpacing() {
        let line = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 30)]
        let points = PagedNotebookCanvasContainerView.resampled(line, count: 5)
        #expect(points.count == 5)
        #expect(points.first == CGPoint(x: 0, y: 0))
        #expect(abs(points.last!.x - 10) < 0.001 && abs(points.last!.y - 30) < 0.001)
        #expect(abs(points[2].x - 10) < 0.001 && abs(points[2].y - 10) < 0.001, "halfway along the 40 pt path")
        #expect(PagedNotebookCanvasContainerView.resampled([CGPoint(x: 3, y: 4)], count: 3) == Array(repeating: CGPoint(x: 3, y: 4), count: 3))
    }
}
