import SwiftUI

struct EtchCommands: Commands {
    @ObservedObject var store: AppStore

    var body: some Commands {
        CommandMenu("Etch") {
            Button("Command Center") { store.isCommandCenterPresented = true }
                .keyboardShortcut("k", modifiers: .command)

            Divider()

            Button(store.selectedNotebook == nil ? "New Notebook" : "New Page") {
                Task {
                    if store.selectedNotebook == nil {
                        await store.performIntent(.newNotebook)
                    } else {
                        await store.performIntent(.addPage)
                    }
                }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Quick Note") { Task { await store.performIntent(.quickNote) } }
                .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("Import PDF") { Task { await store.performIntent(.importPDF) } }
                .keyboardShortcut("o", modifiers: .command)

            if store.selectedNotebook != nil {
                Divider()

                Button("Previous Page") { Task { await store.performIntent(.previousPage) } }
                    .keyboardShortcut("[", modifiers: .command)
                Button("Next Page") { Task { await store.performIntent(.nextPage) } }
                    .keyboardShortcut("]", modifiers: .command)
                Button("Browse Pages") { Task { await store.performIntent(.showPages) } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Toggle Focus Mode") { Task { await store.performIntent(.toggleFocus) } }
                    .keyboardShortcut(".", modifiers: .command)
                Button("Fit Page") { Task { await store.performIntent(.fitPage) } }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Return to Library") { Task { await store.performIntent(.returnToLibrary) } }
                    .keyboardShortcut("l", modifiers: .command)

                Divider()

                Button("Pen") { Task { await store.performIntent(.pen) } }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Highlighter") { Task { await store.performIntent(.highlighter) } }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Eraser") { Task { await store.performIntent(.eraser) } }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Lasso") { Task { await store.performIntent(.lasso) } }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Export PDF") { Task { await store.performIntent(.exportPDF) } }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
    }
}
