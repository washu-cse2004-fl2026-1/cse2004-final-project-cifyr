import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @State private var searchText = ""
    @State private var sheet: LibrarySheet?
    @State private var importingPDF = false
    @State private var notebookToDelete: Notebook?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 310)
        } detail: {
            libraryContent
        }
        .navigationSplitViewStyle(.balanced)
        .tint(OndaTheme.accent)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newNotebook:
                NewNotebookSheet(folderID: store.selectedFolderID)
            case .newFolder:
                NameEntrySheet(title: "New Folder", prompt: "Folder name") { name in
                    await store.createFolder(name: name)
                }
            case .rename(let notebook):
                NameEntrySheet(title: "Rename Notebook", prompt: "Notebook name", initialValue: notebook.name) { name in
                    await store.renameNotebook(id: notebook.id, name: name)
                }
            }
        }
        .fileImporter(isPresented: $importingPDF, allowedContentTypes: [.pdf]) { result in
            Task {
                switch result {
                case .success(let url):
                    if let id = await store.importPDF(from: url) { await store.openNotebook(id: id) }
                case .failure(let error):
                    store.presentedError = AppError(title: "PDF import failed", message: error.localizedDescription)
                }
            }
        }
        .confirmationDialog(
            "Delete \(notebookToDelete?.name ?? "notebook")?",
            isPresented: Binding(get: { notebookToDelete != nil }, set: { if !$0 { notebookToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Notebook", role: .destructive) {
                guard let notebookToDelete else { return }
                Task { await store.deleteNotebook(id: notebookToDelete.id) }
                self.notebookToDelete = nil
            }
            Button("Cancel", role: .cancel) { notebookToDelete = nil }
        } message: {
            Text("The notebook will be removed from Onda. This cannot be undone in the app.")
        }
    }

    private var sidebar: some View {
        List(selection: $store.selectedFolderID) {
            Section {
                Button {
                    store.selectedFolderID = nil
                } label: {
                    Label("All Notes", systemImage: "square.grid.2x2")
                }
                .listRowBackground(store.selectedFolderID == nil ? OndaTheme.accent.opacity(0.12) : Color.clear)

                Button {
                    Task { await store.openQuickNote() }
                } label: {
                    Label("Quick Note", systemImage: "bolt.fill")
                }

                if !store.recentNotebooks.isEmpty {
                    Menu {
                        ForEach(store.recentNotebooks) { notebook in
                            Button(notebook.name) { Task { await store.openNotebook(id: notebook.id) } }
                        }
                    } label: {
                        Label("Recent", systemImage: "clock")
                    }
                }
            }

            Section("Folders") {
                ForEach(store.library.folders) { folder in
                    Label(folder.name, systemImage: "folder")
                        .tag(folder.id as UUID?)
                }
                Button {
                    sheet = .newFolder
                } label: {
                    Label("New Folder", systemImage: "folder.badge.plus")
                        .foregroundStyle(OndaTheme.accent)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(OndaTheme.shell)
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(OndaTheme.accent)
                    Text("ONDA")
                        .font(.system(size: 21, weight: .black, design: .rounded))
                        .tracking(2)
                }
                Text("Notes with room to breathe")
                    .font(.caption)
                    .foregroundStyle(OndaTheme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
    }

    private var libraryContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                header

                if !filteredRecent.isEmpty && searchText.isEmpty && store.selectedFolderID == nil {
                    notebookSection(title: "Pick up where you left off", notebooks: filteredRecent, compact: true)
                }

                notebookSection(
                    title: store.selectedFolderID.flatMap(folderName) ?? "Your notebooks",
                    notebooks: filteredNotebooks,
                    compact: false
                )
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 28)
        }
        .background(OndaTheme.canvas)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search notebooks")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { importingPDF = true } label: { Label("Import PDF", systemImage: "square.and.arrow.down") }
                Button { sheet = .newNotebook } label: { Label("New Notebook", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .tint(OndaTheme.accent)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 7) {
                Text(greeting)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(OndaTheme.accent)
                Text("Make space for a thought.")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(OndaTheme.ink)
            }
            Spacer()
            Button {
                Task { await store.openQuickNote() }
            } label: {
                Label("Quick note", systemImage: "bolt.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 46)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(OndaTheme.ink)
        }
    }

    @ViewBuilder
    private func notebookSection(title: String, notebooks: [Notebook], compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(OndaTheme.ink)

            if notebooks.isEmpty {
                ContentUnavailableView {
                    Label(searchText.isEmpty ? "No notebooks here" : "No matches", systemImage: "book.closed")
                } description: {
                    Text(searchText.isEmpty ? "Create a notebook or move one into this folder." : "Try another notebook name.")
                } actions: {
                    if searchText.isEmpty {
                        Button("Create Notebook") { sheet = .newNotebook }
                            .buttonStyle(.borderedProminent)
                            .tint(OndaTheme.accent)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 260)
                .ondaCard()
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 210 : 235, maximum: 310), spacing: 18)], spacing: 18) {
                    ForEach(notebooks) { notebook in
                        NotebookCard(notebook: notebook, compact: compact)
                            .onTapGesture { Task { await store.openNotebook(id: notebook.id) } }
                            .contextMenu { contextMenu(for: notebook) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for notebook: Notebook) -> some View {
        Button { Task { await store.openNotebook(id: notebook.id) } } label: { Label("Open", systemImage: "arrow.up.right") }
        Button { sheet = .rename(notebook) } label: { Label("Rename", systemImage: "pencil") }
        Menu("Move to Folder") {
            Button("No Folder") { Task { await store.moveNotebook(id: notebook.id, to: nil) } }
            ForEach(store.library.folders) { folder in
                Button(folder.name) { Task { await store.moveNotebook(id: notebook.id, to: folder.id) } }
            }
        }
        Divider()
        Button(role: .destructive) { notebookToDelete = notebook } label: { Label("Delete", systemImage: "trash") }
    }

    private var filteredNotebooks: [Notebook] {
        let source = store.notebooks
        guard !searchText.isEmpty else { return source }
        return source.filter { $0.name.localizedStandardContains(searchText) }
    }

    private var filteredRecent: [Notebook] {
        Array(store.recentNotebooks.prefix(4))
    }

    private func folderName(_ id: UUID) -> String? {
        store.library.folders.first(where: { $0.id == id })?.name
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        return hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
    }
}

private enum LibrarySheet: Identifiable {
    case newNotebook
    case newFolder
    case rename(Notebook)

    var id: String {
        switch self {
        case .newNotebook: "new-notebook"
        case .newFolder: "new-folder"
        case .rename(let notebook): "rename-\(notebook.id)"
        }
    }
}

private struct NotebookCard: View {
    let notebook: Notebook
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                OndaTheme.coverColor(notebook.cover)
                Circle()
                    .fill(.white.opacity(0.09))
                    .frame(width: 180, height: 180)
                    .offset(x: 100, y: -90)
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: notebook.kind == .pdf ? "doc.richtext" : "scribble.variable")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Text(notebook.name)
                        .font(.system(size: compact ? 19 : 22, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(notebook.kind == .pdf ? "PDF notebook" : "Onda notebook")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
                .padding(20)
            }
            .frame(height: compact ? 132 : 164)

            HStack {
                Label("\(notebook.pages.count)", systemImage: "doc")
                Spacer()
                Text(notebook.updatedAt, format: .relative(presentation: .named))
            }
            .font(.caption)
            .foregroundStyle(OndaTheme.muted)
            .padding(.horizontal, 17)
            .frame(height: 48)
        }
        .background(OndaTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(OndaTheme.line) }
        .shadow(color: .black.opacity(hovering ? 0.12 : 0.06), radius: hovering ? 22 : 12, y: hovering ? 10 : 5)
        .scaleEffect(hovering ? 1.015 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 20))
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.22), value: hovering)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

