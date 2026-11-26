import Combine
import PDFKit
import PencilKit
import Testing
import UIKit
@testable import Etch

@MainActor
struct AppStoreTests {
    @Test func firstLaunchOpensQuickNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))

        await store.load()

        #expect(store.selectedNotebook?.isQuickNote == true)
        #expect(store.selectedNotebook?.name == "Quick Notes")
        #expect(store.library.notebooks.count == 1)
        #expect(store.selectedNotebook?.lastOpenedAt != nil)
    }

    // Each library write used to wake sync, so applying a round's merge, or opening a notebook, scheduled a round that
    // found nothing; and opening wrote library.json twice when ink was waiting.
    @Test func onlyChangesSyncCanSendWakeIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        var changes = 0
        store.onLocalChange = { changes += 1 }
        let id = try #require(await store.createNotebook(name: "Biology"))
        #expect(changes == 1)
        await store.openNotebook(id: id)
        #expect(changes == 1, "the open time never syncs")

        var merged = store.library
        let index = try #require(merged.notebooks.firstIndex { $0.id == id })
        merged.notebooks[index].name = "Cells"
        _ = try await store.applySyncedLibrary(expected: store.library, merged: merged, touched: [], reloadOpenNotebook: false)
        #expect(store.selectedNotebook?.name == "Cells")
        #expect(changes == 1, "sync's own merge has nothing to send back")

        let page = try #require(store.selectedNotebook?.pages.first?.id)
        store.scheduleDrawingSave(notebookID: id, pageID: page, drawing: PKDrawing(strokes: InkGestureSynthesizer.handwriting("hi", origin: CGPoint(x: 80, y: 120))))
        let quickNotes = try #require(store.library.notebooks.first(where: \.isQuickNote)?.id)
        changes = 0
        await store.openNotebook(id: quickNotes)
        #expect(changes == 2, "the page's save and one library write recording it with the open time")
    }

    // No home screen: a launch goes back to the notebook open last, never a second Quick Notes.
    @Test func aLaunchReopensTheLastNotebookAndMakesNoSecondQuickNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = AppStore(repository: NoteRepository(rootURL: root))
        await first.load()
        let other = try #require(await first.createNotebook(name: "MEC", paper: .ruled))
        // Opening dates are saved to the second.
        try await Task.sleep(for: .seconds(1.1))
        await first.openNotebook(id: other)
        #expect(first.selectedNotebookID == other)

        let relaunched = AppStore(repository: NoteRepository(rootURL: root))
        await relaunched.load()

        #expect(relaunched.selectedNotebookID == other)
        #expect(relaunched.library.notebooks.filter(\.isQuickNote).count == 1, "launching again never makes a second one")
    }

    @Test func deletingTheOpenNotebookGoesBackToQuickNotesWhichCannotBeDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let quick = try #require(store.selectedNotebookID)
        let doomed = try #require(await store.createNotebook(name: "Doomed"))
        await store.openNotebook(id: doomed)

        await store.deleteNotebook(id: doomed)
        #expect(store.selectedNotebookID == quick)

        await store.deleteNotebook(id: quick)
        #expect(store.library.notebooks.contains { $0.id == quick })
        #expect(store.selectedNotebookID == quick)
    }

    @Test func createsMovesAndPersistsNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        await store.createFolder(name: "School")
        let folderID = try #require(store.library.folders.first?.id)
        let notebookID = try #require(await store.createNotebook(name: "Linear Algebra", paper: .grid))

        await store.moveNotebook(id: notebookID, to: folderID)
        let reloaded = try await repository.loadLibrary()

        #expect(reloaded.notebooks.first(where: { $0.id == notebookID })?.folderID == folderID)
        #expect(reloaded.notebooks.first(where: { $0.id == notebookID })?.pages.count == 1)
    }

    @Test func renamedFolderKeepsItsNotebooks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let folderID = try #require(await store.createFolder(name: "School"))
        let notebookID = try #require(await store.createNotebook(name: "Biology", paper: .ruled))
        await store.moveNotebook(id: notebookID, to: folderID)

        await store.renameFolder(id: folderID, name: "  Fall term ")
        await store.renameFolder(id: folderID, name: "   ")
        let reloaded = try await repository.loadLibrary()

        #expect(reloaded.folders.first { $0.id == folderID }?.name == "Fall term")
        #expect(reloaded.notebooks.first { $0.id == notebookID }?.folderID == folderID)
        #expect(store.notebookCount(inFolder: folderID) == 1)
    }

    @Test func deletingAFolderKeepsEverythingInsideIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let school = try #require(await store.createFolder(name: "School"))
        let biology = try #require(await store.createFolder(name: "Biology", parentID: school))
        let labs = try #require(await store.createFolder(name: "Labs", parentID: biology))
        let notes = try #require(await store.createNotebook(name: "Cells", paper: .ruled))
        await store.moveNotebook(id: notes, to: biology)
        store.selectedFolderID = biology

        await store.deleteFolder(id: biology)
        let reloaded = try await repository.loadLibrary()

        #expect(!reloaded.folders.contains { $0.id == biology })
        #expect(reloaded.notebooks.first { $0.id == notes }?.folderID == school, "the notebook moves up, not out")
        #expect(reloaded.folders.first { $0.id == labs }?.parentID == school)
        #expect(store.selectedFolderID == school, "the view follows to where the notebooks went")
    }

    @Test func deletedPageComesBackWhereItWas() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Pages", paper: .ruled))
        _ = await store.addPage(to: notebookID)
        _ = await store.addPage(to: notebookID)
        let pages = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages)
        let middle = pages[1]
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: middle.id, drawing: ink)

        let removed = try #require(await store.deletePage(notebookID: notebookID, pageID: middle.id))
        #expect(removed.index == 1)
        let afterDelete = try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.pages
        #expect(afterDelete?.map(\.id) == [pages[0].id, pages[2].id])
        #expect(afterDelete?.map(\.title) == ["Page 1", "Page 2"])

        await store.restorePage(removed.page, at: removed.index, notebookID: notebookID)
        let restored = try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.pages
        #expect(restored?.map(\.id) == pages.map(\.id))
        let drawing = await store.loadDrawing(notebookID: notebookID, pageID: middle.id)
        #expect(drawing.strokes.count == 1, "the page's ink comes back with it")
    }

    @Test func aNotebooksOnlyPageIsNotDeleted() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Single", paper: .ruled))
        let only = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first)
        #expect(await store.deletePage(notebookID: notebookID, pageID: only.id) == nil)
        #expect(store.library.notebooks.first { $0.id == notebookID }?.pages.count == 1)
    }

    @Test func createsCanvasNotebookWithSelectedPaper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()

        let notebookID = try #require(await store.createNotebook(
            name: "Ideas",
            paper: .dotted,
            layoutMode: .canvas
        ))
        let reloaded = try await repository.loadLibrary()
        let notebook = try #require(reloaded.notebooks.first(where: { $0.id == notebookID }))

        #expect(notebook.layoutMode == .canvas)
        #expect(notebook.pages.first?.paper == .dotted)
    }

    // Saves while writing land on disk every time but never republish the library, since each republish re-renders
    // the editor under the next word. Leaving the notebook records them.
    @Test func savesWhileWritingDoNotRepublishTheLibraryEachTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Writing", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let created = store.library.notebooks.first { $0.id == notebookID }?.updatedAt
        let first = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: first)
        try await Task.sleep(for: .milliseconds(800))
        #expect(store.library.notebooks.first { $0.id == notebookID }?.updatedAt == created)

        let second = PKDrawing(strokes: first.strokes + [InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300))])
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: second)
        try await Task.sleep(for: .milliseconds(800))
        #expect(store.library.notebooks.first { $0.id == notebookID }?.updatedAt == created)
        #expect(await store.loadDrawing(notebookID: notebookID, pageID: pageID).strokes.count == 2, "the ink itself is saved")

        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: second)
        #expect(store.library.notebooks.first { $0.id == notebookID }?.updatedAt != created, "leaving the notebook refreshes it")
    }

    // The app leaving the foreground (or another notebook opening) records pages saved while writing, even when
    // nothing is left to write.
    @Test func leavingRecordsPagesSavedWhileWriting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Away", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let created = store.library.notebooks.first { $0.id == notebookID }?.updatedAt
        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))]))
        // Past a whole second, so the library file's whole-second dates can tell the new stamp from the old.
        try await Task.sleep(for: .milliseconds(1200))
        #expect(!store.hasUnsavedDrawings)

        await store.saveUnsavedDrawings(reason: "app left the foreground")
        let recorded = try #require(store.library.notebooks.first { $0.id == notebookID }?.updatedAt)
        #expect(recorded > (created ?? .distantFuture))
        let onDisk = try #require(try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.updatedAt)
        #expect(onDisk > (created ?? .distantFuture), "on disk too")
    }

    // An editor flushing several pages writes the library once, after the last.
    @Test func pagesSavedTogetherAreRecordedOnceAtTheEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Batch", paper: .ruled))
        let secondPage = try #require(await store.addPage(to: notebookID))
        let firstPage = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let before = store.library.notebooks.first { $0.id == notebookID }?.updatedAt
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        // Past a whole second, so the library file's whole-second dates can tell the new stamp from the old.
        try await Task.sleep(for: .milliseconds(1200))

        await store.recordingSavesTogether {
            await store.saveDrawingImmediately(notebookID: notebookID, pageID: firstPage, drawing: ink)
            await store.saveDrawingImmediately(notebookID: notebookID, pageID: secondPage, drawing: ink)
            #expect(store.library.notebooks.first { $0.id == notebookID }?.updatedAt == before, "not yet: one write at the end")
        }
        let pages = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages)
        #expect(pages.allSatisfy { $0.updatedAt > (before ?? .distantPast) })
        let onDisk = try #require(try await repository.loadLibrary().notebooks.first { $0.id == notebookID }?.pages)
        #expect(onDisk.allSatisfy { $0.updatedAt > (before ?? .distantFuture) }, "the library file was written at the end")
    }

    // No timer runs while nothing waits to be saved; the first change arms one.
    @Test func autosaveSleepsUntilThereIsInkToSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root), autosaveInterval: .milliseconds(200))
        await store.load()
        let notebookID = try #require(store.library.notebooks.first?.id)
        let pageID = try #require(store.library.notebooks.first?.pages.first?.id)
        #expect(!store.isAutosaveArmed)

        store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 5, y: 5))]))
        #expect(store.isAutosaveArmed)
        try await Task.sleep(for: .milliseconds(900))
        #expect(!store.hasUnsavedDrawings)
        #expect(!store.isAutosaveArmed, "everything saved: nothing left to wake for")
    }

    @Test func switchingNotebooksSavesInkStillWaitingToSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let first = try #require(await store.createNotebook(name: "MTX", paper: .ruled))
        let second = try #require(await store.createNotebook(name: "Other", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == first }?.pages.first?.id)
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])

        store.scheduleDrawingSave(notebookID: first, pageID: pageID, drawing: ink)
        await store.openNotebook(id: second)

        #expect(!store.hasUnsavedDrawings)
        let saved = try #require(try await repository.loadDrawing(notebookID: first, pageID: pageID))
        #expect(try PKDrawing(data: saved).strokes.count == 1, "the ink is on disk before the next notebook opens")
    }

    @Test func writingNonstopStillSavesEveryFewSeconds() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository, autosaveInterval: .milliseconds(300))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Lecture", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)

        // A stroke every 100 ms keeps restarting the 450 ms debounce, so only the autosave can write.
        var strokes: [PKStroke] = []
        for index in 0..<12 {
            strokes.append(InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 20 + index * 12), to: CGPoint(x: 200, y: 20 + index * 12)))
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: PKDrawing(strokes: strokes))
            try await Task.sleep(for: .milliseconds(100))
        }

        let saved = try #require(try await repository.loadDrawing(notebookID: notebookID, pageID: pageID))
        #expect(try PKDrawing(data: saved).strokes.count >= 6, "a crash now loses at most the last autosave interval")
    }

    @Test func aFailedSaveStaysQueuedForTheNextTry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Blocked", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        // A file where the Drawings folder belongs makes the write fail.
        let notebookFolder = root.appendingPathComponent("Notebooks/\(notebookID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: notebookFolder, withIntermediateDirectories: true)
        let blocker = notebookFolder.appendingPathComponent("Drawings")
        try Data("x".utf8).write(to: blocker)
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])

        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: ink)
        #expect(store.hasUnsavedDrawings)
        store.presentedError = nil

        try FileManager.default.removeItem(at: blocker)
        await store.saveUnsavedDrawings(reason: "retry")
        #expect(!store.hasUnsavedDrawings)
        #expect(await store.loadDrawing(notebookID: notebookID, pageID: pageID).strokes.count == 1)
    }

    // Each window's root view loads the store; a second load used to replace the library being edited.
    @Test func aSecondLoadKeepsTheLibraryAlreadyOpen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let opened = store.library.notebooks.map(\.id)
        try await repository.saveLibrary(LibrarySnapshot())

        await store.load()
        #expect(!opened.isEmpty)
        #expect(store.library.notebooks.map(\.id) == opened)
    }

    // The editor watches the store; loading a library mustn't re-render it once per notebook at launch.
    @Test func loadingDoesNotRepublishOncePerNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let first = AppStore(repository: NoteRepository(rootURL: root))
        await first.load()
        var ids: [UUID] = []
        for number in 1...8 { ids.append(try #require(await first.createNotebook(name: "Notebook \(number)"))) }

        let relaunched = AppStore(repository: NoteRepository(rootURL: root))
        var changes = 0
        let watcher = relaunched.objectWillChange.sink { changes += 1 }
        await relaunched.load()
        withExtendedLifetime(watcher) {}

        #expect(ids.allSatisfy { id in relaunched.library.notebooks.contains { $0.id == id } }, "every notebook is read")
        #expect(changes <= 4, "library, selection and loaded, not one per notebook (\(changes) changes)")
    }

    // Found in review: with a write failing, reopening the notebook read the older file, and the next stroke replaced
    // the queued ink with it.
    @Test func readingAPageReturnsInkStillWaitingToSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Queued", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let notebookFolder = root.appendingPathComponent("Notebooks/\(notebookID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: notebookFolder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: notebookFolder.appendingPathComponent("Drawings"))
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])

        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: ink)
        #expect(store.hasUnsavedDrawings, "the write failed and the ink waits")
        store.presentedError = nil

        let read = try #require(await store.readDrawing(notebookID: notebookID, pageID: pageID))
        #expect(read.strokes.map(\.id) == ink.strokes.map(\.id))
        #expect(await store.loadDrawing(notebookID: notebookID, pageID: pageID).strokes.count == 1)
    }

    @Test func anUnreadablePageComesBackFromItsNewestKeptCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        let notebookID = UUID()
        let pageID = UUID()
        let older = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        let newer = PKDrawing(strokes: older.strokes + [InkGestureSynthesizer.tap(at: CGPoint(x: 300, y: 300))])
        try await repository.saveDrawing(older.dataRepresentation(), notebookID: notebookID, pageID: pageID)
        try await repository.saveDrawing(newer.dataRepresentation(), notebookID: notebookID, pageID: pageID)
        #expect(try await repository.drawingVersions(notebookID: notebookID, pageID: pageID).count == 1)
        let file = root.appendingPathComponent("Notebooks/\(notebookID.uuidString)/Drawings/\(pageID.uuidString).drawing")
        try Data("not a drawing".utf8).write(to: file)

        let read = try #require(await store.readDrawing(notebookID: notebookID, pageID: pageID))
        #expect(read.strokes.map(\.id) == older.strokes.map(\.id))
        #expect(store.presentedError != nil, "the writer is told the page came from an earlier copy")
    }

    // Found in review: every read of a damaged page (the handwriting backfill 10 s after launch, each thumbnail) put up
    // the alert again, in whatever notebook was open.
    @Test func aDamagedPageIsAnnouncedOnceAndNeverFromTheBackground() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        let notebookID = UUID()
        let pageID = UUID()
        try await repository.saveDrawing(Data("not a drawing".utf8), notebookID: notebookID, pageID: pageID)

        #expect(await store.readDrawing(notebookID: notebookID, pageID: pageID, announcing: false) == nil)
        #expect(store.presentedError == nil, "the backfill only logs it")
        #expect(await store.readDrawing(notebookID: notebookID, pageID: pageID) == nil)
        #expect(store.presentedError != nil, "opening it says so")
        store.presentedError = nil
        #expect(await store.readDrawing(notebookID: notebookID, pageID: pageID) == nil)
        #expect(store.presentedError == nil, "once")
    }

    // Found in review: a page that failed to decode loaded as empty, and the next stroke overwrote its file.
    @Test func anUnreadablePageWithNoCopyIsNotReadAsEmpty() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        let notebookID = UUID()
        let pageID = UUID()
        try await repository.saveDrawing(Data("not a drawing".utf8), notebookID: notebookID, pageID: pageID)

        #expect(await store.readDrawing(notebookID: notebookID, pageID: pageID) == nil)
        #expect(store.presentedError != nil)
        #expect(await store.readDrawing(notebookID: UUID(), pageID: UUID())?.strokes.isEmpty == true, "a missing file is an empty page")
    }

    // Found in review: with library.json and its backup both unreadable, the next save replaced both with an empty library.
    @Test func aLibraryThatFailedToLoadIsNeverOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let primary = root.appendingPathComponent("library.json")
        let backup = root.appendingPathComponent("library.backup.json")
        try Data("damaged primary".utf8).write(to: primary)
        try Data("damaged backup".utf8).write(to: backup)
        let store = AppStore(repository: NoteRepository(rootURL: root))

        await store.load()
        #expect(store.libraryLoadFailed)
        #expect(store.library.notebooks.isEmpty, "no starter notebook is made over a library that failed to load")
        let notebookID = try #require(await store.createNotebook(name: "After", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first?.pages.first?.id)
        await store.saveDrawingImmediately(notebookID: notebookID, pageID: pageID, drawing: PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 5, y: 5))]))

        #expect(try Data(contentsOf: primary) == Data("damaged primary".utf8))
        #expect(try Data(contentsOf: backup) == Data("damaged backup".utf8))
    }

    // Found in review: after a failed load the binder still opened a new Quick Notes the library never recorded, so
    // its ink was lost on relaunch. Nothing opens now, and a retry reads the library once it's readable.
    @Test func aLibraryThatFailedToLoadOpensNothingUntilARetryReadsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let primary = root.appendingPathComponent("library.json")
        try Data("damaged primary".utf8).write(to: primary)
        let store = AppStore(repository: NoteRepository(rootURL: root), makesStartHere: false)

        await store.load()
        await store.openQuickNote()
        #expect(store.libraryLoadFailed)
        #expect(store.selectedNotebookID == nil)
        #expect(store.library.notebooks.isEmpty)

        let notebook = Notebook.make(name: "Biology", paper: .ruled)
        try await NoteRepository(rootURL: root.appendingPathComponent("elsewhere")).saveLibrary(LibrarySnapshot(notebooks: [notebook]))
        try FileManager.default.removeItem(at: primary)
        try FileManager.default.copyItem(at: root.appendingPathComponent("elsewhere/library.json"), to: primary)
        await store.retryLoad()
        #expect(!store.libraryLoadFailed)
        #expect(store.isLoaded)
        #expect(store.library.notebooks.contains { $0.id == notebook.id })
        #expect(store.library.notebooks.contains { $0.isQuickNote })
    }

    // Found in review: loading from the backup and then saving copied the damaged library.json over the only good copy.
    @Test func aDamagedLibraryIsNotCopiedOverTheBackup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let notebook = Notebook.make(name: "Biology", paper: .ruled)
        try await NoteRepository(rootURL: root).saveLibrary(LibrarySnapshot(notebooks: [notebook]))
        let primary = root.appendingPathComponent("library.json")
        let backup = root.appendingPathComponent("library.backup.json")
        try FileManager.default.copyItem(at: primary, to: backup)
        try Data("damaged primary".utf8).write(to: primary)

        let repository = NoteRepository(rootURL: root)
        let loaded = try await repository.loadLibrary()
        #expect(loaded.notebooks.map(\.id) == [notebook.id])
        var changed = loaded
        changed.notebooks[0].name = "Biology II"
        try await repository.saveLibrary(changed)
        #expect(try await NoteRepository(rootURL: root).loadLibrary().notebooks.first?.name == "Biology II")
        let kept = try JSONDecoder.etchTestDecoder.decode(LibrarySnapshot.self, from: Data(contentsOf: backup))
        #expect(kept.notebooks.first?.name == "Biology", "the backup is still the last good library")

        try await repository.saveLibrary(changed)
        let next = try JSONDecoder.etchTestDecoder.decode(LibrarySnapshot.self, from: Data(contentsOf: backup))
        #expect(next.notebooks.first?.name == "Biology II", "once library.json is whole again, saves back it up as before")
    }

    // The editor's settle (putting back ink a gesture holds) runs inside the suspend save's background time.
    @Test func suspendSaveRunsTheEditorsPreparationFirstAndEndsItsTask() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Suspend", paper: .ruled))
        let pageID = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let ink = PKDrawing(strokes: [InkGestureSynthesizer.line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 200, y: 40))])
        let owner = UUID()
        let runs = Counter()
        #expect(!store.hasUnsavedDrawings)
        store.setSuspendPreparation(owner: owner) {
            runs.value += 1
            store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: ink)
        }

        store.saveBeforeSuspending()
        for _ in 0..<200 where runs.value == 0 || store.hasUnsavedDrawings || store.suspendTaskID != .invalid {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(runs.value == 1)
        #expect(store.suspendTaskID == .invalid, "the background task is ended")
        let saved = try #require(try await repository.loadDrawing(notebookID: notebookID, pageID: pageID))
        #expect(try PKDrawing(data: saved).strokes.count == 1, "ink queued by the preparation is written in the same save")

        store.clearSuspendPreparation(owner: UUID())
        store.saveBeforeSuspending()
        for _ in 0..<200 where runs.value == 1 || store.hasUnsavedDrawings || store.suspendTaskID != .invalid {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(runs.value == 2, "another editor's clear leaves this one's preparation")
        store.clearSuspendPreparation(owner: owner)
        store.saveBeforeSuspending()
        #expect(store.suspendTaskID == .invalid, "nothing to save and no editor: no background task")
    }

    // Found in a hunt: leaving again (inactive, back, written, background) while the first suspend save still ran was
    // dropped, so that save ended its background time with the new ink unwritten and the app could be suspended on it.
    @Test func leavingAgainWhileASuspendSaveRunsSavesTheNewInkToo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Twice", paper: .ruled))
        let firstPage = try #require(store.library.notebooks.first { $0.id == notebookID }?.pages.first?.id)
        let secondPage = try #require(await store.addPage(to: notebookID))
        let line = { (y: CGFloat) in InkGestureSynthesizer.line(from: CGPoint(x: 10, y: y), to: CGPoint(x: 300, y: y + 4)) }
        store.scheduleDrawingSave(notebookID: notebookID, pageID: firstPage, drawing: PKDrawing(strokes: (0..<400).map { line(CGFloat($0) * 3) }))
        let runs = Counter()
        store.setSuspendPreparation(owner: UUID()) { runs.value += 1 }

        store.saveBeforeSuspending()
        // The preparation has run and the first save has taken its list of pages once this resumes.
        for _ in 0..<500 where runs.value == 0 { await Task.yield() }
        #expect(store.suspendTaskID != .invalid, "the first save is still writing")
        store.scheduleDrawingSave(notebookID: notebookID, pageID: secondPage, drawing: PKDrawing(strokes: [line(500)]))
        store.saveBeforeSuspending()
        for _ in 0..<400 where store.suspendTaskID != .invalid { try await Task.sleep(for: .milliseconds(5)) }

        #expect(store.suspendTaskID == .invalid)
        #expect(!store.hasUnsavedDrawings, "the background time lasts until the second departure's ink is written")
        #expect(runs.value == 2, "the editor settles again for the second departure")
        let saved = try #require(try await repository.loadDrawing(notebookID: notebookID, pageID: secondPage))
        #expect(try PKDrawing(data: saved).strokes.count == 1)
    }

    private final class Counter {
        var value = 0
    }

    // Found in review: openNotebook held the notebook's index across the save, so a notebook deleted meanwhile made it
    // stamp the wrong notebook or index past the end.
    @Test func openingANotebookSurvivesTheLibraryChangingMeanwhile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let starterPage = try #require(store.library.notebooks.first?.pages.first?.id)
        let starter = try #require(store.library.notebooks.first?.id)
        let doomed = try #require(await store.createNotebook(name: "Doomed", paper: .ruled))
        let target = try #require(await store.createNotebook(name: "Target", paper: .ruled))
        // Ink waiting to save makes the open wait on a write, which is when the delete gets in.
        store.scheduleDrawingSave(notebookID: starter, pageID: starterPage, drawing: PKDrawing(strokes: [InkGestureSynthesizer.tap(at: CGPoint(x: 5, y: 5))]))

        let open = Task { await store.openNotebook(id: target) }
        let delete = Task { await store.deleteNotebook(id: doomed) }
        await open.value
        await delete.value

        #expect(store.selectedNotebookID == target)
        #expect(store.library.notebooks.first { $0.id == target }?.lastOpenedAt != nil)
        #expect(!store.library.notebooks.contains { $0.id == doomed })
    }

    // Found in a hunt: importImage held the notebook's index across copying the picture, so a notebook before it
    // deleted meanwhile put the picture page in the next notebook (or indexed past the end and crashed).
    @Test func anImagePageLandsInItsNotebookWhenAnotherIsDeletedMeanwhile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let doomed = try #require(await store.createNotebook(name: "Doomed", paper: .ruled))
        let target = try #require(await store.createNotebook(name: "Target", paper: .ruled))
        let bystander = try #require(await store.createNotebook(name: "Bystander", paper: .ruled))
        let picture = root.appendingPathComponent("picture.png")
        try #require(UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }).write(to: picture)

        let importing = Task { await store.importImage(from: picture, into: target) }
        // The import runs to its copy of the file; the delete gets in while the copy is under way.
        await Task.yield()
        await store.deleteNotebook(id: doomed)
        let pageID = try #require(await importing.value)

        let targetPages = try #require(store.library.notebooks.first { $0.id == target }?.pages)
        #expect(targetPages.map(\.id).contains(pageID), "the picture page is in the notebook it was imported into")
        #expect(targetPages.last?.order == targetPages.count - 1)
        #expect(store.library.notebooks.first { $0.id == bystander }?.pages.count == 1, "no other notebook gains it")
        let page = try #require(targetPages.first { $0.id == pageID })
        #expect(page.size.height < page.size.width, "a landscape picture gets a landscape page, not a stretched portrait one")
        #expect(abs(page.size.height / page.size.width - 0.75) < 0.01)
    }

    @Test func importsMultipagePDFAndExportsEveryPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        try renderer.writePDF(to: sourceURL) { context in
            context.beginPage()
            "First".draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
            context.beginPage()
            "Second".draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
        }

        let notebookID = try #require(await store.importPDF(from: sourceURL))
        let notebook = try #require(store.library.notebooks.first(where: { $0.id == notebookID }))
        let exportedURL = try await ExportService.notebookPDF(notebook: notebook, store: store)
        let exported = try #require(PDFDocument(url: exportedURL))

        #expect(notebook.pages.count == 2)
        #expect(exported.pageCount == 2)
        #expect(notebook.pages.allSatisfy { $0.backgroundAsset?.kind == .pdf })
    }

    @Test func remembersLastPagePerNotebook() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(await store.createNotebook(name: "Long Notes"))
        let pageID = try #require(await store.addPage(to: notebookID))

        store.setLastPageID(pageID, for: notebookID)

        #expect(store.lastPageID(for: notebookID) == pageID)
    }
}

