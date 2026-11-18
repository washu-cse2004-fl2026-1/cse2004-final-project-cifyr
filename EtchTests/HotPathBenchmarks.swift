import Foundation
import PencilKit
import Testing
import UIKit
@testable import Etch

// Timings for the work between a Pencil lift and idle, and for the taps that open things. Each line prints as
// "ETCH-BENCH <name> median=<ms> p95=<ms> n=<count> load=<1m/5m/15m>". Ceilings are loose so a loaded machine or a
// Debug (-Onone) build doesn't fail them; compare the printed numbers before and after a change instead.
@MainActor
@Suite(.serialized)
struct HotPathBenchmarks {
    // MARK: Per stroke

    // The session's whole commit for ordinary writing on a page already holding `count` strokes, plus the
    // PKDrawing(strokes:) rebuild the canvas pays for each one.
    @Test(arguments: [300, 1_000, 3_000])
    func strokeCommitOnAFullPage(strokes count: Int) {
        let page = BenchPage.make(count)
        // The harness writes a gesture trace line per stroke; the app does only with diagnostics on.
        for traced in [false, true] {
            commitWriting(on: page, count: count, traced: traced)
        }
    }

    private func commitWriting(on page: BenchPage.Page, count: Int, traced: Bool) {
        let harness = BenchHarness(traced: traced)
        harness.drawing = page.drawing
        let writing = BenchPage.lineOfWriting(at: CGPoint(x: 60, y: page.bounds.maxY + 50), strokes: 60)
        let clock = ContinuousClock()
        var commits: [Duration] = [], rebuilds: [Duration] = []
        var first: Duration = .zero
        for (index, stroke) in writing.enumerated() {
            let before = harness.drawing
            var after = PKDrawing()
            rebuilds.append(clock.measure { after = PKDrawing(strokes: before.strokes + [stroke]) })
            harness.drawing = after
            let took = clock.measure { harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: after) }
            if index == 0 { first = took } else { commits.append(took) }
        }
        harness.session.flushDeferred()
        let label = traced ? "-traced" : ""
        Bench.report("commit.first-stroke\(label)/\(count)", [first])
        let commit = Bench.report("commit.writing\(label)/\(count)", commits)
        if !traced { Bench.report("pk.rebuild-plus-one/\(count)", rebuilds) }
        #expect(harness.drawing.strokes.count == count + writing.count, "plain writing stays as written")
        #expect(commit.median < 500)
    }

    // What the main actor spends on one stroke's gesture trace line with diagnostics on (the file write is not
    // counted once it moves off the main actor).
    @Test func traceLinePerStroke() {
        let suite = "EtchBenchTrace-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: InkGestureTrace.enabledKey)
        let trace = InkGestureTrace(defaults: defaults, fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).jsonl"))
        let records = BenchPage.lineOfWriting(at: CGPoint(x: 60, y: 200), strokes: 60).map { stroke in
            InkGestureStrokeRecord(points: stroke.path.map(\.location), beganAt: 0, endedAt: 0.2)
        }
        let clock = ContinuousClock()
        let samples = records.map { record in
            clock.measure { trace.log("stroke", pageID: UUID(), fields: ["kind": "plain", "points": "\(record.points.count)"], strokes: [record]) }
        }
        let result = Bench.report("trace.log-stroke", samples)
        #expect(result.median < 500)
    }

    // Runs plain-writing commits on a 3000-stroke page for about ten seconds so a sampler can attach
    // (TEST_RUNNER_ETCH_BENCH_PROFILE=1 xcodebuild test ..., then `sample Etch 5`).
    @Test(.enabled(if: BenchPage.profiling))
    func profileWritingCommits() {
        let page = BenchPage.make(3_000)
        let writing = BenchPage.lineOfWriting(at: CGPoint(x: 60, y: page.bounds.maxY + 50), strokes: 60)
        let end = ContinuousClock.now + .seconds(10)
        var rounds = 0
        while ContinuousClock.now < end {
            let harness = BenchHarness(traced: false)
            harness.drawing = page.drawing
            harness.pencil(writing)
            harness.session.flushDeferred()
            rounds += 1
        }
        print("ETCH-BENCH profile rounds=\(rounds)")
    }

    // The second bar of "12+7=" below a full page: the equation check finds the stroke before it and gathers the ink
    // around it.
    @Test(arguments: [300, 1_000, 3_000])
    func equalsSignOnAFullPage(strokes count: Int) async {
        let page = BenchPage.make(count)
        let clock = ContinuousClock()
        var samples: [Duration] = []
        var offered = 0
        for _ in 0..<8 {
            let harness = BenchHarness(traced: false)
            // A reader that is never asked (no read ahead) lets the = be offered whatever ink is above it.
            harness.session.environment.mathReader = { { _, _ in throw CancellationError() } }
            harness.drawing = page.drawing
            let written = InkGestureSynthesizer.handwriting("12+7=", origin: CGPoint(x: 100, y: page.bounds.maxY + 80))
            harness.pencil(Array(written.dropLast()))
            let before = harness.drawing
            let after = PKDrawing(strokes: before.strokes + [written[written.count - 1]])
            harness.drawing = after
            samples.append(clock.measure { harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: after) })
            for _ in 0..<200 where harness.session.proposal?.mathStage != .offered { try? await Task.sleep(for: .milliseconds(10)) }
            if harness.session.proposal?.mathStage == .offered { offered += 1 }
        }
        let result = Bench.report("commit.equals-bar/\(count)", samples)
        print("ETCH-BENCH commit.equals-bar/\(count) offered \(offered) of 8")
        #expect(offered > 0, "the = was offered, so the timed path is the equation check")
        #expect(result.median < 1_000)
    }

    // A tick in a drawn box beside a word, on a page just opened (the record cache is cold): checklistLine reads a
    // record for every stroke on the page.
    @Test(arguments: [300, 1_000, 3_000])
    func tickOnAFullPage(strokes count: Int) {
        let page = BenchPage.make(count)
        let clock = ContinuousClock()
        var cold: [Duration] = [], warm: [Duration] = []
        var struck = 0
        for round in 0..<6 {
            let harness = BenchHarness(traced: false)
            harness.drawing = page.drawing
            let top = page.bounds.maxY + 80
            let box = InkGestureSynthesizer.polyline([
                CGPoint(x: 100, y: top), CGPoint(x: 126, y: top + 1), CGPoint(x: 125, y: top + 26), CGPoint(x: 101, y: top + 25), CGPoint(x: 100, y: top + 3)
            ])
            harness.pencil([box] + InkGestureSynthesizer.handwriting("buy milk", origin: CGPoint(x: 142, y: top + 22)))
            harness.session.flushDeferred()
            if round % 2 == 1 {
                // Warm: every stroke on the page already has its record.
                harness.pencil(InkGestureSynthesizer.handwriting("x", origin: CGPoint(x: 700, y: top + 200)))
                harness.session.flushDeferred()
            }
            let tick = CheckboxTests.tick(in: box.renderBounds)
            let before = harness.drawing
            let after = PKDrawing(strokes: before.strokes + [tick])
            harness.drawing = after
            let took = clock.measure { harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: after) }
            if round % 2 == 0 { cold.append(took) } else { warm.append(took) }
            if harness.drawing.strokes.count == after.strokes.count + 1 { struck += 1 }
        }
        Bench.report("commit.tick-cold/\(count)", cold)
        let result = Bench.report("commit.tick-warm/\(count)", warm)
        #expect(struck > 0, "the tick struck its line, so the timed path is the checklist one")
        #expect(result.median < 1_000)
    }

    // A quick zigzag over a word below a full page: the scratch-out compares it with the ink under it.
    @Test(arguments: [300, 1_000, 3_000])
    func scratchOutOnAFullPage(strokes count: Int) {
        let page = BenchPage.make(count)
        let clock = ContinuousClock()
        var samples: [Duration] = []
        var erased = 0
        for _ in 0..<6 {
            let harness = BenchHarness(traced: false)
            harness.drawing = page.drawing
            let word = InkGestureSynthesizer.handwriting("milk", origin: CGPoint(x: 140, y: page.bounds.maxY + 100))
            harness.pencil(word)
            harness.session.flushDeferred()
            let bounds = InkGestureSynthesizer.bounds(of: word)
            let wiggle = QuickWiggleEraseTests.wiggle(at: CGPoint(x: bounds.minX - 4, y: bounds.minY - 4), passes: 9,
                                                      amplitude: bounds.height + 8, width: bounds.width + 8, duration: 0.5)
            let before = harness.drawing
            let after = PKDrawing(strokes: before.strokes + [wiggle])
            harness.drawing = after
            samples.append(clock.measure { harness.session.strokeCommitted(pageID: harness.pageID, before: before, after: after) })
            if harness.drawing.strokes.count < before.strokes.count { erased += 1 }
        }
        let result = Bench.report("commit.scratch-out/\(count)", samples)
        #expect(erased > 0, "the zigzag erased the word, so the timed path is the scratch-out")
        #expect(result.median < 1_000)
    }

    // MARK: PencilKit copies, diffs and saves

    @Test(arguments: [300, 1_000, 3_000])
    func drawingCopiesDiffsAndSaves(strokes count: Int) throws {
        let page = BenchPage.make(count)
        let drawing = page.drawing
        let strokes = drawing.strokes
        let extra = InkGestureSynthesizer.tap(at: CGPoint(x: 40, y: page.bounds.maxY + 40))
        let appended = PKDrawing(strokes: strokes + [extra])
        var erasedStrokes = strokes
        erasedStrokes.remove(at: strokes.count / 2)
        let erased = PKDrawing(strokes: erasedStrokes)
        let copyA = PKDrawing(strokes: strokes), copyB = PKDrawing(strokes: strokes)
        let probe = CGRect(x: 200, y: page.bounds.midY, width: 80, height: 40)

        Bench.run("pk.strokes-getter/\(count)", iterations: 40) { blackhole(drawing.strokes.count) }
        Bench.run("pk.rebuild/\(count)", iterations: 40) { blackhole(PKDrawing(strokes: strokes).strokes.count) }
        Bench.run("pk.equal-distinct-copies/\(count)", iterations: 40) { blackhole(copyA == copyB) }
        Bench.run("pk.hasSameStrokes/\(count)", iterations: 40) { blackhole(copyA.hasSameStrokes(as: copyB)) }
        Bench.run("pk.renderBounds-scan/\(count)", iterations: 40) {
            var hits = 0
            for stroke in drawing.strokes where stroke.renderBounds.intersects(probe) { hits += 1 }
            blackhole(hits)
        }
        // A drawing rebuilt from the same strokes, as every commit's `after` is, measures its strokes' bounds afresh
        // (PencilKit's B-spline pass); a sample of strokeCommitted put 83% of its time here, in strokeRecords(near:).
        var fresh: [Duration] = []
        let clock = ContinuousClock()
        for _ in 0..<12 {
            let rebuilt = PKDrawing(strokes: strokes + [extra])
            fresh.append(clock.measure {
                var hits = 0
                for stroke in rebuilt.strokes where stroke.renderBounds.intersects(probe) { hits += 1 }
                blackhole(hits)
            })
        }
        Bench.report("pk.renderBounds-scan-rebuilt-drawing/\(count)", fresh)
        let known = Dictionary(uniqueKeysWithValues: strokes.map { ($0.id, $0.renderBounds) })
        Bench.run("bounds-by-id-scan/\(count)", iterations: 40) {
            var hits = 0
            for stroke in drawing.strokes where known[stroke.id]?.intersects(probe) == true { hits += 1 }
            blackhole(hits)
        }
        Bench.run("pk.id-set/\(count)", iterations: 40) { blackhole(Set(drawing.strokes.map(\.id)).count) }
        Bench.run("commit.diff-append/\(count)", iterations: 40) {
            blackhole(NotebookStrokeCommit(pageID: page.id, before: drawing, after: appended).addedStrokes.count)
        }
        Bench.run("commit.diff-erase/\(count)", iterations: 40) {
            blackhole(NotebookStrokeCommit(pageID: page.id, before: drawing, after: erased).removedStrokeIDs.count)
        }
        Bench.run("record.every-stroke/\(count)", iterations: 5, warmup: 1) {
            for stroke in strokes { blackhole(InkGestureSession.record(for: stroke).points.count) }
        }
        Bench.run("pk.creationDate-max/\(count)", iterations: 40) {
            blackhole(drawing.strokes.max(by: { $0.path.creationDate < $1.path.creationDate })?.id)
        }
        Bench.run("save.dataRepresentation/\(count)", iterations: 12) { blackhole(drawing.dataRepresentation().count) }
        let data = drawing.dataRepresentation()
        print("ETCH-BENCH save.bytes/\(count) \(data.count)")
        let load = Bench.run("load.PKDrawing-data/\(count)", iterations: 12) { blackhole((try? PKDrawing(data: data))?.strokes.count) }
        #expect(load.median < 2_000)
    }

    // Endless canvases hold ink shifted; the surface reads it back after each stroke PencilKit appends.
    @Test(arguments: [300, 1_000, 3_000])
    func surfaceReadsTheCanvasAfterAStroke(strokes count: Int) {
        let page = BenchPage.make(count)
        let surface = NotebookPageSurfaceView(pageID: page.id)
        surface.isEndless = true
        surface.setDrawing(page.drawing)
        blackhole(surface.drawing.strokes.count)
        let offset = NotebookCanvasLayout.canvasInkOffset
        let clock = ContinuousClock()
        var added: [Duration] = [], unchanged: [Duration] = []
        for index in 0..<30 {
            let x = offset + 60 + CGFloat(index) * 12
            let stroke = InkGestureSynthesizer.line(from: CGPoint(x: x, y: offset + page.bounds.maxY + 40), to: CGPoint(x: x + 8, y: offset + page.bounds.maxY + 70))
            surface.canvasView.drawing = PKDrawing(strokes: surface.canvasView.drawing.strokes + [stroke])
            added.append(clock.measure { blackhole(surface.drawing.strokes.count) })
            unchanged.append(clock.measure { blackhole(surface.drawing.strokes.count) })
        }
        let result = Bench.report("surface.drawing-after-stroke/\(count)", added)
        Bench.report("surface.drawing-unchanged/\(count)", unchanged)
        #expect(surface.drawing.strokes.count == count + 30)
        #expect(result.median < 1_000)
    }

    // Ways to add one stroke to a page drawing: a rebuild from every stroke, or PencilKit's own append.
    @Test(arguments: [300, 1_000, 3_000])
    func addingOneStroke(strokes count: Int) {
        let page = BenchPage.make(count)
        let drawing = page.drawing
        let strokes = drawing.strokes
        let canvas = PKCanvasView()
        canvas.drawing = drawing
        var index = 0
        func next() -> PKStroke {
            index += 1
            let x = 60 + CGFloat(index % 80) * 12
            return InkGestureSynthesizer.line(from: CGPoint(x: x, y: page.bounds.maxY + 40), to: CGPoint(x: x + 8, y: page.bounds.maxY + 70))
        }
        Bench.run("pk.rebuild-from-strokes-plus-one/\(count)", iterations: 30) { blackhole(PKDrawing(strokes: strokes + [next()])) }
        Bench.run("pk.appending-one/\(count)", iterations: 30) { blackhole(drawing.appending(PKDrawing(strokes: [next()]))) }
        Bench.run("pk.canvas-drawing-getter/\(count)", iterations: 30) { blackhole(canvas.drawing) }
        let same = drawing
        Bench.run("pk.equal-same-copy/\(count)", iterations: 30) { blackhole(same == drawing) }
        let appended = drawing.appending(PKDrawing(strokes: [next()]))
        Bench.run("pk.equal-appended/\(count)", iterations: 30) { blackhole(appended == drawing) }
        Bench.run("pk.strokes-ids/\(count)", iterations: 30) { blackhole(drawing.strokes.map(\.id).count) }
        // Each append joins another drawing's history; this shows whether a long session of writing slows it down.
        let clock = ContinuousClock()
        var chained = drawing, chain: [Duration] = []
        for _ in 0..<300 {
            let stroke = PKDrawing(strokes: [next()])
            chain.append(clock.measure { chained = chained.appending(stroke) })
        }
        Bench.report("pk.appending-chain-first30/\(count)", Array(chain.prefix(30)))
        Bench.report("pk.appending-chain-last30/\(count)", Array(chain.suffix(30)))
        let rebuilt = PKDrawing(strokes: chained.strokes)
        print("ETCH-BENCH pk.appending-chain-bytes/\(count) \(chained.dataRepresentation().count) rebuilt \(rebuilt.dataRepresentation().count)")
    }

    // MARK: Per touch

    // While the Pencil moves, the scratch preview checks the whole stroke so far every 120 ms (pencilDrawing).
    @Test(arguments: [300, 1_000, 3_000])
    func scratchPreviewCheckWhileDrawing(points count: Int) {
        let circle = BenchPage.circle(points: count)
        let zigzag = (0..<count).map { CGPoint(x: 100 + CGFloat($0) * 0.4, y: $0 % 12 < 6 ? 100 : 130) }
        Bench.run("touch.scratch-check-circle/\(count)pts", iterations: 30) {
            blackhole(InkShapeRecognizer.isLoopScratch(circle) || InkShapeRecognizer.isDenseScribble(circle))
        }
        let result = Bench.run("touch.scratch-check-zigzag/\(count)pts", iterations: 30) {
            blackhole(InkShapeRecognizer.isLoopScratch(zigzag) || InkShapeRecognizer.isDenseScribble(zigzag))
        }
        #expect(result.median < 500)
    }

    // MARK: Shapes

    @Test(arguments: [300, 1_000, 3_000])
    func shapeRecognitionOnALongStroke(points count: Int) {
        let circle = BenchPage.circle(points: count)
        Bench.run("shape.for-circle/\(count)pts", iterations: 20) { blackhole(InkShapeRecognizer.shape(for: circle) != nil) }
        Bench.run("shape.recovered-circle/\(count)pts", iterations: 20) { blackhole(InkShape.recovered(from: circle) != nil) }
        let stroke = InkGestureSynthesizer.polyline(circle)
        Bench.run("shape.finePoints/\(count)pts", iterations: 20) { blackhole(InkGestureSession.finePoints(of: stroke).count) }
        let result = Bench.run("shape.record/\(count)pts", iterations: 20) { blackhole(InkGestureSession.record(for: stroke).points.count) }

        // A held circle on the page snaps to a clean shape in the commit itself.
        let harness = BenchHarness(traced: false)
        let held = InkGestureSynthesizer.polyline(circle, hold: 0.6)
        let after = PKDrawing(strokes: [held])
        harness.drawing = after
        let took = ContinuousClock().measure { harness.session.strokeCommitted(pageID: harness.pageID, before: PKDrawing(), after: after, penHold: 0.6) }
        Bench.report("commit.held-circle/\(count)pts", [took])
        #expect(result.median < 500)
    }

    // MARK: Handwriting learning on the main actor

    @Test func handwritingObserveCopiesOnTheMainActor() {
        let strokes = BenchPage.lineOfWriting(at: CGPoint(x: 60, y: 200), strokes: 40)
        let result = Bench.run("handwriting.ink-copies/40-strokes", iterations: 30) {
            blackhole(strokes.map(HandwritingInk.init).count)
        }
        #expect(result.median < 200)
    }

    // What one re-render of a view full of hand-drawn icons (the island, the ink menu, switcher rows) spends making
    // their strokes: drawn afresh, as every Canvas did, and from the cache.
    @Test func iconRedraws() {
        let icons = GraphiteIconName.allCases
        Bench.run("icons.drawn/\(icons.count)", iterations: 30) {
            for name in icons { blackhole(GraphiteIcons.drawnPasses(for: name, seed: "bench").count) }
        }
        Bench.run("icons.cached/\(icons.count)", iterations: 30) {
            for name in icons { blackhole(GraphiteIcons.passes(for: name, seed: "bench").count) }
        }
    }

    // MARK: Library

    // The switcher's index and the editor's page lookup (run on every editor body) for a library of `count`
    // notebooks of 12 pages, and the library file written on every open.
    @Test(arguments: [50, 300, 1_000])
    func libraryIndexAndLookup(notebooks count: Int) throws {
        var library = LibrarySnapshot()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        library.folders = (0..<12).map { NotebookFolder(id: UUID(), name: "Folder \($0)", parentID: nil, createdAt: base) }
        let subjects = ["Biology", "Chemistry", "Calculus", "History", "Physics", "Spanish", "Lab", "Reading"]
        library.notebooks = (0..<count).map { index in
            var notebook = Notebook.make(name: "\(subjects[index % subjects.count]) \(index)", folderID: index % 3 == 0 ? nil : library.folders[index % 12].id,
                                         now: base.addingTimeInterval(Double(index) * 60))
            notebook.pages = (0..<12).map { NotePage.make(order: 11 - $0) }
            notebook.lastOpenedAt = index % 4 == 0 ? base.addingTimeInterval(Double(index) * 90) : nil
            return notebook
        }
        let open = library.notebooks[count / 2].id
        Bench.run("binder.front/\(count)", iterations: 30) { blackhole(BinderIndex.groups(for: library, current: open, place: .front, query: "").count) }
        Bench.run("binder.folder/\(count)", iterations: 30) {
            blackhole(BinderIndex.groups(for: library, current: open, place: .folder(library.folders[1].id), query: "").count)
        }
        let search = Bench.run("binder.search/\(count)", iterations: 30) {
            blackhole(BinderIndex.groups(for: library, current: open, place: .front, query: "chm").count)
        }
        // The switcher's cached index: a re-render that changed nothing, and typing (each query new, names read once).
        let index = BinderIndexCache()
        Bench.run("binder.front-rerender/\(count)", iterations: 30) {
            blackhole(index.groups(for: library, current: open, place: .front, query: "").count)
        }
        let typed = ["c", "ch", "chm", "chem", "chemi", "chemis"]
        var keystroke = 0
        Bench.run("binder.search-keystroke/\(count)", iterations: 30) {
            keystroke += 1
            blackhole(index.groups(for: library, current: open, place: .front, query: typed[keystroke % typed.count]).count)
        }

        let cache = OrderedPagesCache()
        blackhole(cache.lookup(open, in: library).pages.count)
        Bench.run("pages-cache.unchanged/\(count)", iterations: 60) { blackhole(cache.lookup(open, in: library).pages.count) }
        var other = library
        other.notebooks[0].name = "Renamed"
        var flip = false
        Bench.run("pages-cache.other-notebook-changed/\(count)", iterations: 60) {
            flip.toggle()
            blackhole(cache.lookup(open, in: flip ? other : library).pages.count)
        }
        Bench.run("library.encode/\(count)", iterations: 10) { blackhole((try? JSONEncoder().encode(library))?.count) }
        let data = try JSONEncoder().encode(library)
        Bench.run("library.decode/\(count)", iterations: 10) { blackhole((try? JSONDecoder().decode(LibrarySnapshot.self, from: data))?.notebooks.count) }
        #expect(search.median < 500)
    }

    // One notebook with many pages: the editor's page order after a page of it changes.
    @Test(arguments: [100, 500])
    func pageOrderForALongNotebook(pages count: Int) {
        var library = LibrarySnapshot()
        var notebook = Notebook.make(name: "Long")
        notebook.pages = (0..<count).map { NotePage.make(order: count - 1 - $0) }
        library.notebooks = [notebook]
        var touched = library
        touched.notebooks[0].pages[count / 2].title = "Touched"
        let cache = OrderedPagesCache()
        var flip = false
        let result = Bench.run("pages-cache.own-page-changed/\(count)pages", iterations: 40) {
            flip.toggle()
            blackhole(cache.lookup(notebook.id, in: flip ? touched : library).pages.count)
        }
        #expect(result.median < 500)
    }
}

