import PencilKit
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Etch

// Asked for 2026-11-30: copy as ink (vector) or as an image.
@MainActor
struct CopyChoiceTests {
    @Test func copyAsInkWritesDrawingDataThatPastesBackAsStrokes() async throws {
        let harness = GestureHarness()
        await harness.writeAndCircle("hi")
        await harness.tapProposal()
        let selected = try #require(harness.session.selection).strokeIDs.count
        harness.session.copySelection()

        let data = try #require(UIPasteboard.general.data(forPasteboardType: InkGestureSession.inkPasteboardType), "ink format is on the pasteboard")
        #expect(try PKDrawing(data: data).strokes.count == selected, "the pasteboard holds the selected strokes as PKDrawing data")
        #expect(UIPasteboard.general.contains(pasteboardTypes: [UTType.png.identifier]), "a picture rides along for other apps")

        let before = harness.drawing.strokes.count
        harness.session.endSelection()
        harness.session.performMenuAction(.paste, pageID: harness.pageID)
        #expect(harness.drawing.strokes.count == before + selected, "Etch takes the ink format as editable strokes")
    }

    @Test func theCopyButtonOffersInkAndImageAndTheOtherFanIsUnchanged() {
        #expect(SelectionFanAction.copyChoices == [.copyInk, .copyImage])
        #expect(SelectionFanAction.allCases == [.duplicate, .picture, .share])
    }
}