// Serialized: both tests share the practice notebook keys in UserDefaults.standard.
@MainActor
@Suite(.serialized)
struct PracticeNotebookTests {
    @Test func practiceNotebookIsCreatedOnceAndReopened() async throws {
        UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
        UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        defer {
            UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
            UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()

        await store.openPracticeNotebook()
        let practice = try #require(store.selectedNotebook)
        #expect(practice.name == "Practice")
        #expect(practice.pages.count == PracticeSheet.sheets.count)
        #expect(practice.pages.allSatisfy { $0.backgroundAsset?.kind == .image })
        let asset = try #require(practice.pages.first?.backgroundAsset)
        #expect(asset.kind == .image)
        let url = try await repository.assetURL(notebookID: practice.id, filename: asset.filename)
        #expect(UIImage(contentsOfFile: url.path) != nil)

        store.closeNotebook()
        await store.openPracticeNotebook()
        #expect(store.selectedNotebookID == practice.id)
        #expect(store.library.notebooks.filter { $0.name == "Practice" }.count == 1)
        #expect(try await repository.loadLibrary().notebooks.contains { $0.id == practice.id })

        // An older practice notebook gains the new sheets and keeps its ink pages.
        UserDefaults.standard.set(PracticeSheet.version - 1, forKey: AppStore.practiceVersionKey)
        store.closeNotebook()
        await store.openPracticeNotebook()
        #expect(store.selectedNotebook?.pages.map(\.id) == practice.pages.map(\.id))
        #expect(store.selectedNotebook?.pages.first?.backgroundAsset != practice.pages.first?.backgroundAsset, "sheet redrawn")
    }

    // Found in review: redrawing the sheets held the notebook's index across each image save.
    @Test func redrawingSheetsSurvivesAnotherNotebookBeingDeleted() async throws {
        UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
        UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        defer {
            UserDefaults.standard.removeObject(forKey: AppStore.practiceNotebookKey)
            UserDefaults.standard.removeObject(forKey: AppStore.practiceVersionKey)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let doomed = try #require(await store.createNotebook(name: "Doomed", paper: .ruled))
        await store.openPracticeNotebook()
        let practice = try #require(store.selectedNotebook)
        UserDefaults.standard.set(PracticeSheet.version - 1, forKey: AppStore.practiceVersionKey)
        store.closeNotebook()

        let open = Task { await store.openPracticeNotebook() }
        let delete = Task { await store.deleteNotebook(id: doomed) }
        await open.value
        await delete.value

        let redrawn = try #require(store.library.notebooks.first { $0.id == practice.id })
        #expect(store.selectedNotebookID == practice.id)
        #expect(redrawn.pages.map(\.id) == practice.pages.map(\.id))
        #expect(redrawn.pages.first?.backgroundAsset != practice.pages.first?.backgroundAsset, "sheet redrawn")
        #expect(!store.library.notebooks.contains { $0.id == doomed })
    }

}

extension AppStoreTests {
    // Library saves reach the repository actor from tasks of different priorities, and an actor runs queued work
    // highest priority first. An older snapshot queued at low priority then landed after a newer one.
    @Test func aLibrarySaveQueuedAtLowPriorityNeverLandsOverANewerOne() async throws {
        for attempt in 0..<5 {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let files = RepositoryGate()
            let repository = NoteRepository(rootURL: root, fileManager: files.fileManager())
            let store = AppStore(repository: repository)
            await store.load()
            let quick = try #require(store.selectedNotebookID)

            // A sync's page write holds the repository, so both library saves below queue up behind it.
            files.arm()
            let hold = Task.detached { try? await repository.saveDrawing(Data([1]), notebookID: quick, pageID: UUID()) }
            try await files.waitUntilHeld()
            let older = Task(priority: .background) { await store.renameNotebook(id: quick, name: "Older") }
            while store.library.notebooks.first(where: { $0.id == quick })?.name != "Older" { await Task.yield() }
            let newer = Task(priority: .userInitiated) { await store.createNotebook(name: "Newer") }
            while !store.library.notebooks.contains(where: { $0.name == "Newer" }) { await Task.yield() }
            try await Task.sleep(for: .milliseconds(50))
            files.release()
            await hold.value
            await older.value
            _ = await newer.value

            let onDisk = try await NoteRepository(rootURL: root).loadLibrary()
            #expect(onDisk.notebooks.contains { $0.name == "Newer" }, "attempt \(attempt): the newest library is on disk")
            #expect(onDisk.notebooks.contains { $0.name == "Older" }, "attempt \(attempt)")
        }
    }

    // The editor's flush saved every page it touched since its last flush, changed or not. When iCloud sync pulled
    // another iPad's ink under a page after its last save, the flush wrote the editor's older copy back, and the
    // next round pushed it as a local edit.
    @Test func aFlushOfUnchangedInkNeverWritesOverInkSyncPulledUnderIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        let notebook = try #require(store.selectedNotebook)
        let pageID = try #require(notebook.pages.first?.id)
        let session = GestureHarness().session
        let mine = PKDrawing(strokes: InkGestureSynthesizer.handwriting("mine", origin: CGPoint(x: 80, y: 120)))
        let theirs = PKDrawing(strokes: InkGestureSynthesizer.handwriting("mine and theirs", origin: CGPoint(x: 80, y: 120)))

        // The editor as it stands after a stroke: the page marked for the next flush and its ink handed over.
        let drawings = PageDrawings()
        drawings.markLoaded(pageID)
        drawings[pageID] = mine
        let unsaved = PageIDSet()
        unsaved.ids.insert(pageID)
        let handed = HandedInk()
        handed.record(mine, for: pageID)
        store.scheduleDrawingSave(notebookID: notebook.id, pageID: pageID, drawing: mine)
        await store.saveUnsavedDrawings(reason: "debounced save", whileWriting: true)

        let local = AppStoreSyncLocal(store: store, repository: repository)
        #expect(try await local.writeDrawing(theirs.dataRepresentation(), notebookID: notebook.id, pageID: pageID) != nil)
        // The editor rebuilt for the pulled ink flushes on its way out, still holding the ink from before the pull.
        await NotebookEditorView.flush(drawings, unsaved: unsaved, handed: handed, session: session, store: store, notebookID: notebook.id)
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: pageID) == theirs.dataRepresentation(), "the pulled ink stays")

