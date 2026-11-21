import Foundation
import OSLog
import PencilKit

private let backfillLog = Logger(subsystem: "com.cadenwarren.etch", category: "handwriting-backfill")

// Teaches the learned hand from pages written before it watched, once per page, in the background. On the writer's
// 161 pages, 46 lines (what live writing had taught) beat the stock letter for 13 of 47 letters; all 552 lines, 37.
// Pages are remembered by ID in `doneURL`, so a quit resumes where it stopped and nothing is read twice; ink written
// since is learned live by HandwritingObserver.
actor HandwritingBackfill {
    struct Page: Sendable, Hashable {
        let notebookID: UUID
        let pageID: UUID
    }

    struct Report: Equatable, Sendable {
        var pagesRead = 0
        var pagesSkipped = 0
        var linesLearned = 0
    }

    typealias Reader = @Sendable (Page) async -> PKDrawing?
    typealias Transcriber = @Sendable ([HandwritingInk]) -> [HandwritingLine]

    static let defaultDoneURL: URL? = HandwritingStore.defaultURL?.deletingLastPathComponent().appendingPathComponent("backfilled.json")
    // Vision reads a few lines at a time, as the observer's block around the latest stroke.
    static let bandHeight: CGFloat = 240
    static let bandStrokeLimit = 200
    // Room between pages for the writer's own work, and how many pages pass between saves of the done list.
    static let pause: Duration = .milliseconds(150)
    static let saveEvery = 10

    private let store: HandwritingStore
    private let doneURL: URL?
    private let read: Reader
    private let transcribe: Transcriber
    private let pause: Duration
    private var done: Set<UUID>

    init(store: HandwritingStore, doneURL: URL? = defaultDoneURL, pause: Duration = HandwritingBackfill.pause,
         read: @escaping Reader, transcribe: @escaping Transcriber = { HandwritingSegmenter.transcribe($0) }) {
        self.store = store
        self.doneURL = doneURL
        self.read = read
        self.transcribe = transcribe
        self.pause = pause
        var read = Self.loadDone(from: doneURL)
        if store.startedFresh, !read.isEmpty {
            backfillLog.notice("The learned hand started fresh; reading the \(read.count) pages read for the old one again")
            read = []
            Self.save(read, to: doneURL)
        }
        done = read
    }

    var pagesDone: Set<UUID> { done }

    // Reads every page not read before, in the order given; stops early when the task is cancelled.
    @discardableResult
    func run(pages: [Page]) async -> Report {
        var report = Report()
        let waiting = pages.filter { !done.contains($0.pageID) }
        report.pagesSkipped = pages.count - waiting.count
        guard !waiting.isEmpty else {
            backfillLog.info("Every one of \(pages.count) pages was already read for the learned hand")
            return report
        }
        backfillLog.info("Reading \(waiting.count) earlier pages for the learned hand (\(report.pagesSkipped) already read)")
        let started = ContinuousClock.now
        for page in waiting {
            guard !Task.isCancelled else { break }
            if let drawing = await read(page) {
                let lines = await Task.detached(priority: .background) { [transcribe] in Self.lines(on: drawing, transcribe: transcribe) }.value
                let learned = store.learn(lines).filter { !$0.learned.isEmpty }.count
                report.linesLearned += learned
                backfillLog.debug("Page \(page.pageID.uuidString, privacy: .public): \(lines.count) lines read, \(learned) taught the hand")
            } else {
                backfillLog.error("Page \(page.pageID.uuidString, privacy: .public) of notebook \(page.notebookID.uuidString, privacy: .public) couldn't be read; skipping it for good")
            }
            done.insert(page.pageID)
            report.pagesRead += 1
            if report.pagesRead % Self.saveEvery == 0 { saveDone() }
            try? await Task.sleep(for: pause)
        }
        saveDone()
        backfillLog.info("Read \(report.pagesRead) earlier pages in \(String(describing: ContinuousClock.now - started), privacy: .public): \(report.linesLearned) lines taught the hand")
        return report
    }

    // The page in bands a few lines tall, each read as lines of known text. Ink Etch wrote is left out: Vision reads
    // it easily, and learning it would teach the hand its own letters.
    static func lines(on drawing: PKDrawing, transcribe: Transcriber = { HandwritingSegmenter.transcribe($0) }) -> [HandwritingLine] {
        var found: [HandwritingLine] = []
        let written = drawing.strokes.filter { !InkGestureSynthesizer.isSynthesized($0) }
        if written.count < drawing.strokes.count {
            backfillLog.debug("Leaving out \(drawing.strokes.count - written.count) strokes Etch wrote")
        }
        let bounds = written.reduce(CGRect.null) { $0.union($1.renderBounds) }
        guard !bounds.isNull else { return [] }
        var top = bounds.minY
        while top < bounds.maxY {
            let band = written.filter { $0.renderBounds.midY >= top && $0.renderBounds.midY < top + bandHeight }
            top += bandHeight
            guard band.count >= 3, band.count <= bandStrokeLimit else { continue }
            found += transcribe(band.map(HandwritingInk.init))
        }
        return found
    }

    private func saveDone() { Self.save(done, to: doneURL) }

    private static func save(_ done: Set<UUID>, to doneURL: URL?) {
        guard let doneURL else { return }
        do {
            try FileManager.default.createDirectory(at: doneURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(done.map(\.uuidString).sorted()).write(to: doneURL, options: .atomic)
        } catch {
            backfillLog.error("Couldn't save the \(done.count) pages read at \(doneURL.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    private static func loadDone(from url: URL?) -> Set<UUID> {
        guard let url else { return [] }
        do {
            let ids = try JSONDecoder().decode([String].self, from: Data(contentsOf: url))
            return Set(ids.compactMap(UUID.init(uuidString:)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        } catch {
            backfillLog.error("Couldn't read the pages already read at \(url.path, privacy: .public); reading them again: \(String(reflecting: error), privacy: .public)")
            return []
        }
    }
}
