import OSLog
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var searchText = ""
    @State private var sheet: LibrarySheet?
    @State private var importingPDF = false
    @State private var notebookToDelete: Notebook?
    @State private var folderToDelete: NotebookFolder?
    @State private var dropTarget: UUID?
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "library")

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
                // The keyboard is for the search field; squeezing the sidebar under it stacks its header on its rows.
                .ignoresSafeArea(.keyboard)
        } detail: {
            libraryContent
        }
        .navigationSplitViewStyle(.balanced)
        .tint(EtchTheme.accent)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newNotebook:
                NewNotebookSheet(library: store.library, folderInView: store.selectedFolderID) { id in
                    Task { await store.openNotebook(id: id) }
                }
            case .newFolder:
                NameEntrySheet(title: "New Folder", prompt: "Folder name") { name in
                    await store.createFolder(name: name)
                }
            case .rename(let notebook):
                NameEntrySheet(title: "Rename Notebook", prompt: "Notebook name", initialValue: notebook.name) { name in
                    await store.renameNotebook(id: notebook.id, name: name)
                }
            case .renameFolder(let folder):
                NameEntrySheet(title: "Rename Folder", prompt: "Folder name", initialValue: folder.name) { name in
                    await store.renameFolder(id: folder.id, name: name)
                }
            case .export(let notebook):
                NotebookExportSheet(notebook: notebook, currentPageID: store.lastPageID(for: notebook.id))
            }
        }
        .fileImporter(isPresented: $importingPDF, allowedContentTypes: [.pdf]) { result in
            Task {
                switch result {
                case .success(let url):
                    store.preparePDFImport(url, ownsFile: false)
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
        .confirmationDialog(
            "Delete the folder \(folderToDelete?.name ?? "")?",
            isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Folder", role: .destructive) {
                guard let folderToDelete else { return }
                Task { await store.deleteFolder(id: folderToDelete.id) }
                self.folderToDelete = nil
            }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            if let folderToDelete {
                Text(folderDeleteMessage(for: folderToDelete))
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List {
            Section {
                SidebarRow(
                    title: "Notebooks",
                    systemImage: "square.grid.2x2",
                    count: store.library.notebooks.filter { !$0.isQuickNote }.count,
                    selected: store.selectedFolderID == nil
                ) {
                    store.selectedFolderID = nil
                }
                .accessibilityIdentifier("library-all")

                SidebarRow(title: "Quick Note", systemImage: "bolt") {
                    Task { await store.openQuickNote() }
                }
            } header: {
                brand
            }

            Section {
                ForEach(sortedFolders, id: \.folder.id) { entry in
                    SidebarRow(
                        title: entry.path,
                        systemImage: dropTarget == entry.folder.id ? "folder.fill" : "folder",
                        count: store.notebookCount(inFolder: entry.folder.id),
                        selected: store.selectedFolderID == entry.folder.id,
                        highlighted: dropTarget == entry.folder.id
                    ) {
                        store.selectedFolderID = entry.folder.id
                    }
                    .accessibilityIdentifier("library-folder")
                    .contextMenu {
                        Button { sheet = .renameFolder(entry.folder) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { folderToDelete = entry.folder } label: { Label("Delete Folder", systemImage: "trash") }
                    }
                    // A notebook card dropped here moves into the folder.
                    .dropDestination(for: String.self) { items, _ in
                        move(items, to: entry.folder.id)
                    } isTargeted: { targeted in
                        if targeted { dropTarget = entry.folder.id } else if dropTarget == entry.folder.id { dropTarget = nil }
                    }
                }
                SidebarRow(title: "New Folder", systemImage: "plus", quiet: true) {
                    sheet = .newFolder
                }
            } header: {
                Text("Folders")
            }

            // Learning the gestures is something to come back to, not a place in the library. A row of the list,
            // not pinned to the bottom, so a short window scrolls it instead of stacking it on the folders.
            Section {
                SidebarRow(title: "Gesture tour", systemImage: "hand.point.up.left", quiet: true) {
                    Task { await store.startTour() }
                }
                .accessibilityIdentifier("library-tour")
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(EtchTheme.Space.md)
        .scrollContentBackground(.hidden)
        .background(EtchTheme.shell)
    }

    // Part of the list rather than pinned above it, so a short window can't stack it on the rows below.
    private var brand: some View {
        HStack(spacing: EtchTheme.Space.sm) {
            Image(systemName: "scribble.variable")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(EtchTheme.onAccent)
                .frame(width: 30, height: 30)
                .background(EtchTheme.accentFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text("Etch")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(EtchTheme.ink)
        }
        .textCase(nil)
        .padding(.bottom, EtchTheme.Space.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var sortedFolders: [(folder: NotebookFolder, path: String)] {
        store.library.folders
            .map { ($0, store.folderPath($0.id)) }
            .sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    private func move(_ items: [String], to folderID: UUID) -> Bool {
        let ids = items.compactMap(UUID.init(uuidString:))
        guard !ids.isEmpty else {
            logger.error("Dropped items on folder \(folderID.uuidString, privacy: .public) aren't notebooks: \(items, privacy: .public)")
            return false
        }
        logger.info("Moving \(ids.count) dropped notebooks into folder \(folderID.uuidString, privacy: .public)")
        Task { for id in ids { await store.moveNotebook(id: id, to: folderID) } }
        return true
    }

    private func folderDeleteMessage(for folder: NotebookFolder) -> String {
        let count = store.notebookCount(inFolder: folder.id)
        if count == 0 { return "The folder is empty." }
        let notebooks = count == 1 ? "Its notebook" : "Its \(count) notebooks"
        guard let parent = folder.parentID else { return "\(notebooks) \(count == 1 ? "stays" : "stay") in your library. Nothing inside is deleted." }
        return "\(notebooks) \(count == 1 ? "moves" : "move") to \(store.folderPath(parent)). Nothing inside is deleted."
    }

    // MARK: Notebooks

    private var libraryContent: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: EtchTheme.Space.lg) {
                    header

                    if shownNotebooks.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: cardMinimum(for: proxy.size.width), maximum: 240), spacing: EtchTheme.Space.lg, alignment: .top)],
                            alignment: .leading,
                            spacing: EtchTheme.Space.xl
                        ) {
                            ForEach(shownNotebooks) { notebook in
                                card(for: notebook)
                            }
                        }
                    }
                }
                .frame(maxWidth: 1180, alignment: .leading)
                .padding(.horizontal, contentPadding(for: proxy.size.width))
                .padding(.top, EtchTheme.Space.sm)
                .padding(.bottom, EtchTheme.Space.xxl)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(EtchTheme.canvas)
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search all notebooks")
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: EtchTheme.Space.md) {
                headerTitle
                Spacer(minLength: EtchTheme.Space.md)
                headerActions
            }
            VStack(alignment: .leading, spacing: EtchTheme.Space.md) {
                headerTitle
                headerActions
            }
        }
    }

    private var headerTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: EtchTheme.Space.xs) {
                Text(title)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let folder = selectedFolder {
                    Menu {
                        Button { sheet = .renameFolder(folder) } label: { Label("Rename Folder", systemImage: "pencil") }
                        Button(role: .destructive) { folderToDelete = folder } label: { Label("Delete Folder", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(EtchTheme.muted)
                            .frame(width: 44, height: 30)
                            // A full 44 pt target without making the title row taller than in the library.
                            .contentShape(Rectangle().inset(by: -7))
                    }
                    .accessibilityLabel("Folder options")
                    .accessibilityIdentifier("folder-options")
                }
            }
            // The empty search result says it in the middle of the page; once is enough.
            if !(isSearching && shownNotebooks.isEmpty) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(EtchTheme.muted)
                    .monospacedDigit()
            }
        }
    }

    private var headerActions: some View {
        HStack(spacing: EtchTheme.Space.sm) {
            Button { importingPDF = true } label: {
                Label("Import PDF", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(EtchSecondaryButtonStyle())
            .accessibilityIdentifier("library-import-pdf")
            Button { sheet = .newNotebook } label: {
                Label("New Notebook", systemImage: "plus")
            }
            .buttonStyle(EtchPrimaryButtonStyle())
        }
        .fixedSize()
    }

    private var title: String {
        selectedFolder.map { store.folderPath($0.id) } ?? "Library"
    }

    private var subtitle: String {
        let count = shownNotebooks.count
        let notebooks = count == 1 ? "1 notebook" : "\(count) notebooks"
        if isSearching { return "\(count == 1 ? "1 notebook matches" : "\(count) notebooks match") \u{201C}\(trimmedSearch)\u{201D} in all folders" }
        return count == 0 ? "No notebooks yet" : notebooks
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if isSearching {
                ContentUnavailableView.search(text: trimmedSearch)
            } else if let folder = selectedFolder {
                ContentUnavailableView {
                    Label("Nothing in \(folder.name) yet", systemImage: "folder")
                } description: {
                    Text("Drag a notebook onto the folder in the sidebar, or make a new one here.")
                } actions: {
                    Button { sheet = .newNotebook } label: { Label("New Notebook", systemImage: "plus") }
                        .buttonStyle(EtchPrimaryButtonStyle())
                }
            } else {
                ContentUnavailableView {
                    Label("No notebooks yet", systemImage: "book.closed")
                } description: {
                    Text("Make a notebook to write in, or bring in a PDF to write on.")
                } actions: {
                    Button { sheet = .newNotebook } label: { Label("New Notebook", systemImage: "plus") }
                        .buttonStyle(EtchPrimaryButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    private func card(for notebook: Notebook) -> some View {
        Button {
            Task { await store.openNotebook(id: notebook.id) }
        } label: {
            NotebookCard(
                notebook: notebook,
                preview: store.notebookPreviews[notebook.id],
                folder: showsFolderNames ? notebook.folderID.map { store.folderPath($0) } : nil
            )
        }
        .buttonStyle(NotebookCardButtonStyle())
        .accessibilityIdentifier("notebook-card")
        .contextMenu { contextMenu(for: notebook) }
        .draggable(notebook.id.uuidString) {
            NotebookCard(notebook: notebook, preview: store.notebookPreviews[notebook.id], folder: nil)
                .frame(width: 140)
        }
        .accessibilityHint("Opens \(notebook.name)")
    }

    @ViewBuilder
    private func contextMenu(for notebook: Notebook) -> some View {
        Button { Task { await store.openNotebook(id: notebook.id) } } label: { Label("Open", systemImage: "arrow.up.right") }
        Button { sheet = .rename(notebook) } label: { Label("Rename", systemImage: "pencil") }
        Menu {
            Button { Task { await store.moveNotebook(id: notebook.id, to: nil) } } label: {
                Label("No Folder", systemImage: notebook.folderID == nil ? "checkmark" : "tray")
            }
            ForEach(sortedFolders, id: \.folder.id) { entry in
                Button { Task { await store.moveNotebook(id: notebook.id, to: entry.folder.id) } } label: {
                    Label(entry.path, systemImage: notebook.folderID == entry.folder.id ? "checkmark" : "folder")
                }
            }
        } label: {
            Label("Move to Folder", systemImage: "folder")
        }
        Button { sheet = .export(notebook) } label: { Label("Export", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { notebookToDelete = notebook } label: { Label("Delete", systemImage: "trash") }
    }

    private var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !trimmedSearch.isEmpty }

    // Search looks through every notebook, wherever it's filed.
    private var shownNotebooks: [Notebook] {
        guard isSearching else { return store.notebooks }
        return store.library.notebooks
            .filter { !$0.isQuickNote && $0.name.localizedStandardContains(trimmedSearch) }
            .sorted(by: NotebookSwitcherGrouping.isMoreRecent)
    }

    // Inside a folder every card shares it; elsewhere the folder tells same-named notebooks apart.
    private var showsFolderNames: Bool { selectedFolder == nil || isSearching }

    private var selectedFolder: NotebookFolder? {
        store.selectedFolderID.flatMap { id in store.library.folders.first { $0.id == id } }
    }

    private func cardMinimum(for width: CGFloat) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return 220 }
        return width < 700 ? 150 : 170
    }

    private func contentPadding(for width: CGFloat) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize { return EtchTheme.Space.md }
        return width < 700 ? EtchTheme.Space.lg : EtchTheme.Space.xl
    }
}

private enum LibrarySheet: Identifiable {
    case newNotebook
    case newFolder
    case rename(Notebook)
    case renameFolder(NotebookFolder)
    case export(Notebook)

    var id: String {
        switch self {
        case .newNotebook: "new-notebook"
        case .newFolder: "new-folder"
        case .rename(let notebook): "rename-\(notebook.id)"
        case .renameFolder(let folder): "rename-folder-\(folder.id)"
        case .export(let notebook): "export-\(notebook.id)"
        }
    }
}

// One sidebar line. Selection is a soft fill in the accent, the same for every row.
private struct SidebarRow: View {
    let title: String
    let systemImage: String
    var count: Int?
    var selected = false
    var highlighted = false
    var quiet = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: EtchTheme.Space.sm) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected || highlighted ? EtchTheme.accent : EtchTheme.muted)
                    .frame(width: 24)
                Text(title)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(quiet ? EtchTheme.muted : EtchTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: EtchTheme.Space.xs)
                if let count {
                    Text("\(count)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(EtchTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
                .fill(selected || highlighted ? EtchTheme.accentSoft : Color.clear)
                .overlay {
                    if highlighted {
                        RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous).strokeBorder(EtchTheme.accent, lineWidth: 1.5)
                    }
                }
                .padding(.horizontal, EtchTheme.Space.xs)
        )
        .accessibilityLabel(title)
        .accessibilityValue(count.map { $0 == 1 ? "1 notebook" : "\($0) notebooks" } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// Cards sink a little under the finger, like pressing on a stack of paper.
private struct NotebookCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

// The notebook itself is the card: its first page, then its name and what's in it underneath.
struct NotebookCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notebook: Notebook
    let preview: UIImage?
    let folder: String?
    @State private var hovering = false

    private static let paper = Color(red: 0.992, green: 0.978, blue: 0.941)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            cover
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.wrappable(notebook.name))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }

    private var cover: some View {
        ZStack {
            Self.paper
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
            } else {
                PaperSample(style: notebook.pages.first?.paper ?? .blank)
            }
        }
        .overlay(alignment: .leading) {
            EtchTheme.coverColor(notebook.cover).frame(width: 5)
        }
        .aspectRatio(0.77, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EtchTheme.Radius.panel, style: .continuous)
                .strokeBorder(hovering ? EtchTheme.accent.opacity(0.45) : EtchTheme.line)
        }
        .shadow(
            color: EtchTheme.Elevation.cardColor.opacity(hovering ? 1.4 : 0.8),
            radius: hovering ? EtchTheme.Elevation.cardRadius : 6,
            y: hovering ? EtchTheme.Elevation.cardY : 2
        )
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: hovering)
        .accessibilityIdentifier("notebook-preview")
    }

    // File names like "exam2_2024_student" have no spaces, so the line would break mid-word with a hyphen.
    // A zero-width space after each underscore lets it wrap there instead.
    static func wrappable(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: "_\u{200B}")
    }

    private var details: String {
        let size = notebook.layoutMode == .canvas
            ? "Canvas"
            : (notebook.pages.count == 1 ? "1 page" : "\(notebook.pages.count) pages")
        let when = notebook.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow))
        return [folder, size, when].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }
}