        // Ink that changed since it was handed over is still written.
        var more = mine
        more.strokes += InkGestureSynthesizer.handwriting("new", origin: CGPoint(x: 80, y: 300))
        drawings[pageID] = more
        unsaved.ids.insert(pageID)
        await NotebookEditorView.flush(drawings, unsaved: unsaved, handed: handed, session: session, store: store, notebookID: notebook.id)
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: pageID) == more.dataRepresentation())

        // A new editor that lands on ink the store wrote earlier (erasing what another iPad added) still saves it.
        let local2 = AppStoreSyncLocal(store: store, repository: repository)
        #expect(try await local2.writeDrawing(theirs.dataRepresentation(), notebookID: notebook.id, pageID: pageID) != nil)
        let next = PageDrawings()
        next.markLoaded(pageID)
        next[pageID] = more
        let nextUnsaved = PageIDSet()
        nextUnsaved.ids.insert(pageID)
        await NotebookEditorView.flush(next, unsaved: nextUnsaved, handed: HandedInk(), session: session, store: store, notebookID: notebook.id)
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: pageID) == more.dataRepresentation())
    }

    // One finished debounce task per page used to stay in the store for the app's life.
    @Test func debouncedSavesLeaveNoTasksBehind() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        let notebookID = try #require(store.selectedNotebookID)
        let pages = [try #require(store.selectedNotebook?.pages.first?.id)]
            + [try #require(await store.addPage(to: notebookID)), try #require(await store.addPage(to: notebookID))]
        let drawing = PKDrawing(strokes: InkGestureSynthesizer.handwriting("ink", origin: CGPoint(x: 80, y: 120)))

        for pageID in pages { store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: drawing) }
        while store.hasUnsavedDrawings { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.scheduledSaveCount == 0, "debounced saves that ran")

        for pageID in pages { store.scheduleDrawingSave(notebookID: notebookID, pageID: pageID, drawing: drawing) }
        await store.saveUnsavedDrawings(reason: "notebook closed")
        #expect(store.scheduledSaveCount == 0, "debounced saves a flush took over")
    }
}

