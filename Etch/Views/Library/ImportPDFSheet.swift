import SwiftUI

// A PDF becomes a new notebook, which always goes into a section (the last one chosen is suggested), or its pages go
// after the last page of a notebook that already exists.
struct ImportPDFSheet: View {
    enum Destination: String, CaseIterable, Identifiable {
        case newNotebook
        case existing

        var id: String { rawValue }
        var title: String {
            switch self {
            case .newNotebook: "New notebook"
            case .existing: "Add to a notebook"
            }
        }
    }

    @EnvironmentObject private var store: AppStore
    let pending: PendingPDFImport

    @State private var name: String
    @State private var folderID: UUID?
    @State private var newFolderName = ""
    @State private var isImporting = false
    @State private var destination = Destination.newNotebook
    @State private var targetNotebookID: UUID?
    @FocusState private var newFolderFocused: Bool

    init(pending: PendingPDFImport, suggestedFolderID: UUID?) {
        self.pending = pending
        _name = State(initialValue: pending.name)
        _folderID = State(initialValue: suggestedFolderID)
    }

    private var folders: [(id: UUID, path: String)] {
        store.library.folders
            .map { ($0.id, store.folderPath($0.id)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // The open notebook first, then the rest by when they were last opened or written in. Not endless canvases: they
    // show one sheet, so added pages would never be seen.
    private var notebooks: [Notebook] {
        let paged = store.library.notebooks.filter { $0.layoutMode != .canvas }
        let open = paged.filter { $0.id == store.selectedNotebookID }
        let rest = paged.filter { $0.id != store.selectedNotebookID }.sorted(by: NotebookSwitcherGrouping.isMoreRecent)
        return open + rest
    }

    private var isCreatingFolder: Bool { folderID == nil && !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty }
    private var canImport: Bool {
        guard !isImporting else { return false }
        switch destination {
        case .newNotebook:
            return !name.trimmingCharacters(in: .whitespaces).isEmpty && (folderID != nil || isCreatingFolder)
        case .existing:
            return targetNotebookID.map { id in store.library.notebooks.contains { $0.id == id } } ?? false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "doc.richtext")
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(EtchTheme.accent)
                            .frame(width: 48, height: 58)
                            .background(EtchTheme.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            if destination == .newNotebook {
                                TextField("Notebook name", text: $name)
                                    .font(.headline)
                                    .accessibilityIdentifier("import-name")
                            } else {
                                Text(pending.name).font(.headline)
                            }
                            Text(pending.pageCount == 1 ? "1 page" : "\(pending.pageCount) pages")
                                .font(.subheadline)
                                .foregroundStyle(EtchTheme.muted)
                        }
                    }
                    .padding(.vertical, 4)
                    Picker("Import as", selection: $destination) {
                        ForEach(Destination.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("import-destination")
                }
                .listRowBackground(EtchTheme.elevatedPanel)

                if destination == .newNotebook {
                    folderSection
                } else {
                    notebookSection
                }
            }
            .scrollContentBackground(.hidden)
            .background(EtchTheme.canvas)
            .navigationTitle("Import PDF")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { store.cancelPendingImport() }
                        .accessibilityIdentifier("import-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(destination == .newNotebook ? "Import" : "Add Pages", action: finish)
                        .disabled(!canImport)
                        .accessibilityIdentifier("import-confirm")
                }
            }
            .onAppear {
                if folders.isEmpty { newFolderFocused = true }
                targetNotebookID = store.selectedNotebookID
            }
            .overlay {
                if isImporting {
                    ProgressView("Importing \(pending.pageCount) pages")
                        .padding(24)
                        .etchFloatingCard()
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
        .accessibilityIdentifier("import-pdf-sheet")
    }

    private func finish() {
        isImporting = true
        Task {
            switch destination {
            case .newNotebook:
                await store.finishPendingImport(
                    name: name,
                    folderID: folderID,
                    newFolderName: isCreatingFolder ? newFolderName : nil
                )
            case .existing:
                if let targetNotebookID { await store.finishPendingImport(appendingTo: targetNotebookID) }
            }
            isImporting = false
        }
    }

    private var notebookSection: some View {
        Section {
            ForEach(notebooks) { notebook in
                Button {
                    targetNotebookID = notebook.id
                } label: {
                    HStack {
                        Label(notebook.name, systemImage: notebook.isQuickNote ? "note.text" : "book.closed")
                            .foregroundStyle(EtchTheme.ink)
                        Spacer()
                        Text(notebook.pages.count == 1 ? "1 page" : "\(notebook.pages.count) pages")
                            .font(.subheadline)
                            .foregroundStyle(EtchTheme.muted)
                        if targetNotebookID == notebook.id {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(EtchTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("import-target-notebook")
                .accessibilityLabel(notebook.name)
                .accessibilityAddTraits(targetNotebookID == notebook.id ? .isSelected : [])
                .listRowBackground(EtchTheme.elevatedPanel)
            }
        } header: {
            Text("Notebook")
        } footer: {
            Text(pending.pageCount == 1
                 ? "The page goes after the notebook's last page, keeping its own shape."
                 : "The \(pending.pageCount) pages go after the notebook's last page, each keeping its own shape.")
        }
    }

    private var folderSection: some View {
        Section {
            ForEach(folders, id: \.id) { folder in
                Button {
                    folderID = folder.id
                    newFolderName = ""
                    newFolderFocused = false
                } label: {
                    HStack {
                        Label(folder.path, systemImage: "folder")
                            .foregroundStyle(EtchTheme.ink)
                        Spacer()
                        if folderID == folder.id {
                            Image(systemName: "checkmark")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(EtchTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("import-folder")
                .accessibilityAddTraits(folderID == folder.id ? .isSelected : [])
                .listRowBackground(EtchTheme.elevatedPanel)
            }
            HStack {
                Image(systemName: "folder.badge.plus")
                    .foregroundStyle(EtchTheme.accent)
                TextField("New section", text: $newFolderName)
                    .focused($newFolderFocused)
                    .submitLabel(.done)
                    .accessibilityIdentifier("import-new-folder")
                    .onChange(of: newFolderName) { _, value in
                        if !value.isEmpty { folderID = nil }
                    }
                if isCreatingFolder {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(EtchTheme.accent)
                }
            }
            .listRowBackground(EtchTheme.elevatedPanel)
        } header: {
            Text("Section")
        } footer: {
            Text(folders.isEmpty ? "Name a section for this PDF to import it." : "Pick a section for this PDF, or name a new one.")
        }
    }
}