private struct NewNotebookSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    let folderID: UUID?
    @State private var name = ""
    @State private var paper = PaperStyle.blank
    @State private var cover = CoverStyle.clay

    var body: some View {
        NavigationStack {
            Form {
                Section("Notebook") {
                    TextField("Notebook name", text: $name)
                        .textInputAutocapitalization(.words)
                }
                Section("Paper") {
                    Picker("Paper", selection: $paper) {
                        ForEach(PaperStyle.allCases) { style in Label(style.title, systemImage: style.symbol).tag(style) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Cover") {
                    HStack(spacing: 18) {
                        ForEach(CoverStyle.allCases) { style in
                            Button {
                                cover = style
                            } label: {
                                Circle()
                                    .fill(OndaTheme.coverColor(style))
                                    .frame(width: 42, height: 42)
                                    .overlay { if cover == style { Circle().stroke(.white, lineWidth: 3).padding(4) } }
                                    .overlay { Circle().stroke(OndaTheme.ink.opacity(0.15)) }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle("New Notebook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task {
                            if let id = await store.createNotebook(name: name, folderID: folderID, paper: paper, cover: cover) {
                                dismiss()
                                await store.openNotebook(id: id)
                            }
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct NameEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String
    let onSave: (String) async -> Void
    @State private var value: String

    init(title: String, prompt: String, initialValue: String = "", onSave: @escaping (String) async -> Void) {
        self.title = title
        self.prompt = prompt
        self.onSave = onSave
        _value = State(initialValue: initialValue)
    }

    var body: some View {
        NavigationStack {
            Form { TextField(prompt, text: $value) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task { await onSave(value); dismiss() }
                        }
                        .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        .presentationDetents([.height(220)])
    }
}

