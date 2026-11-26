import PencilKit
import Testing
@testable import Etch

private func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
    value.map { abs($0 - expected) < 0.01 } ?? false
}

@MainActor
struct SelectionRestyleTests {
    private func selectWord(_ harness: GestureHarness) async throws -> Set<UUID> {
        await harness.writeAndCircle("hello")
        await harness.tapProposal()
        return try #require(harness.session.selection?.strokeIDs)
    }

    @Test func recolorTurnsTheSelectedInkAndUndoesInOneStep() async throws {
        let harness = GestureHarness()
        let ids = try await selectWord(harness)
        let original = harness.drawing
        #expect(harness.session.selectionStyle?.ink != .red)

        harness.session.recolorSelection(to: .red)
        let selected = Set(try #require(harness.session.selection?.strokeIDs))
        #expect(selected.count == ids.count && selected.isDisjoint(with: ids), "recolored strokes get fresh IDs and stay selected")
        let red = harness.drawing.strokes.filter { selected.contains($0.id) }
        #expect(red.count == ids.count)
        #expect(red.allSatisfy { InkGestureSession.paletteInk(of: $0) == .red })
        #expect(red.allSatisfy { $0.ink.inkType == .pen })
        #expect(harness.session.selectionStyle?.ink == .red)
        #expect(harness.drawing.strokes.count == original.strokes.count, "nothing else on the page changes")

        #expect(harness.history.newestName == "Recolor")

        harness.history.undo()
        #expect(harness.drawing.hasSameStrokes(as: original))
        #expect(zip(harness.drawing.strokes, original.strokes).allSatisfy { $0.ink.color == $1.ink.color })
    }

    @Test func recolorKeepsAHighlightersTransparency() async throws {
        let harness = GestureHarness()
        let stroke = PKStroke(ink: PKInk(.marker, color: UIColor.black.withAlphaComponent(0.4)), path: InkGestureSynthesizer.line(from: CGPoint(x: 100, y: 400), to: CGPoint(x: 400, y: 400)).path)
        harness.drawing = PKDrawing(strokes: [stroke])
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 250, y: 400))
        #expect(harness.session.selection != nil)
        harness.session.recolorSelection(to: .blue)
        let recolored = try #require(harness.drawing.strokes.first)
        var alpha: CGFloat = 0
        recolored.ink.color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        #expect(recolored.ink.inkType == .marker && abs(alpha - 0.4) < 0.01)
        #expect(InkGestureSession.paletteInk(of: recolored) == .blue)
    }

    @Test func thickerAndThinnerStepThroughThePenWidths() async throws {
        let harness = GestureHarness()
        let ids = try await selectWord(harness)
        let original = harness.drawing
        let before = harness.drawing.strokes.filter { ids.contains($0.id) }.map(InkGestureSession.typicalWidth(of:))
        #expect(before.allSatisfy { near($0, 3) }, "the synthesizer writes at 3 points")

        harness.session.reweightSelection(by: 1)
        #expect(near(harness.session.selectionStyle?.width, 3.5))
        harness.session.reweightSelection(by: 1)
        #expect(near(harness.session.selectionStyle?.width, 6))
        let selected = try #require(harness.session.selection?.strokeIDs)
        #expect(harness.drawing.strokes.filter { selected.contains($0.id) }.count == ids.count)

        harness.session.reweightSelection(by: -1)
        #expect(near(harness.session.selectionStyle?.width, 3.5))
        #expect(harness.history.newestName == "Thinner")

        harness.history.undo()
        harness.history.undo()
        harness.history.undo()
        #expect(harness.drawing.hasSameStrokes(as: original), "each step undoes on its own")
    }

    @Test func thePenWidthsEndAtTheThickest() async throws {
        let harness = GestureHarness()
        _ = try await selectWord(harness)
        for _ in 0..<3 { harness.session.reweightSelection(by: 1) }
        #expect(near(harness.session.selectionStyle?.width, 12))
        harness.session.reweightSelection(by: 1)
        #expect(near(harness.session.selectionStyle?.width, 12))
        harness.history.undo()
        #expect(near(widest(harness), 6), "nothing thicker to step to, so no step was recorded")
    }

    private func widest(_ harness: GestureHarness) -> CGFloat {
        harness.drawing.strokes.map(InkGestureSession.typicalWidth(of:)).max() ?? 0
    }

    @Test func aMixOfInksMarksNone() async throws {
        let harness = GestureHarness()
        let ids = try await selectWord(harness)
        let first = try #require(ids.first)
        harness.drawing = PKDrawing(strokes: harness.drawing.strokes.map { stroke in
            stroke.id == first ? PKStroke(ink: PKInk(.pen, color: InkNamedColor.red.uiColor), path: stroke.path, transform: stroke.transform, mask: stroke.mask, randomSeed: stroke.randomSeed, id: stroke.id) : stroke
        })
        #expect(harness.session.selectionStyle?.ink == nil)
    }
}

// Asked for 2026-11-26: the overlay read the bar's fill, style and typed block on every redraw, scroll frames included.
// They're worked out when the selection changes, and must show what the session would work out at that moment.
@MainActor
struct SelectionBarTests {
    @Test func theStoredBarFollowsTheSelection() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hello")
        #expect(harness.session.pendingSelection != nil)
        #expect(harness.session.selectionBar.style?.ink == harness.session.selectionStyle?.ink, "the loop still waiting shows its bar")
        await harness.tapProposal()
        #expect(harness.session.selection != nil)
        #expect(harness.session.selectionBar.style?.width == harness.session.selectionStyle?.width)
        harness.session.recolorSelection(to: .red)
        #expect(harness.session.selectionBar.style?.ink == .red)
        harness.session.reweightSelection(by: 1)
        #expect(near(harness.session.selectionBar.style?.width, try #require(harness.session.selectionStyle?.width)))
        harness.session.endSelection()
        #expect(harness.session.selectionBar.style == nil && harness.session.selectionBar.fillable == nil)
    }
}
