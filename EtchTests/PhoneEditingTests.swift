import CoreGraphics
import PencilKit
import Testing
@testable import Etch

// The iPhone's editing: plain finger ink, typed text placed in view and picked up whole, a tap lifting a line of writing.
@MainActor
@Suite struct PhoneEditingTests {
    private func phoneHarness() -> GestureHarness {
        let harness = GestureHarness()
        harness.session.plainInk = true
        harness.session.selectsWritingOnTap = true
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 816, height: 1056) }
        harness.session.environment.visibleRect = { _ in CGRect(x: 0, y: 0, width: 816, height: 1056) }
        harness.session.environment.zoomScale = { 0.47 }
        return harness
    }

    @Test func plainInkIsNeverReadAsAGesture() async throws {
        let harness = phoneHarness()
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200), style: .neat)
        harness.pencil(word)
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal == nil, "a loop on the phone stays ink")
        #expect(harness.drawing.strokes.count == word.count + 1)
        harness.session.undo()
        #expect(harness.drawing.strokes.count == word.count, "each stroke is its own undo")
    }

    @Test func typedTextGoesOnTheFirstEmptyLineInView() {
        let area = CGRect(x: 0, y: 0, width: 800, height: 1000)
        let empty = InkGestureSession.typingCursor(in: area, occupied: [], xHeight: 20, bottom: 980)
        #expect(empty.baseline < 120, "an empty page starts near the top: \(empty.baseline)")
        #expect(empty.left == 40 && empty.right == 760)

        let written = CGRect(x: 60, y: 30, width: 400, height: 200)
        let below = InkGestureSession.typingCursor(in: area, occupied: [written], xHeight: 20, bottom: 980)
        #expect(below.baseline - 20 * 2.4 >= written.maxY, "under the writing, ascenders clear of it: \(below.baseline)")

        let full = InkGestureSession.typingCursor(in: area, occupied: [area], xHeight: 20, bottom: 980)
        #expect(full.baseline == area.midY, "a full view takes the middle")
    }

    @Test func typedTextIsWrittenAsOneStepAndSelected() throws {
        let harness = phoneHarness()
        let typed = try #require(harness.session.layTyped("Hello there", pageID: harness.pageID, ink: PKInk(.pen, color: .black), width: 3.5))
        #expect(harness.drawing.strokes.isEmpty, "laying out doesn't write")
        harness.session.placeTyped(typed)
        #expect(harness.drawing.strokes.count == typed.strokes.count)
        let selection = try #require(harness.session.selection)
        #expect(selection.strokeIDs == Set(typed.strokes.map(\.id)), "comes up selected to drag")
        let bounds = typed.strokes.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let xHeight = InkGestureSession.typedXHeight(zoom: 0.47)
        #expect(bounds.height > xHeight && bounds.height < xHeight * 4, "one line at the typed size: \(bounds)")
        harness.session.endSelection()
        harness.session.undo()
        #expect(harness.drawing.strokes.isEmpty, "one undo takes it back")
        #expect(harness.session.layTyped("   ", pageID: harness.pageID, ink: PKInk(.pen, color: .black), width: 3.5) == nil)
    }

    @Test func aTapPicksUpTheTypedBlockWholeEvenAfterAMove() async throws {
        let harness = phoneHarness()
        let typed = try #require(harness.session.layTyped("one two three", pageID: harness.pageID, ink: PKInk(.pen, color: .black), width: 3.5))
        harness.session.placeTyped(typed)
        harness.session.moveSelection(by: CGPoint(x: 0, y: 300), finished: true)
        harness.session.endSelection()
        #expect(harness.session.selection == nil)
        let moved = harness.drawing.strokes
        #expect(moved.count == typed.strokes.count)
        let first = try #require(moved.min { $0.renderBounds.minX < $1.renderBounds.minX })
        let tap = InkGestureSession.finePoints(of: first)[0]
        await harness.session.fingerTap(pageID: harness.pageID, point: tap)
        let picked = try #require(harness.session.selection, "the tap picked something up")
        #expect(picked.strokeIDs == Set(moved.map(\.id)), "the whole block, not the letter under the finger")
    }

    @Test func aTapPicksUpItsLineOfWritingOnly() async throws {
        let harness = phoneHarness()
        let line = InkGestureSynthesizer.handwriting("hello world", origin: CGPoint(x: 100, y: 200), style: .neat)
        let below = InkGestureSynthesizer.handwriting("later", origin: CGPoint(x: 100, y: 420), style: .neat)
        harness.pencil(line + below)
        let target = try #require(line.first)
        await harness.session.fingerTap(pageID: harness.pageID, point: InkGestureSession.finePoints(of: target)[0])
        let picked = try #require(harness.session.selection)
        #expect(picked.strokeIDs == Set(line.map(\.id)), "both words on the line, nothing from the line below")

        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 700, y: 900))
        #expect(harness.session.selection == nil, "a tap on the page sets it down")
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 700, y: 900))
        #expect(harness.session.selection == nil, "a tap on empty paper picks nothing up")
    }
}
