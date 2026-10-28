import Foundation
import OSLog
import PencilKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppStore: ObservableObject {
    private static let lastNotebookKey = "Etch.LastOpenedNotebookID"
    private static let actionHistoryKey = "Etch.ActionHistory"
    private static let lastPageKeyPrefix = "Etch.LastPage."
    @Published private(set) var library = LibrarySnapshot()
    @Published private(set) var actionHistory: [EtchIntent: IntentUsage] = [:]
    @Published var selectedFolderID: UUID?
    @Published var selectedNotebookID: UUID?
    @Published var presentedError: AppError?
    @Published var isLoaded = false
    @Published var isCommandCenterPresented = false
    @Published var pendingEditorIntent: EtchIntent?
    @Published var pendingLibraryIntent: EtchIntent?
    @Published private(set) var editorPredictionContext: PredictionContext?

    private let repository: NoteRepository
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "app-store")
    private var saveTasks: [UUID: Task<Void, Never>] = [:]

    init(repository: NoteRepository = NoteRepository()) {
        self.repository = repository
        actionHistory = Self.loadActionHistory()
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
        isQuickNote: Bool = false
    ) async -> UUID? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let notebook = Notebook.make(
            name: cleanName,
            folderID: folderID,
            paper: paper,
            cover: cover,
            isQuickNote: isQuickNote
        )
        library.notebooks.append(notebook)
        logger.info("Creating notebook \(cleanName, privacy: .public) with id \(notebook.id.uuidString, privacy: .public)")
        await persistLibrary(operation: "create notebook \(cleanName)")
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
        editorPredictionContext = nil
        UserDefaults.standard.removeObject(forKey: Self.lastNotebookKey)
    }

    func updateEditorPredictionContext(_ context: PredictionContext) {
        editorPredictionContext = context
    }

    func lastPageID(for notebookID: UUID) -> UUID? {
        UserDefaults.standard.string(forKey: Self.lastPageKeyPrefix + notebookID.uuidString).flatMap(UUID.init(uuidString:))
    }

    func setLastPageID(_ pageID: UUID, for notebookID: UUID) {
        UserDefaults.standard.set(pageID.uuidString, forKey: Self.lastPageKeyPrefix + notebookID.uuidString)
    }

    var currentPredictionContext: PredictionContext {
        if selectedNotebook != nil, let editorPredictionContext {
            return editorPredictionContext
        }
        return PredictionContext(
            scope: .library,
            hasRecentNotebook: !recentNotebooks.isEmpty,
            notebookCount: library.notebooks.filter { !$0.isQuickNote }.count
        )
    }

    func suggestions(limit: Int = 3) -> [EtchSuggestion] {
        Array(PredictionEngine.rankedSuggestions(
            for: currentPredictionContext,
            history: actionHistory
        ).prefix(limit))
    }

    func recordIntent(_ intent: EtchIntent, at date: Date = .now) {
        let previous = actionHistory[intent]
        actionHistory[intent] = IntentUsage(count: (previous?.count ?? 0) + 1, lastUsedAt: date)
        persistActionHistory()
    }

    func performIntent(_ intent: EtchIntent) async {
        recordIntent(intent)
        switch intent {
        case .resumeLatest:
            if let notebook = recentNotebooks.first { await openNotebook(id: notebook.id) }
        case .newNotebook:
            if let id = await createNotebook(name: nextUntitledNotebookName()) { await openNotebook(id: id) }
        case .quickNote:
            await openQuickNote()
        case .importPDF:
            if selectedNotebook != nil {
                pendingEditorIntent = .importPDF
            } else {
                pendingLibraryIntent = .importPDF
            }
        case .returnToLibrary:
            if selectedNotebook != nil { pendingEditorIntent = .returnToLibrary }
        default:
            guard selectedNotebook != nil else { return }
            pendingEditorIntent = intent
        }
    }

    func openQuickNote() async {
        if let quickNote = library.notebooks.first(where: \.isQuickNote) {
            await openNotebook(id: quickNote.id)
        } else if let id = await createNotebook(name: "Quick Notes", paper: .dotted, cover: .ink, isQuickNote: true) {
            await openNotebook(id: id)
        }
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

    private func nextUntitledNotebookName() -> String {
        let base = "Untitled Notebook"
        let existing = Set(library.notebooks.map(\.name))
        guard existing.contains(base) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)") { suffix += 1 }
        return "\(base) \(suffix)"
    }

    private func persistActionHistory() {
        let entries = actionHistory.map { ActionHistoryEntry(intent: $0.key, usage: $0.value) }
        do {
            let data = try JSONEncoder().encode(entries)
            UserDefaults.standard.set(data, forKey: Self.actionHistoryKey)
        } catch {
            logger.error("Could not save action history: \(String(reflecting: error), privacy: .public)")
        }
    }

    private static func loadActionHistory() -> [EtchIntent: IntentUsage] {
        guard let data = UserDefaults.standard.data(forKey: actionHistoryKey),
              let entries = try? JSONDecoder().decode([ActionHistoryEntry].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: entries.map { ($0.intent, $0.usage) })
    }

    private func report(_ title: String, _ error: Error) {
        logger.error("\(title, privacy: .public): \(String(reflecting: error), privacy: .public)")
        presentedError = AppError(title: title, message: error.localizedDescription)
    }
}

private struct ActionHistoryEntry: Codable {
    let intent: EtchIntent
    let usage: IntentUsage
}

struct AppError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
