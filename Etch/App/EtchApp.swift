import SwiftUI

@main
struct EtchApp: App {
    @StateObject private var store: AppStore

    init() {
        let rootURL = ProcessInfo.processInfo.environment["ETCH_UI_TEST_ROOT"].map {
            FileManager.default.temporaryDirectory.appendingPathComponent($0, isDirectory: true)
        }
        _store = StateObject(wrappedValue: AppStore(repository: NoteRepository(rootURL: rootURL)))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .task { await store.load() }
        }
        .commands { EtchCommands(store: store) }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ZStack {
                EtchTheme.shell.ignoresSafeArea()
                if let notebook = store.selectedNotebook {
                    NotebookEditorView(notebookID: notebook.id)
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                } else if store.isLoaded {
                    LibraryView()
                        .transition(.opacity)
                } else {
                    ProgressView("Opening your library")
                        .tint(EtchTheme.accent)
                }
            }
            .disabled(store.isCommandCenterPresented)
            .accessibilityHidden(store.isCommandCenterPresented)

            if store.isCommandCenterPresented {
                EtchCommandCenterView()
                    .environmentObject(store)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.975)))
                    .zIndex(10)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.selectedNotebookID)
        .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: store.isCommandCenterPresented)
        .alert(item: $store.presentedError) { error in
            Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
        }
    }
}
