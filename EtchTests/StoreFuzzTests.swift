import PencilKit
import Testing
import UIKit
@testable import Etch

// Random runs of the store's ink and page operations against a temp library, checking after every step that the store
// hands back the newest ink for each page, and at the end that disk holds exactly that ink and page order.
@MainActor
struct StoreFuzzTests {
    struct SeededRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private final class Model {
        var expected: [UUID: [UUID]] = [:]
    }

    private static func ids(_ drawing: PKDrawing) -> [UUID] { drawing.strokes.map(\.id) }

    @Test(arguments: Array(UInt64(1)...8))
    func inkAndPagesSurviveRandomEditing(seed: UInt64) async throws {
        var random = SeededRandom(state: seed)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository, autosaveInterval: .milliseconds(150))
        await store.load()
        let first = try #require(await store.createNotebook(name: "Fuzz A", paper: .ruled))
        let second = try #require(await store.createNotebook(name: "Fuzz B", paper: .grid))
        let notebooks = [first, second]
        let model = Model()
        var drawings: [UUID: PKDrawing] = [:]
        var deleted: [(notebookID: UUID, page: NotePage, index: Int)] = []
        var pending: [Task<Void, Never>] = []

        func pages(_ notebookID: UUID) -> [NotePage] {
            store.library.notebooks.first { $0.id == notebookID }?.pages.sorted { $0.order < $1.order } ?? []
        }
        func nextDrawing(for pageID: UUID) -> PKDrawing {
            var strokes = drawings[pageID]?.strokes ?? []
            if !strokes.isEmpty, Int.random(in: 0..<4, using: &random) == 0 {
                strokes.remove(at: Int.random(in: 0..<strokes.count, using: &random))
            } else {
                let y = CGFloat(Int.random(in: 20..<900, using: &random))
                strokes.append(InkGestureSynthesizer.line(from: CGPoint(x: 20, y: y), to: CGPoint(x: 300, y: y + 4)))
            }
            let drawing = PKDrawing(strokes: strokes)
            drawings[pageID] = drawing
            return drawing
        }

        for step in 0..<70 {
            let notebookID = notebooks[Int.random(in: 0..<notebooks.count, using: &random)]
            let shown = pages(notebookID)
            guard let page = shown.randomElement(using: &random) else { continue }
            switch Int.random(in: 0..<11, using: &random) {
            case 0, 1, 2:
                let drawing = nextDrawing(for: page.id)
                model.expected[page.id] = Self.ids(drawing)
                store.scheduleDrawingSave(notebookID: notebookID, pageID: page.id, drawing: drawing)
            case 3:
                let drawing = nextDrawing(for: page.id)
                // Started now, finished whenever: the store sets the newest ink before its first await.
                pending.append(Task { @MainActor in
                    model.expected[page.id] = Self.ids(drawing)
                    await store.saveDrawingImmediately(notebookID: notebookID, pageID: page.id, drawing: drawing)
                })
            case 4:
                if let removed = await store.deletePage(notebookID: notebookID, pageID: page.id) {
                    deleted.append((notebookID, removed.page, removed.index))
                }
            case 5:
                if let restore = deleted.popLast() {
                    await store.restorePage(restore.page, at: restore.index, notebookID: restore.notebookID)
                }
            case 6:
                _ = await store.insertPage(into: notebookID, at: Int.random(in: 0...shown.count, using: &random))
            case 7:
                await store.movePage(notebookID: notebookID, pageID: page.id, to: Int.random(in: 0..<shown.count, using: &random))
            case 8:
                await store.openNotebook(id: notebooks.randomElement(using: &random)!)
            case 9:
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...500, using: &random)))
            default:
                await store.saveUnsavedDrawings(reason: "fuzz step \(step)", whileWriting: Bool.random(using: &random))
            }
            // Whatever is in flight, a read gives the newest ink handed to the store. Saves started as tasks finish
            // first on some steps, so the rest of the run still overlaps them.
            guard Bool.random(using: &random) else { continue }
            for task in pending { await task.value }
            pending.removeAll()
            for (pageID, strokeIDs) in model.expected {
                guard let owner = notebooks.first(where: { id in store.library.notebooks.first { $0.id == id }?.pages.contains { $0.id == pageID } == true })
                        ?? deleted.first(where: { $0.page.id == pageID })?.notebookID else { continue }
                let read = try #require(await store.readDrawing(notebookID: owner, pageID: pageID))
                #expect(Self.ids(read) == strokeIDs, "seed \(seed) step \(step): page \(pageID) reads back its newest ink")
            }
        }
        for task in pending { await task.value }
        await store.saveUnsavedDrawings(reason: "fuzz end")
        #expect(!store.hasUnsavedDrawings)

        let reloaded = try await repository.loadLibrary()
        for notebookID in notebooks {
            let onDisk = reloaded.notebooks.first { $0.id == notebookID }?.pages.sorted { $0.order < $1.order }.map(\.id)
            #expect(onDisk == pages(notebookID).map(\.id), "seed \(seed): the page order on disk is the one shown")
            #expect(pages(notebookID).map(\.order) == Array(0..<pages(notebookID).count), "orders stay contiguous")
        }
        let fresh = AppStore(repository: NoteRepository(rootURL: root))
        await fresh.load()
        for (pageID, strokeIDs) in model.expected {
            guard let owner = notebooks.first(where: { id in reloaded.notebooks.first { $0.id == id }?.pages.contains { $0.id == pageID } == true })
                    ?? deleted.first(where: { $0.page.id == pageID })?.notebookID else { continue }
            let saved = try #require(await fresh.readDrawing(notebookID: owner, pageID: pageID))
            #expect(Self.ids(saved) == strokeIDs, "seed \(seed): page \(pageID) on disk is the ink last shown")
        }
    }
}

