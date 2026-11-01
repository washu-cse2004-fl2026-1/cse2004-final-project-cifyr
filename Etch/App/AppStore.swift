import Foundation
import OSLog
import PencilKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppStore: ObservableObject {
    private static let lastNotebookKey = "Etch.LastOpenedNotebookID"
    private static let lastPageKeyPrefix = "Etch.LastPage."
    static let practiceNotebookKey = "Etch.PracticeNotebookID"
    static let practiceVersionKey = "Etch.PracticeSheetVersion"
    static let tourNotebookKey = "Etch.TourNotebookID"
    @Published private(set) var library = LibrarySnapshot()
    @Published private(set) var notebookPreviews: [UUID: UIImage] = [:]
    @Published var selectedFolderID: UUID?
    @Published var selectedNotebookID: UUID?
    @Published var presentedError: AppError?
    @Published var isLoaded = false
    // Lives here, not in the editor, so the tour carries on when the writer switches notebooks.
    @Published var tour: GestureTourProgress?

    private let repository: NoteRepository
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "app-store")
    private var saveTasks: [UUID: Task<Void, Never>] = [:]

    init(repository: NoteRepository = NoteRepository()) {
        self.repository = repository
    }

    var notebooks: [Notebook] {
        library.notebooks
            .filter { !$0.isQuickNote && ($0.folderID == selectedFolderID || selectedFolderID == nil) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var recentNotebooks: [Notebook] {
        library.notebooks
            .filter { !$0.isQuickNote && $0.lastOpenedAt != nil }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            .prefix(5)
            .map { $0 }
    }

    var selectedNotebook: Notebook? {
        guard let selectedNotebookID else { return nil }
        return library.notebooks.first { $0.id == selectedNotebookID }
    }

    func load() async {
        logger.info("Opening local notebook library")
        defer { isLoaded = true }
        do {
            library = try await repository.loadLibrary()
            var starterNotebookID: UUID?
            if library.notebooks.isEmpty {
                var starter = Notebook.make(name: "My First Notebook", paper: .ruled, cover: .clay)
                starter.lastOpenedAt = .now
                library.notebooks = [starter]
                starterNotebookID = starter.id
                try await repository.saveLibrary(library)
            }
            if let rawID = UserDefaults.standard.string(forKey: Self.lastNotebookKey),
               let id = UUID(uuidString: rawID),
               library.notebooks.contains(where: { $0.id == id }) {
                selectedNotebookID = id
            } else if let starterNotebookID {
                selectedNotebookID = starterNotebookID
                UserDefaults.standard.set(starterNotebookID.uuidString, forKey: Self.lastNotebookKey)
            }
            await loadLibraryPreviews()
            logger.info("Library ready with \(self.library.notebooks.count) notebooks")
        } catch {
            report("Could not open your library", error)
        }
    }

    @discardableResult
    func createNotebook(
        name: String,
        folderID: UUID? = nil,
        paper: PaperStyle = .blank,
        cover: CoverStyle = .clay,
        layoutMode: NotebookLayoutMode = .pages,
        isQuickNote: Bool = false
    ) async -> UUID? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let notebook = Notebook.make(
            name: cleanName,
            folderID: folderID,
            paper: paper,
            cover: cover,
            layoutMode: layoutMode,
            isQuickNote: isQuickNote
        )
        library.notebooks.append(notebook)
        logger.info("Creating notebook \(cleanName, privacy: .public) with id \(notebook.id.uuidString, privacy: .public)")
        await persistLibrary(operation: "create notebook \(cleanName)")
        await refreshNotebookPreview(id: notebook.id)
        return notebook.id
    }

    func createFolder(name: String, parentID: UUID? = nil) async {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        library.folders.append(NotebookFolder(id: UUID(), name: cleanName, parentID: parentID, createdAt: .now))
        await persistLibrary(operation: "create folder \(cleanName)")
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
        library.notebooks.removeAll { $0.id == id }
        notebookPreviews[id] = nil
        UserDefaults.standard.removeObject(forKey: Self.lastPageKeyPrefix + id.uuidString)
        if selectedNotebookID == id { closeNotebook() }
        await persistLibrary(operation: "delete notebook \(id.uuidString)")
    }

    func openNotebook(id: UUID) async {
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else { return }
        library.notebooks[index].lastOpenedAt = .now
        selectedNotebookID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastNotebookKey)
        await persistLibrary(operation: "record recent notebook \(id.uuidString)")
    }

    func closeNotebook() {
        selectedNotebookID = nil
        UserDefaults.standard.removeObject(forKey: Self.lastNotebookKey)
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
        } else if let id = await createNotebook(name: "Quick Notes", paper: .dotted, cover: .ink, isQuickNote: true) {
            await openNotebook(id: id)
        }
    }

    // The tour runs in its own notebook, on a clean page, so practice ink never lands in real notes.
    func startTour() async {
        tour = GestureTourProgress()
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
        guard let id = await createNotebook(name: "Tour", paper: .ruled, cover: .moss) else {
            logger.error("Could not create the tour notebook; starting the tour in place")
            return
        }
        defaults.set(id.uuidString, forKey: Self.tourNotebookKey)
        logger.info("Created tour notebook \(id.uuidString, privacy: .public)")
        await openNotebook(id: id)
    }

    func endTour() {
        logger.info("Tour ended at step \(self.tour?.index ?? -1)")
        tour = nil
    }

    // Reopens the practice notebook if it still exists, redrawing its sheets when they've changed.
    func openPracticeNotebook() async {
        let defaults = UserDefaults.standard
        if let rawID = defaults.string(forKey: Self.practiceNotebookKey),
           let id = UUID(uuidString: rawID),
           let index = library.notebooks.firstIndex(where: { $0.id == id }) {
            if defaults.integer(forKey: Self.practiceVersionKey) < PracticeSheet.version {
                await refreshPracticeSheets(notebookIndex: index)
            }
            logger.info("Opening existing practice notebook \(id.uuidString, privacy: .public)")
            await openNotebook(id: id)
            return
        }
        let notebook = Notebook.make(name: "Practice", cover: .moss)
        library.notebooks.append(notebook)
        guard await refreshPracticeSheets(notebookIndex: library.notebooks.count - 1) else {
            library.notebooks.removeLast()
            return
        }
        defaults.set(notebook.id.uuidString, forKey: Self.practiceNotebookKey)
        logger.info("Created practice notebook \(notebook.id.uuidString, privacy: .public)")
        await refreshNotebookPreview(id: notebook.id)
        await openNotebook(id: notebook.id)
    }

    // Draws each practice sheet as a page background, adding pages when there are new sheets. Ink on them is kept.
    @discardableResult
    private func refreshPracticeSheets(notebookIndex: Int) async -> Bool {
        let notebookID = library.notebooks[notebookIndex].id
        for sheet in PracticeSheet.sheets.indices {
            guard let png = PracticeSheet.renderPNG(sheet: sheet) else {
                logger.error("Practice sheet \(sheet) rendered no PNG data")
                presentedError = AppError(title: "Could not create the practice page", message: "The page image could not be drawn.")
                return false
            }
            do {
                let filename = try await repository.saveAsset(png, fileExtension: "png", notebookID: notebookID)
                let asset = PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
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

    func reorderPages(notebookID: UUID, from offsets: IndexSet, to destination: Int) async {
        guard let index = library.notebooks.firstIndex(where: { $0.id == notebookID }) else { return }
        library.notebooks[index].pages.move(fromOffsets: offsets, toOffset: destination)
        for pageIndex in library.notebooks[index].pages.indices {
            library.notebooks[index].pages[pageIndex].order = pageIndex
            library.notebooks[index].pages[pageIndex].title = "Page \(pageIndex + 1)"
        }
        library.notebooks[index].updatedAt = .now
        await persistLibrary(operation: "reorder pages in \(notebookID.uuidString)")
    }

    func updatePagePaper(notebookID: UUID, pageID: UUID, paper: PaperStyle) async {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else { return }
        library.notebooks[notebookIndex].pages[pageIndex].paper = paper
        library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
        await persistLibrary(operation: "change paper for \(pageID.uuidString)")
        if pageIndex == 0 { await refreshNotebookPreview(id: notebookID) }
    }

    func loadDrawing(notebookID: UUID, pageID: UUID) async -> PKDrawing {
        do {
            guard let data = try await repository.loadDrawing(notebookID: notebookID, pageID: pageID) else {
                return PKDrawing()
            }
            return try PKDrawing(data: data)
        } catch {
            report("Could not load this page's drawing", error)
            return PKDrawing()
        }
    }

    func scheduleDrawingSave(notebookID: UUID, pageID: UUID, drawing: PKDrawing) {
        saveTasks[pageID]?.cancel()
        saveTasks[pageID] = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(450))
            } catch is CancellationError {
                return
            } catch {
                self?.report("Could not schedule page save", error)
                return
            }
            guard !Task.isCancelled else { return }
            let data = drawing.dataRepresentation()
            await self?.saveDrawingData(data, notebookID: notebookID, pageID: pageID)
        }
    }

    func saveDrawingImmediately(notebookID: UUID, pageID: UUID, drawing: PKDrawing) async {
        saveTasks[pageID]?.cancel()
        await saveDrawingData(drawing.dataRepresentation(), notebookID: notebookID, pageID: pageID)
    }

    func assetURL(notebookID: UUID, asset: PageBackgroundAsset) async -> URL? {
        do {
            return try await repository.assetURL(notebookID: notebookID, filename: asset.filename)
        } catch {
            report("Could not open page background \(asset.filename)", error)
            return nil
        }
    }

    func importPDF(from url: URL) async -> UUID? {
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
                let bounds = pdfPage.bounds(for: .mediaBox)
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
                name: url.deletingPathExtension().lastPathComponent,
                folderID: selectedFolderID,
                kind: .pdf,
                cover: .sand,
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

    func repositoryAssetURL(notebookID: UUID, filename: String) async throws -> URL {
        try await repository.assetURL(notebookID: notebookID, filename: filename)
    }

    func repositoryExportURL(filename: String) async throws -> URL {
        try await repository.exportURL(filename: filename)
    }

    private func saveDrawingData(_ data: Data, notebookID: UUID, pageID: UUID) async {
        do {
            try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID)
            if let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
               let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) {
                library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
                library.notebooks[notebookIndex].updatedAt = .now
                try await repository.saveLibrary(library)
                if pageIndex == 0 {
                    await refreshNotebookPreview(id: notebookID, drawingData: data)
                }
            }
        } catch {
            report("Could not save page \(pageID.uuidString)", error)
        }
    }

    private func persistLibrary(operation: String) async {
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

    private func refreshNotebookPreview(id notebookID: UUID, drawingData: Data? = nil) async {
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }),
              let page = notebook.pages.sorted(by: { $0.order < $1.order }).first else {
            notebookPreviews[notebookID] = nil
            return
        }
        do {
            let storedDrawingData: Data?
            if let drawingData {
                storedDrawingData = drawingData
            } else {
                storedDrawingData = try await repository.loadDrawing(notebookID: notebookID, pageID: page.id)
            }
            let drawing = try storedDrawingData.map { try PKDrawing(data: $0) } ?? PKDrawing()
            let assetURL: URL? = if let asset = page.backgroundAsset {
                try await repository.assetURL(notebookID: notebookID, filename: asset.filename)
            } else {
                nil
            }
            let previewData = try ExportService.firstPagePreview(page: page, drawing: drawing, assetURL: assetURL)
            try await repository.saveFirstPagePreview(previewData, notebookID: notebookID)
            notebookPreviews[notebookID] = UIImage(data: previewData)
        } catch {
            logger.error("Could not render preview for notebook \(notebookID.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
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
