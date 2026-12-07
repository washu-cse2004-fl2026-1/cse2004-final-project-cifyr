import GameController
import OSLog
import SwiftUI
import UniformTypeIdentifiers

// The binder's index, over the page like Arc's command bar: search, Quick Notes, a few recent notebooks and the
// sections, one place at a time. It is also where notebooks are made, imported, renamed, filed and removed, since
// there is no library screen.
struct NotebookSwitcherView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let currentNotebookID: UUID
    let onSwitch: (UUID) -> Void
    let onClose: () -> Void
    // Saves the open notebook's pending ink before an export reads it from disk.
    let prepareExport: () async -> Void
    var maxListHeight: CGFloat = 560
    // Only an index opened from the keyboard (Cmd-K) starts typing; a tapped one would raise the on-screen keyboard.
    var focusesSearch = false
    // Handed to the settings page, which offers it as "Add Image as Page" for the open notebook.
    var onAddImagePage: (() -> Void)?

    @State private var query = ""
    @State private var place: BinderIndex.Place = .front
    @State private var highlighted: String?
    @State private var sheet: SwitcherSheet?
    @State private var importing = false
    @State private var shareMenuOpen = false
    // What the share menu is making ("etch"); the menu shows it and takes no second tap until it's done.
    @State private var preparingShare: String?
    @State private var notebookToDelete: Notebook?
    @State private var notebookToLeave: Notebook?
    @State private var folderToDelete: NotebookFolder?
    @State private var listHeight: CGFloat = 0
    @FocusState private var searchFocused: Bool
    // Not observed: it only remembers the last answer so a render that changed nothing in it doesn't sort again.
    @State private var index = BinderIndexCache()
    // A PDF goes on to the folder question; an Etch notebook (.etch) is restored whole.
    static let importTypes: [UTType] = [.pdf, .etchNotebook]
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "notebook-switcher")

    private var groups: [BinderIndex.Group] {
        index.groups(for: store.library, current: currentNotebookID, place: place, query: query, deleted: store.recentlyDeleted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
            if query.isEmpty, place != .front { crumb }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(groups) { group in
                        if let title = group.title { groupHeading(title, addsSection: title == "Sections" && place == .front && query.isEmpty) }
                        ForEach(group.rows) { row in rowView(row) }
                    }
                }
                .padding(.bottom, 4)
                // Room for the pencil loop, which runs a little past its row.
                .padding(.horizontal, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            // As tall as its rows, up to what the screen allows; only a long section scrolls.
            .frame(height: min(max(listHeight, 44), maxListHeight))
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            // Clipped above and below, so a long list scrolls inside the card instead of running over the footer and
            // off the paper (seen in landscape with many sections); the sides stay open for the pencil loop.
            .scrollClipDisabled()
            .mask(Rectangle().padding(.horizontal, -32))
            .padding(.horizontal, -8)
            footer
        }
        .overlayPreferenceValue(ShareButtonBounds.self) { anchor in
            if shareMenuOpen, let anchor { shareMenuLayer(anchor) }
        }
        // The iPhone's index spans its screen.
        .frame(width: EtchDevice.isPhone ? nil : 500)
        .frame(maxWidth: EtchDevice.isPhone ? .infinity : nil)
        .padding(.top, 6)
        .modifier(SwitcherSheetStyle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notebook-switcher")
        .onAppear(perform: appear)
        .onChange(of: query) { _, _ in highlighted = BinderIndex.choosable(groups).first?.id }
        .onChange(of: place) { _, _ in highlighted = BinderIndex.choosable(groups).first?.id }
        .onKeyPress(.downArrow) { moveHighlight(by: 1); return .handled }
        .onKeyPress(.upArrow) { moveHighlight(by: -1); return .handled }
        .onKeyPress(.return) { chooseHighlighted(); return .handled }
        .onKeyPress(.escape) { escape(); return .handled }
        .sheet(item: $sheet, content: sheetContent)
        // A sheet takes over typing; the keyboard shouldn't come back up over the index when it closes.
        .onChange(of: sheet?.id) { _, presented in if presented != nil { searchFocused = false } }
        // One picker for both: a PDF goes on to the folder question, an Etch notebook comes back whole and opens.
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes) { result in
            switch result {
            case .success(let url):
                logger.info("Importing \(url.lastPathComponent, privacy: .public) from the switcher")
                onClose()
                if url.pathExtension.lowercased() == EtchNotebookFile.fileExtension {
                    Task {
                        guard let id = await store.importEtchNotebook(from: url) else { return }
                        onSwitch(id)
                    }
                } else {
                    store.preparePDFImport(url, ownsFile: false)
                }
            case .failure(let error):
                logger.error("Import picker failed: \(String(reflecting: error), privacy: .public)")
                store.presentedError = AppError(title: "Import failed", message: error.localizedDescription)
            }
        }
        .confirmationDialog(
            "Delete \(notebookToDelete?.name ?? "notebook")?",
            isPresented: Binding(get: { notebookToDelete != nil }, set: { if !$0 { notebookToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Notebook", role: .destructive) {
                guard let doomed = notebookToDelete else { return }
                logger.info("Deleting notebook \(doomed.id.uuidString, privacy: .public) from the switcher")
                Task { await store.deleteNotebook(id: doomed.id) }
                notebookToDelete = nil
            }
            Button("Cancel", role: .cancel) { notebookToDelete = nil }
        } message: {
            Text("It stays in Recently Deleted for 30 days, then it's gone for good.")
        }
        .confirmationDialog(
            "Leave \(notebookToLeave?.name ?? "notebook")?",
            isPresented: Binding(get: { notebookToLeave != nil }, set: { if !$0 { notebookToLeave = nil } }),
            titleVisibility: .visible
        ) {
            Button("Leave Notebook", role: .destructive) {
                guard let leaving = notebookToLeave else { return }
                notebookToLeave = nil
                leave(leaving)
            }
            Button("Cancel", role: .cancel) { notebookToLeave = nil }
        } message: {
            Text("It stays in \(notebookToLeave?.sharedFrom?.ownerEmail ?? "its owner")'s binder. Your copy waits in Recently Deleted for 30 days.")
        }
        .confirmationDialog(
            "Delete the section \(folderToDelete?.name ?? "")?",
            isPresented: Binding(get: { folderToDelete != nil }, set: { if !$0 { folderToDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Section", role: .destructive) {
                guard let doomed = folderToDelete else { return }
                logger.info("Deleting section \(doomed.id.uuidString, privacy: .public) from the switcher")
                Task { await store.deleteFolder(id: doomed.id) }
                if place == .folder(doomed.id) { place = .front }
                folderToDelete = nil
            }
            Button("Cancel", role: .cancel) { folderToDelete = nil }
        } message: {
            Text("Its notebooks stay, as loose sheets. Nothing inside is deleted.")
        }
    }

    // MARK: Pieces

    private var searchField: some View {
        HStack(spacing: 8) {
            GraphiteIcon(.search, size: 24, ink: .graphiteSoft, seed: "index-search")
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("find a notebook").foregroundStyle(GraphitePalette.faint))
                .font(Font.graphiteLabel(size: 19))
                .foregroundStyle(GraphitePalette.graphite)
                .tint(GraphitePalette.pencilBlue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.go)
                .onSubmit(chooseHighlighted)
                .accessibilityIdentifier("switcher-search")
            if !query.isEmpty {
                Button { query = "" } label: { Text("clear").font(.graphiteSmall).foregroundStyle(GraphitePalette.faint) }
                    .buttonStyle(.plain)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("switcher-clear-search")
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) {
            SketchLine(from: UnitPoint(x: 0, y: 0.5), to: UnitPoint(x: 1, y: 0.35), seed: "index-search-rule", lineWidth: 1.2, ink: .graphiteSoft)
                .frame(height: 6)
        }
    }

    // The sections line ends in "+ section", which makes one where the sections are listed.
    @ViewBuilder
    private func groupHeading(_ title: String, addsSection: Bool = false) -> some View {
        let heading = HStack(spacing: 10) {
            Text(title.lowercased())
                .font(.graphiteSmall)
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .fixedSize()
            SketchLine(seed: "heading-\(title)", lineWidth: 0.8, ink: .faint, roughness: 0.3)
                .frame(height: 6)
        }
        if addsSection {
            HStack(spacing: 6) {
                heading
                    .accessibilityElement()
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isHeader)
                newSectionButton
            }
            .padding(.leading, 6)
            .padding(.top, 2)
        } else {
            heading
                .padding(.horizontal, 6)
                .padding(.top, 10)
                .accessibilityElement()
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var newSectionButton: some View {
        Button { sheet = .newFolder } label: {
            HStack(spacing: 3) {
                GraphiteIcon(.plus, size: 15, ink: .graphiteSoft, seed: "heading-new-section")
                    .frame(width: 16, height: 16)
                Text("section")
                    .font(Font.graphiteLabel(size: 15))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New section")
        .accessibilityIdentifier("switcher-new-folder")
    }

    private var crumb: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { place = .front }
        } label: {
            HStack(spacing: 8) {
                GraphiteIcon(.back, size: 22, ink: .graphiteSoft, seed: "index-back")
                    .frame(width: 26, height: 26)
                Text("all").font(.graphiteLabel(size: 17)).foregroundStyle(GraphitePalette.graphiteSoft)
                Text(BinderIndex.title(of: place, in: store.library) ?? "")
                    .font(Font.graphiteLabel(size: 20))
                    .foregroundStyle(GraphitePalette.graphite)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .graphiteUnderline(seed: "crumb-\(String(describing: place))", ink: .graphiteSoft)
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back to all sections")
        .accessibilityIdentifier("switcher-back")
    }

    private var footer: some View {
        HStack(spacing: 4) {
            footerButton("import", icon: .importPage, id: "switcher-import", value: "PDF or Etch notebook") { importing = true }
            footerButton("share", icon: .share, id: "switcher-share", value: shareMenuOpen ? "open" : nil) { toggleShareMenu() }
                .anchorPreference(key: ShareButtonBounds.self, value: .bounds) { $0 }
            footerButton("settings", icon: .settings, id: "switcher-settings") { sheet = .settings }
            // In simulated first use (2026-11-23) everyone looking for help looked here, under the title.
            footerButton("help", icon: .more, id: "switcher-help") { sheet = .help }
            Spacer(minLength: 0)
            if GCKeyboard.coalesced != nil {
                // The hint gives way first: with three footer actions it only fits on one line, or not at all.
                ViewThatFits(in: .horizontal) {
                    Text("⌘K closes · ⌘0 quick notes")
                    Text("⌘K closes")
                    Color.clear.frame(width: 0, height: 0)
                }
                .font(.graphiteSmall)
                .foregroundStyle(GraphitePalette.faint)
                .lineLimit(1)
            }
        }
        .overlay(alignment: .top) {
            SketchLine(seed: "index-footer-rule", lineWidth: 0.8, ink: .faint, roughness: 0.3).frame(height: 6).offset(y: -8)
        }
    }

    private func footerButton(_ title: String, icon: GraphiteIconName, id: String, value: String? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Four across a phone's card only fit with the word under the icon, as the selection bar captions do.
            let layout = EtchDevice.isPhone ? AnyLayout(VStackLayout(spacing: 1)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                GraphiteIcon(icon, size: 22, ink: .graphiteSoft, seed: "footer-\(id)").frame(width: 26, height: 26)
                Text(title).font(Font.graphiteLabel(size: EtchDevice.isPhone ? 12 : 16)).foregroundStyle(GraphitePalette.graphiteSoft)
                    .lineLimit(1)
                    .fixedSize()
            }
                .padding(.horizontal, EtchDevice.isPhone ? 4 : 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityValue(value ?? "")
    }

    // MARK: Share menu

    private var currentNotebook: Notebook? {
        store.library.notebooks.first { $0.id == currentNotebookID }
    }

    // Sharing with people goes through the sync account, and only for one's own notebook.
    // Offered whenever there's a server to share through; signed out, the item signs in first.
    private var canShareWithPeople: Bool {
        guard let notebook = currentNotebook, notebook.sharedFrom == nil, !notebook.isQuickNote else { return false }
        return SyncController.current?.shared != nil
    }

    private var isSignedIn: Bool { SyncController.current?.account?.session != nil }

    // Over the index, above the footer's share button; a tap anywhere else on the sheet puts it away.
    private func shareMenuLayer(_ anchor: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let button = proxy[anchor]
            ZStack(alignment: .bottomLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { closeShareMenu() }
                    .accessibilityHidden(true)
                shareMenu
                    .padding(.leading, max(0, min(button.minX - 6, proxy.size.width - Self.shareMenuWidth)))
                    .padding(.bottom, max(0, proxy.size.height - button.minY + 6))
                    .transition(.graphiteSketch(from: .bottom, seed: "share-menu"))
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
        }
    }

    private static let shareMenuWidth: CGFloat = 250

    private var shareMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(currentNotebook?.name ?? "")
                .font(.graphiteSmall)
                .foregroundStyle(GraphitePalette.faint)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 2)
            // People first: the two files below are copies, this is the notebook itself, written in together live.
            if canShareWithPeople {
                shareMenuItem(isSignedIn ? "share with people…" : "sign in to share…", icon: .sync, id: "share-menu-people") {
                    shareWithPeople()
                }
                SketchLine(seed: "share-menu-rule", lineWidth: 0.8, ink: .faint, roughness: 0.3)
                    .frame(height: 6)
                    .padding(.horizontal, 12)
                    .accessibilityHidden(true)
            }
            shareMenuItem("send a pdf copy…", icon: .pdf, id: "share-menu-export-pdf") { exportPDF() }
            shareMenuItem("send an etch copy", icon: .notebooks, id: "share-menu-etch", busy: preparingShare == "etch") { shareEtchFile() }
        }
        .padding(.vertical, 6)
        .frame(width: Self.shareMenuWidth, alignment: .leading)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "share-menu")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("switcher-share-menu")
    }

    private func shareMenuItem(_ title: String, icon: GraphiteIconName, id: String, busy: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                GraphiteIcon(icon, size: 22, ink: .graphiteSoft, seed: "share-menu-\(id)")
                    .frame(width: 26, height: 26)
                Text(busy ? "preparing…" : title)
                    .font(Font.graphiteLabel(size: 17))
                    .foregroundStyle(busy ? GraphitePalette.faint : GraphitePalette.graphite)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preparingShare != nil)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func rowView(_ row: BinderIndex.Row) -> some View {
        let isHighlighted = highlighted == row.id
        switch row {
        case .quickNotes(let notebook):
            rowButton(row, title: notebook.name, detail: notebook.id == currentNotebookID ? "open" : "always here",
                      icon: .page, isCurrent: notebook.id == currentNotebookID, isHighlighted: isHighlighted) {
                open(notebook)
            }
            .accessibilityIdentifier("switcher-quick-notes")
        case .current(let notebook):
            rowButton(row, title: notebook.name, detail: "current book", icon: icon(for: notebook), isCurrent: notebook.id == currentNotebookID,
                      isHighlighted: isHighlighted, ink: store.library.ink(forFolder: notebook.folderID)) {
                open(notebook)
            }
            .accessibilityIdentifier("switcher-current-book")
            .accessibilityLabel("Current book, \(notebook.name)")
        case .notebook(let notebook):
            rowButton(row, title: notebook.name, detail: detail(for: notebook),
                      icon: icon(for: notebook), isCurrent: notebook.id == currentNotebookID, isHighlighted: isHighlighted,
                      ink: store.library.ink(forFolder: notebook.folderID)) {
                open(notebook)
            }
            .contextMenu { notebookMenu(notebook) }
            .accessibilityIdentifier("switcher-notebook")
            .accessibilityLabel(notebook.name)
            .overlay(alignment: .trailing) { rowMenuButton(id: "notebook-\(notebook.id.uuidString)") { notebookMenu(notebook) } }
        case .folder(let id, let title, let count):
            rowButton(row, title: title, detail: count == 1 ? "1 notebook" : "\(count) notebooks",
                      icon: .folder, isCurrent: false, isHighlighted: isHighlighted, chevron: true,
                      ink: store.library.ink(forFolder: id)) {
                step(into: id)
            }
            .contextMenu {
                if let folder = store.library.folders.first(where: { $0.id == id }) { folderMenu(folder) }
            }
            .accessibilityIdentifier("switcher-folder")
            .accessibilityLabel("Section \(title), \(count == 1 ? "1 notebook" : "\(count) notebooks")")
            // After the row's own label, so the row stays one button and the menu its own.
            .overlay(alignment: .trailing) {
                if let folder = store.library.folders.first(where: { $0.id == id }) {
                    rowMenuButton(id: "folder-\(folder.id.uuidString)") { folderMenu(folder) }
                }
            }
        case .newNotebook(let folderID):
            rowButton(row, title: folderID.map { "New notebook in \(store.library.folderPath($0))" } ?? "New notebook",
                      detail: nil, icon: .plus, isCurrent: false, isHighlighted: isHighlighted) {
                sheet = .newNotebook(folderID, name: "")
            }
            .accessibilityIdentifier("switcher-new-notebook")
        case .newNamed(let name):
            rowButton(row, title: "New notebook “\(name)”", detail: nil, icon: .plus, isCurrent: false, isHighlighted: isHighlighted) {
                sheet = .newNotebook(folderInView, name: name)
            }
            .accessibilityIdentifier("switcher-new-notebook")
        case .recentlyDeleted(let count):
            rowButton(row, title: BinderIndex.deletedTitle, detail: count == 1 ? "1 notebook" : "\(count) notebooks",
                      icon: .trash, isCurrent: false, isHighlighted: isHighlighted, chevron: true) {
                stepIntoDeleted()
            }
            .accessibilityIdentifier("switcher-recently-deleted")
        case .deleted(let deleted):
            let days = deleted.daysLeft()
            rowButton(row, title: deleted.notebook.name, detail: days == 1 ? "1 day left" : "\(days) days left",
                      icon: .trash, isCurrent: false, isHighlighted: isHighlighted) {
                restore(deleted)
            }
            .accessibilityIdentifier("switcher-deleted-notebook")
            .accessibilityLabel("Restore \(deleted.notebook.name), \(days) days left")
        }
    }

    private func rowButton(
        _ row: BinderIndex.Row,
        title: String,
        detail: String?,
        icon: GraphiteIconName,
        isCurrent: Bool,
        isHighlighted: Bool,
        chevron: Bool = false,
        // A colored folder letters its own name and its notebooks' names in its ink.
        ink: InkNamedColor? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                GraphiteIcon(icon, size: 24, ink: .graphiteSoft, seed: row.id)
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)
                Text(title)
                    .font(Font.graphiteLabel(size: 17))
                    .foregroundStyle(ink.map { Color(uiColor: $0.uiColor) } ?? GraphitePalette.graphite)
                    .lineLimit(1)
                    // Exam PDFs share their start and end ("Midterm_2_…_Exam"); the middle is what's dropped.
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.graphiteSmall)
                        .foregroundStyle(GraphitePalette.graphiteSoft)
                        .lineLimit(1)
                }
                if chevron {
                    GraphiteIcon(.back, size: 18, ink: .graphiteSoft, seed: "chevron-\(row.id)")
                        .scaleEffect(x: -1)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 10)
            // Notebook and section rows carry a "…" menu at the trailing edge.
            .padding(.trailing, hasRowMenu(row) ? 50 : 18)
            .frame(minHeight: 46)
            .background {
                // The keyboard's choice is a faint wash; the open notebook gets the pencil loop.
                if isHighlighted && !isCurrent && GCKeyboard.coalesced != nil {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(GraphitePalette.wash)
                }
            }
            .graphiteCircled(isCurrent, seed: "current-\(row.id)")
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    @ViewBuilder
    private func notebookMenu(_ notebook: Notebook) -> some View {
        if let from = notebook.sharedFrom {
            sharedNotebookMenu(notebook, from: from)
        } else {
            ownNotebookMenu(notebook)
        }
    }

    // Someone else's notebook: it lives in their binder, so it can be left but not filed or deleted here.
    @ViewBuilder
    private func sharedNotebookMenu(_ notebook: Notebook, from: SharedOrigin) -> some View {
        if from.role == .edit {
            Button { sheet = .rename(notebook) } label: { Label("Rename", systemImage: "pencil") }
        }
        Button { sheet = .export(notebook) } label: { Label("Export", systemImage: "square.and.arrow.up") }
        Button(role: .destructive) { notebookToLeave = notebook } label: { Label("Leave", systemImage: "person.crop.circle.badge.minus") }
    }

    @ViewBuilder
    private func ownNotebookMenu(_ notebook: Notebook) -> some View {
        Button { sheet = .rename(notebook) } label: { Label("Rename", systemImage: "pencil") }
        if !notebook.isQuickNote, SyncController.current?.shared != nil, SyncController.current?.account?.session != nil {
            Button { sheet = .share(notebook) } label: { Label("Share…", systemImage: "person.2") }
        }
        Menu {
            Button { move(notebook, to: nil) } label: {
                Label(BinderIndex.looseTitle, systemImage: notebook.folderID == nil ? "checkmark" : "doc")
            }
            ForEach(index.sortedFolders(in: store.library), id: \.folder.id) { folder, path in
                Button { move(notebook, to: folder.id) } label: {
                    Label(path, systemImage: notebook.folderID == folder.id ? "checkmark" : "folder")
                }
            }
        } label: { Label("Move to Section", systemImage: "folder") }
        Button { sheet = .export(notebook) } label: { Label("Export", systemImage: "square.and.arrow.up") }
        Button(role: .destructive) { notebookToDelete = notebook } label: { Label("Delete", systemImage: "trash") }
    }

    // The same choices as the long-press menu, in plain sight: a hidden gesture can't be the only way to rename.
    private func rowMenuButton<Items: View>(id: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            GraphiteIcon(.more, size: 22, ink: .graphiteSoft, seed: "row-more-\(id)")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier("switcher-row-more")
    }

    // Menus draw icons as templates in one tint; an original-rendered image keeps each ink's own color, so the
    // section inks read as colors rather than a list of names.
    private static func inkDot(_ ink: InkNamedColor, chosen: Bool) -> Image {
        let symbol = UIImage(systemName: chosen ? "checkmark.circle.fill" : "circle.fill") ?? UIImage()
        return Image(uiImage: symbol.withTintColor(ink.uiColor, renderingMode: .alwaysOriginal))
    }

    @ViewBuilder
    private func folderMenu(_ folder: NotebookFolder) -> some View {
        Button { sheet = .renameFolder(folder) } label: { Label("Rename", systemImage: "pencil") }
        Menu {
            Button { color(folder, with: nil) } label: {
                Label("No Color", systemImage: folder.inkKey == nil ? "checkmark" : "circle")
            }
            ForEach(NotebookFolder.inkChoices, id: \.key) { ink in
                Button { color(folder, with: ink.key) } label: {
                    Label { Text(ink.title) } icon: { Self.inkDot(ink, chosen: folder.inkKey == ink.key) }
                }
            }
        } label: { Label("Color", systemImage: "paintpalette") }
        Button(role: .destructive) { folderToDelete = folder } label: { Label("Delete Section", systemImage: "trash") }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: SwitcherSheet) -> some View {
        switch sheet {
        case .newNotebook(let folderID, let name):
            NewNotebookSheet(library: store.library, folderInView: folderID, name: name) { id in onSwitch(id) }
                .environmentObject(store)
        case .newFolder:
            NameEntrySheet(title: "New Section", prompt: "Section name, like MTX") { name in
                if let id = await store.createFolder(name: name) { place = .folder(id) }
            }
        case .rename(let notebook):
            NameEntrySheet(title: "Rename Notebook", prompt: "Notebook name", initialValue: notebook.name) { name in
                await store.renameNotebook(id: notebook.id, name: name)
            }
        case .renameFolder(let folder):
            NameEntrySheet(title: "Rename Section", prompt: "Section name", initialValue: folder.name) { name in
                await store.renameFolder(id: folder.id, name: name)
            }
        case .help:
            InkCommandListSheet()
        case .settings:
            // Page-sized, like turning to another page of the binder rather than a small card over it.
            SettingsNotebookView(onAddImagePage: onAddImagePage)
                .presentationSizing(.page)
        case .share(let notebook):
            if let api = SyncController.current?.shared?.api {
                ShareNotebookSheet(notebook: notebook, api: api) { anyone in await store.setNotebookShared(notebook.id, anyone) }
            }
        case .shareFile(let url):
            ShareSheet(items: [url])
        case .export(let notebook):
            NotebookExportSheet(
                notebook: notebook,
                currentPageID: store.lastPageID(for: notebook.id),
                prepare: notebook.id == currentNotebookID ? prepareExport : {}
            )
            .environmentObject(store)
        }
    }

    // MARK: Behaviour

    // Opens on the front, where recent notebooks and every section are one tap away.
    private func appear() {
        place = .front
        highlighted = BinderIndex.choosable(groups).first?.id
        if focusesSearch { searchFocused = true }
        logger.debug("Switcher opened at \(String(describing: place), privacy: .public)")
    }

    private func open(_ notebook: Notebook) {
        if notebook.id == currentNotebookID {
            onClose()
        } else {
            logger.info("Switching to \(notebook.id.uuidString, privacy: .public) from the switcher")
            onSwitch(notebook.id)
        }
    }

    private func step(into folderID: UUID?) {
        logger.debug("Stepping into section \(folderID?.uuidString ?? "loose", privacy: .public)")
        query = ""
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { place = .folder(folderID) }
    }

    private func stepIntoDeleted() {
        logger.debug("Stepping into Recently Deleted (\(store.recentlyDeleted.count) notebooks)")
        query = ""
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) { place = .deleted }
    }

    // Brought back and opened, so it's plain where it went.
    private func restore(_ deleted: DeletedNotebook) {
        logger.info("Restoring \(deleted.notebook.id.uuidString, privacy: .public) from the switcher")
        Task {
            guard let id = await store.restoreDeletedNotebook(deleted) else { return }
            onSwitch(id)
        }
    }

    private func leave(_ notebook: Notebook) {
        guard let from = notebook.sharedFrom else { return }
        logger.info("Leaving shared notebook \(notebook.id.uuidString, privacy: .public) from the switcher")
        Task {
            do {
                try await SyncController.current?.shared?.api.leave(owner: from.owner, notebookID: notebook.id)
                await store.removeSharedNotebook(notebook.id)
            } catch {
                logger.error("Leaving shared notebook \(notebook.id.uuidString, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
                store.presentedError = AppError(title: "Couldn't leave \(notebook.name)", message: error.localizedDescription)
            }
        }
    }

    private func color(_ folder: NotebookFolder, with inkKey: String?) {
        logger.info("Coloring section \(folder.id.uuidString, privacy: .public) \(inkKey ?? "none", privacy: .public) from the switcher")
        Task { await store.setFolderInk(id: folder.id, inkKey: inkKey) }
    }

    private func move(_ notebook: Notebook, to folderID: UUID?) {
        Task { await store.moveNotebook(id: notebook.id, to: folderID) }
    }

    private func toggleShareMenu() {
        guard preparingShare == nil else { return }
        logger.debug("Share menu \(shareMenuOpen ? "closed" : "opened", privacy: .public) for \(currentNotebookID.uuidString, privacy: .public)")
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { shareMenuOpen.toggle() }
    }

    private func closeShareMenu() {
        guard preparingShare == nil else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { shareMenuOpen = false }
    }

    private func shareEtchFile() {
        prepareShare("etch", failure: "Notebook export failed") {
            try await ExportService.notebookFile(notebookID: currentNotebookID, store: store)
        }
    }

    private func exportPDF() {
        guard let notebook = currentNotebook else { return }
        logger.info("Export sheet for \(notebook.id.uuidString, privacy: .public) from the share menu")
        shareMenuOpen = false
        sheet = .export(notebook)
    }

    private func shareWithPeople() {
        guard let notebook = currentNotebook else { return }
        shareMenuOpen = false
        guard isSignedIn else {
            logger.info("Signing in to share \(notebook.id.uuidString, privacy: .public) with people")
            EventLog.shared.record("share.people.signIn", ["notebook": notebook.id.uuidString])
            SyncController.current?.account?.signIn()
            return
        }
        logger.info("Sharing \(notebook.id.uuidString, privacy: .public) with people from the share menu")
        EventLog.shared.record("share.people.open", ["notebook": notebook.id.uuidString])
        sheet = .share(notebook)
    }

    // Saves the open notebook's ink first, so the file matches the page.
    private func prepareShare(_ kind: String, failure title: String, make: @escaping () async throws -> URL) {
        guard preparingShare == nil else { return }
        preparingShare = kind
        let notebookID = currentNotebookID
        logger.info("Preparing \(kind, privacy: .public) of \(notebookID.uuidString, privacy: .public) to share")
        EventLog.shared.record("share.\(kind).start", ["notebook": notebookID.uuidString])
        Task {
            await prepareExport()
            do {
                let url = try await make()
                logger.info("Sharing \(url.lastPathComponent, privacy: .public)")
                EventLog.shared.record("share.\(kind).ready", ["notebook": notebookID.uuidString, "file": url.lastPathComponent])
                preparingShare = nil
                shareMenuOpen = false
                sheet = .shareFile(url)
            } catch {
                logger.error("Preparing \(kind, privacy: .public) of \(notebookID.uuidString, privacy: .public) failed: \(String(reflecting: error), privacy: .public)")
                EventLog.shared.record("error", ["title": title, "message": error.localizedDescription])
                preparingShare = nil
                shareMenuOpen = false
                store.presentedError = AppError(title: title, message: error.localizedDescription)
            }
        }
    }

    private func moveHighlight(by step: Int) {
        let rows = BinderIndex.choosable(groups)
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : rows.count)
        highlighted = rows[(index + step + rows.count) % rows.count].id
    }

    private func chooseHighlighted() {
        guard let row = BinderIndex.choosable(groups).first(where: { $0.id == highlighted }) else { return }
        switch row {
        case .quickNotes(let notebook), .current(let notebook), .notebook(let notebook): open(notebook)
        case .folder(let id, _, _): step(into: id)
        case .newNotebook(let folderID): sheet = .newNotebook(folderID, name: "")
        case .newNamed(let name): sheet = .newNotebook(folderInView, name: name)
        case .recentlyDeleted: stepIntoDeleted()
        case .deleted(let deleted): restore(deleted)
        }
    }

    // Like Arc: the first Escape clears what was typed, then backs out of a section, then closes.
    private func escape() {
        if shareMenuOpen {
            closeShareMenu()
        } else if !query.isEmpty {
            query = ""
        } else if place != .front {
            place = .front
        } else {
            onClose()
        }
    }

    // The section a searched-for or recent notebook lives in, while inside a section, would only repeat the crumb.
    private var folderInView: UUID? {
        if case .folder(let id) = place { return id }
        return nil
    }

    private func detail(for notebook: Notebook) -> String {
        var parts: [String] = []
        if let from = notebook.sharedFrom {
            parts.append("from \(from.ownerEmail?.split(separator: "@").first.map(String.init) ?? "a friend")")
            if from.role == .view { parts.append("view") }
            return parts.joined(separator: " · ")
        }
        if notebook.isShared { parts.append("shared") }
        if place == .front || !query.isEmpty, let folderID = notebook.folderID,
           store.library.folders.contains(where: { $0.id == folderID }) {
            parts.append(store.library.folderPath(folderID))
        }
        if notebook.layoutMode == .canvas {
            parts.append("canvas")
        } else {
            if notebook.sourcePDFFile != nil { parts.append("pdf") }
            parts.append(notebook.pages.count == 1 ? "1 p" : "\(notebook.pages.count) pp")
        }
        return parts.joined(separator: " · ")
    }

    private func hasRowMenu(_ row: BinderIndex.Row) -> Bool {
        switch row {
        case .notebook: true
        case .folder(let id, _, _): id != nil
        case .quickNotes, .current, .newNotebook, .newNamed, .recentlyDeleted, .deleted: false
        }
    }

    private func icon(for notebook: Notebook) -> GraphiteIconName {
        if notebook.layoutMode == .canvas { return .canvas }
        return notebook.sourcePDFFile == nil ? .page : .pdf
    }
}

