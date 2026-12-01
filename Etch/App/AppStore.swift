import OSLog
import PencilKit
import SwiftUI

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
    private static let lastViewportKeyPrefix = "Etch.LastViewport."
    static let startHereNotebookKey = "Etch.StartHereNotebookID"
    static let startHereVersionKey = "Etch.StartHereVersion"
    // Which guide page each of the notebook's pages shows, by page id, so an update redraws the right ones even after
    // the writer reorders them.
    static let startHerePagesKey = "Etch.StartHerePages"
    static let tourNotebookKey = "Etch.TourNotebookID"
    static let lastImportFolderKey = "Etch.LastImportFolderID"
    static let quickNotesName = "Quick Notes"
    @Published private(set) var library = LibrarySnapshot()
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
    // Pages saved since the library last recorded them, per notebook. Recording republishes the library (re-rendering
    // the editor under the next word), so saves while writing only collect here; leaving the notebook or the app
    // records them all at once.
    private var unrecordedSaves: [UUID: Set<UUID>] = [:]
    private var announcedDamage: Set<PageKey> = []
    private var recordingDeferrals = 0
    private var librarySequence: UInt64 = 0
    // Every window's root view asks for a load; a second one would replace the library already being edited.
    private var loadStarted = false
    // Set when library.json and its backup both failed to decode. Saving the empty library then would overwrite
    // both, so library saves stop, and no notebook opens (its ink would be recorded nowhere), until a retry reads it.
    @Published private(set) var libraryLoadFailed = false
    // Notebooks deleted in the last 30 days, newest first; the switcher offers them back.
    @Published private(set) var recentlyDeleted: [DeletedNotebook] = []
    // The open editor's settle-and-flush, run first by a suspend save so ink a gesture holds is written too.
    private var suspendPreparation: (owner: UUID, run: @MainActor () async -> Void)?
    private(set) var suspendTaskID: UIBackgroundTaskIdentifier = .invalid
    private var suspendSaveAgain = false
    // Bumped when sync wrote the open notebook's ink underneath the editor, so RootView builds a fresh one.
    @Published private(set) var editorGeneration = 0
    // A page the open editor should scroll to: pages a PDF added to the notebook that's already open.
    @Published var pageToReveal: PageReveal?
    // Only the app makes the Start here notebook; tests and previews start with a bare library.
    private let makesStartHere: Bool
    // The learned hand that earlier pages teach once the library is open; nil in tests, which must never read the
    // writer's notebooks into it.
    private let handwriting: HandwritingStore?
    private var handwritingBackfill: Task<Void, Never>?
    static let backfillDelay: Duration = .seconds(10)
    // Draws a Start here page's PNG; tests of the guide's lifecycle swap in a tiny one, as drawing every page in
    // synthesized handwriting takes seconds.
    private let startHereRenderer: (Int) -> Data?

    init(repository: NoteRepository = NoteRepository(), autosaveInterval: Duration = .seconds(5), makesStartHere: Bool = false,
         handwriting: HandwritingStore? = nil, startHereRenderer: @escaping (Int) -> Data? = { StartHereGuide.renderPNG(page: $0) }) {
        self.repository = repository
        self.autosaveInterval = autosaveInterval
        self.makesStartHere = makesStartHere
        self.handwriting = handwriting
        self.startHereRenderer = startHereRenderer
    }

    var hasUnsavedDrawings: Bool { !unsavedDrawings.isEmpty || !pageWrites.isEmpty }
    var isAutosaveArmed: Bool { autosaveTask != nil }
    var scheduledSaveCount: Int { saveTasks.count }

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
            // Nothing at all: the first launch on this iPad (a deleted Start here leaves Quick Notes behind).
            let isFresh = library.notebooks.isEmpty && library.folders.isEmpty
            // There is no home screen; Quick Notes is made on first launch and is where a binder with nothing else opens.
            if !library.notebooks.contains(where: \.isQuickNote) {
                let quickNote = Self.makeQuickNote()
                library.notebooks.append(quickNote)
                logger.info("Made Quick Notes \(quickNote.id.uuidString, privacy: .public) for a library of \(self.library.notebooks.count - 1) notebooks")
                // The library read fine, so a failed write here mustn't stop later saves; the next one records it.
                do {
                    try await writeLibrary()
                } catch {
                    report("Could not save the new Quick Notes", error)
                }
            }
            let startHere = isFresh && makesStartHere ? await makeStartHere() : nil
            // Launches go back to the notebook that was open last, not to Quick Notes.
            let lastOpen = UserDefaults.standard.string(forKey: Self.lastNotebookKey).flatMap(UUID.init(uuidString:))
            if let id = startHere ?? Self.launchNotebookID(in: library, lastOpen: lastOpen),
               let notebook = library.notebooks.first(where: { $0.id == id }) {
                selectedNotebookID = id
                UserDefaults.standard.set(id.uuidString, forKey: Self.lastNotebookKey)
                logger.info("Launching into \(notebook.name, privacy: .public) \(id.uuidString, privacy: .public), page \(self.lastPageID(for: id)?.uuidString ?? "first", privacy: .public)")
            }
            if startHere == nil, makesStartHere { await refreshStartHereIfOutdated() }
            logger.info("Library ready with \(self.library.notebooks.count) notebooks")
            await clearOldDeletedNotebooks()
            relaxImportedFileProtectionOnce()
            if let handwriting { startHandwritingBackfill(handwriting) }
            #if DEBUG
            await seedPerformanceNotebookIfRequested()
            await seedCanvasNotebookIfRequested()
            offerSampleImportIfRequested()
            offerSampleNotebookFileIfRequested()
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

    // A circled "new notebook": named as the new-notebook sheet would suggest, in the section of the notebook it was
    // written in (Quick Notes has none).
    @discardableResult
    func createNotebook(besides notebookID: UUID?) async -> UUID? {
        let current = library.notebooks.first { $0.id == notebookID }
        let folderID = current?.isQuickNote == true ? nil : current?.folderID
        let form = NewNotebookForm(library: library, folderInView: folderID)
        logger.info("New notebook \(form.resolvedName, privacy: .public) beside \(notebookID?.uuidString ?? "none", privacy: .public), folder \(folderID?.uuidString ?? "none", privacy: .public)")
        return await createNotebook(name: form.resolvedName, folderID: folderID, paper: form.paper, layoutMode: form.layoutMode)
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
            saveTasks.removeValue(forKey: key)?.cancel()
            unsavedDrawings[key] = nil
        }
        unrecordedSaves[id] = nil
        let doomed = library.notebooks.first { $0.id == id }
        library.notebooks.removeAll { $0.id == id }
        UserDefaults.standard.removeObject(forKey: Self.lastPageKeyPrefix + id.uuidString)
        UserDefaults.standard.removeObject(forKey: Self.lastViewportKeyPrefix + id.uuidString)
        await persistLibrary(operation: "delete notebook \(id.uuidString)")
        if let doomed { await setAside([doomed]) }
        if selectedNotebookID == id {
            logger.info("Deleted the open notebook \(id.uuidString, privacy: .public); going back to Quick Notes")
            await openQuickNote()
        }
    }

    // Deleted notebooks keep their files in Recently Deleted for 30 days. A failure leaves them where they were.
    private func setAside(_ notebooks: [Notebook]) async {
        for notebook in notebooks {
            do {
                try await repository.moveToTrash(notebook)
            } catch {
                logger.error("Couldn't move notebook \(notebook.id.uuidString, privacy: .public) to Recently Deleted; its files stay in place: \(String(reflecting: error), privacy: .public)")
            }
        }
        await refreshRecentlyDeleted()
    }

    private func refreshRecentlyDeleted() async {
        let present = Set(library.notebooks.map(\.id))
        // One brought back by sync is in the binder already; offering it again would make a second copy.
        recentlyDeleted = await repository.trash().filter { !present.contains($0.notebook.id) }
    }

    func clearOldDeletedNotebooks(now: Date = .now) async {
        let cleared = await repository.purgeTrash(deletedBefore: now.addingTimeInterval(-DeletedNotebook.keptFor))
        if cleared > 0 { logger.info("Cleared \(cleared) notebooks deleted more than 30 days ago") }
        await refreshRecentlyDeleted()
    }

    @discardableResult
    func restoreDeletedNotebook(_ deleted: DeletedNotebook) async -> UUID? {
        guard !libraryLoadFailed else { return nil }
        guard !library.notebooks.contains(where: { $0.id == deleted.notebook.id }) else {
            logger.notice("Notebook \(deleted.notebook.id.uuidString, privacy: .public) is in the binder already; not restoring a second copy")
            await refreshRecentlyDeleted()
            return nil
        }
        do {
            var notebook = try await repository.restoreFromTrash(deleted)
            // A folder deleted meanwhile leaves it loose rather than pointing at nothing.
            if let folderID = notebook.folderID, !library.folders.contains(where: { $0.id == folderID }) { notebook.folderID = nil }
            notebook.isQuickNote = false
            // A notebook left or unshared comes back as this account's own copy; still marked as someone else's, the
            // next sync would set it aside again.
            if notebook.sharedFrom != nil {
                notebook.sharedFrom = nil
                notebook.isShared = false
            }
            notebook.updatedAt = .now
            library.notebooks.append(notebook)
            logger.info("Restored notebook \(notebook.id.uuidString, privacy: .public) \(notebook.name, privacy: .public) from Recently Deleted")
            await persistLibrary(operation: "restore notebook \(notebook.id.uuidString)")
            await refreshRecentlyDeleted()
            return notebook.id
        } catch {
            report("Could not restore \(deleted.notebook.name)", error)
            await refreshRecentlyDeleted()
            return nil
        }
    }

    func openNotebook(id: UUID) async {
        guard library.notebooks.contains(where: { $0.id == id }) else { return }
        // Whatever the last notebook still holds goes to disk before the next one reads anything. Its pages are recorded
        // below with the open time, so library.json is written once.
        await saveUnsavedDrawings(reason: "opening notebook \(id.uuidString)", whileWriting: true)
        // Looked up again: the library can change while the ink saves.
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }) else {
            logger.error("Notebook \(id.uuidString, privacy: .public) went away while opening it")
            return
        }
        library.notebooks[index].lastOpenedAt = .now
        selectedNotebookID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastNotebookKey)
        if unrecordedSaves.isEmpty {
            await persistLibrary(operation: "record recent notebook \(id.uuidString)", notifySync: false)
        } else {
            await recordSavedPages()
        }
    }

    func lastPageID(for notebookID: UUID) -> UUID? {
        UserDefaults.standard.string(forKey: Self.lastPageKeyPrefix + notebookID.uuidString).flatMap(UUID.init(uuidString:))
    }

    func setLastPageID(_ pageID: UUID, for notebookID: UUID) {
        UserDefaults.standard.set(pageID.uuidString, forKey: Self.lastPageKeyPrefix + notebookID.uuidString)
    }

    // The notebook a launch opens: the one recorded as open last when it's still here, else the one opened most
    // recently on this iPad (lastOpenedAt never syncs, and is saved to the second), else Quick Notes.
    static func launchNotebookID(in library: LibrarySnapshot, lastOpen: UUID? = nil) -> UUID? {
        if let lastOpen, library.notebooks.contains(where: { $0.id == lastOpen }) { return lastOpen }
        let opened = library.notebooks.compactMap { notebook in notebook.lastOpenedAt.map { (notebook.id, $0) } }
        if let newest = opened.max(by: { $0.1 < $1.1 }) { return newest.0 }
        return library.notebooks.first(where: \.isQuickNote)?.id
    }

    // Where the page was scrolled and zoomed when the notebook was last left, on this iPad only.
    func lastViewport(for notebookID: UUID) -> NotebookViewport? {
        guard let data = UserDefaults.standard.data(forKey: Self.lastViewportKeyPrefix + notebookID.uuidString) else { return nil }
        do {
            return try JSONDecoder().decode(NotebookViewport.self, from: data)
        } catch {
            logger.error("Saved view of notebook \(notebookID.uuidString, privacy: .public) is unreadable; opening at its last page: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    func setLastViewport(_ viewport: NotebookViewport, for notebookID: UUID) {
        do {
            let data = try JSONEncoder().encode(viewport)
            UserDefaults.standard.set(data, forKey: Self.lastViewportKeyPrefix + notebookID.uuidString)
            setLastPageID(viewport.pageID, for: notebookID)
        } catch {
            logger.error("Could not remember the view of notebook \(notebookID.uuidString, privacy: .public): \(String(reflecting: error), privacy: .public)")
        }
    }


    // The library couldn't be read: read it again, as at launch. Nothing was written in between.
    func retryLoad() async {
        guard libraryLoadFailed else { return }
        logger.info("Reading the library again after it failed to load")
        libraryLoadFailed = false
        loadStarted = false
        isLoaded = false
        await load()
    }

    // Another account signed in: this library goes aside for the account it synced with, and the new account's own
    // (kept here from before, or empty for sync to fill) opens in its place. Nothing is merged between accounts.
    func switchAccountLibrary(to owner: NoteRepository.Owner, carrying: [URL]) async throws {
        guard isLoaded, !libraryLoadFailed else { throw SyncError.libraryNotReady }
        await saveUnsavedDrawings(reason: "switching to another account's library")
        for task in saveTasks.values { task.cancel() }
        saveTasks.removeAll()
        unsavedDrawings.removeAll()
        unrecordedSaves.removeAll()
        logger.notice("Switching from \(self.library.notebooks.count) notebooks to the library of account \(owner.userID, privacy: .private)")
        try await repository.switchLibrary(to: owner, carrying: carrying)
        library = try await repository.loadLibrary()
        if !library.notebooks.contains(where: \.isQuickNote) {
            library.notebooks.append(Self.makeQuickNote())
            try await writeLibrary()
        }
        selectedFolderID = nil
        selectedNotebookID = Self.launchNotebookID(in: library)
        if let id = selectedNotebookID { UserDefaults.standard.set(id.uuidString, forKey: Self.lastNotebookKey) }
        editorGeneration &+= 1
        await refreshRecentlyDeleted()
        logger.notice("Opened account \(owner.userID, privacy: .private)'s library: \(self.library.notebooks.count) notebooks")
    }

    // MARK: Sharing

    var hasSharedNotebooks: Bool { library.notebooks.contains { $0.sharedFrom != nil } }

    // The inbox as the server lists it: a notebook no longer shared here goes to Recently Deleted (its ink stays on this
    // iPad for 30 days), and one whose role changed takes the new role.
    func reconcileShared(_ entries: [SharedNotebookEntry]) async {
        guard isLoaded, !libraryLoadFailed else { return }
        let origins = Dictionary(entries.map { ($0.notebookID, $0.origin) }, uniquingKeysWith: { first, _ in first })
        var gone: [Notebook] = []
        var changed = false
        for index in library.notebooks.indices.reversed() {
            guard let from = library.notebooks[index].sharedFrom else { continue }
            guard let origin = origins[library.notebooks[index].id], origin.owner == from.owner else {
                gone.append(library.notebooks.remove(at: index))
                changed = true
                continue
            }
            if origin != from {
                logger.info("Shared notebook \(self.library.notebooks[index].id.uuidString, privacy: .public) is now \(origin.role.rawValue, privacy: .public) here")
                library.notebooks[index].sharedFrom = origin
                changed = true
            }
        }
        guard changed else { return }
        await persistLibrary(operation: "update shared notebooks")
        if !gone.isEmpty {
            logger.notice("\(gone.count) notebooks are no longer shared with this account; setting them aside")
            if let open = selectedNotebookID, gone.contains(where: { $0.id == open }) { await openQuickNote() }
            await setAside(gone)
        }
    }

    // The owner shared a notebook or stopped sharing it with its last person: synced, so every device merges its ink.
    func setNotebookShared(_ id: UUID, _ shared: Bool) async {
        guard let index = library.notebooks.firstIndex(where: { $0.id == id }), library.notebooks[index].isShared != shared else { return }
        library.notebooks[index].isShared = shared
        library.notebooks[index].updatedAt = .now
        logger.info("Notebook \(id.uuidString, privacy: .public) is \(shared ? "shared" : "no longer shared", privacy: .public)")
        await persistLibrary(operation: "mark notebook \(id.uuidString) shared")
    }

    // Left from this side: off this iPad, kept 30 days in Recently Deleted like any delete.
    func removeSharedNotebook(_ id: UUID) async {
        guard let notebook = library.notebooks.first(where: { $0.id == id }), notebook.sharedFrom != nil else { return }
        library.notebooks.removeAll { $0.id == id }
        await persistLibrary(operation: "leave shared notebook \(id.uuidString)")
        if selectedNotebookID == id { await openQuickNote() }
        await setAside([notebook])
    }

    func libraryOwner() async -> NoteRepository.Owner? {
        await repository.owner()
    }

    // `joiningExisting`: the account already has notebooks, so this device's untouched guide would only arrive on the
    // others as a second copy of something they've had or deleted.
    func claimLibrary(for owner: NoteRepository.Owner, joiningExisting: Bool = false) async {
        do {
            try await repository.setOwner(owner)
        } catch {
            logger.error("Couldn't record which account this library syncs with: \(String(reflecting: error), privacy: .public)")
        }
        if joiningExisting { await setAsideUntouchedStartHere() }
    }

    private func setAsideUntouchedStartHere() async {
        guard let id = UserDefaults.standard.string(forKey: Self.startHereNotebookKey).flatMap(UUID.init(uuidString:)),
              let notebook = library.notebooks.first(where: { $0.id == id }) else { return }
        guard await !hasWriting(notebook) else {
            logger.info("Start here \(id.uuidString, privacy: .public) has writing on it; it joins the account like any notebook")
            return
        }
        startHereTask?.cancel()
        logger.notice("Joining an account with notebooks; setting this device's untouched Start here \(id.uuidString, privacy: .public) aside instead of uploading it")
        library.notebooks.removeAll { $0.id == id }
        await persistLibrary(operation: "set aside an untouched Start here")
        await setAside([notebook])
        if selectedNotebookID == id { await openQuickNote() }
    }

    // Ink, placed images or an imported page: anything the writer put there. A guide page's own background doesn't count.
    func hasWriting(_ notebook: Notebook) async -> Bool {
        let isGuide = UserDefaults.standard.string(forKey: Self.startHereNotebookKey) == notebook.id.uuidString
        for page in notebook.pages {
            if !page.images.isEmpty || (!isGuide && page.backgroundAsset != nil) { return true }
            if let drawing = await readDrawing(notebookID: notebook.id, pageID: page.id, announcing: false), !drawing.strokes.isEmpty { return true }
        }
        return false
    }

    // Two devices that each made Quick Notes before they first synced end up with two, and the binder opens on one.
    // Every device settles them the same way: the one with writing stays (the older on a tie), an empty extra goes,
    // and an extra with writing stays as an ordinary notebook.
    func settleQuickNotes() async {
        let quickNotes = library.notebooks.filter(\.isQuickNote)
        guard quickNotes.count > 1 else { return }
        var written: [UUID: Bool] = [:]
        for notebook in quickNotes { written[notebook.id] = await hasWriting(notebook) }
        let ranked = quickNotes.sorted {
            let (a, b) = (written[$0.id] == true, written[$1.id] == true)
            if a != b { return a }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        let keep = ranked[0]
        var dropped: [Notebook] = []
        for extra in ranked.dropFirst() {
            guard let index = library.notebooks.firstIndex(where: { $0.id == extra.id }) else { continue }
            if written[extra.id] == true {
                library.notebooks[index].isQuickNote = false
                library.notebooks[index].name = Self.quickNotesName + " (earlier)"
                logger.notice("Two Quick Notes after sync; \(extra.id.uuidString, privacy: .public) has writing, so it stays as a notebook")
            } else {
                dropped.append(extra)
                logger.notice("Two Quick Notes after sync; setting the empty \(extra.id.uuidString, privacy: .public) aside, keeping \(keep.id.uuidString, privacy: .public)")
            }
        }
        library.notebooks.removeAll { notebook in dropped.contains { $0.id == notebook.id } }
        await persistLibrary(operation: "settle two Quick Notes")
        if !dropped.isEmpty { await setAside(dropped) }
        if let open = selectedNotebookID, dropped.contains(where: { $0.id == open }) { await openNotebook(id: keep.id) }
    }

    func openQuickNote() async {
        guard !libraryLoadFailed else {
            logger.error("Not opening Quick Notes: the library failed to load, so its ink would be recorded nowhere")
            return
        }
        if let quickNote = library.notebooks.first(where: \.isQuickNote) {
            await openNotebook(id: quickNote.id)
        } else {
            let quickNote = Self.makeQuickNote()
            library.notebooks.append(quickNote)
            await persistLibrary(operation: "make Quick Notes")
            await openNotebook(id: quickNote.id)
        }
    }

    // Dotted, and opened now: it's where a binder with nothing else opens.
    static func makeQuickNote() -> Notebook {
        var quickNote = Notebook.make(name: quickNotesName, paper: .dotted, isQuickNote: true)
        quickNote.lastOpenedAt = .now
        return quickNote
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

    // -EtchSampleNotebookFile YES hands the app a two-page "Field Notes.etch" with ink, filed under "Lab", the way
    // Files would, so UI tests can drive a notebook file's import.
    private func offerSampleNotebookFileIfRequested() {
        guard UserDefaults.standard.bool(forKey: "EtchSampleNotebookFile") else { return }
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("Inbox", isDirectory: true)
        let url = inbox.appendingPathComponent("Field Notes.etch")
        var notebook = Notebook.make(name: "Field Notes", paper: .ruled)
        notebook.pages.append(.make(order: 1, paper: .grid))
        let section = EtchNotebookManifest.Section(id: UUID(), name: "Lab", path: "Lab")
        notebook.folderID = section.id
        let ink = PKDrawing(strokes: InkGestureSynthesizer.handwriting("field", origin: CGPoint(x: 120, y: 160)))
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let manifest = EtchNotebookManifest(exportedAt: .now, appVersion: nil, notebook: notebook, section: section)
            let data = try EtchNotebookFile.encode([
                .init(name: EtchNotebookFile.manifestName, data: try EtchNotebookFile.encoder().encode(manifest)),
                .init(name: EtchNotebookFile.drawingName(notebook.pages[0].id), data: ink.dataRepresentation()),
            ])
            try data.write(to: url, options: .atomic)
            openIncomingFile(url)
        } catch {
            logger.error("Could not write the sample notebook file: \(String(reflecting: error), privacy: .public)")
        }
    }

    // -EtchSeedCanvas <name> [-EtchSeedCanvasPaper grid] opens a canvas notebook of that name, made on the first launch,
    // so canvas UI tests skip making one through the index and relaunching into it.
    private func seedCanvasNotebookIfRequested() async {
        guard let name = UserDefaults.standard.string(forKey: "EtchSeedCanvas"), !name.isEmpty else { return }
        if let existing = library.notebooks.first(where: { $0.name == name }) {
            await openNotebook(id: existing.id)
            return
        }
        let paper = UserDefaults.standard.string(forKey: "EtchSeedCanvasPaper").flatMap(PaperStyle.init(rawValue:)) ?? .blank
        guard let id = await createNotebook(name: name, paper: paper, layoutMode: .canvas) else {
            logger.error("Could not seed the canvas notebook \(name, privacy: .public)")
            return
        }
        logger.info("Seeded canvas notebook \(name, privacy: .public) \(id.uuidString, privacy: .public)")
        await openNotebook(id: id)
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
        for (pageIndex, guidePage) in [(3, 0), (7, 1)] {
            guard let png = StartHereGuide.renderPNG(page: guidePage),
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

    // MARK: Start here

    // Drawing the rest of the guide's pages after the first is open; tests wait on it.
    private(set) var startHereTask: Task<Void, Never>?

    // The first launch's guide notebook. Its first page is drawn before it opens and the rest are added as each is
    // drawn, so the writer isn't kept waiting for pages they haven't reached. Nil when the first page can't be drawn.
    func makeStartHere() async -> UUID? {
        var notebook = Notebook.make(name: StartHereGuide.notebookName)
        // A second on from Quick Notes, made in the same instant: dates are saved to the second, and the newer one is
        // what a launch reopens.
        notebook.lastOpenedAt = Date.now.addingTimeInterval(1)
        logger.info("Making the Start here notebook \(notebook.id.uuidString, privacy: .public), \(StartHereGuide.pages.count) pages, version \(StartHereGuide.version)")
        guard let asset = await startHereAsset(page: 0, notebookID: notebook.id) else { return nil }
        notebook.pages[0].backgroundAsset = asset
        library.notebooks.append(notebook)
        let defaults = UserDefaults.standard
        defaults.set(notebook.id.uuidString, forKey: Self.startHereNotebookKey)
        defaults.set(StartHereGuide.version, forKey: Self.startHereVersionKey)
        defaults.set([notebook.pages[0].id.uuidString: 0], forKey: Self.startHerePagesKey)
        await persistLibrary(operation: "make Start here")
        let id = notebook.id
        startHereTask = Task { [weak self] in
            await self?.addStartHerePages(from: 1, notebookID: id)
        }
        return id
    }

    func isStartHere(_ notebookID: UUID) -> Bool {
        UserDefaults.standard.string(forKey: Self.startHereNotebookKey) == notebookID.uuidString
    }

    private func addStartHerePages(from first: Int, notebookID: UUID) async {
        guard first < StartHereGuide.pages.count else { return }
        for index in first..<StartHereGuide.pages.count {
            // One page per turn of the main actor, so the open editor keeps taking ink meanwhile.
            await Task.yield()
            guard let asset = await startHereAsset(page: index, notebookID: notebookID) else { return }
            guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
                logger.info("Start here \(notebookID.uuidString, privacy: .public) was removed while its pages were drawn; stopping at \(index)")
                return
            }
            var page = NotePage.make(order: library.notebooks[notebookIndex].pages.count)
            page.backgroundAsset = asset
            library.notebooks[notebookIndex].pages.append(page)
            var map = UserDefaults.standard.dictionary(forKey: Self.startHerePagesKey) as? [String: Int] ?? [:]
            map[page.id.uuidString] = index
            UserDefaults.standard.set(map, forKey: Self.startHerePagesKey)
            await persistLibrary(operation: "add Start here page \(index + 1)")
        }
        logger.info("Start here \(notebookID.uuidString, privacy: .public) has all \(StartHereGuide.pages.count) pages")
    }

    // An app update that changed the guide redraws the pages of a Start here notebook that's still kept, under the
    // writer's ink, and adds any new ones at the end. A deleted one is never made again.
    func refreshStartHereIfOutdated() async {
        let defaults = UserDefaults.standard
        guard let id = defaults.string(forKey: Self.startHereNotebookKey).flatMap(UUID.init(uuidString:)),
              library.notebooks.contains(where: { $0.id == id }) else { return }
        let map = defaults.dictionary(forKey: Self.startHerePagesKey) as? [String: Int] ?? [:]
        // Pages the guide gained since this notebook was made, or that a first launch quit before drawing, go at its
        // end. The map keeps pages the writer deleted, so those aren't made again.
        let newest = map.values.max() ?? -1
        guard defaults.integer(forKey: Self.startHereVersionKey) < StartHereGuide.version else {
            if newest + 1 < StartHereGuide.pages.count {
                logger.info("Start here \(id.uuidString, privacy: .public) stopped at page \(newest + 1) of \(StartHereGuide.pages.count); drawing the rest")
                startHereTask = Task { [weak self] in
                    await self?.addStartHerePages(from: newest + 1, notebookID: id)
                }
            }
            return
        }
        logger.info("Redrawing Start here \(id.uuidString, privacy: .public) from version \(defaults.integer(forKey: Self.startHereVersionKey)) to \(StartHereGuide.version)")
        for (rawID, guideIndex) in map.sorted(by: { $0.value < $1.value }) {
            guard let pageID = UUID(uuidString: rawID), guideIndex < StartHereGuide.pages.count,
                  library.notebooks.first(where: { $0.id == id })?.pages.contains(where: { $0.id == pageID }) == true,
                  let asset = await startHereAsset(page: guideIndex, notebookID: id),
                  let notebookIndex = library.notebooks.firstIndex(where: { $0.id == id }),
                  let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else { continue }
            library.notebooks[notebookIndex].pages[pageIndex].backgroundAsset = asset
            library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
        }
        defaults.set(StartHereGuide.version, forKey: Self.startHereVersionKey)
        await persistLibrary(operation: "redraw Start here")
        if newest + 1 < StartHereGuide.pages.count {
            await addStartHerePages(from: newest + 1, notebookID: id)
        }
    }

    private func startHereAsset(page index: Int, notebookID: UUID) async -> PageBackgroundAsset? {
        let started = ProcessInfo.processInfo.systemUptime
        guard let png = startHereRenderer(index) else {
            logger.error("Start here page \(index + 1) rendered no PNG data")
            return nil
        }
        do {
            let filename = try await repository.saveAsset(png, fileExtension: "png", notebookID: notebookID)
            logger.debug("Drew Start here page \(index + 1) (\(png.count) bytes) in \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms")
            return PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
        } catch {
            report("Could not save the Start here page", error)
            return nil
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
    }

    // Numbered the way sync numbers them, so a conflicted copy keeps its mark through a move, insert or delete.
    private func renumberPages(in notebookIndex: Int) {
        for pageIndex in library.notebooks[notebookIndex].pages.indices {
            library.notebooks[notebookIndex].pages[pageIndex].order = pageIndex
            let title = library.notebooks[notebookIndex].pages[pageIndex].title
            library.notebooks[notebookIndex].pages[pageIndex].title = SyncMerge.numberedTitle(title, index: pageIndex)
        }
        library.notebooks[notebookIndex].updatedAt = .now
    }

    // Changes the page and stamps it edited, and its notebook too unless `stampsNotebook` is false. False, after logging,
    // when the notebook or page is gone (looked up at the call, so after any save the caller awaited).
    @discardableResult
    private func mutatePage(_ notebookID: UUID, _ pageID: UUID, to what: String, stampsNotebook: Bool = true,
                            _ change: (inout NotePage) -> Void) -> Bool {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let pageIndex = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else {
            logger.error("No page \(pageID.uuidString, privacy: .public) in notebook \(notebookID.uuidString, privacy: .public) to \(what, privacy: .public)")
            return false
        }
        change(&library.notebooks[notebookIndex].pages[pageIndex])
        library.notebooks[notebookIndex].pages[pageIndex].updatedAt = .now
        if stampsNotebook { library.notebooks[notebookIndex].updatedAt = .now }
        return true
    }

    private func page(_ notebookID: UUID, _ pageID: UUID) -> NotePage? {
        library.notebooks.first { $0.id == notebookID }?.pages.first { $0.id == pageID }
    }

    // A picture page keeps the picture's shape at `width`, held to 1:3 either way so it can still be written on.
    nonisolated static func pictureSize(_ pixelSize: CGSize, width: CGFloat) -> PageSize {
        let ratio = min(max(pixelSize.height / max(pixelSize.width, 1), 1.0 / 3), 3)
        return PageSize(width: width, height: (width * ratio).rounded())
    }

    func updatePagePaper(notebookID: UUID, pageID: UUID, paper: PaperStyle) async {
        guard mutatePage(notebookID, pageID, to: "change paper on", stampsNotebook: false, { $0.paper = paper }) else { return }
        await persistLibrary(operation: "change paper for \(pageID.uuidString)")
    }

    func updatePageImages(notebookID: UUID, pageID: UUID, images: [PageImage]) async {
        guard mutatePage(notebookID, pageID, to: "place images on", { $0.images = images }) else { return }
        await persistLibrary(operation: "update \(images.count) images on \(pageID.uuidString)")
    }

    // Stores a captured or picked picture with the notebook; returns its filename, or nil after reporting why it failed.
    func saveImageAsset(_ data: Data, notebookID: UUID, fileExtension: String = "png") async -> String? {
        do {
            return try await repository.saveAsset(data, fileExtension: fileExtension, notebookID: notebookID)
        } catch {
            report("Could not save the image", error)
            return nil
        }
    }

    // MARK: Page editor

    // A blank page at `index` (clamped), on the paper of the page before it unless one is given.
    @discardableResult
    func insertPage(into notebookID: UUID, at index: Int, paper: PaperStyle? = nil) async -> UUID? {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
            logger.error("No notebook \(notebookID.uuidString, privacy: .public) to add a page to")
            return nil
        }
        let pages = library.notebooks[notebookIndex].pages
        let position = min(max(0, index), pages.count)
        let neighbour = position > 0 ? pages[position - 1] : pages.first
        let page = NotePage.make(order: position, paper: paper ?? neighbour?.paper ?? .blank)
        library.notebooks[notebookIndex].pages.insert(page, at: position)
        renumberPages(in: notebookIndex)
        logger.info("Inserted page \(page.id.uuidString, privacy: .public) at \(position) of \(pages.count + 1) in \(notebookID.uuidString, privacy: .public)")
        await persistLibrary(operation: "insert page at \(position) in \(notebookID.uuidString)")
        return page.id
    }

    func movePage(notebookID: UUID, pageID: UUID, to index: Int) async {
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }),
              let from = library.notebooks[notebookIndex].pages.firstIndex(where: { $0.id == pageID }) else {
            logger.error("No page \(pageID.uuidString, privacy: .public) in notebook \(notebookID.uuidString, privacy: .public) to move")
            return
        }
        let to = min(max(0, index), library.notebooks[notebookIndex].pages.count - 1)
        guard from != to else { return }
        let page = library.notebooks[notebookIndex].pages.remove(at: from)
        library.notebooks[notebookIndex].pages.insert(page, at: to)
        renumberPages(in: notebookIndex)
        logger.info("Moved page \(pageID.uuidString, privacy: .public) from \(from) to \(to) in \(notebookID.uuidString, privacy: .public)")
        await persistLibrary(operation: "move page \(pageID.uuidString) to \(to)")
    }

    // A picture behind the page's ink. The page takes the picture's shape at its own width, since a background is
    // stretched to fill the page; extreme shapes are held to 1:3 so the page can still be written on.
    @discardableResult
    func setPageBackgroundImage(notebookID: UUID, pageID: UUID, imageData: Data, fileExtension: String, pixelSize: CGSize) async -> Bool {
        guard library.notebooks.contains(where: { $0.id == notebookID }) else { return false }
        guard let filename = await saveImageAsset(imageData, notebookID: notebookID, fileExtension: fileExtension) else { return false }
        guard mutatePage(notebookID, pageID, to: "set its background \(filename) on, after saving it", {
            $0.backgroundAsset = PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
            $0.size = Self.pictureSize(pixelSize, width: $0.size.width)
        }) else { return false }
        logger.info("Page \(pageID.uuidString, privacy: .public) takes background \(filename, privacy: .public) from a \(Int(pixelSize.width))x\(Int(pixelSize.height)) picture")
        await persistLibrary(operation: "set background of \(pageID.uuidString)")
        return true
    }

    // Back to plain paper; the picture file stays with the notebook, like a deleted page's ink.
    func clearPageBackground(notebookID: UUID, pageID: UUID) async {
        guard page(notebookID, pageID)?.backgroundAsset != nil else { return }
        logger.info("Clearing the background of page \(pageID.uuidString, privacy: .public)")
        mutatePage(notebookID, pageID, to: "clear the background of") { $0.backgroundAsset = nil }
        await persistLibrary(operation: "clear background of \(pageID.uuidString)")
    }

    // Undoes the page editor's "plain" or "picture": the background the page had, and the shape that went with it.
    // The files stay with the notebook when a background is taken off, so the old one is still there to point at.
    func restorePageBackground(notebookID: UUID, pageID: UUID, asset: PageBackgroundAsset?, size: PageSize) async {
        guard mutatePage(notebookID, pageID, to: "put background \(asset?.filename ?? "none") back on", {
            $0.backgroundAsset = asset
            $0.size = size
        }) else { return }
        logger.info("Put background \(asset?.filename ?? "none", privacy: .public) back on page \(pageID.uuidString, privacy: .public) at \(Int(size.width))x\(Int(size.height))")
        await persistLibrary(operation: "restore background of \(pageID.uuidString)")
    }

    // A PDF page's shape as shown: its crop box, turned by its own rotation, at the notebook's page width. Read the way
    // the page picture draws it (PaperPictureCache.drawPDFPage).
    nonisolated static func pageSize(for page: CGPDFPage) -> PageSize {
        let box = page.getBoxRect(.cropBox)
        let angle = ((Int(page.rotationAngle) % 360) + 360) % 360
        let turned = angle == 90 || angle == 270 ? CGSize(width: box.height, height: box.width) : box.size
        let width = PageSize.portrait.width
        return PageSize(width: width, height: width * turned.height / max(turned.width, 1))
    }

    enum PDFCheck: Sendable, Equatable {
        // Page shapes in order (nil for a page that won't open); empty when they weren't asked for.
        case readable(pageCount: Int, sizes: [PageSize?])
        case unreadable
        case locked
    }

    // What import needs from a PDF. Parsing every page takes a while for a long deck, so importers read it detached.
    nonisolated static func checkPDF(at url: URL, sizes: Bool) -> PDFCheck {
        guard let document = CGPDFDocument(url as CFURL) else { return .unreadable }
        // Opening tries the empty password, so only a PDF with a real one stays locked.
        guard !document.isEncrypted || document.isUnlocked else { return .locked }
        let count = document.numberOfPages
        guard count > 0 else { return .unreadable }
        // CGPDFDocument pages count from 1.
        return .readable(pageCount: count, sizes: sizes ? (1...count).map { document.page(at: $0).map(pageSize(for:)) } : [])
    }

    private func readPDFPages(at url: URL) async -> [PageSize?]? {
        let check = await Task.detached(priority: .userInitiated) { Self.checkPDF(at: url, sizes: true) }.value
        guard case .readable(_, let sizes) = reportUnusable(check, url: url) else { return nil }
        return sizes
    }

    // Copies the PDF into the notebook and adds one page per PDF page at `index` (nil: the end), each its own shape.
    // Returns the new pages' ids in order, empty after reporting a failure.
    @discardableResult
    func insertPDFPages(from url: URL, into notebookID: UUID, at index: Int? = nil) async -> [UUID] {
        logger.info("Inserting \(url.lastPathComponent, privacy: .public) into notebook \(notebookID.uuidString, privacy: .public) at \(index.map(String.init) ?? "the end", privacy: .public)")
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard library.notebooks.contains(where: { $0.id == notebookID }) else {
            logger.error("No notebook \(notebookID.uuidString, privacy: .public) to add \(url.lastPathComponent, privacy: .public) to")
            return []
        }
        guard let sizes = await readPDFPages(at: url) else { return [] }
        let filename: String
        do {
            filename = try await repository.importAsset(from: url, notebookID: notebookID)
        } catch {
            report("Could not add \(url.lastPathComponent)", error)
            return []
        }
        guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
            logger.error("Notebook \(notebookID.uuidString, privacy: .public) went away while \(url.lastPathComponent, privacy: .public) was copied")
            return []
        }
        let now = Date.now
        let added = Self.pdfPages(sizes, filename: filename, now: now)
        let count = library.notebooks[notebookIndex].pages.count
        let position = min(max(0, index ?? count), count)
        library.notebooks[notebookIndex].pages.insert(contentsOf: added, at: position)
        renumberPages(in: notebookIndex)
        logger.info("Added \(added.count) pages of \(url.lastPathComponent, privacy: .public) at \(position); notebook now has \(count + added.count)")
        await persistLibrary(operation: "insert \(url.lastPathComponent) into \(notebookID.uuidString)")
        return added.map(\.id)
    }

    func imageURL(notebookID: UUID, filename: String) async -> URL? {
        do {
            return try await repository.assetURL(notebookID: notebookID, filename: filename)
        } catch {
            logger.error("Image \(filename, privacy: .public) has no file: \(String(reflecting: error), privacy: .public)")
            return nil
        }
    }

    // After launch settles, newest notebooks first: their writing is the hand as it is now.
    private func startHandwritingBackfill(_ handwriting: HandwritingStore) {
        let pages = library.notebooks.sorted(by: NotebookSwitcherGrouping.isMoreRecent).flatMap { notebook in
            notebook.pages.map { HandwritingBackfill.Page(notebookID: notebook.id, pageID: $0.id) }
        }
        let backfill = HandwritingBackfill(store: handwriting) { [weak self] page in
            await self?.readDrawing(notebookID: page.notebookID, pageID: page.pageID, announcing: false)
        }
        handwritingBackfill = Task(priority: .background) {
            try? await Task.sleep(for: Self.backfillDelay)
            await backfill.run(pages: pages)
        }
    }

    // For exports and previews: a page that can't be read shows blank there, and the error is reported.
    func loadDrawing(notebookID: UUID, pageID: UUID) async -> PKDrawing {
        await readDrawing(notebookID: notebookID, pageID: pageID) ?? PKDrawing()
    }

    // The page's newest ink: still queued, or on disk once any write under way lands. Nil when the file and every kept
    // version fail to read; an editor must then refuse ink on the page, or the next save would replace the file.
    // `announcing` false for reads the writer didn't ask for (the handwriting backfill): a damaged page is only logged.
    func readDrawing(notebookID: UUID, pageID: UUID, announcing: Bool = true) async -> PKDrawing? {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        // Once per page per launch: thumbnails and exports read a damaged page again and again.
        let announce = announcing && !announcedDamage.contains(key)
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
                    guard announce else { return drawing }
                    announcedDamage.insert(key)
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
        if announce {
            announcedDamage.insert(key)
            report("Could not load this page's drawing; it won't take ink until it can be read", failure)
        }
        return nil
    }

    func scheduleDrawingSave(notebookID: UUID, pageID: UUID, drawing: PKDrawing) {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        unsavedDrawings[key] = withSyncedInkAwaiting(drawing, key)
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
            // A newer save cancels this one before taking its place, so an uncancelled task is still the one listed.
            if !Task.isCancelled { self?.saveTasks[key] = nil }
        }
    }

    func saveDrawingImmediately(notebookID: UUID, pageID: UUID, drawing: PKDrawing) async {
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        unsavedDrawings[key] = withSyncedInkAwaiting(drawing, key)
        saveTasks.removeValue(forKey: key)?.cancel()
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
                if unsavedDrawings[key] != nil { saveTasks.removeValue(forKey: key)?.cancel() }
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

    // Stamps every page saved since the last time in the library and writes library.json once.
    func recordSavedPages() async {
        guard !unrecordedSaves.isEmpty else { return }
        let saved = unrecordedSaves
        unrecordedSaves = [:]
        guard !libraryLoadFailed else { return }
        var updated = library
        let now = Date.now
        for (notebookID, pages) in saved {
            guard let notebookIndex = updated.notebooks.firstIndex(where: { $0.id == notebookID }) else { continue }
            var stamped = false
            for pageIndex in updated.notebooks[notebookIndex].pages.indices where pages.contains(updated.notebooks[notebookIndex].pages[pageIndex].id) {
                updated.notebooks[notebookIndex].pages[pageIndex].updatedAt = now
                stamped = true
            }
            guard stamped else { continue }
            updated.notebooks[notebookIndex].updatedAt = now
        }
        logger.info("Recording saves of \(saved.values.map(\.count).reduce(0, +)) pages in \(saved.count) notebooks")
        // One assignment, so observers re-render once rather than for every page stamped.
        library = updated
        do {
            try await writeLibrary()
        } catch {
            report("Saved the ink but could not update the library", error)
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
            // The app came back and left again while this save ran; ink written in between may be past the list of
            // pages it took, so it goes round once more before giving the time back.
            logger.info("Left again while a suspend save runs; it saves once more before ending")
            suspendSaveAgain = true
            return
        }
        suspendTaskID = UIApplication.shared.beginBackgroundTask(withName: "Save ink") { [weak self] in
            MainActor.assumeIsolated {
                self?.logger.error("Ran out of background time while saving ink")
                self?.endSuspendTask()
            }
        }
        logger.info("Saving before the app is suspended; background task \(self.suspendTaskID.rawValue)")
        let taskID = suspendTaskID
        Task {
            repeat {
                suspendSaveAgain = false
                await suspendPreparation?.run()
                await saveUnsavedDrawings(reason: "app left the foreground")
            } while suspendSaveAgain && suspendTaskID == taskID
            // Its own task only: one that ran out of time was ended already, and the current one may be a newer
            // save's, still writing.
            endSuspendTask(only: taskID)
        }
    }

    private func endSuspendTask(only taskID: UIBackgroundTaskIdentifier? = nil) {
        guard suspendTaskID != .invalid, taskID == nil || taskID == suspendTaskID else {
            logger.info("A suspend save finished after its background time ended; leaving the current task \(self.suspendTaskID.rawValue) running")
            return
        }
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
            let saved = await self.saveDrawingData(data, notebookID: key.notebookID, pageID: key.pageID, whileWriting: whileWriting)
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
        guard case .readable(let pageCount, _) = reportUnusable(Self.checkPDF(at: url, sizes: false), url: url) else {
            if ownsFile { removeHandedOverFile(url) }
            return
        }
        // A second PDF shared while the first waits replaces it; the first's handed-over copy is ours to remove.
        if let waiting = pendingImport, waiting.ownsFile, waiting.url != url { removeHandedOverFile(waiting.url) }
        pendingImport = PendingPDFImport(
            url: url,
            name: url.deletingPathExtension().lastPathComponent,
            pageCount: pageCount,
            ownsFile: ownsFile
        )
    }

    // Tells the writer why a PDF can't be used. A password-locked one opens and counts its pages but draws none, so it
    // would import as blank sheets.
    private func reportUnusable(_ check: PDFCheck, url: URL) -> PDFCheck {
        switch check {
        case .readable:
            break
        case .unreadable:
            logger.error("PDF at \(url.path, privacy: .public) could not be opened or has no pages")
            presentedError = AppError(title: "Unsupported PDF", message: "\(url.lastPathComponent) could not be read as a PDF document.")
        case .locked:
            logger.error("PDF at \(url.path, privacy: .public) is locked with a password; its pages can't be drawn")
            presentedError = AppError(title: "Password-protected PDF", message: "\(url.lastPathComponent) is locked with a password. Save a copy without the password, then add that.")
        }
        return check
    }

    // One page per PDF page, each its own shape and numbered in order; a page that won't open is left out.
    private static func pdfPages(_ sizes: [PageSize?], filename: String, now: Date) -> [NotePage] {
        let pages = sizes.enumerated().compactMap { pageIndex, size in
            size.map { (pageIndex, $0) }
        }
        return pages.enumerated().map { order, page in
            .make(order: order, size: page.1, backgroundAsset: PageBackgroundAsset(kind: .pdf, filename: filename, pageIndex: page.0), now: now)
        }
    }

    var suggestedImportFolderID: UUID? {
        let remembered = UserDefaults.standard.string(forKey: Self.lastImportFolderKey).flatMap(UUID.init(uuidString:))
        return [remembered, selectedFolderID].compactMap { $0 }.first { id in library.folders.contains { $0.id == id } }
    }

    // Imports the waiting PDF into the chosen folder (creating it when `newFolderName` is given) and opens it.
    @discardableResult
    func finishPendingImport(name: String, folderID: UUID?, newFolderName: String? = nil) async -> UUID? {
        guard let pending = pendingImport else { return nil }
        var target = folderID
        if let newFolderName, !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty {
            target = await createFolder(name: newFolderName)
        }
        // Still waiting, with its file, so the writer can pick again: the folder may have gone by sync meanwhile.
        guard let target, library.folders.contains(where: { $0.id == target }) else {
            logger.error("PDF import of \(pending.url.lastPathComponent, privacy: .public) had no folder to go in")
            presentedError = AppError(title: "Choose a folder", message: "Pick or create a folder for \(pending.name).")
            return nil
        }
        if pendingImport == pending { pendingImport = nil }
        defer { if pending.ownsFile { removeHandedOverFile(pending.url) } }
        UserDefaults.standard.set(target.uuidString, forKey: Self.lastImportFolderKey)
        guard let id = await importPDF(from: pending.url, name: name, folderID: target) else { return nil }
        await openNotebook(id: id)
        return id
    }

    // Adds the waiting PDF's pages after the last page of an existing notebook and opens it there.
    @discardableResult
    func finishPendingImport(appendingTo notebookID: UUID) async -> UUID? {
        guard let pending = pendingImport else { return nil }
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }), notebook.layoutMode != .canvas else {
            logger.error("PDF import of \(pending.url.lastPathComponent, privacy: .public) chose notebook \(notebookID.uuidString, privacy: .public), which is gone or an endless canvas")
            presentedError = AppError(title: "Pick another notebook", message: "\(pending.name) can't go in that notebook.")
            return nil
        }
        pendingImport = nil
        defer { if pending.ownsFile { removeHandedOverFile(pending.url) } }
        // Ink still waiting is written first, so the notebook's pages on disk are whole before more are added.
        await saveUnsavedDrawings(reason: "adding \(pending.url.lastPathComponent) to \(notebookID.uuidString)")
        guard let first = await insertPDFPages(from: pending.url, into: notebookID).first else { return nil }
        setLastPageID(first, for: notebookID)
        if selectedNotebookID == notebookID {
            pageToReveal = PageReveal(notebookID: notebookID, pageID: first)
        } else {
            await openNotebook(id: notebookID)
        }
        return first
    }

    func cancelPendingImport() {
        guard let pending = pendingImport else { return }
        logger.info("PDF import of \(pending.url.lastPathComponent, privacy: .public) cancelled")
        pendingImport = nil
        if pending.ownsFile { removeHandedOverFile(pending.url) }
    }

    // Imports before 2026-11-30 kept the .complete class other apps gave them; done once, and again after a failure.
    private func relaxImportedFileProtectionOnce() {
        guard !UserDefaults.standard.bool(forKey: LibraryFileProtection.migratedKey) else { return }
        let repository = repository
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox", isDirectory: true)
        Task(priority: .utility) {
            let result = await repository.relaxImportedFileProtection(inbox: inbox)
            if result.failed == 0 { UserDefaults.standard.set(true, forKey: LibraryFileProtection.migratedKey) }
        }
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
        guard let sizes = await readPDFPages(at: url) else { return nil }
        let now = Date.now
        let notebookID = UUID()
        do {
            let filename = try await repository.importAsset(from: url, notebookID: notebookID)
            let pages = Self.pdfPages(sizes, filename: filename, now: now)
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
            return notebookID
        } catch {
            report("Could not import \(url.lastPathComponent)", error)
            return nil
        }
    }

    // Prepared like a placed photo (upright, at most 2400 px, JPEG unless it has see-through parts) on a page shaped
    // like it: copied whole, a landscape photo was stretched onto a portrait page and decoded at full size per render.
    func importImage(from url: URL, into notebookID: UUID) async -> UUID? {
        guard library.notebooks.contains(where: { $0.id == notebookID }) else { return nil }
        do {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            guard let prepared = try await Task.detached(priority: .userInitiated, operation: { PickedImage.prepare(try Data(contentsOf: url)) }).value else {
                report("Could not import \(url.lastPathComponent)", CocoaError(.fileReadCorruptFile))
                return nil
            }
            let filename = try await repository.saveAsset(prepared.data, fileExtension: prepared.fileExtension, notebookID: notebookID)
            // Looked up after the copy: notebooks before this one can be deleted meanwhile.
            guard let notebookIndex = library.notebooks.firstIndex(where: { $0.id == notebookID }) else {
                logger.error("Notebook \(notebookID.uuidString, privacy: .public) went away while \(url.lastPathComponent, privacy: .public) was copied")
                return nil
            }
            let page = NotePage.make(
                order: library.notebooks[notebookIndex].pages.count,
                size: Self.pictureSize(prepared.pixelSize, width: PageSize.portrait.width),
                backgroundAsset: PageBackgroundAsset(kind: .image, filename: filename, pageIndex: nil)
            )
            logger.info("Image page \(page.id.uuidString, privacy: .public) from \(url.lastPathComponent, privacy: .public): \(Int(prepared.pixelSize.width))x\(Int(prepared.pixelSize.height))")
            library.notebooks[notebookIndex].pages.append(page)
            library.notebooks[notebookIndex].updatedAt = .now
            await persistLibrary(operation: "import image \(url.lastPathComponent)")
            return page.id
        } catch {
            report("Could not import \(url.lastPathComponent)", error)
            return nil
        }
    }

    // MARK: Etch notebook files (.etch)

    // A file another app handed over (Safari, Files, AirDrop): a copy in Documents/Inbox, which is ours to remove.
    func openIncomingFile(_ url: URL) {
        let ownsFile = url.pathComponents.contains("Inbox")
        guard url.pathExtension.lowercased() == EtchNotebookFile.fileExtension else {
            preparePDFImport(url, ownsFile: ownsFile)
            return
        }
        Task {
            guard let id = await importEtchNotebook(from: url, ownsFile: ownsFile) else { return }
            await openNotebook(id: id)
        }
    }

    // The notebook's entries as its files stand now: ink still waiting is written first.
    func etchNotebookEntries(for notebookID: UUID) async throws -> (notebook: Notebook, entries: [EtchNotebookFile.Entry]) {
        await saveUnsavedDrawings(reason: "packing notebook \(notebookID.uuidString) into a file")
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }) else {
            throw RepositoryError.missingNotebook(notebookID)
        }
        let manifest = EtchNotebookTransfer.manifest(for: notebook, in: library)
        let repository = repository
        let entries = try await EtchNotebookTransfer.entries(
            manifest: manifest,
            drawing: { try await repository.loadDrawing(notebookID: notebookID, pageID: $0) },
            asset: { try await repository.loadAsset(notebookID: notebookID, filename: $0) }
        )
        return (notebook, entries)
    }

    // Brings a .etch file in as a new notebook, never over one that's here: one whose id is in the binder, in
    // Recently Deleted or still on disk gets new ids. Returns its id, or nil after telling the writer why not.
    @discardableResult
    func importEtchNotebook(from url: URL, ownsFile: Bool = false) async -> UUID? {
        logger.info("Importing notebook file \(url.lastPathComponent, privacy: .public), owned copy \(ownsFile)")
        EventLog.shared.record("import.etch.start", ["file": url.lastPathComponent, "owned": ownsFile])
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
            if ownsFile { removeHandedOverFile(url) }
        }
        guard !libraryLoadFailed else {
            logger.error("Not importing \(url.lastPathComponent, privacy: .public): the library failed to load")
            presentedError = AppError(title: "Library not saved", message: "Your library couldn't be read, so nothing can be added to it. Restart Etch to try reading it again.")
            return nil
        }
        var writtenID: UUID?
        do {
            let entries = try await Task.detached(priority: .userInitiated) {
                try EtchNotebookFile.decode(Data(contentsOf: url, options: .mappedIfSafe))
            }.value
            let sourceID = try EtchNotebookTransfer.readManifest(entries).notebook.id
            let onDisk = await repository.hasNotebookFiles(id: sourceID)
            let taken = onDisk || library.notebooks.contains { $0.id == sourceID }
                || recentlyDeleted.contains { $0.notebook.id == sourceID }
            let snapshot = library
            let restored = try await Task.detached(priority: .userInitiated) {
                try EtchNotebookTransfer.restore(entries, keepIDs: !taken, library: snapshot)
            }.value
            let notebook = restored.notebook
            writtenID = notebook.id
            for (filename, data) in restored.assets {
                try await repository.writeAsset(data, filename: filename, notebookID: notebook.id)
            }
            for (pageID, data) in restored.drawings {
                try await repository.saveDrawing(data, notebookID: notebook.id, pageID: pageID)
            }
            // Sync can add notebooks while the files are written; the id is checked again before it's recorded.
            guard !library.notebooks.contains(where: { $0.id == notebook.id }) else {
                throw RepositoryError.importFailed(url, CocoaError(.fileWriteFileExists))
            }
            var placed = notebook
            if let folderID = placed.folderID, !library.folders.contains(where: { $0.id == folderID }) { placed.folderID = nil }
            library.notebooks.append(placed)
            logger.info("Imported notebook file \(url.lastPathComponent, privacy: .public) as \(placed.id.uuidString, privacy: .public) \(placed.name, privacy: .public) in \(placed.folderID?.uuidString ?? "Loose sheets", privacy: .public)")
            EventLog.shared.record("import.etch.done", ["notebook": placed.id.uuidString, "pages": placed.pages.count,
                                                        "newIDs": !restored.keptIDs, "section": placed.folderID != nil])
            await persistLibrary(operation: "import notebook file \(url.lastPathComponent)")
            return placed.id
        } catch {
            if let writtenID, !library.notebooks.contains(where: { $0.id == writtenID }) {
                await repository.discardUnrecordedNotebookFiles(id: writtenID)
            }
            report("Could not import \(url.lastPathComponent)", error)
            return nil
        }
    }

    func repositoryExportURL(filename: String) async throws -> URL {
        try await repository.exportURL(filename: filename)
    }

    // `whileWriting` saves (the debounced ones and the autosave) leave the library for later (recordSavedPages); any
    // other save records them, once per batch (recordingSavesTogether).
    @discardableResult
    private func saveDrawingData(_ data: Data, notebookID: UUID, pageID: UUID, whileWriting: Bool) async -> Bool {
        do {
            try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID)
        } catch {
            report("Could not save page \(pageID.uuidString)", error)
            return false
        }
        unrecordedSaves[notebookID, default: []].insert(pageID)
        onLocalChange()
        guard !whileWriting, recordingDeferrals == 0 else {
            logger.debug("Saved page \(pageID.uuidString, privacy: .public); the library records it later")
            return true
        }
        await recordSavedPages()
        return true
    }

    // Every library save goes through here: the snapshot is numbered as it's taken, on the main actor, so the
    // repository can drop one that reaches it after a newer one. `notifySync` false for writes sync has nothing to
    // send for: its own merge, or the open time, which never syncs.
    private func writeLibrary(notifySync: Bool = true) async throws {
        librarySequence += 1
        try await repository.saveLibrary(library, sequence: librarySequence)
        if notifySync { onLocalChange() }
    }

    // Called after every saved change to the library or a page; sync uses it to send edits soon after they're made.
    var onLocalChange: () -> Void = {}
    // The worker told the open notebook's live room it was saved; set by sync to fetch it now.
    var onPeerSaved: () -> Void = {}

    private func persistLibrary(operation: String, notifySync: Bool = true) async {
        guard !libraryLoadFailed else {
            logger.error("Not saving the library to \(operation, privacy: .public): it failed to load, and saving would overwrite it")
            presentedError = AppError(title: "Library not saved", message: "Your library couldn't be read, so changes to it aren't saved. Restart Etch to try reading it again.")
            return
        }
        do {
            try await writeLibrary(notifySync: notifySync)
        } catch {
            report("Could not \(operation)", error)
        }
    }

    // MARK: Sync hooks (Etch/Sync)

    func syncSnapshot(flushingInk: Bool) async throws -> LocalSnapshot {
        // An unread library looks empty; syncing it would read as every notebook deleted.
        guard isLoaded, !libraryLoadFailed else { throw SyncError.libraryNotReady }
        if flushingInk { await saveUnsavedDrawings(reason: "sync at a safe point") }
        return LocalSnapshot(library: library, openNotebookID: selectedNotebookID)
    }

    typealias SyncedInkHandler = (_ pageID: UUID, _ added: [PKStroke], _ erased: [UUID]) -> Void
    // Set by an open notebook's editor: sync's ink for one of its pages, as the strokes it added and erased, so pages
    // it holds in memory take it without a rebuild.
    private var syncedInkHandler: (owner: UUID, notebookID: UUID, absorb: SyncedInkHandler)?
    // Sync's ink handed to the editor and not yet on its page: a save of the page meanwhile includes it, or the save
    // would read to the next sync as those strokes erased here.
    private var syncedInkAwaiting: [PageKey: [(added: [PKStroke], erased: [UUID])]] = [:]
    // Sync's writes per page: a page that was loading as one landed reads its ink again.
    private var syncedInkWrites: [PageKey: Int] = [:]

    func syncedInkWriteCount(notebookID: UUID, pageID: UUID) -> Int {
        syncedInkWrites[PageKey(notebookID: notebookID, pageID: pageID), default: 0]
    }

    func setSyncedInkHandler(owner: UUID, notebookID: UUID, _ absorb: @escaping SyncedInkHandler) {
        syncedInkHandler = (owner, notebookID, absorb)
    }

    // After the editor's last save: what it never took is in the page's file already.
    func clearSyncedInkHandler(owner: UUID) {
        guard let handler = syncedInkHandler, handler.owner == owner else { return }
        syncedInkHandler = nil
        syncedInkAwaiting = syncedInkAwaiting.filter { $0.key.notebookID != handler.notebookID }
    }

    func syncedInkTaken(notebookID: UUID, pageID: UUID) {
        syncedInkAwaiting[PageKey(notebookID: notebookID, pageID: pageID)] = nil
    }

    private func withSyncedInkAwaiting(_ drawing: PKDrawing, _ key: PageKey) -> PKDrawing {
        guard let changes = syncedInkAwaiting[key] else { return drawing }
        logger.info("Saving page \(key.pageID.uuidString, privacy: .public) with \(changes.count) synced changes its editor hasn't taken yet")
        return changes.reduce(drawing) { InkMerge.applying(added: $1.added, erased: $1.erased, to: $0) }
    }

    // Writes ink sync brought for a page; false, writing nothing, when the page has ink waiting to save.
    func writeSyncedDrawing(_ data: Data, notebookID: UUID, pageID: UUID) async throws -> Bool {
        guard !hasPendingInk(notebookID: notebookID, pageID: pageID) else {
            logger.info("Page \(pageID.uuidString, privacy: .public) of notebook \(notebookID.uuidString, privacy: .public) has ink waiting to save; leaving its synced ink for later")
            return false
        }
        let key = PageKey(notebookID: notebookID, pageID: pageID)
        // What the editor showed: the page's file, since it has no ink waiting to save.
        let absorb = syncedInkHandler.flatMap { $0.notebookID == notebookID ? $0.absorb : nil }
        var delta: (added: [PKStroke], erased: [UUID])?
        if absorb != nil {
            let before = try await repository.loadDrawing(notebookID: notebookID, pageID: pageID)
            // Both decodes and the diff run off the main actor, where a full page's took long enough to drop strokes.
            var shown = PKDrawing()
            if let before, let decoded = try? await Self.decoded(before) { shown = decoded }
            let incoming = try await Self.decoded(data)
            let change = await Task.detached(priority: .userInitiated) { [shown] in InkMerge.delta(from: shown, to: incoming) }.value
            // Waiting before the file is written, so a save the editor makes meanwhile already carries it.
            if !change.added.isEmpty || !change.erased.isEmpty {
                delta = change
                syncedInkAwaiting[key, default: []].append(change)
            }
        }
        do {
            // Through the repository, so the page's previous ink is kept as a version when the pulled copy is much
            // smaller.
            try await repository.saveDrawing(data, notebookID: notebookID, pageID: pageID)
        } catch {
            if delta != nil { syncedInkAwaiting[key]?.removeLast() }
            throw error
        }
        syncedInkWrites[key, default: 0] += 1
        // A save queued while the file was written was made without it.
        if delta != nil, let queued = unsavedDrawings[key] { unsavedDrawings[key] = withSyncedInkAwaiting(queued, key) }
        if let delta, let absorb {
            logger.info("Sync brought \(delta.added.count) strokes and \(delta.erased.count) erasures to page \(pageID.uuidString, privacy: .public) of the open notebook")
            absorb(pageID, delta.added, delta.erased)
        }
        return true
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
            logger.info("Sync changed \(changed.count) notebooks, removed \(removed.count), folders \(self.library.folders.count) -> \(rebased.folders.count)")
            library = rebased
            try await writeLibrary(notifySync: false)
        }
        if let open = selectedNotebookID {
            if removed.contains(open) {
                logger.info("The open notebook \(open.uuidString, privacy: .public) was deleted on another device; going to Quick Notes")
                await openQuickNote()
            } else if reloadOpenNotebook, touched.contains(open) || before[open]?.pages.map(\.id) != library.notebooks.first(where: { $0.id == open })?.pages.map(\.id) {
                logger.info("Sync rewrote the open notebook \(open.uuidString, privacy: .public); rebuilding the editor")
                editorGeneration &+= 1
            }
        }
        // After leaving the open one, so its last ink is saved before its folder moves.
        if !removed.isEmpty { await setAside(removed.compactMap { before[$0] }) }
        await settleQuickNotes()
        return skipped
    }

    private func report(_ title: String, _ error: Error) {
        EventLog.shared.record("error", ["title": title, "message": error.localizedDescription, "detail": String(reflecting: error).prefix(2000).description])
        logger.error("\(title, privacy: .public): \(String(reflecting: error), privacy: .public)")
        presentedError = AppError(title: title, message: error.localizedDescription)
    }
}

struct PageReveal: Equatable {
    let id = UUID()
    let notebookID: UUID
    let pageID: UUID
}

struct AppError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
