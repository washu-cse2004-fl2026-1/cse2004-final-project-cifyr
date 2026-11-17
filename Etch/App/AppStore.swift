import Foundation
import OSLog
import PencilKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct PendingPDFImport: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let name: String
    let pageCount: Int
    let ownsFile: Bool
}

@MainActor
final class AppStore: ObservableObject {
    private static let lastNotebookKey = "Etch.LastOpenedNotebookID"
    private static let lastPageKeyPrefix = "Etch.LastPage."
    static let practiceNotebookKey = "Etch.PracticeNotebookID"
    static let practiceVersionKey = "Etch.PracticeSheetVersion"
    static let tourNotebookKey = "Etch.TourNotebookID"
    static let lastImportFolderKey = "Etch.LastImportFolderID"
    static let quickNotesName = "Quick Notes"
    @Published private(set) var library = LibrarySnapshot()
    // Not published: no view shows these, and each one published re-rendered the open editor, once per notebook at
    // launch and again as each preview is redrawn.
    private(set) var notebookPreviews: [UUID: UIImage] = [:]
    @Published var selectedFolderID: UUID?
    @Published var selectedNotebookID: UUID?
    @Published var presentedError: AppError?
    @Published var isLoaded = false
    // Lives here, not in the editor, so the tour carries on when the writer switches notebooks.
    @Published var tour: GestureTourProgress?
    private var tourReturnNotebookID: UUID?
    // A PDF waiting for the writer to pick its folder; every import lands in a folder.
    @Published var pendingImport: PendingPDFImport?

