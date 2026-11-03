import SwiftUI

@main
struct EtchApp: App {
    @StateObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let rootURL = ProcessInfo.processInfo.environment["ETCH_UI_TEST_ROOT"].map {
            FileManager.default.temporaryDirectory.appendingPathComponent($0, isDirectory: true)
        }
        _store = StateObject(wrappedValue: AppStore(repository: NoteRepository(rootURL: rootURL)))
        #if DEBUG
        // UI tests start as a first-time writer who hasn't said which hand they use.
        if UserDefaults.standard.bool(forKey: "EtchResetWritingHand") {
            UserDefaults.standard.removeObject(forKey: WritingHand.storageKey)
        }
        // UI tests start with the island where a new user would find it, not where the last test threw it.
        if UserDefaults.standard.bool(forKey: "EtchResetIsland") {
            UserDefaults.standard.removeObject(forKey: "islandEdge")
            UserDefaults.standard.removeObject(forKey: "islandPosition")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .task { await store.load() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { store.saveBeforeSuspending() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pendingImport: Binding<PendingPDFImport?> {
        Binding(get: { store.pendingImport }, set: { if $0 == nil { store.cancelPendingImport() } })
    }

    var body: some View {
        ZStack {
            EtchTheme.shell.ignoresSafeArea()
            if let notebook = store.selectedNotebook {
                NotebookEditorView(notebookID: notebook.id)
                    .id(notebook.id)
                    // Notebooks come forward from slightly behind, like picking one up off a desk.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97)),
                        removal: .opacity.combined(with: .scale(scale: 1.01))
                    ))
            } else if store.isLoaded {
                LibraryView()
                    .transition(.opacity)
            } else {
                ProgressView("Opening your library")
                    .tint(EtchTheme.accent)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.9), value: store.selectedNotebookID)
        // PDFs shared from Safari or opened from Files arrive here as a copy in Documents/Inbox.
        .onOpenURL { url in
            store.preparePDFImport(url, ownsFile: url.pathComponents.contains("Inbox"))
        }
        .sheet(item: pendingImport) { pending in
            ImportPDFSheet(pending: pending, suggestedFolderID: store.suggestedImportFolderID)
                .environmentObject(store)
        }
        .alert(item: $store.presentedError) { error in
            Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
        }
    }
}
