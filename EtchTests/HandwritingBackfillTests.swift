import Foundation
import PencilKit
import Testing
@testable import Etch

// Earlier pages teach the learned hand once each. Transcription stands in for Vision with the segmenter's own alignment
// of known text, which is what Vision's reading feeds; everything lives in a temporary folder.
struct HandwritingBackfillTests {
    actor Reads {
        var pages: [UUID] = []
        func add(_ id: UUID) { pages.append(id) }
    }

    private static let page = PKDrawing(strokes: InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 60, y: 120),
                                                                                  style: .init(xHeight: 24)))
    private static let transcribe: HandwritingBackfill.Transcriber = { inks in
        HandwritingSegmenter.align(inks, text: "hello", source: .transcription).map { [$0] } ?? []
    }

    private func pages(_ count: Int) -> [HandwritingBackfill.Page] {
        (0..<count).map { _ in HandwritingBackfill.Page(notebookID: UUID(), pageID: UUID()) }
    }

    private func doneURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "etch-backfill-\(UUID().uuidString)/backfilled.json")
    }

    @Test func eachPageTeachesTheHandOnceAcrossLaunches() async {
        let store = HandwritingStore(url: nil)
        let reads = Reads()
        let url = doneURL()
        let all = pages(3)
        let first = HandwritingBackfill(store: store, doneURL: url, pause: .zero, read: { page in
            await reads.add(page.pageID)
            return Self.page
        }, transcribe: Self.transcribe)
        let report = await first.run(pages: all)
        #expect(report.pagesRead == 3 && report.pagesSkipped == 0)
        #expect(report.linesLearned == 3)
        #expect(store.profile.linesLearned == 3 && !store.profile.samples(for: "h").isEmpty)

        let relaunched = HandwritingBackfill(store: store, doneURL: url, pause: .zero, read: { page in
            await reads.add(page.pageID)
            return Self.page
        }, transcribe: Self.transcribe)
        #expect(await relaunched.pagesDone == Set(all.map(\.pageID)), "the pages read are remembered on disk")
        let again = await relaunched.run(pages: all + pages(1))
        #expect(again.pagesRead == 1 && again.pagesSkipped == 3, "only the new page is read")
        #expect(await reads.pages.count == 4)
    }

    @Test func aPageThatCantBeReadIsSkippedForGood() async {
        let store = HandwritingStore(url: nil)
        let backfill = HandwritingBackfill(store: store, doneURL: doneURL(), pause: .zero, read: { _ in nil }, transcribe: Self.transcribe)
        let all = pages(2)
        let report = await backfill.run(pages: all)
        #expect(report.pagesRead == 2 && report.linesLearned == 0)
        #expect(await backfill.pagesDone == Set(all.map(\.pageID)))
        #expect(store.profile.linesLearned == 0)
    }

    @Test func aCancelledRunKeepsWhatItReadAndResumes() async {
        let store = HandwritingStore(url: nil)
        let url = doneURL()
        let all = pages(4)
        let stopping = HandwritingBackfill(store: store, doneURL: url, pause: .zero, read: { page in
            // The app quitting while the second page is read.
            if page == all[1] { withUnsafeCurrentTask { $0?.cancel() } }
            return Self.page
        }, transcribe: Self.transcribe)
        let stopped = await Task { await stopping.run(pages: all) }.value
        #expect(stopped.pagesRead == 2)
        let resumed = HandwritingBackfill(store: store, doneURL: url, pause: .zero, read: { _ in Self.page }, transcribe: Self.transcribe)
        let rest = await resumed.run(pages: all)
        #expect(rest.pagesRead == 2 && rest.pagesSkipped == 2)
    }

    @Test func aTallPageIsReadInBands() {
        var strokes = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 60, y: 120), style: .init(xHeight: 24))
        strokes += InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 60, y: 900), style: .init(xHeight: 24))
        let bands = HandwritingBackfill.lines(on: PKDrawing(strokes: strokes), transcribe: Self.transcribe)
        #expect(bands.count == 2)
    }
}
