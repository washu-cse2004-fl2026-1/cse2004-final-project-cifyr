import SwiftUI

// Every imported PDF goes into a folder, so the import always asks which one, remembering the last choice.
struct ImportPDFSheet: View {
    @EnvironmentObject private var store: AppStore
    let pending: PendingPDFImport

    @State private var name: String
    @State private var folderID: UUID?
    @State private var newFolderName = ""
    @State private var isImporting = false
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

    private var isCreatingFolder: Bool { folderID == nil && !newFolderName.trimmingCharacters(in: .whitespaces).isEmpty }
    private var canImport: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && (folderID != nil || isCreatingFolder) && !isImporting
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
                            TextField("Notebook name", text: $name)
                                .font(.headline)
                                .accessibilityIdentifier("import-name")
                            Text(pending.pageCount == 1 ? "1 page" : "\(pending.pageCount) pages")
                                .font(.subheadline)
                                .foregroundStyle(EtchTheme.muted)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(EtchTheme.elevatedPanel)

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
                        TextField("New folder", text: $newFolderName)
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
                    Text("Folder")
                } footer: {
                    Text(folders.isEmpty ? "Name a folder for this PDF. Every notebook lives in one." : "Pick where this PDF goes, or name a new folder.")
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
                    Button("Import") {
                        isImporting = true
                        Task {
                            await store.finishPendingImport(
                                name: name,
                                folderID: folderID,
                                newFolderName: isCreatingFolder ? newFolderName : nil
                            )
                            isImporting = false
                        }
                    }
                    .disabled(!canImport)
                    .accessibilityIdentifier("import-confirm")
                }
            }
            .onAppear {
                if folders.isEmpty { newFolderFocused = true }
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
}