// GestureHarness's session and page, with the gesture trace off as it is in the app unless diagnostics are on.
@MainActor
final class BenchHarness {
    let tools: InkToolState
    let history = EditorHistoryController()
    let session: InkGestureSession
    let pageID = UUID()
    var drawing = PKDrawing()

    init(traced: Bool) {
        let suite = "EtchBench-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(traced, forKey: InkGestureTrace.enabledKey)
        tools = InkToolState(defaults: defaults)
        session = InkGestureSession(
            tools: tools,
            history: history,
            recognizer: DelayedRecognizer(text: "", delay: .zero),
            trace: InkGestureTrace(defaults: defaults, fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).jsonl"))
        )
        session.environment = InkGestureSession.Environment(
            drawing: { [unowned self] _ in drawing },
            applyDrawing: { [unowned self] updated, _ in drawing = updated }
        )
        session.remoteMathPause = .zero
    }

    func pencil(_ strokes: [PKStroke]) {
        for stroke in strokes {
            let before = drawing
            let after = PKDrawing(strokes: before.strokes + [stroke])
            drawing = after
            session.strokeCommitted(pageID: pageID, before: before, after: after)
        }
    }
}

// Pages of synthesized writing laid out in rows and columns, as dense as a full lecture page.
@MainActor
enum BenchPage {
    struct Page {
        let id = UUID()
        let drawing: PKDrawing
        let bounds: CGRect
    }