    private let repository: NoteRepository
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "app-store")
    private struct PageKey: Hashable {
        let notebookID: UUID
        let pageID: UUID
    }
    private var saveTasks: [PageKey: Task<Void, Never>] = [:]
    // The newest ink not yet on disk, per page. The store holds it rather than the editor, so it outlives a notebook
    // switch or a closed editor until it is written.
    private var unsavedDrawings: [PageKey: PKDrawing] = [:]
    // One write per page at a time, so an older copy can never land after a newer one.
    private var pageWrites: [PageKey: Task<Void, Never>] = [:]
    private let autosaveInterval: Duration
    // Armed by the first change not yet on disk and gone once everything is saved, so an idle editor never wakes.
    private var autosaveTask: Task<Void, Never>?
    // Pages saved since the library last recorded them, per notebook, with the ink each was saved with. Recording
    // republishes the library (re-rendering the editor under the next word) and redraws the first page's preview, so
    // saves while writing only collect here; leaving the notebook or the app records them all at once.
    private var unrecordedSaves: [UUID: [UUID: PKDrawing]] = [:]
    private var recordingDeferrals = 0
    // Every window's root view asks for a load; a second one would replace the library already being edited.
    private var loadStarted = false
    // Set when library.json and its backup both failed to decode. Saving the empty library then would overwrite
    // both, so library saves stop until the app is relaunched.
    private(set) var libraryLoadFailed = false
    // The open editor's settle-and-flush, run first by a suspend save so ink a gesture holds is written too.
    private var suspendPreparation: (owner: UUID, run: @MainActor () async -> Void)?
    private(set) var suspendTaskID: UIBackgroundTaskIdentifier = .invalid
    // Bumped when iCloud sync wrote the open notebook's ink underneath the editor, so RootView builds a fresh one.
    @Published private(set) var editorGeneration = 0

    init(repository: NoteRepository = NoteRepository(), autosaveInterval: Duration = .seconds(5)) {
        self.repository = repository
        self.autosaveInterval = autosaveInterval
    }

    var hasUnsavedDrawings: Bool { !unsavedDrawings.isEmpty || !pageWrites.isEmpty }
    var isAutosaveArmed: Bool { autosaveTask != nil }

    // Most recently opened or written in first, the same order as the sidebar in the editor.
    var notebooks: [Notebook] {
        library.notebooks
            .filter { !$0.isQuickNote && ($0.folderID == selectedFolderID || selectedFolderID == nil) }
            .sorted(by: NotebookSwitcherGrouping.isMoreRecent)
    }

    var selectedNotebook: Notebook? {
        guard let selectedNotebookID else { return nil }
        return library.notebooks.first { $0.id == selectedNotebookID }
    }

    func load() async {
        guard !loadStarted else {
            logger.info("Library load asked for again; keeping the library already open")
            return
        }
        loadStarted = true
        logger.info("Opening local notebook library")
        defer { isLoaded = true }
        do {
            library = try await repository.loadLibrary()
            // There is no home screen: every launch opens on Quick Notes, made on first launch.
            if !library.notebooks.contains(where: \.isQuickNote) {
                var quickNote = Notebook.make(name: Self.quickNotesName, paper: .dotted, isQuickNote: true)
                quickNote.lastOpenedAt = .now
                library.notebooks.append(quickNote)
                logger.info("Made Quick Notes \(quickNote.id.uuidString, privacy: .public) for a library of \(self.library.notebooks.count - 1) notebooks")
                try await repository.saveLibrary(library)
            }
            if let quickNote = library.notebooks.first(where: \.isQuickNote) {
                selectedNotebookID = quickNote.id
                UserDefaults.standard.set(quickNote.id.uuidString, forKey: Self.lastNotebookKey)
                logger.info("Launching into Quick Notes \(quickNote.id.uuidString, privacy: .public)")
            }
            await loadLibraryPreviews()
            logger.info("Library ready with \(self.library.notebooks.count) notebooks")
            #if DEBUG
            await seedPerformanceNotebookIfRequested()
            offerSampleImportIfRequested()
            if UserDefaults.standard.bool(forKey: "EtchOpenPractice") { await openPracticeNotebook() }
            #endif
        } catch {
            libraryLoadFailed = true
            report("Could not open your library", error)
        }
    }

    @discardableResult
    func createNotebook(
        name: String,
        folderID: UUID? = nil,
        paper: PaperStyle = .blank,
        layoutMode: NotebookLayoutMode = .pages,
        isQuickNote: Bool = false
    ) async -> UUID? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let notebook = Notebook.make(
            name: cleanName,
            folderID: folderID,
            paper: paper,
            layoutMode: layoutMode,
            isQuickNote: isQuickNote
        )
        library.notebooks.append(notebook)
        logger.info("Creating notebook \(cleanName, privacy: .public) with id \(notebook.id.uuidString, privacy: .public)")
        await persistLibrary(operation: "create notebook \(cleanName)")
        await refreshNotebookPreview(id: notebook.id)
        return notebook.id
    }

    // The new-notebook sheet's choices: makes the new folder first when one was named, then the notebook inside it.
    @discardableResult
    func createNotebook(from form: NewNotebookForm) async -> UUID? {
        var folderID: UUID?
        switch form.folder {
        case .none:
            folderID = nil
        case .existing(let id):
            guard library.folders.contains(where: { $0.id == id }) else {
                logger.error("New notebook \(form.resolvedName, privacy: .public) chose folder \(id.uuidString, privacy: .public), which no longer exists")
                presentedError = AppError(title: "Folder is gone", message: "Pick another folder for \(form.resolvedName).")
                return nil
            }
            folderID = id
        case .new:
            guard let created = await createFolder(name: form.trimmedNewFolderName) else {
                logger.error("New notebook \(form.resolvedName, privacy: .public) asked for a folder with an empty name")
                return nil
            }
            folderID = created
        }
        logger.info("New notebook form: \(form.resolvedName, privacy: .public), \(form.layoutMode.rawValue, privacy: .public), folder \(folderID?.uuidString ?? "none", privacy: .public)")
        return await createNotebook(
            name: form.resolvedName,
            folderID: folderID,
            paper: form.paper,
            layoutMode: form.layoutMode
        )
    }

    @discardableResult
    func createFolder(name: String, parentID: UUID? = nil) async -> UUID? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let folder = NotebookFolder(id: UUID(), name: cleanName, parentID: parentID, createdAt: .now)
        library.folders.append(folder)
        await persistLibrary(operation: "create folder \(cleanName)")
        return folder.id
    }

    // "School / Biology" for nested folders, so same-named folders can be told apart.
    func folderPath(_ folderID: UUID) -> String {
        library.folderPath(folderID)
    }

    func renameFolder(id: UUID, name: String) async {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        logger.info("Renaming folder \(id.uuidString, privacy: .public) from \(self.library.folders[index].name, privacy: .public) to \(cleanName, privacy: .public)")
        library.folders[index].name = cleanName
        await persistLibrary(operation: "rename folder \(id.uuidString)")
    }

    // Nil takes the color off, so the folder's notebooks are lettered in plain graphite again.
    func setFolderInk(id: UUID, inkKey: String?) async {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else {
            logger.error("Can't color folder \(id.uuidString, privacy: .public): it no longer exists")
            return
        }
        logger.info("Coloring folder \(id.uuidString, privacy: .public) \(self.library.folders[index].name, privacy: .public) with \(inkKey ?? "no ink", privacy: .public)")
        library.folders[index].inkKey = inkKey
        await persistLibrary(operation: "color folder \(id.uuidString)")
    }

    // Removing a folder never removes ink: its notebooks and folders move up to where the folder was.
    func deleteFolder(id: UUID) async {
        guard let folder = library.folders.first(where: { $0.id == id }) else { return }
        let notebookCount = library.notebooks.filter { $0.folderID == id }.count
        logger.info("Deleting folder \(id.uuidString, privacy: .public) \(folder.name, privacy: .public); \(notebookCount) notebooks move to \(folder.parentID?.uuidString ?? "no folder", privacy: .public)")
        for index in library.notebooks.indices where library.notebooks[index].folderID == id {
            library.notebooks[index].folderID = folder.parentID
        }
        for index in library.folders.indices where library.folders[index].parentID == id {
            library.folders[index].parentID = folder.parentID
        }
        library.folders.removeAll { $0.id == id }
        if selectedFolderID == id { selectedFolderID = folder.parentID }
        await persistLibrary(operation: "delete folder \(id.uuidString)")
    }

    func notebookCount(inFolder folderID: UUID) -> Int {
        library.notebooks.filter { !$0.isQuickNote && $0.folderID == folderID }.count
    }

    func renameNotebook(id: UUID, name: String) async {
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        library.notebooks[index].name = cleanName
        library.notebooks[index].updatedAt = .now
        await persistLibrary(operation: "rename notebook \(id.uuidString)")
    }

    func moveNotebook(id: UUID, to folderID: UUID?) async {
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        library.notebooks[index].folderID = folderID
        library.notebooks[index].updatedAt = .now
        await persistLibrary(operation: "move notebook \(id.uuidString)")
    }

    func deleteNotebook(id: UUID) async {
        // Quick Notes is where the binder opens; it can be emptied but not thrown away.
        guard library.notebooks.first(where: { $0.id == id })?.isQuickNote != true else {
            logger.info("Kept Quick Notes \(id.uuidString, privacy: .public): it can't be deleted")
            return
        }
        for key in Array(unsavedDrawings.keys) where key.notebookID == id {
            saveTasks[key]?.cancel()
            unsavedDrawings[key] = nil
        }
        unrecordedSaves[id] = nil
        library.notebooks.removeAll { $0.id == id }
        notebookPreviews[id] = nil
        UserDefaults.standard.removeObject(forKey: Self.lastPageKeyPrefix + id.uuidString)
        await persistLibrary(operation: "delete notebook \(id.uuidString)")
        if selectedNotebookID == id {
            logger.info("Deleted the open notebook \(id.uuidString, privacy: .public); going back to Quick Notes")
            await openQuickNote()
        }
    }

    func openNotebook(id: UUID) async {
        guard library.notebooks.contains(where: { $0.id == id }) else { return }
        // Whatever the last notebook still holds goes to disk before the next one reads anything.
        await saveUnsavedDrawings(reason: "opening notebook \(id.uuidString)")
        // Looked up again: the library can change while the ink saves.
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else {
            logger.error("Notebook \(id.uuidString, privacy: .public) went away while opening it")
            return
        }
        library.notebooks[index].lastOpenedAt = .now
        selectedNotebookID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastNotebookKey)
        await persistLibrary(operation: "record recent notebook \(id.uuidString)")
    }

    func closeNotebook() {
        selectedNotebookID = nil
        UserDefaults.standard.removeObject(forKey: Self.lastNotebookKey)
        Task { await saveUnsavedDrawings(reason: "notebook closed") }
    }

    func lastPageID(for notebookID: UUID) -> UUID? {
        UserDefaults.standard.string(forKey: Self.lastPageKeyPrefix + notebookID.uuidString).flatMap(UUID.init(uuidString:))
    }

    func setLastPageID(_ pageID: UUID, for notebookID: UUID) {
        UserDefaults.standard.set(pageID.uuidString, forKey: Self.lastPageKeyPrefix + notebookID.uuidString)
    }


    func openQuickNote() async {
        if let quickNote = library.notebooks.first(where: \.isQuickNote) {
            await openNotebook(id: quickNote.id)
        } else if let id = await createNotebook(name: Self.quickNotesName, paper: .dotted, isQuickNote: true) {
            await openNotebook(id: id)
        }
    }

    // The tour runs in its own notebook, on a clean page, so practice ink never lands in real notes.
    func startTour() async {
        tour = GestureTourProgress()
        let tourID = UserDefaults.standard.string(forKey: Self.tourNotebookKey).flatMap(UUID.init(uuidString:))
        if selectedNotebookID != tourID { tourReturnNotebookID = selectedNotebookID }
        let defaults = UserDefaults.standard
        if let rawID = defaults.string(forKey: Self.tourNotebookKey),
           let id = UUID(uuidString: rawID),
           let notebook = library.notebooks.first(where: { $0.id == id }) {
            if let last = notebook.pages.max(by: { $0.order < $1.order }),
               !(await loadDrawing(notebookID: id, pageID: last.id)).strokes.isEmpty,
               let pageID = await addPage(to: id) {
                setLastPageID(pageID, for: id)
            }
            logger.info("Starting the tour in existing notebook \(id.uuidString, privacy: .public)")
            await openNotebook(id: id)
            return
        }
        guard let id = await createNotebook(name: "Tour", paper: .ruled) else {
            logger.error("Could not create the tour notebook; starting the tour in place")
            return
        }
        defaults.set(id.uuidString, forKey: Self.tourNotebookKey)
        logger.info("Created tour notebook \(id.uuidString, privacy: .public)")
        await openNotebook(id: id)
    }

    #if DEBUG
    // -EtchSampleImport YES hands the app a 3-page PDF the way Safari would, so UI tests can drive the import sheet.
    private func offerSampleImportIfRequested() {
        guard UserDefaults.standard.bool(forKey: "EtchSampleImport") else { return }
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("Inbox", isDirectory: true)
        let url = inbox.appendingPathComponent("Cell Biology Slides.pdf")
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: url) { context in
                for number in 1...3 {
                    context.beginPage()
                    ("Slide \(number)" as NSString).draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.systemFont(ofSize: 48, weight: .bold)])
                }
            }
            preparePDFImport(url, ownsFile: true)
        } catch {
            logger.error("Could not write the sample PDF: \(String(reflecting: error), privacy: .public)")
        }
    }

    // -EtchPerfPDFPages N imports an N-page slide deck, the size of a semester's lecture PDF.
    private func seedPerformancePDF(pages: Int) async {
        let name = "PDF Test \(pages)"
        if let existing = library.notebooks.first(where: { $0.name == name }) {
            await openNotebook(id: existing.id)
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).pdf")
        do {
            try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 792, height: 612)).writePDF(to: url) { context in
                for number in 1...pages {
                    context.beginPage()
                    UIColor(hue: CGFloat(number % 12) / 12, saturation: 0.3, brightness: 0.95, alpha: 1).setFill()
                    context.fill(CGRect(x: 0, y: 0, width: 792, height: 110))
                    ("Lecture slide \(number)" as NSString).draw(at: CGPoint(x: 48, y: 36), withAttributes: [.font: UIFont.systemFont(ofSize: 40, weight: .bold)])
                    for line in 0..<9 {
                        ("Point \(line + 1): cells, membranes, transport and signaling" as NSString)
                            .draw(at: CGPoint(x: 64, y: 150 + CGFloat(line) * 46), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
                    }
                }
            }
        } catch {
            logger.error("Could not write the test PDF: \(String(reflecting: error), privacy: .public)")
            return
        }
        let folder = await createFolder(name: "Perf")
        guard let id = await importPDF(from: url, name: name, folderID: folder) else { return }
        await openNotebook(id: id)
    }

    // -EtchPerfSeed YES opens a long notebook full of writing, with two picture pages, for scroll measurements.
    private func seedPerformanceNotebookIfRequested() async {
        let pdfPages = UserDefaults.standard.integer(forKey: "EtchPerfPDFPages")
        if pdfPages > 0 {
            await seedPerformancePDF(pages: pdfPages)
            return
        }
        guard UserDefaults.standard.bool(forKey: "EtchPerfSeed") else { return }
        if let existing = library.notebooks.first(where: { $0.name == "Scroll Test" }) {
            await openNotebook(id: existing.id)
            return
        }
        guard let id = await createNotebook(name: "Scroll Test", paper: .ruled) else { return }
        let papers: [PaperStyle] = [.ruled, .grid, .dotted, .blank]
        for index in 1..<12 { _ = await addPage(to: id, paper: papers[index % papers.count]) }
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        for (pageIndex, sheet) in [(3, 0), (7, 1)] {
            guard let png = PracticeSheet.renderPNG(sheet: sheet),
                  let filename = try? await repository.saveAsset(png, fileExtension: "png", notebookID: id) else { continue }
            library.notebooks[notebookIndex].pages[pageIndex].backgroundAsset = PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
        }
        await persistLibrary(operation: "seed scroll test")
        for page in library.notebooks[notebookIndex].pages {
            let strokes = (0..<30).flatMap { line in
                InkGestureSynthesizer.handwriting("the quick brown fox jumps over", origin: CGPoint(x: 90, y: 150 + CGFloat(line) * 60))
            }
            await saveDrawingImmediately(notebookID: id, pageID: page.id, drawing: PKDrawing(strokes: strokes))
        }
        logger.notice("Seeded the scroll test notebook \(id.uuidString, privacy: .public)")
        await openNotebook(id: id)
    }
    #endif

    // Ending the tour puts the writer back in the notebook they were in before it started.
    func endTour() async {
        logger.info("Tour ended at step \(self.tour?.index ?? -1)")
        tour = nil
        guard let returnID = tourReturnNotebookID else { return }
        tourReturnNotebookID = nil
        if returnID != selectedNotebookID, library.notebooks.contains(where: { $0.id == returnID }) {
            await openNotebook(id: returnID)
        }
    }

    // Reopens the practice notebook if it still exists, redrawing its sheets when they've changed.
    func openPracticeNotebook() async {
        let defaults = UserDefaults.standard
        if let rawID = defaults.string(forKey: Self.practiceNotebookKey),
           let id = UUID(uuidString: rawID),
           library.notebooks.contains(where: { $0.id == id }) {
            if defaults.integer(forKey: Self.practiceVersionKey) < PracticeSheet.version {
                await refreshPracticeSheets(notebookID: id)
            }
            logger.info("Opening existing practice notebook \(id.uuidString, privacy: .public)")
            await openNotebook(id: id)
            return
        }
        let notebook = Notebook.make(name: "Practice")
        library.notebooks.append(notebook)
        guard await refreshPracticeSheets(notebookID: notebook.id) else {
            library.notebooks.removeAll { $0.id == notebook.id }
            return
        }
        defaults.set(notebook.id.uuidString, forKey: Self.practiceNotebookKey)
        logger.info("Created practice notebook \(notebook.id.uuidString, privacy: .public)")
        await refreshNotebookPreview(id: notebook.id)
        await openNotebook(id: notebook.id)
    }

    // Draws each practice sheet as a page background, adding pages when there are new sheets. Ink on them is kept.
    @discardableResult
    private func refreshPracticeSheets(notebookID: UUID) async -> Bool {
        for sheet in PracticeSheet.sheets.indices {
            guard let png = PracticeSheet.renderPNG(sheet: sheet) else {
                logger.error("Practice sheet \(sheet) rendered no PNG data")
                presentedError = AppError(title: "Could not create the practice page", message: "The page image could not be drawn.")
                return false
            }
            do {
                let filename = try await repository.saveAsset(png, fileExtension: "png", notebookID: notebookID)
                let asset = PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
                // Looked up after every save: other notebooks can come and go meanwhile.
                guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
                    logger.error("Practice notebook \(notebookID.uuidString, privacy: .public) went away while its sheets were drawn")
                    return false
                }
                if sheet < library.notebooks[notebookIndex].pages.count {
                    library.notebooks[notebookIndex].pages[sheet].backgroundAsset = asset
                } else {
                    var page = NotePage.make(order: sheet)
                    page.backgroundAsset = asset
                    library.notebooks[notebookIndex].pages.append(page)
                }
            } catch {
                report("Could not create the practice page", error)
                return false
            }
        }
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else { return false }
        library.notebooks[notebookIndex].updatedAt = .now
        UserDefaults.standard.set(PracticeSheet.version, forKey: Self.practiceVersionKey)
        await persistLibrary(operation: "refresh practice sheets")
        return true
    }

    func addPage(to notebookID: UUID, paper: PaperStyle? = nil) async -> UUID? {
        guard let index = library.notebooks.firstIndex(where: { $0.id == notebookID }) else { return nil }
        let current = library.notebooks[index]
        let inheritedPaper = paper ?? current.pages.last?.paper ?? .blank
        let page = NotePage.make(order: current.pages.count, paper: inheritedPaper)
        library.notebooks[index].pages.append(page)
        library.notebooks[index].updatedAt = .now
        await persistLibrary(operation: "add page to \(notebookID.uuidString)")
        return page.id
    }

    // The page's drawing and pictures stay on disk, so restorePage brings it back exactly.
    func deletePage(notebookID: UUID, pageID: UUID) async -> (page: NotePage, index: Int)? {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else {
            logger.error("No page \(pageID.uuidString, privacy: .public) in notebook \(notebookID.uuidString, privacy: .public) to delete")
            return nil
        }
        guard library.notebooks[notebookIndex].pages.count > 1 else {
            logger.info("Not deleting the only page of notebook \(notebookID.uuidString, privacy: .public)")
            return nil
        }
        let page = library.notebooks[notebookIndex].pages.remove(at: pageIndex)
        renumberPages(in: notebookIndex)
        await persistLibrary(operation: "delete page \(pageID.uuidString) at \(pageIndex) in \(notebookID.uuidString)")
        if pageIndex == 0 { await refreshNotebookPreview(id: notebookID) }
        return (page, pageIndex)
    }

    func restorePage(_ page: NotePage, at index: Int, notebookID: UUID) async {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
            logger.error("No notebook \(notebookID.uuidString, privacy: .public) to restore page \(page.id.uuidString, privacy: .public) into")
            return
        }
        guard !library.notebooks[notebookIndex].pages.contains(where: { $0.id == page.id }) else { return }
        let position = min(max(0, index), library.notebooks[notebookIndex].pages.count)
        library.notebooks[notebookIndex].pages.insert(page, at: position)
        renumberPages(in: notebookIndex)
        await persistLibrary(operation: "restore page \(page.id.uuidString) at \(position) in \(notebookID.uuidString)")
        if position == 0 { await refreshNotebookPreview(id: notebookID) }
    }

    private func renumberPages(in notebookIndex: Int) {
        for pageIndex in library.notebooks[notebookIndex].pages.indices {
            library.notebooks[notebookIndex].pages[pageIndex].order = pageIndex
            library.notebooks[notebookIndex].pages[pageIndex].title = "Page \(pageIndex + 1)"
        }
        library.notebooks[notebookIndex].updatedAt = .now
    }

    func updatePagePaper(notebookID: UUID, pageID: UUID, paper: PaperStyle) async {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else { return }
        library.notebooks[notebookIndex].pages[pageIndex].paper = paper
        library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
        await persistLibrary(operation: "change paper for \(pageID.uuidString)")
        if pageIndex == 0 { await refreshNotebookPreview(id: notebookID) }
    }

    func updatePageImages(notebookID: UUID, pageID: UUID, images: [PageImage]) async {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else {
            logger.error("No page \(pageID.uuidString, privacy: .public) in notebook \(notebookID.uuidString, privacy: .public) to place images on")
            return
        }
        library.notebooks[notebookIndex].pages[pageIndex].images = images
        library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
        library.notebooks[notebookIndex].updatedAt = .now
        await persistLibrary(operation: "update \(images.count) images on \(pageID.uuidString)")
    }

    // Stores a captured picture with the notebook; returns its filename, or nil after reporting why it failed.
    func saveImageAsset(_ png: Data, notebookID: UUID) async -> String? {
        do {
            return try await repository.saveAsset(png, fileExtension: "png", notebookID: notebookID)
        } catch {
            report("Could not save the captured image", error)
            return nil
        }
    }

    func imageURL(notebookID: UUID, filename: String) async -> URL? {
        do {
            return try await repository.assetURL(notebookID: notebookID, filename: filename)
        } catch {
            logger.error("Image \(filename, privacy: .public) has no file: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    // For exports and previews: a page that can't be read shows blank there, and the error is reported.
    func loadDrawing(notebookID: UUID, pageID: UUID) async -> PKDrawing {
        await readDrawing(notebookID: notebookID, pageID: pageID) ?? PKDrawing()
    }

    // The page's newest ink: still queued, or on disk once any write under way lands. Nil when the file and every kept
    // version fail to read; an editor must then refuse ink on the page, or the next save would replace the file.
    func readDrawing(notebookID: UUID, pageID: UUID) async -> PKDrawing? {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        while let running = pageWrites[key] { await running.value }
        if let queued = unsavedDrawings[key] {
            logger.info("Page \(pageID.uuidString, privacy: .public) read from ink still waiting to save (\(queued.strokes.count) strokes)")
            return queued
        }
        let failure: Error
        do {
            guard let data = try await repository.loadDrawing(notebookID: notebookID, pageID: pageID) else {
                return PKDrawing()
            }
            return try await Self.decoded(data)
        } catch {
            logger.error("Page \(pageID.uuidString, privacy: .public) of notebook \(notebookID.uuidString, privacy: .public) failed to load: \(String(reflecting: error), privacy: .public)")
            failure = error
        }
        do {
            for version in try await repository.drawingVersions(notebookID: notebookID, pageID: pageID) {
                do {
                    let drawing = try await Self.decoded(Data(contentsOf: version))
                    logger.notice("Page \(pageID.uuidString, privacy: .public) recovered from kept copy \(version.lastPathComponent, privacy: .public) with \(drawing.strokes.count) strokes")
                    presentedError = AppError(
                        title: "Page restored from an earlier copy",
                        message: "This page's file couldn't be read (\(failure.localizedDescription)), so its copy from \(version.deletingPathExtension().lastPathComponent) is shown."
                    )
                    return drawing
                } catch {
                    logger.error("Kept copy \(version.lastPathComponent, privacy: .public) of page \(pageID.uuidString, privacy: .public) failed to load too: \(String(reflecting: error), privacy: .public)")
                }
            }
        } catch {
            logger.error("Could not list kept copies of page \(pageID.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
        report("Could not load this page's drawing; it won't take ink until it can be read", failure)
        return nil
    }

    func scheduleDrawingSave(notebookID: UUID, pageID: UUID, drawing: PKDrawing) {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        unsavedDrawings[key] = drawing
        armAutosave()
        saveTasks[key]?.cancel()
        saveTasks[key] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(450))
            } catch is CancellationError {
                return
            } catch {
                self?.report("Could not schedule page save", error)
                return
            }
            guard !Task.isCancelled else { return }
            await self?.writeUnsavedDrawing(key, whileWriting: true)
        }
    }

    func saveDrawingImmediately(notebookID: UUID, pageID: UUID, drawing: PKDrawing) async {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        unsavedDrawings[key] = drawing
        saveTasks[key]?.cancel()
        await writeUnsavedDrawing(key, whileWriting: false)
    }

    // Writes every page still waiting, and waits for writes already under way, so the ink is on disk on return. Unless
    // it's while writing, the library then records every page saved since it last did, once.
    func saveUnsavedDrawings(reason: String, whileWriting: Bool = false) async {
        let keys = Set(unsavedDrawings.keys).union(pageWrites.keys)
        guard !keys.isEmpty else {
            if !whileWriting { await recordSavedPages() }
            return
        }
        logger.info("Saving \(keys.count) pages with unsaved ink: \(reason, privacy: .public)")
        func writeAll() async {
            for key in keys {
                if unsavedDrawings[key] != nil { saveTasks[key]?.cancel() }
                await writeUnsavedDrawing(key, whileWriting: whileWriting)
            }
        }
        if whileWriting {
            await writeAll()
        } else {
            await recordingSavesTogether { await writeAll() }
        }
    }

    // Writing nonstop keeps restarting the debounced save; this caps how much a crash can lose: ink is on disk no
    // later than one interval after it first changed.
    private func armAutosave() {
        guard autosaveTask == nil else { return }
        autosaveTask = Task { [weak self, autosaveInterval] in
            try? await Task.sleep(for: autosaveInterval)
            guard let self, !Task.isCancelled else { return }
            // Cleared first, so ink written while this save runs arms the next one.
            self.autosaveTask = nil
            await self.saveUnsavedDrawings(reason: "autosave", whileWriting: true)
        }
    }

    // Saves made inside `body` that would each record the library are recorded once, at the end.
    func recordingSavesTogether(_ body: () async -> Void) async {
        recordingDeferrals += 1
        await body()
        recordingDeferrals -= 1
        if recordingDeferrals == 0 { await recordSavedPages() }
    }

    // Stamps every page saved since the last time in the library, writes library.json once, and redraws the preview
    // of each notebook whose first page changed.
    func recordSavedPages() async {
        guard !unrecordedSaves.isEmpty else { return }
        let saved = unrecordedSaves
        unrecordedSaves = [:]
        guard !libraryLoadFailed else { return }
        var updated = library
        var previews: [(notebookID: UUID, drawing: PKDrawing)] = []
        let now = Date.now
        for (notebookID, pages) in saved {
            guard let notebookIndex = updated.notebooks.firstIndex(where: { $0.id == notebookID }) else { continue }
            var stamped = false
            for pageIndex in updated.notebooks[notebookIndex].pages.indices where pages[updated.notebooks[notebookIndex].pages[pageIndex].id] != nil {
                updated.notebooks[notebookIndex].pages[pageIndex].updatedAt = now
                stamped = true
            }
            guard stamped else { continue }
            updated.notebooks[notebookIndex].updatedAt = now
            if let first = updated.notebooks[notebookIndex].pages.first, let drawing = pages[first.id] {
                previews.append((notebookID, drawing))
            }
        }
        logger.info("Recording saves of \(saved.values.map(\.count).reduce(0, +)) pages in \(saved.count) notebooks; \(previews.count) previews to redraw")
        // One assignment, so observers re-render once rather than for every page stamped.
        library = updated
        do {
            try await repository.saveLibrary(library)
        } catch {
            report("Saved the ink but could not update the library", error)
        }
        for preview in previews {
            await refreshNotebookPreview(id: preview.notebookID, drawing: preview.drawing)
        }
    }

    // `owner` lets an editor that's leaving clear only its own preparation, not the next editor's.
    func setSuspendPreparation(owner: UUID, _ run: @escaping @MainActor () async -> Void) {
        suspendPreparation = (owner, run)
    }

    func clearSuspendPreparation(owner: UUID) {
        if suspendPreparation?.owner == owner { suspendPreparation = nil }
    }

    // The app may be suspended right after it leaves the foreground; ask for time to finish writing. The open editor
    // settles first, inside that time, so ink a gesture holds off the page is written too.
    func saveBeforeSuspending() {
        guard hasUnsavedDrawings || suspendPreparation != nil || !unrecordedSaves.isEmpty else { return }
        guard suspendTaskID == .invalid else {
            logger.debug("A suspend save is already running")
            return
        }
        suspendTaskID = UIApplication.shared.beginBackgroundTask(withName: "Save ink") { [weak self] in
            MainActor.assumeIsolated {
                self?.logger.error("Ran out of background time while saving ink")
                self?.endSuspendTask()
            }
        }
        logger.info("Saving before the app is suspended; background task \(self.suspendTaskID.rawValue)")
        let preparation = suspendPreparation?.run
        Task {
            await preparation?()
            await saveUnsavedDrawings(reason: "app left the foreground")
            endSuspendTask()
        }
    }

    private func endSuspendTask() {
        guard suspendTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(suspendTaskID)
        suspendTaskID = .invalid
    }

    private func writeUnsavedDrawing(_ key: PageKey, whileWriting: Bool) async {
        while let running = pageWrites[key] { await running.value }
        guard let drawing = unsavedDrawings.removeValue(forKey: key) else { return }
        let write = Task { [weak self] in
            guard let self else { return }
            defer { self.pageWrites[key] = nil }
            let data = await Self.serialized(drawing)
            let saved = await self.saveDrawingData(data, drawing: drawing, notebookID: key.notebookID, pageID: key.pageID, whileWriting: whileWriting)
            // A failed write keeps the ink queued for the next try, unless newer ink took its place.
            if !saved, self.unsavedDrawings[key] == nil {
                self.unsavedDrawings[key] = drawing
                self.armAutosave()
            }
        }
        pageWrites[key] = write
        await write.value
    }

    // Encoding a full page takes milliseconds; off the main thread it can't hold up the stroke being drawn.
    private static func serialized(_ drawing: PKDrawing) async -> Data {
        await Task.detached(priority: .userInitiated) { drawing.dataRepresentation() }.value
    }

    // Decoding takes as long, and pages load while the first strokes are written.
    private static func decoded(_ data: Data) async throws -> PKDrawing {
        try await Task.detached(priority: .userInitiated) { try PKDrawing(data: data) }.value
    }

    func assetURL(notebookID: UUID, asset: PageBackgroundAsset) async -> URL? {
        do {
            return try await repository.assetURL(notebookID: notebookID, filename: asset.filename)
        } catch {
            report("Could not open page background \(asset.filename)", error)
            return nil
        }
    }

    // Reads the PDF once to show its name and page count, then asks which folder it belongs in.
    // `ownsFile` marks a copy handed over by another app (Safari, Files), which is removed once it's used.
    func preparePDFImport(_ url: URL, ownsFile: Bool) {
        logger.info("PDF offered for import: \(url.lastPathComponent, privacy: .public), owned copy \(ownsFile)")
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            logger.error("PDF at \(url.path, privacy: .public) could not be opened or has no pages")
            presentedError = AppError(title: "Unsupported PDF", message: "\(url.lastPathComponent) could not be read as a PDF document.")
            if ownsFile { removeHandedOverFile(url) }
            return
        }
        pendingImport = PendingPDFImport(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            pageCount: document.pageCount,
            ownsFile: ownsFile
        )
    }

    var suggestedImportFolderID: UUID? {
        let remembered = UserDefaults.standard.string(forKey: Self.lastImportFolderKey).flatMap(UUID.init(uuidString:))
        return [remembered, selectedFolderID].compactMap { $0 }.first { id in library.folders.contains { $0.id == id } }
    }

    // Imports the waiting PDF into the chosen folder (creating it when `newFolderName` is given) and opens it.
    @discardableResult
    func finishPendingImport(name: String, folderID: UUID?, newFolderName: String? = nil) async -> UUID? {
        guard let pending = pendingImport else { return nil }
        pendingImport = nil
        defer { if pending.ownsFile { removeHandedOverFile(pending.url) } }
        var target = folderID
        if let newFolderName, !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty {
            target = await createFolder(name: newFolderName)
        }
        guard let target, library.folders.contains(where: { $0.id == target }) else {
            logger.error("PDF import of \(pending.url.lastPathComponent, privacy: .public) had no folder to go in")
            presentedError = AppError(title: "Choose a folder", message: "Pick or create a folder for \(pending.name).")
            return nil
        }
        UserDefaults.standard.set(target.uuidString, forKey: Self.lastImportFolderKey)
        guard let id = await importPDF(from: pending.url, name: name, folderID: target) else { return nil }
        await openNotebook(id: id)
        return id
    }

    func cancelPendingImport() {
        guard let pending = pendingImport else { return }
        logger.info("PDF import of \(pending.url.lastPathComponent, privacy: .public) cancelled")
        pendingImport = nil
        if pending.ownsFile { removeHandedOverFile(pending.url) }
    }

    // Other apps hand over a copy in Documents/Inbox; it's ours to clean up once imported or declined.
    private func removeHandedOverFile(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("Could not remove the handed-over copy \(url.path, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    func importPDF(from url: URL, name: String? = nil, folderID: UUID? = nil) async -> UUID? {
        logger.info("Starting PDF import for \(url.lastPathComponent, privacy: .public)")
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let document = PDFDocument(url: url), document.pageCount > 0 else {
            presentedError = AppError(title: "Unsupported PDF", message: "\(url.lastPathComponent) could not be read as a PDF document.")
            return nil
        }
        let now = Date.now
        let notebookID = UUID()
        do {
            let filename = try await repository.importAsset(from: url, notebookID: notebookID)
            var pages: [NotePage] = []
            for pageIndex in 0..<document.pageCount {
                guard let pdfPage = document.page(at: pageIndex) else { continue }
                // The crop box is what's shown and what the page picture draws (PaperPictureCache.drawPDFPage).
                let bounds = pdfPage.bounds(for: .cropBox)
                let width = 1536.0
                let height = width * bounds.height / max(bounds.width, 1)
                pages.append(.make(
                    order: pages.count,
                    size: PageSize(width: width, height: height),
                    backgroundAsset: PageBackgroundAsset(kind: .pdf, filename: filename, pageIndex: pageIndex),
                    now: now
                ))
            }
            let notebook = Notebook(
                id: notebookID,
                name: name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) }
                    ?? url.deletingPathExtension().lastPathComponent,
                folderID: folderID ?? selectedFolderID,
                kind: .pdf,
                layoutMode: .pages,
                pages: pages,
                sourcePDFFile: filename,
                isQuickNote: false,
                createdAt: now,
                updatedAt: now,
                lastOpenedAt: now
            )
            library.notebooks.append(notebook)
            logger.info("Imported PDF \(url.lastPathComponent, privacy: .public) with \(pages.count) pages")
            await persistLibrary(operation: "import PDF \(url.lastPathComponent)")
            await refreshNotebookPreview(id: notebookID)
            return notebookID
        } catch {
            report("Could not import \(url.lastPathComponent)", error)
            return nil
        }
    }

    func importImage(from url: URL, into notebookID: UUID) async -> UUID? {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else { return nil }
        do {
            let filename = try await repository.importAsset(from: url, notebookID: notebookID)
            let page = NotePage.make(
                order: library.notebooks[notebookIndex].pages.count,
                backgroundAsset: PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
            )
            library.notebooks[notebookIndex].pages.append(page)
            library.notebooks[notebookIndex].updatedAt = .now
            await persistLibrary(operation: "import image \(url.lastPathComponent)")
            return page.id
        } catch {
            report("Could not import \(url.lastPathComponent)", error)
            return nil
        }
    }

    func repositoryExportURL(filename: String) async throws -> URL {
        try await repository.exportURL(filename: filename)
    }

    // `whileWriting` saves (the debounced ones and the autosave) leave the library and preview for later
    // (recordSavedPages); any other save records them, once per batch (recordingSavesTogether).
    @discardableResult
    private func saveDrawingData(_ data: Data, drawing: PKDrawing, notebookID: UUID, pageID: UUID, whileWriting: Bool) async -> Bool {
        do {
            try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID)
        } catch {
            report("Could not save page \(pageID.uuidString)", error)
            return false
        }
        unrecordedSaves[notebookID, default: [:]][pageID] = drawing
        guard !whileWriting, recordingDeferrals == 0 else {
            logger.debug("Saved page \(pageID.uuidString, privacy: .public); the library records it later")
            return true
        }
        await recordSavedPages()
        return true
    }

    private func persistLibrary(operation: String) async {
        guard !libraryLoadFailed else {
            logger.error("Not saving the library to \(operation, privacy: .public): it failed to load, and saving would overwrite it")
            presentedError = AppError(title: "Library not saved", message: "Your library couldn't be read, so changes to it aren't saved. Restart Etch to try reading it again.")
            return
        }
        do {
            try await repository.saveLibrary(library)
        } catch {
            report("Could not \(operation)", error)
        }
    }

    private func loadLibraryPreviews() async {
        for notebook in library.notebooks where !notebook.isQuickNote {
            do {
                if let data = try await repository.loadFirstPagePreview(notebookID: notebook.id),
                   let image = UIImage(data: data) {
                    notebookPreviews[notebook.id] = image
                } else {
                    await refreshNotebookPreview(id: notebook.id)
                }
            } catch {
                logger.error("Could not load preview for notebook \(notebook.id.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
            }
        }
    }

    private func refreshNotebookPreview(id notebookID: UUID, drawing knownDrawing: PKDrawing? = nil) async {
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }),
              let page = notebook.pages.sorted(by: { $0.order < $1.order }).first else {
            notebookPreviews[notebookID] = nil
            return
        }
        do {
            let drawing: PKDrawing
            if let knownDrawing {
                drawing = knownDrawing
            } else {
                if let data = try await repository.loadDrawing(notebookID: notebookID, pageID: page.id) {
                    drawing = try await Self.decoded(data)
                } else {
                    drawing = PKDrawing()
                }
            }
            let assetURL: URL? = if let asset = page.backgroundAsset {
                try await repository.assetURL(notebookID: notebookID, filename: asset.filename)
            } else {
                nil
            }
            let previewData = try await Task.detached(priority: .userInitiated) {
                try ExportService.firstPagePreview(page: page, drawing: drawing, assetURL: assetURL)
            }.value
            try await repository.saveFirstPagePreview(previewData, notebookID: notebookID)
            notebookPreviews[notebookID] = UIImage(data: previewData)
        } catch {
            logger.error("Could not render preview for notebook \(notebookID.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }

    // MARK: iCloud sync hooks (Etch/Sync)

    func syncSnapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        // An unread library looks empty; syncing it would read as every notebook deleted.
        guard isLoaded, !libraryLoadFailed else { throw SyncError.libraryNotReady }
        if flushingInk { await saveUnsavedDrawings(reason: "iCloud sync at a safe point") }
        return LocalSnapshot(library: library, openNotebookID: selectedNotebookID)
    }

    func hasPendingInk(notebookID: UUID, pageID: UUID) -> Bool {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        return unsavedDrawings[key] != nil || pageWrites[key] != nil
    }

    // Applies a sync's merge over the library as it is now; anything edited since `expected` is kept as edited and
    // returned, to be merged next round.
    func applySyncedLibrary(expected: LibrarySnapshot, merged: LibrarySnapshot, touched: Set<UUID>, reloadOpenNotebook: Bool) async throws -> Set<UUID> {
        guard !libraryLoadFailed else { throw SyncError.libraryNotReady }
        let (rebased, skipped) = SyncMerge.rebase(current: library, expected: expected, merged: merged)
        let before = Dictionary(library.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = touched
        for notebook in rebased.notebooks where before[notebook.id] != notebook { changed.insert(notebook.id) }
        let removed = Set(before.keys).subtracting(rebased.notebooks.map(\.id))
        if rebased != library {
            logger.info("iCloud sync changed \(changed.count) notebooks, removed \(removed.count), folders \(self.library.folders.count) -> \(rebased.folders.count)")
            library = rebased
            try await repository.saveLibrary(library)
        }
        for id in removed { notebookPreviews[id] = nil }
        if let open = selectedNotebookID {
            if removed.contains(open) {
                logger.info("The open notebook \(open.uuidString, privacy: .public) was deleted on another device; going to Quick Notes")
                await openQuickNote()
            } else if reloadOpenNotebook, touched.contains(open) || before[open]?.pages.map(\.id) != library.notebooks.first(where: { $0.id == open })?.pages.map(\.id) {
                logger.info("iCloud sync rewrote the open notebook \(open.uuidString, privacy: .public); rebuilding the editor")
                editorGeneration &+= 1
            }
        }
        for id in changed.subtracting(removed) { await refreshNotebookPreview(id: id) }
        return skipped
    }

    private func report(_ title: String, _ error: Error) {
        logger.error("\(title, privacy: .public): \(String(reflecting: error), privacy: .public)")
        presentedError = AppError(title: title, message: error.localizedDescription)
    }
}

struct AppError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
