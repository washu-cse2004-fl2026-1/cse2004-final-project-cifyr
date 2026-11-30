import SwiftUI

@main
struct EtchApp: App {
    @StateObject private var store: AppStore
    @StateObject private var sync: SyncController
    @Environment(\.scenePhase) private var scenePhase

    init() {
        GraphitePaper.warmUp()
        // The beta records everything (EventLog) and uploads it under the signed-in account.
        EventLog.shared.upload = {
            guard let config = EtchAccountConfig.fromBundle(), let token = EtchAccount.currentToken() else { return nil }
            return (config.syncURL, token)
        }
        EventLog.shared.record("app.launch", EventLog.deviceInfo())
        EventLog.shared.recoverPending()
        #if DEBUG
        let rootURL = ProcessInfo.processInfo.environment["ETCH_UI_TEST_ROOT"].map {
            FileManager.default.temporaryDirectory.appendingPathComponent($0, isDirectory: true)
        }
        #else
        // A Release build never takes a library root from its environment.
        let rootURL: URL? = nil
        #endif
        let repository = NoteRepository(rootURL: rootURL)
        // UI tests keep the engine they set; the default would send their math to the writer's Mac.
        if rootURL == nil {
            MathEngine.adoptDefaults()
            MathEngine.adoptDroppedGeminiKey()
        }
        #if DEBUG
        // UI tests start from an empty binder unless they're testing the first launch's guide.
        let makesStartHere = rootURL == nil || UserDefaults.standard.bool(forKey: "EtchStartHere")
        #else
        let makesStartHere = true
        #endif
        let store = AppStore(repository: repository, makesStartHere: makesStartHere, handwriting: rootURL == nil ? .shared : nil)
        _store = StateObject(wrappedValue: store)
        _sync = StateObject(wrappedValue: SyncController.live(store: store, repository: repository, isTestRun: rootURL != nil))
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
        // And with no inks picked lately, so the menu's colors are the same in every test.
        if UserDefaults.standard.bool(forKey: "EtchResetRecentInks") {
            UserDefaults.standard.removeObject(forKey: InkToolState.recentColorsKey)
        }
        // Or with these, newest first, comma separated: "teal,plum,gold".
        if let seeded = UserDefaults.standard.string(forKey: "EtchSeedRecentInks") {
            UserDefaults.standard.set(seeded.split(separator: ",").map(String.init), forKey: InkToolState.recentColorsKey)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(sync)
                .task {
                    await store.load()
                    sync.libraryDidLoad()
                }
                .modifier(SyncSignInPrompt(account: sync.account))
        }
        .onChange(of: scenePhase) { _, phase in
            EventLog.shared.record("app.phase", ["phase": String(describing: phase)])
            // Leaving the app sends what's recorded so far.
            if phase == .background { EventLog.shared.flush() }
            if phase != .active { store.saveBeforeSuspending() }
            sync.scenePhaseChanged(phase)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    // Notebooks change under a sweep of ink from the top-right corner, where the dog-ear is.
    @StateObject private var inkblot = InkblotTransitionController()

    private var pendingImport: Binding<PendingPDFImport?> {
        Binding(get: { store.pendingImport }, set: { if $0 == nil { store.cancelPendingImport() } })
    }

    var body: some View {
        ZStack {
            EtchTheme.shell.ignoresSafeArea()
            if let notebook = store.selectedNotebook {
                NotebookEditorView(notebookID: notebook.id)
                    .id("\(notebook.id.uuidString)-\(store.editorGeneration)")
            } else if store.libraryLoadFailed {
                LibraryUnreadableView { Task { await store.retryLoad() } }
            } else if store.isLoaded {
                // There's no library screen to fall back to; with nothing open the binder opens on Quick Notes.
                Color.clear
                    .task { await store.openQuickNote() }
            }
            #if DEBUG
            if GraphiteGallery.isRequested { GraphiteGallery().zIndex(10) }
            #endif
        }
        .environmentObject(inkblot)
        .inkblotTransition(inkblot)
        // The page runs to the top edge like a sheet of paper; the clock and battery would sit on the index tab. The
        // iPhone keeps them: its top bar sits below them.
        .statusBarHidden(!EtchDevice.isPhone)
        .persistentSystemOverlays(.hidden)
        // A palm sliding off the bottom edge mid-stroke shouldn't send the app home.
        .defersSystemGestures(on: .bottom)
        #if DEBUG
        .overlay { if InkblotDemo.isEnabled { InkblotDemoView() } }
        // Screenshot runs pass -EtchOrientation landscape, since the simulator can't be turned from a script.
        .task {
            guard UserDefaults.standard.string(forKey: "EtchOrientation") == "landscape" else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
            print("ETCH-DEBUG turning to landscape from \(scene.effectiveGeometry.interfaceOrientation.rawValue)")
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeLeft)) { error in
                print("ETCH-DEBUG could not turn to landscape: \(error)")
            }
        }
        #endif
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

// Shown in place of the binder when library.json and its backup both fail to decode, so nothing is written over them.
struct LibraryUnreadableView: View {
    let retry: () -> Void

    var body: some View {
        VStack(spacing: EtchTheme.Space.md) {
            Text("Your notebooks couldn't be opened")
                .font(.title3.weight(.semibold))
                .foregroundStyle(EtchTheme.ink)
            Text("Nothing has been changed or saved over them. Try again, or restart Etch.")
                .font(.body)
                .foregroundStyle(EtchTheme.muted)
                .multilineTextAlignment(.center)
            Button("Try again", action: retry)
                .buttonStyle(.bordered)
                .tint(EtchTheme.accent)
                .accessibilityIdentifier("library-retry")
        }
        .padding(EtchTheme.Space.xl)
        .frame(maxWidth: 420)
    }
}
