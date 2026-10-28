import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
        .tint(EtchTheme.accent)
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
            Text("The notebook will be removed from Etch. This cannot be undone in the app.")
        }
        .onChange(of: store.pendingLibraryIntent) { _, intent in
            guard intent == .importPDF else { return }
            store.pendingLibraryIntent = nil
            importingPDF = true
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
                .listRowBackground(store.selectedFolderID == nil ? EtchTheme.accentSoft : Color.clear)

                Button {
                    Task { await store.performIntent(.quickNote) }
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
                        .foregroundStyle(EtchTheme.accent)
                }
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(EtchTheme.Space.lg)
        .scrollContentBackground(.hidden)
        .background(EtchTheme.shell)
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: EtchTheme.Space.xs) {
                HStack(spacing: EtchTheme.Space.sm) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(EtchTheme.onAccent)
                        .frame(width: 34, height: 34)
                        .background(EtchTheme.accentFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text("ETCH")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .tracking(1.5)
                }
                Text("Your writing space")
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, EtchTheme.Space.lg)
            .padding(.top, EtchTheme.Space.md)
            .padding(.bottom, EtchTheme.Space.sm)
        }
    }

    private var libraryContent: some View {
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: EtchTheme.Space.xl) {
                    header

                    if !filteredRecent.isEmpty && searchText.isEmpty && store.selectedFolderID == nil {
                        notebookSection(title: "Recent", notebooks: filteredRecent, compact: true)
                    }

                    notebookSection(
                        title: store.selectedFolderID == nil ? "All notebooks" : "Notebooks",
                        notebooks: filteredNotebooks,
                        compact: false
                    )
                }
                .frame(maxWidth: 1180, alignment: .leading)
                .padding(.horizontal, contentPadding(for: proxy.size.width))
                .padding(.top, EtchTheme.Space.lg)
                .padding(.bottom, EtchTheme.Space.xxl)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(EtchTheme.canvas)
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search notebooks")
        .toolbar {
            if !store.isCommandCenterPresented {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { store.isCommandCenterPresented = true } label: {
                        Label("Command Center", systemImage: "command")
                    }
                    .accessibilityIdentifier("command-center-button")
                    .keyboardShortcut("k", modifiers: .command)
                    Button {
                        store.recordIntent(.importPDF)
                        importingPDF = true
                    } label: { Label("Import PDF", systemImage: "square.and.arrow.down") }
                    Button { sheet = .newNotebook } label: { Label("New", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                        .tint(EtchTheme.accentFill)
                }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: EtchTheme.Space.lg) {
                headerTitle
                Spacer(minLength: EtchTheme.Space.lg)
                headerSuggestion
            }
            VStack(alignment: .leading, spacing: EtchTheme.Space.md) {
                headerTitle
                headerSuggestion
            }
        }
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.xxs) {
            Text(store.selectedFolderID.flatMap(folderName) ?? "Library")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .foregroundStyle(EtchTheme.ink)
            Text(greeting)
                .font(.subheadline)
                .foregroundStyle(EtchTheme.muted)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var headerSuggestion: some View {
        if let suggestion = suggestedHeaderAction {
            SuggestedActionPill(suggestion: suggestion) {
                Task { await store.performIntent(suggestion.intent) }
            }
        }
    }

    @ViewBuilder
    private func notebookSection(title: String, notebooks: [Notebook], compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.sm) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(EtchTheme.muted)

            if notebooks.isEmpty {
                ContentUnavailableView {
                    Label(searchText.isEmpty ? "No notebooks here" : "No matches", systemImage: "book.closed")
                } description: {
                    Text(searchText.isEmpty ? "Create a notebook or move one into this folder." : "Try another notebook name.")
                } actions: {
                    if searchText.isEmpty {
                        Button("Create Notebook") { sheet = .newNotebook }
                            .buttonStyle(.borderedProminent)
                            .tint(EtchTheme.accentFill)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 260)
                .background(EtchTheme.panel, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous)
                        .stroke(EtchTheme.line)
                }
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: compact ? 200 : 220, maximum: 300), spacing: EtchTheme.Space.md)],
                    spacing: EtchTheme.Space.md
                ) {
                    ForEach(notebooks) { notebook in
                        Button {
                            Task { await store.openNotebook(id: notebook.id) }
                        } label: {
                            NotebookCard(notebook: notebook, compact: compact)
                        }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("notebook-card")
                            .contextMenu { contextMenu(for: notebook) }
                            .accessibilityHint("Opens \(notebook.name)")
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

    private var suggestedHeaderAction: EtchSuggestion? {
        store.suggestions(limit: 3).first { $0.intent != .quickNote }
    }

    private func contentPadding(for width: CGFloat) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return EtchTheme.Space.md }
        return width < 700 ? EtchTheme.Space.md : EtchTheme.Space.xl
    }

    private func folderName(_ id: UUID) -> String? {
        store.library.folders.first(where: { $0.id == id })?.name
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: .now)
        return hour < 12 ? "Good morning." : hour < 18 ? "Good afternoon." : "Good evening."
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebook: Notebook
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                EtchTheme.coverColor(notebook.cover)
                VStack(alignment: .leading, spacing: EtchTheme.Space.xs) {
                    HStack {
                        Image(systemName: notebook.kind == .pdf ? "doc.richtext" : "scribble.variable")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Spacer()
                        Text(notebook.kind == .pdf ? "PDF" : "NOTE")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    Spacer()
                    Text(notebook.name)
                        .font(compact ? .headline : .title3.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                .padding(EtchTheme.Space.md)
            }
            .frame(height: compact ? 116 : 142)

            HStack {
                Label("\(notebook.pages.count) page\(notebook.pages.count == 1 ? "" : "s")", systemImage: "doc")
                Spacer()
                Text(notebook.updatedAt, format: .relative(presentation: .named))
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(EtchTheme.muted)
            .padding(.horizontal, EtchTheme.Space.md)
            .frame(minHeight: 44)
        }
        .background(EtchTheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous)
                .stroke(hovering ? EtchTheme.accent.opacity(0.45) : EtchTheme.line)
        }
        .shadow(
            color: EtchTheme.Elevation.cardColor.opacity(hovering ? 1.35 : 0.7),
            radius: hovering ? EtchTheme.Elevation.cardRadius : 7,
            y: hovering ? EtchTheme.Elevation.cardY : 3
        )
        .scaleEffect(hovering && !reduceMotion ? 1.008 : 1)
        .contentShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous))
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovering)
        .accessibilityElement(children: .combine)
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
                    HStack(spacing: EtchTheme.Space.md) {
                        ForEach(CoverStyle.allCases) { style in
                            Button {
                                cover = style
                            } label: {
                                Circle()
                                    .fill(EtchTheme.coverColor(style))
                                    .frame(width: 42, height: 42)
                                    .overlay { if cover == style { Circle().stroke(.white, lineWidth: 3).padding(4) } }
                                    .overlay { Circle().stroke(EtchTheme.ink.opacity(0.15)) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(style.rawValue.capitalized + " cover")
                            .accessibilityValue(cover == style ? "Selected" : "")
                        }
                    }
                    .padding(.vertical, EtchTheme.Space.xs)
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