// Where the footer's share button is, so its menu can open just above it.
private struct ShareButtonBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private enum SwitcherSheet: Identifiable {
    case newNotebook(UUID?, name: String)
    case newFolder
    case rename(Notebook)
    case renameFolder(NotebookFolder)
    case export(Notebook)
    case share(Notebook)
    // A file the share menu made, handed to the system share sheet.
    case shareFile(URL)
    case settings
    case help

    var id: String {
        switch self {
        case .newNotebook(let folderID, let name): "new-\(folderID?.uuidString ?? "loose")-\(name)"
        case .newFolder: "new-folder"
        case .rename(let notebook): "rename-\(notebook.id.uuidString)"
        case .renameFolder(let folder): "rename-folder-\(folder.id.uuidString)"
        case .export(let notebook): "export-\(notebook.id.uuidString)"
        case .share(let notebook): "share-\(notebook.id.uuidString)"
        case .shareFile(let url): "share-file-\(url.path)"
        case .settings: "settings"
        case .help: "help"
        }
    }
}

// The index is a pad sheet taped over the page, torn along its top edge.
private struct SwitcherSheetStyle: ViewModifier {
    func body(content: Content) -> some View {
        GraphiteSheet(seed: "binder-index", tilt: .degrees(-0.3),
                      padding: EdgeInsets(top: 30, leading: 22, bottom: 16, trailing: 22)) {
            content
        }
    }
}
