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

    private static let page = PKDrawing(strokes: written("hello", at: CGPoint(x: 60, y: 120)))

    // Each page its own writing: the hand learns one sample of the very same ink only once.
    private static func page(for page: HandwritingBackfill.Page) -> PKDrawing {
        PKDrawing(strokes: written("hello", at: CGPoint(x: 60, y: 120), seed: UInt64(truncatingIfNeeded: page.pageID.hashValue) | 1))
    }

    // Synthesized letters given a pencil's tilt and an uneven pace, as the writer's own ink has.
    static func written(_ text: String, at origin: CGPoint, seed: UInt64? = nil) -> [PKStroke] {
        var style = InkGestureSynthesizer.Style(xHeight: 24)
        if let seed { style.seed = seed }
        return InkGestureSynthesizer.handwriting(text, origin: origin, style: style).map { stroke in
            let points = stroke.path.enumerated().map { index, point in
                PKStrokePoint(location: point.location, timeOffset: point.timeOffset * (1 + 0.1 * Double(index % 3)),
                              size: point.size, opacity: point.opacity, force: point.force, azimuth: 0.8, altitude: 1.1)
            }
            return PKStroke(ink: stroke.ink, path: PKStrokePath(controlPoints: points, creationDate: stroke.path.creationDate))
        }
    }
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
            return Self.page(for: page)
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

    // Found in review: when an old hand was set aside (a version bump), its done list stayed, so the new hand never
    // read the pages it was learned from.
    @Test func pagesAreReadAgainForAHandThatStartedFresh() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "etch-fresh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let profileURL = folder.appending(path: "profile.json")
        let url = folder.appending(path: "backfilled.json")
        let all = pages(2)
        _ = await HandwritingBackfill(store: HandwritingStore(url: nil), doneURL: url, pause: .zero, read: { _ in Self.page },
                                      transcribe: Self.transcribe).run(pages: all)

        var old = HandwritingProfile()
        old.version = HandwritingProfile.currentVersion - 1
        try JSONEncoder().encode(old).write(to: profileURL)
        let fresh = HandwritingStore(url: profileURL)
        #expect(fresh.startedFresh)
        let again = await HandwritingBackfill(store: fresh, doneURL: url, pause: .zero, read: { _ in Self.page },
                                              transcribe: Self.transcribe).run(pages: all)
        #expect(again.pagesRead == 2)

        let reopened = HandwritingStore(url: profileURL)
        #expect(!reopened.startedFresh)
        let third = await HandwritingBackfill(store: reopened, doneURL: url, pause: .zero, read: { _ in Self.page },
                                              transcribe: Self.transcribe).run(pages: all)
        #expect(third.pagesRead == 0, "read once for the new hand, then done")
    }

    // Found in review: a hand file that couldn't be read at launch (still locked, say) loaded as empty and the next save
    // replaced it.
    @Test func aHandThatCouldntBeReadIsntSavedOver() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "etch-locked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "profile.json")
        var learned = HandwritingProfile()
        learned.linesLearned = 12
        let saved = try JSONEncoder().encode(learned)
        try saved.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let store = HandwritingStore(url: url)
        #expect(!store.startedFresh)
        #expect(store.profile.linesLearned == 0, "it couldn't be read")
        store.reset()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == saved)
    }

    @Test func aTallPageIsReadInBands() {
        let strokes = Self.written("hello", at: CGPoint(x: 60, y: 120)) + Self.written("hello", at: CGPoint(x: 60, y: 900))
        let bands = HandwritingBackfill.lines(on: PKDrawing(strokes: strokes), transcribe: Self.transcribe)
        #expect(bands.count == 2)
    }

    // Found in review: the backfill read answers and dictation Etch had written and taught the hand its own letters.
    @Test func inkEtchWroteIsNotLearned() throws {
        let etch = InkGestureSynthesizer.handwriting("hello", origin: CGPoint(x: 60, y: 900), style: .init(xHeight: 24))
        let saved = try PKDrawing(data: PKDrawing(strokes: Self.written("hello", at: CGPoint(x: 60, y: 120)) + etch).dataRepresentation())
        let etchMarked = saved.strokes.suffix(etch.count).allSatisfy { InkGestureSynthesizer.isSynthesized($0) }
        let writerMarked = saved.strokes.prefix(saved.strokes.count - etch.count).contains { InkGestureSynthesizer.isSynthesized($0) }
        #expect(etchMarked, "the mark survives saving")
        #expect(!writerMarked)
        #expect(HandwritingBackfill.lines(on: saved, transcribe: Self.transcribe).count == 1)
        #expect(HandwritingBackfill.lines(on: PKDrawing(strokes: etch), transcribe: Self.transcribe).isEmpty)
    }

    // A finger is upright too, but its pace changes along the stroke.
    @Test func aFingerStrokeIsTheWriters() {
        let points = (0..<12).map { index in
            PKStrokePoint(location: CGPoint(x: Double(index * index), y: 10), timeOffset: Double(index) * 0.01,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
        #expect(!InkGestureSynthesizer.isSynthesized(stroke))
    }
}
