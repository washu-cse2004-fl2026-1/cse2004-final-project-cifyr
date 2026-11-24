import PencilKit
import Testing
import UIKit
@testable import Etch

// Asked on the iPad (2026-11-23): a picture captured in the app couldn't be moved to another page. Ink and pictures
// dragged so their middle sits on another page move there.
@MainActor
struct PageMoveTests {
    private final class Pages {
        var drawings: [UUID: PKDrawing] = [:]
        var images: [UUID: [PageImage]] = [:]
        var loaded: Set<UUID> = []
    }

    // Two pages stacked 1,000 points apart, as the canvas lays a notebook out.
    private func twoPages() -> (InkGestureSession, EditorHistoryController, Pages, UUID, UUID) {
        let first = UUID(), second = UUID()
        let pages = Pages()
        pages.loaded = [first, second]
        let history = EditorHistoryController()
        let defaults = UserDefaults(suiteName: "EtchTests-\(UUID().uuidString)")!
        let session = InkGestureSession(tools: InkToolState(defaults: defaults), history: history, recognizer: InkGestureTextRecognizer(),
                                        trace: InkGestureTrace(defaults: defaults, fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).jsonl")))
        var environment = InkGestureSession.Environment(
            drawing: { pages.drawings[$0] ?? PKDrawing() },
            applyDrawing: { drawing, page in pages.drawings[page] = drawing },
            paper: { _ in .blank },
            setPaper: { _, _ in },
            now: { 1_000 }
        )
        environment.images = { pages.images[$0] ?? [] }
        environment.setImages = { images, page, _ in pages.images[page] = images }
        environment.isLoaded = { pages.loaded.contains($0) }
        environment.pageUnder = { point, page in
            let y = point.y + (page == second ? 1_000 : 0)
            return y < 1_000 ? (first, CGPoint(x: point.x, y: y)) : (second, CGPoint(x: point.x, y: y - 1_000))
        }
        session.environment = environment
        return (session, history, pages, first, second)
    }

    @Test func inkAndAPictureDraggedOntoTheNextPageMoveThere() throws {
        let (session, history, pages, first, second) = twoPages()
        let ink = InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 100, y: 800))
        let picture = PageImage(id: UUID(), filename: "shot.png", frame: CGRect(x: 100, y: 860, width: 120, height: 80))
        pages.drawings[first] = PKDrawing(strokes: ink)
        pages.images[first] = [picture]
        let bounds = PKDrawing(strokes: ink).bounds.union(picture.frame)
        session.selection = InkGestureSelection(pageID: first, strokeIDs: Set(ink.map(\.id)), imageIDs: [picture.id], bounds: bounds)

        session.moveSelection(by: CGPoint(x: 0, y: 300), finished: true)

        #expect(pages.drawings[first]?.strokes.isEmpty == true, "gone from the first page")
        let moved = try #require(pages.drawings[second])
        #expect(moved.strokes.count == ink.count)
        #expect(abs(moved.bounds.minY - (PKDrawing(strokes: ink).bounds.minY + 300 - 1_000)) < 2, "where it was dropped, in the second page's points")
        #expect(pages.images[first]?.isEmpty == true)
        #expect(pages.images[second]?.first?.frame.minY == picture.frame.minY + 300 - 1_000)
        #expect(session.selection?.pageID == second, "still selected, on its new page")

        history.undo()
        #expect(pages.drawings[first]?.strokes.count == ink.count, "one undo puts it back")
        #expect(pages.drawings[second]?.strokes.isEmpty == true)
        #expect(pages.images[first]?.map(\.id) == [picture.id])
        #expect(pages.images[second]?.isEmpty == true)
    }

    @Test func aDropOnAPageNotYetLoadedStaysPut() {
        let (session, _, pages, first, second) = twoPages()
        pages.loaded = [first]
        let ink = InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 100, y: 800))
        pages.drawings[first] = PKDrawing(strokes: ink)
        session.selection = InkGestureSelection(pageID: first, strokeIDs: Set(ink.map(\.id)), bounds: PKDrawing(strokes: ink).bounds)
        session.moveSelection(by: CGPoint(x: 0, y: 300), finished: true)
        #expect(pages.drawings[first]?.strokes.count == ink.count, "its ink isn't all there to add to")
        #expect(pages.drawings[second] == nil)
    }

    @Test func aDragWithinThePageStaysOnIt() {
        let (session, _, pages, first, _) = twoPages()
        let ink = InkGestureSynthesizer.handwriting("ab", origin: CGPoint(x: 100, y: 200))
        pages.drawings[first] = PKDrawing(strokes: ink)
        session.selection = InkGestureSelection(pageID: first, strokeIDs: Set(ink.map(\.id)), bounds: PKDrawing(strokes: ink).bounds)
        session.moveSelection(by: CGPoint(x: 40, y: 60), finished: true)
        #expect(pages.drawings[first]?.strokes.count == ink.count)
        #expect(session.selection?.pageID == first)
    }

    @Test func oneFingerScrollsStayOnTheirAxisAndTwoFollowTheHand() {
        #expect(NotebookScrollView.locksDirection(touches: 1))
        #expect(!NotebookScrollView.locksDirection(touches: 2), "a pinch moves the page while it zooms")
    }
}