// Random Pencil touches whose strokes land before or after the lift (as on an iPad), mixed with the editor's updates
// and app changes between strokes: every stroke is committed once, as the writer's, and the editor ends holding
// exactly what the canvas shows.
@MainActor
struct CanvasFuzzTests {
    private final class Editor {
        var drawing = PKDrawing()
        var commits: [NotebookStrokeCommit] = []
    }

    @Test(arguments: [NotebookCanvasMode.pages, .canvas], Array(UInt64(1)...6))
    func everyStrokeIsCommittedOnceAndTheEditorMatchesTheCanvas(mode: NotebookCanvasMode, seed: UInt64) async throws {
        var random = StoreFuzzTests.SeededRandom(state: seed)
        let page = NotePage.make(order: 0)
        var tool = DrawingToolKind.pen
        var configuration: DrawingToolConfiguration { DrawingToolConfiguration(kind: tool, color: .black, width: 4, fingerDrawing: false) }
        let container = PagedNotebookCanvasContainerView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1366))
        let editor = Editor()
        func show() {
            container.update(pages: [NotebookCanvasPage(page: page, drawing: editor.drawing, assetURL: nil)], mode: mode, configuration: configuration)
        }
        container.update(pages: [NotebookCanvasPage(page: page, drawing: PageDrawingLoad.empty, assetURL: nil)], mode: mode, configuration: configuration)
        editor.drawing = PageDrawingLoad.empty
        container.layoutIfNeeded()
        let canvas = try #require(container.pageViews[page.id]?.canvasView)
        container.onDrawingChanged = { _, drawing in editor.drawing = drawing }
        container.onStrokeCommitted = { pageID, before, after, _ in
            editor.commits.append(NotebookStrokeCommit(pageID: pageID, before: before, after: after))
        }

        var written: [UUID] = []
        var appAdded: Set<UUID> = []
        var erased: [UUID] = []
        // When each touch whose stroke hasn't landed began: PencilKit dates a stroke from its touch's start.
        var awaitingLanding: [Date] = []
        var down = false
        func land() {
            let y = CGFloat(Int.random(in: 40..<1200, using: &random))
            let stroke = InkGestureSynthesizer.line(from: CGPoint(x: 60, y: y), to: CGPoint(x: 300, y: y + 3), start: awaitingLanding.removeFirst())
            written.append(stroke.id)
            canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes + [stroke])
        }

        for step in 0..<120 {
            switch Int.random(in: 0..<7, using: &random) {
            case 0 where !down:
                container.canvasViewDidBeginUsingTool(canvas)
                down = true
                if tool == .pen { awaitingLanding.append(Date()) }
            case 1 where down:
                container.canvasViewDidEndUsingTool(canvas)
                down = false
            case 2 where !awaitingLanding.isEmpty:
                land()
            case 2 where down && tool == .eraser && !canvas.drawing.strokes.isEmpty:
                var strokes = canvas.drawing.strokes
                erased.append(strokes.remove(at: Int.random(in: 0..<strokes.count, using: &random)).id)
                canvas.drawing = PKDrawing(strokes: strokes)
            case 6 where !down:
                // A Pencil double-tap between strokes, even before the last one has landed.
                tool = tool == .pen ? .eraser : .pen
                show()
            case 3:
                show()
            case 4 where !container.hasInkInFlight:
                // The app's own change between strokes (a gesture's cleanup, an undo): taken from or added to the page.
                var strokes = editor.drawing.strokes
                if !strokes.isEmpty, Bool.random(using: &random) {
                    strokes.remove(at: Int.random(in: 0..<strokes.count, using: &random))
                } else {
                    let added = InkGestureSynthesizer.tap(at: CGPoint(x: 700, y: CGFloat(step * 9 + 30)))
                    appAdded.insert(added.id)
                    strokes.append(added)
                }
                editor.drawing = PKDrawing(strokes: strokes)
                container.applyDrawing(editor.drawing, to: page.id)
            case 5:
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...80, using: &random)))
            default:
                break
            }
            #expect(editor.drawing.strokes.map(\.id) == canvas.drawing.strokes.map(\.id), "seed \(seed) step \(step): the editor holds what the canvas shows")
        }
        if down { container.canvasViewDidEndUsingTool(canvas) }
        while !awaitingLanding.isEmpty { land() }
        try await Task.sleep(for: .milliseconds(650))
        show()

        let committed = editor.commits.flatMap { $0.addedStrokes.map(\.id) }
        let removed = editor.commits.flatMap(\.removedStrokeIDs)
        // A stroke written and erased within one interaction (an eraser touch begun before the pen's stroke landed)
        // nets to nothing, so it is in no commit at all.
        let erasedAtOnce = Set(written).subtracting(committed)
        #expect(committed.count == Set(committed).count, "seed \(seed): no stroke is committed twice")
        #expect(committed.filter { written.contains($0) } == written.filter { !erasedAtOnce.contains($0) }, "seed \(seed): written strokes commit in order")
        #expect(erasedAtOnce.isSubset(of: erased), "seed \(seed): every written stroke is committed unless the writer erased it at once")
        #expect(Set(removed) == Set(erased).subtracting(erasedAtOnce), "seed \(seed): only the writer's erasing is theirs")
        #expect(committed.allSatisfy { !appAdded.contains($0) }, "seed \(seed): the app's additions are never the writer's")
        #expect(editor.drawing.strokes.map(\.id) == canvas.drawing.strokes.map(\.id), "seed \(seed): the editor ends with the canvas's ink")
    }
}
