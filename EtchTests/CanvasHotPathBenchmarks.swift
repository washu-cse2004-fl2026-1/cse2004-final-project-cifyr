import PencilKit
import Testing
import UIKit
@testable import Etch

// Timings for what the editor's canvas does on every SwiftUI pass, every scroll frame and every change to a shared
// page's ink. Printed like HotPathBenchmarks ("ETCH-BENCH <name> median=..."); compare before and after a change.
@MainActor
@Suite(.serialized)
struct CanvasHotPathBenchmarks {
    private static let configuration = DrawingToolConfiguration(kind: .pen, color: .black, width: 4, fingerDrawing: false)

    private func notebook(pages count: Int) -> (container: PagedNotebookCanvasContainerView, pages: [NotebookCanvasPage]) {
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1_024, height: 1_366))
        let ink = BenchPage.make(300).drawing
        let pages = (0..<count).map { NotebookCanvasPage(page: NotePage.make(order: $0), drawing: ink, assetURL: nil) }
        container.update(pages: pages, mode: .pages, configuration: Self.configuration)
        container.layoutIfNeeded()
        return (container, pages)
    }

    // An editor update that changes nothing on the canvas: every SwiftUI pass of the editor hands all pages back.
    @Test(arguments: [30, 150])
    func editorUpdateWithNothingChanged(pages count: Int) {
        let (container, pages) = notebook(pages: count)
        let result = Bench.run("canvas.update-unchanged/\(count)", iterations: 40) {
            container.update(pages: pages, mode: .pages, configuration: Self.configuration)
        }
        #expect(container.pageViews.count == count)
        #expect(result.median < 500)
    }

    // One scroll frame partway down a long notebook: the page on screen, picture detail and render zoom.
    @Test(arguments: [30, 150])
    func scrollFrameOnALongNotebook(pages count: Int) {
        let (container, _) = notebook(pages: count)
        let scroll = container.scrollView
        let top = scroll.contentSize.height * 0.4
        var step = 0
        let result = Bench.run("canvas.scroll-frame/\(count)", iterations: 60) {
            step += 1
            scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: top + CGFloat(step) * 9)
        }
        #expect(container.activePageID != nil)
        #expect(result.median < 500)
    }

    // A proposal's or selection's outline moved into the overlay's points, once per scroll frame while it shows.
    @Test(arguments: [500, 5_000])
    func outlineIntoViewPoints(points count: Int) {
        let (container, pages) = notebook(pages: 3)
        container.scrollView.setZoomScale(container.scrollView.zoomScale * 1.7, animated: false)
        let outline = BenchPage.circle(points: count)
        let result = Bench.run("canvas.view-paths/\(count)", iterations: 60) {
            blackhole(container.viewPaths(for: [outline], on: pages[1].id))
        }
        #expect(container.viewPaths(for: [outline], on: pages[1].id).first?.count == count)
        #expect(result.median < 500)
    }

    // Each change to a page's ink in a notebook shared live: alone in the room, and with someone else in it.
    @Test(arguments: [300, 1_000, 3_000])
    func liveWritingPublishesAStroke(strokes count: Int) {
        for withPeer in [false, true] {
            let writing = LiveWriting()
            var notebook = Notebook.make(name: "Bench")
            notebook.isShared = true
            writing.start(notebook: notebook, baseURL: URL(string: "https://sync.etch.test"), userID: "google.me", connects: false)
            let live = writing.live!
            var sent = 0
            live.transport = { _ in sent += 1 }
            live.handle(LiveMessage(t: "welcome", you: LivePeer(id: "me", name: "me", color: "#2F6FDE", role: "owner"),
                                    peers: withPeer ? [LivePeer(id: "them", name: "sam", color: "#D2462F", role: "edit")] : []))
            let page = BenchPage.make(count)
            writing.seen(page.drawing, pageID: page.id)
            var drawing = page.drawing
            let clock = ContinuousClock()
            var samples: [Duration] = []
            for stroke in BenchPage.lineOfWriting(at: CGPoint(x: 60, y: page.bounds.maxY + 50), strokes: 30) {
                drawing = drawing.appending(PKDrawing(strokes: [stroke]))
                let next = drawing
                samples.append(clock.measure { writing.publish(next, pageID: page.id) })
            }
            let result = Bench.report("live.publish-\(withPeer ? "with-peer" : "alone")/\(count)", samples)
            #expect(withPeer ? sent > 0 : sent == 0)
            #expect(result.median < 500)
            writing.stop()
        }
    }
}