struct PaperSample: View {
    let style: PaperStyle

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.992, green: 0.978, blue: 0.941)))
            let spacing: CGFloat = 16
            let ink = Color(red: 0.38, green: 0.43, blue: 0.44).opacity(0.18)
            switch style {
            case .blank:
                break
            case .ruled:
                var path = Path()
                for y in stride(from: spacing * 2, through: size.height, by: spacing) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(ink), lineWidth: 1)
            case .grid:
                var path = Path()
                for x in stride(from: spacing, through: size.width, by: spacing) {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: spacing, through: size.height, by: spacing) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(ink), lineWidth: 1)
            case .dotted:
                for x in stride(from: spacing, through: size.width, by: spacing) {
                    for y in stride(from: spacing, through: size.height, by: spacing) {
                        context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(ink))
                    }
                }
            }
        }
        .background(Color(red: 0.992, green: 0.978, blue: 0.941))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(EtchTheme.line)
        }
    }
}

private struct NameEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String
    let onSave: (String) async -> Void
    @State private var value: String
    @FocusState private var isFocused: Bool

    init(title: String, prompt: String, initialValue: String = "", onSave: @escaping (String) async -> Void) {
        self.title = title
        self.prompt = prompt
        self.onSave = onSave
        _value = State(initialValue: initialValue)
    }

    var body: some View {
        NavigationStack {
            TextField(prompt, text: $value)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit(save)
                .etchField()
                .padding(.horizontal, EtchTheme.Space.lg)
                .padding(.top, EtchTheme.Space.xs)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(EtchTheme.canvas)
                .onAppear { isFocused = true }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(trimmed.isEmpty)
                    }
                }
        }
        // Sized to the one field: a taller sheet only adds empty space under it.
        .presentationDetents([.height(150)])
    }

    private var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        Task { await onSave(trimmed); dismiss() }
    }
}