    private static var made: [Int: Page] = [:]
    // Set true locally to run profileWritingCommits; left off so the suite stays quick.
    nonisolated static let profiling = false

    static func make(_ count: Int) -> Page {
        if let page = made[count] { return page }
        let phrase = "the quick brown fox jumps over"
        let width = InkGestureSynthesizer.bounds(of: InkGestureSynthesizer.handwriting(phrase, origin: .zero)).width
        let columns = max(1, Int(1_400 / (width + 40)))
        var strokes: [PKStroke] = []
        var slot = 0
        while strokes.count < count {
            let origin = CGPoint(x: 60 + CGFloat(slot % columns) * (width + 40), y: 120 + CGFloat(slot / columns) * 48)
            strokes += InkGestureSynthesizer.handwriting(phrase, origin: origin)
            slot += 1
        }
        strokes = Array(strokes.prefix(count))
        let page = Page(drawing: PKDrawing(strokes: strokes), bounds: InkGestureSynthesizer.bounds(of: strokes))
        made[count] = page
        return page
    }

    static func lineOfWriting(at origin: CGPoint, strokes count: Int) -> [PKStroke] {
        var strokes: [PKStroke] = []
        var x = origin.x
        let words = ["notes", "on", "membrane", "transport", "and", "signals"]
        var index = 0
        while strokes.count < count {
            let word = InkGestureSynthesizer.handwriting(words[index % words.count], origin: CGPoint(x: x, y: origin.y))
            strokes += word
            x = InkGestureSynthesizer.bounds(of: word).maxX + 24
            index += 1
        }
        return Array(strokes.prefix(count))
    }

