import SwiftUI

@main
struct OndaApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.light)
                .task { await store.load() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ZStack {
            OndaTheme.shell.ignoresSafeArea()
            if let notebook = store.selectedNotebook {
                NotebookEditorView(notebookID: notebook.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else if store.isLoaded {
                LibraryView()
                    .transition(.opacity)
            } else {
                ProgressView("Opening your library")
                    .tint(OndaTheme.accent)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.selectedNotebookID)
        .alert(item: $store.presentedError) { error in
            Alert(title: Text(error.title), message: Text(error.message), dismissButton: .default(Text("OK")))
        }
    }
}