// Holds the repository actor inside its next page write until released, so other calls queue up behind it.
final class RepositoryGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var held = false
    private let gate = DispatchSemaphore(value: 0)

    func arm() { lock.withLock { armed = true } }
    func release() { gate.signal() }

    func waitUntilHeld() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !lock.withLock({ held }) {
            guard ContinuousClock.now < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    fileprivate func pass() {
        let hold = lock.withLock { () -> Bool in
            defer { armed = false }
            held = held || armed
            return armed
        }
        if hold { gate.wait() }
    }

    func fileManager() -> FileManager { GatedFileManager(gate: self) }
}

private final class GatedFileManager: FileManager {
    let gate: RepositoryGate
    init(gate: RepositoryGate) {
        self.gate = gate
        super.init()
    }

    // keepVersion asks for the page's attributes on every saveDrawing.
    override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        gate.pass()
        return try super.attributesOfItem(atPath: path)
    }
}

extension JSONDecoder {
    static var etchTestDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// Deleting a notebook used to leave its files on disk for good with no way back; now they wait 30 days in Recently
// Deleted, where the switcher offers them back.
@MainActor
struct RecentlyDeletedTests {
    private func freshStore() async -> (AppStore, NoteRepository) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        return (store, repository)
    }

    private static func someInk() -> Data {
        let points = (0..<6).map { PKStrokePoint(location: CGPoint(x: 10 + Double($0) * 8, y: 40), timeOffset: Double($0) * 0.01,
                                                 size: CGSize(width: 3, height: 3), opacity: 1, force: 0.5, azimuth: 0, altitude: .pi / 2) }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))])
            .dataRepresentation()
    }

    // Another device's Quick Notes arriving by sync, made `age` seconds from now.
    private func syncInQuickNotes(_ store: AppStore, _ repository: NoteRepository, age: TimeInterval, ink: Bool) async throws -> Notebook {
        var theirs = Notebook.make(name: "Quick Notes", paper: .dotted, isQuickNote: true)
        theirs = Notebook(id: theirs.id, name: theirs.name, folderID: nil, kind: theirs.kind, layoutMode: theirs.layoutMode, pages: theirs.pages,
                          sourcePDFFile: nil, isQuickNote: true, createdAt: Date.now.addingTimeInterval(age), updatedAt: .now, lastOpenedAt: nil)
        if ink { try await repository.saveDrawing(Self.someInk(), notebookID: theirs.id, pageID: theirs.pages[0].id) }
        let before = store.library
        var after = before
        after.notebooks.append(theirs)
        _ = try await store.applySyncedLibrary(expected: before, merged: after, touched: [theirs.id], reloadOpenNotebook: false)
        return theirs
    }

    @Test func twoEmptyQuickNotesSettleToTheOlderOne() async throws {
        let (store, repository) = await freshStore()
        let mine = try #require(store.library.notebooks.first { $0.isQuickNote })
        let theirs = try await syncInQuickNotes(store, repository, age: 3600, ink: false)
        #expect(store.library.notebooks.filter(\.isQuickNote).map(\.id) == [mine.id])
        #expect(store.recentlyDeleted.map(\.notebook.id) == [theirs.id], "set aside, not lost")
    }

    @Test func theQuickNotesWithWritingIsTheOneKept() async throws {
        let (store, repository) = await freshStore()
        let mine = try #require(store.library.notebooks.first { $0.isQuickNote })
        let theirs = try await syncInQuickNotes(store, repository, age: 3600, ink: true)
        #expect(store.library.notebooks.filter(\.isQuickNote).map(\.id) == [theirs.id])
        #expect(!store.library.notebooks.contains { $0.id == mine.id })
        #expect(store.selectedNotebookID == theirs.id, "the binder opens on the one that's kept")
    }

    @Test func twoQuickNotesWithWritingKeepBothAndOneBecomesANotebook() async throws {
        let (store, repository) = await freshStore()
        let mine = try #require(store.library.notebooks.first { $0.isQuickNote })
        try await repository.saveDrawing(Self.someInk(), notebookID: mine.id, pageID: mine.pages[0].id)
        let theirs = try await syncInQuickNotes(store, repository, age: 3600, ink: true)
        #expect(store.library.notebooks.filter(\.isQuickNote).map(\.id) == [mine.id], "the older stays Quick Notes")
        let kept = try #require(store.library.notebooks.first { $0.id == theirs.id })
        #expect(!kept.isQuickNote && kept.name == "Quick Notes (earlier)")
    }

    @Test func anUntouchedStartHereStaysOffAnAccountThatHasNotebooks() async throws {
        let defaults = UserDefaults.standard
        let saved = defaults.string(forKey: AppStore.startHereNotebookKey)
        defer { defaults.set(saved, forKey: AppStore.startHereNotebookKey) }
        let owner = NoteRepository.Owner(userID: "google.test", email: "t@x.com")

        let (store, repository) = await freshStore()
        let guide = try #require(await store.createNotebook(name: "Start here"))
        defaults.set(guide.uuidString, forKey: AppStore.startHereNotebookKey)
        await store.claimLibrary(for: owner, joiningExisting: false)
        #expect(store.library.notebooks.contains { $0.id == guide }, "a new account keeps its guide")
        await store.claimLibrary(for: owner, joiningExisting: true)
        #expect(!store.library.notebooks.contains { $0.id == guide })

        let written = try #require(await store.createNotebook(name: "Start here"))
        defaults.set(written.uuidString, forKey: AppStore.startHereNotebookKey)
        let page = try #require(store.library.notebooks.first { $0.id == written }?.pages.first?.id)
        try await repository.saveDrawing(Self.someInk(), notebookID: written, pageID: page)
        await store.claimLibrary(for: owner, joiningExisting: true)
        #expect(store.library.notebooks.contains { $0.id == written }, "a guide written on joins like any notebook")
    }

    @Test func aDeletedNotebookComesBackWithItsInk() async throws {
        let (store, repository) = await freshStore()
        let id = try #require(await store.createNotebook(name: "Lab notes"))
        let page = try #require(store.library.notebooks.first { $0.id == id }?.pages.first?.id)
        try await repository.saveDrawing(Data("ink".utf8), notebookID: id, pageID: page)

        await store.deleteNotebook(id: id)
        #expect(!store.library.notebooks.contains { $0.id == id })
        #expect(try await repository.loadDrawing(notebookID: id, pageID: page) == nil, "its files moved out of Notebooks")
        let deleted = try #require(store.recentlyDeleted.first)
        #expect(deleted.notebook.id == id)
        #expect(deleted.daysLeft() == 30)

        let restored = await store.restoreDeletedNotebook(deleted)
        #expect(restored == id)
        #expect(store.library.notebooks.contains { $0.id == id && $0.name == "Lab notes" })
        #expect(try await repository.loadDrawing(notebookID: id, pageID: page) == Data("ink".utf8))
        #expect(store.recentlyDeleted.isEmpty)
    }

    @Test func notebooksDeletedOverThirtyDaysAgoAreCleared() async throws {
        let (store, repository) = await freshStore()
        let old = Notebook.make(name: "Old")
        let recent = Notebook.make(name: "Recent")
        let now = Date.now
        try await repository.moveToTrash(old, deletedAt: now.addingTimeInterval(-31 * 86_400))
        try await repository.moveToTrash(recent, deletedAt: now.addingTimeInterval(-29 * 86_400))

        await store.clearOldDeletedNotebooks(now: now)
        #expect(store.recentlyDeleted.map(\.notebook.id) == [recent.id])
        #expect(await repository.trash().count == 1, "the old one's files are gone")
    }

    @Test func aDeleteFromAnotherIPadIsRecoverableHereToo() async throws {
        let (store, repository) = await freshStore()
        let id = try #require(await store.createNotebook(name: "Shared"))
        let page = try #require(store.library.notebooks.first { $0.id == id }?.pages.first?.id)
        try await repository.saveDrawing(Data("ink".utf8), notebookID: id, pageID: page)
        let before = store.library
        var after = before
        after.notebooks.removeAll { $0.id == id }

        _ = try await store.applySyncedLibrary(expected: before, merged: after, touched: [], reloadOpenNotebook: false)
        #expect(store.recentlyDeleted.map(\.notebook.id) == [id])
    }

    @Test func restoringNeverMakesASecondCopyOfANotebookSyncBroughtBack() async throws {
        let (store, repository) = await freshStore()
        let id = try #require(await store.createNotebook(name: "Twice"))
        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        await store.deleteNotebook(id: id)
        let deleted = try #require(store.recentlyDeleted.first)
        // Sync brought it back from another iPad that edited it.
        let before = store.library
        var after = before
        after.notebooks.append(notebook)
        _ = try await store.applySyncedLibrary(expected: before, merged: after, touched: [], reloadOpenNotebook: false)

        #expect(await store.restoreDeletedNotebook(deleted) == nil)
        #expect(store.library.notebooks.filter { $0.id == id }.count == 1)
        #expect(await repository.trash().count == 1, "the deleted copy waits out its 30 days")
    }

    @Test func aRestoreKeepsInkSyncWroteSinceAndAddsTheRest() async throws {
        let (_, repository) = await freshStore()
        let notebook = Notebook.make(name: "Merged")
        let (kept, pulled) = (UUID(), UUID())
        try await repository.saveDrawing(Data("deleted copy".utf8), notebookID: notebook.id, pageID: kept)
        try await repository.saveDrawing(Data("old".utf8), notebookID: notebook.id, pageID: pulled)
        try await repository.moveToTrash(notebook)
        try await repository.saveDrawing(Data("pulled since".utf8), notebookID: notebook.id, pageID: pulled)

        let deleted = try #require(await repository.trash().first)
        _ = try await repository.restoreFromTrash(deleted)
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: kept) == Data("deleted copy".utf8))
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: pulled) == Data("pulled since".utf8))
        #expect(await repository.trash().isEmpty)
    }

    @Test func aSharedNotebookNoLongerSharedIsSetAsideAndComesBackAsYourOwn() async throws {
        let (store, _) = await freshStore()
        var theirs = Notebook.make(name: "Their physics")
        theirs.sharedFrom = SharedOrigin(owner: "google.them", ownerEmail: "sam@x.com", role: .edit)
        theirs.isShared = true
        let before = store.library
        var after = before
        after.notebooks.append(theirs)
        _ = try await store.applySyncedLibrary(expected: before, merged: after, touched: [], reloadOpenNotebook: false)
        let entry = SharedNotebookEntry(owner: "google.them", ownerEmail: "sam@x.com", notebookID: theirs.id, name: "Their physics", role: .view)
        await store.reconcileShared([entry])
        #expect(store.library.notebooks.first { $0.id == theirs.id }?.sharedFrom?.role == .view, "the new role applies")

        await store.reconcileShared([])
        #expect(!store.library.notebooks.contains { $0.id == theirs.id })
        let deleted = try #require(store.recentlyDeleted.first { $0.notebook.id == theirs.id })
        _ = await store.restoreDeletedNotebook(deleted)
        let restored = try #require(store.library.notebooks.first { $0.id == theirs.id })
        #expect(restored.sharedFrom == nil && !restored.isShared)
        await store.reconcileShared([])
        #expect(store.library.notebooks.contains { $0.id == theirs.id }, "an inbox without it leaves your copy alone")
    }

    @Test func theIndexOffersRecentlyDeletedOnlyWhenThereIsSome() {
        let library = LibrarySnapshot(notebooks: [Notebook.make(name: "Quick Notes", isQuickNote: true)])
        let deleted = DeletedNotebook(notebook: Notebook.make(name: "Gone"), deletedAt: .now, entry: "x")
        let empty = BinderIndex.groups(for: library, current: nil, place: .front, query: "")
        #expect(!empty.flatMap(\.rows).contains { $0.id == "recently-deleted" })
        let front = BinderIndex.groups(for: library, current: nil, place: .front, query: "", deleted: [deleted])
        #expect(front.flatMap(\.rows).contains(.recentlyDeleted(count: 1)))
        let inside = BinderIndex.groups(for: library, current: nil, place: .deleted, query: "", deleted: [deleted])
        #expect(inside.flatMap(\.rows) == [.deleted(deleted)])
    }
}