    static func circle(points count: Int) -> [CGPoint] {
        (0..<count).map { index in
            let t = CGFloat(index) / CGFloat(count) * 2 * .pi
            let radius = 200 + sin(t * 7) * 3
            return CGPoint(x: 500 + cos(t) * radius, y: 500 + sin(t) * radius)
        }
    }
}

enum Bench {
    struct Result {
        let median: Double
        let p95: Double
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    static var load: String {
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        return String(format: "%.1f/%.1f/%.1f", loads[0], loads[1], loads[2])
    }

    @discardableResult
    static func report(_ name: String, _ samples: [Duration]) -> Result {
        let sorted = samples.map(milliseconds).sorted()
        guard !sorted.isEmpty else { return Result(median: 0, p95: 0) }
        let median = sorted[sorted.count / 2]
        let p95 = sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
        print(String(format: "ETCH-BENCH %@ median=%.3fms p95=%.3fms n=%d load=%@", name, median, p95, sorted.count, load))
        return Result(median: median, p95: p95)
    }

    @MainActor
    @discardableResult
    static func run(_ name: String, iterations: Int, warmup: Int = 2, _ body: () -> Void) -> Result {
        for _ in 0..<warmup { body() }
        let clock = ContinuousClock()
        var samples: [Duration] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations { samples.append(clock.measure(body)) }
        return report(name, samples)
    }
}

// Keeps a measured result alive so the work isn't optimized away in a Release build.
@inline(never)
func blackhole<T>(_ value: T) {
    withExtendedLifetime(value) {}
}
