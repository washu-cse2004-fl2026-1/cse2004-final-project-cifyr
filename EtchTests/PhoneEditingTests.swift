import CoreGraphics
import PencilKit
import Testing
@testable import Etch

// The iPhone's editing: finger ink read for gestures like the Pencil's, typed text placed in view, picked up whole and
// edited in place, a tap lifting a line of writing.
@MainActor
@Suite struct PhoneEditingTests {
    private func phoneHarness() -> GestureHarness {
        let harness = GestureHarness()
        harness.session.selectsWritingOnTap = true
        harness.session.environment.pageBounds = { _ in CGRect(x: 0, y: 0, width: 816, height: 1056) }
        harness.session.environment.visibleRect = { _ in CGRect(x: 0, y: 0, width: 816, height: 1056) }
        harness.session.environment.zoomScale = { 0.47 }
        return harness
    }

    @Test func plainInkIsNeverReadAsAGesture() async throws {
        let harness = phoneHarness()
        harness.session.plainInk = true
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200), style: .neat)
        harness.pencil(word)
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal == nil, "a loop on the phone stays ink")
        #expect(harness.drawing.strokes.count == word.count + 1)
        harness.session.undo()
        #expect(harness.drawing.strokes.count == word.count, "each stroke is its own undo")
    }

    @Test func aFingerTapsDotIsTheTapWhileSomethingWaitsForOne() async throws {
        let harness = phoneHarness()
        harness.session.fingerIsPen = true
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200), style: .neat)
        harness.pencil(word)
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal != nil || harness.session.selection != nil)
        let waiting = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 150, y: 210))])
        #expect(harness.drawing.strokes.count == waiting, "the tap's dot isn't kept as ink")
        #expect(harness.session.proposal != nil || harness.session.selection != nil, "and doesn't cancel what waits for the tap")
    }

    @Test func aDotWithNothingWaitingIsInkSoAnICanBeDotted() async throws {
        let harness = phoneHarness()
        harness.session.fingerIsPen = true
        harness.pencil(InkGestureSynthesizer.handwriting("l", origin: CGPoint(x: 120, y: 200), style: .neat))
        let before = harness.drawing.strokes.count
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 124, y: 150))])
        try await Task.sleep(for: .milliseconds(700))
        #expect(harness.drawing.strokes.count == before + 1, "the dot stays")
    }

    @Test func aFingerTapJustHandledTakesItsDotWithIt() async throws {
        let harness = phoneHarness()
        harness.session.fingerIsPen = true
        let word = InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 100, y: 200), style: .neat)
        harness.pencil(word)
        harness.session.selection = InkGestureSelection(pageID: harness.pageID, strokeIDs: Set(word.map(\.id)), bounds: PKDrawing(strokes: word).bounds)
        await harness.session.fingerTap(pageID: harness.pageID, point: CGPoint(x: 400, y: 600))
        #expect(harness.session.selection == nil, "the tap set the selection down")
        harness.pencil([InkGestureSynthesizer.tap(at: CGPoint(x: 401, y: 601))])
        #expect(harness.drawing.strokes.count == word.count, "the dot that came with the tap is gone")
    }

    // Found in review (2026-11-23): every phone tap was remembered, so the dot it made, and a second dot just after
    // (a colon, an umlaut), was taken off the page.
    @Test func dotsWithNothingWaitingStayWhateverTheTapRecognizerSaw() async throws {
        let harness = phoneHarness()
        harness.session.selectsWritingOnTap = false
        harness.session.fingerIsPen = true
        for (index, point) in [CGPoint(x: 400, y: 600), CGPoint(x: 400, y: 615)].enumerated() {
            await harness.session.fingerTap(pageID: harness.pageID, point: point)
            harness.pencil([InkGestureSynthesizer.tap(at: point)])
            harness.now += 0.2
            #expect(harness.drawing.strokes.count == index + 1, "a colon's dots both stay")
        }
    }

    @Test func aDotBesideADrawnBoxDoesntPickTheBoxUp() async throws {
        let harness = phoneHarness()
        harness.session.selectsWritingOnTap = false
        harness.session.fingerIsPen = true
        let box = InkGestureSynthesizer.polyline([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 100), CGPoint(x: 400, y: 300),
                                                  CGPoint(x: 100, y: 300), CGPoint(x: 100, y: 102)])
        harness.pencil([box])
        harness.session.flushDeferred()
        harness.session.dismissProposal(reason: "test box")
        let point = CGPoint(x: 250, y: 296)
        await harness.session.fingerTap(pageID: harness.pageID, point: point)
        #expect(harness.session.selection == nil, "a period written inside a box is a period")
    }

    @Test func aFingerLoopSelectsOnThePhoneAsThePencilDoes() async throws {
        let harness = phoneHarness()
        let word = InkGestureSynthesizer.handwriting("red", origin: CGPoint(x: 120, y: 200), style: .neat)
        harness.pencil(word)
        harness.pencil([InkGestureSynthesizer.loop(around: InkGestureSynthesizer.bounds(of: word))])
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.session.proposal != nil || harness.session.selection != nil, "the loop is read as a selection")
        #expect(harness.drawing.strokes.count == word.count, "and doesn't stay on the page as ink")
    }

    @Test func typedTextIsEditedWhereItNowSitsAsOneStep() async throws {
        let harness = phoneHarness()
        let ink = PKInk(.pen, color: .systemBlue)
        let typed = try #require(harness.session.layTyped("one two", pageID: harness.pageID, ink: ink, width: 3.5))
        harness.session.placeTyped(typed)
        harness.session.moveSelection(by: CGPoint(x: 40, y: 300), finished: true)
        let moved = harness.drawing.strokes
        let movedBounds = moved.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let block = try #require(harness.session.selectedTypedBlock, "the moved block is still its typed text")
        #expect(block.text == "one two")

        let edit = try #require(harness.session.relayTyped("three four five", replacing: block, pageID: harness.pageID))
        harness.session.placeTyped(edit)
        let now = harness.drawing.strokes
        #expect(Set(now.map(\.id)).isDisjoint(with: moved.map(\.id)), "the old words are gone")
        #expect(now.count == edit.strokes.count)
        let bounds = now.reduce(CGRect.null) { $0.union($1.renderBounds) }
        let xHeight = InkGestureSession.typedXHeight(zoom: 0.47)
        #expect(abs(bounds.minX - movedBounds.minX) < xHeight && abs(bounds.minY - movedBounds.minY) < xHeight * 2,
                "written where the block was dragged to: \(bounds) vs \(movedBounds)")
        #expect(now.allSatisfy { $0.ink.color == ink.color }, "in the block's own ink")
        #expect(harness.session.selectedTypedBlock?.text == "three four five", "and it can be edited again")

        harness.session.endSelection()
        harness.session.undo()
        #expect(Set(harness.drawing.strokes.map(\.id)) == Set(moved.map(\.id)), "one undo brings the old words back")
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
