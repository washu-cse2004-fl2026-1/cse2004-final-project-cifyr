import OSLog
import SwiftUI

// Arc-style sidebar that slides over the page: every notebook one tap away, most recent first, without leaving the page.
struct NotebookSwitcherView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SwitcherFolderMemory.storageKey) private var folderMemoryRaw = ""
    let currentNotebookID: UUID
    let onSwitch: (UUID) -> Void
    let onLibrary: () -> Void
    let onClose: () -> Void
    // Saves the open notebook's pending ink before an export reads it from disk.
    let prepareExport: () async -> Void
    @State private var sheet: SwitcherSheet?

    var body: some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.sm) {
            HStack(spacing: 2) {
                Text("Notebooks")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                // Flat inside the panel: only top-level surfaces float. Icons keep the header one line at any width.
                headerButton("plus", label: "New notebook") { sheet = .newNotebook }
                    .accessibilityIdentifier("switcher-new-notebook")
                if let current = store.library.notebooks.first(where: { $0.id == currentNotebookID }) {
                    headerButton("square.and.arrow.up", label: "Export \(current.name)") { sheet = .export(current) }
                        .accessibilityIdentifier("switcher-export-current")
                }
                // Words, not a grid glyph: it's the one way out of the notebook.
                Button(action: onLibrary) {
                    Text("Library")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(EtchTheme.panel, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Open the library")
                .accessibilityIdentifier("switcher-library")
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    // One flat ForEach with per-section ids: a notebook shown in Recent and in its folder
                    // must not share an identity, or the lazy stack leaves one copy blank.
                    ForEach(items) { item in
                        switch item {
                        case .header(let section, let expanded):
                            if section.kind == .recent {
                                Text(section.title)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(EtchTheme.muted)
                                    .padding(.horizontal, 12)
                                    .padding(.top, 4)
                                    .accessibilityAddTraits(.isHeader)
                            } else {
                                folderHeader(for: section, expanded: expanded)
                            }
                        case .notebook(_, let notebook):
                            notebookButton(for: notebook)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(EtchTheme.Space.md)
        .frame(width: 320)
        .frame(maxHeight: .infinity, alignment: .top)
        .etchFloatingCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notebook-switcher")
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newNotebook:
                NewNotebookSheet(library: store.library, folderInView: currentFolderID) { id in onSwitch(id) }
                    .environmentObject(store)
            case .export(let notebook):
                NotebookExportSheet(
                    notebook: notebook,
                    currentPageID: store.lastPageID(for: notebook.id),
                    prepare: notebook.id == currentNotebookID ? prepareExport : {}
                )
                .environmentObject(store)
            }
        }
    }

    // The sidebar has no folder of its own in view; the open notebook's folder is where the writer is.
    private var currentFolderID: UUID? {
        store.library.notebooks.first { $0.id == currentNotebookID }?.folderID
    }

    private func headerButton(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(EtchTheme.ink)
                .frame(width: 36, height: 36)
                .background(EtchTheme.panel, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .hoverEffect(.highlight)
    }

    private var items: [SwitcherItem] {
        let memory = SwitcherFolderMemory(encoded: folderMemoryRaw)
        let sections = NotebookSwitcherGrouping.sections(for: store.library, current: currentNotebookID)
        let shown = NotebookSwitcherGrouping.withoutRepeats(sections) { memory.isExpanded($0, currentNotebookID: currentNotebookID) }
        return shown.flatMap { section -> [SwitcherItem] in
            let expanded = memory.isExpanded(section, currentNotebookID: currentNotebookID)
            let header: [SwitcherItem] = section.kind == .all ? [] : [.header(section, expanded: expanded)]
            return header + (expanded ? section.notebooks.map { .notebook(sectionID: section.id, $0) } : [])
        }
    }

    private func notebookButton(for notebook: Notebook) -> some View {
        Button {
            if notebook.id == currentNotebookID { onClose() } else { onSwitch(notebook.id) }
        } label: {
            row(for: notebook)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { sheet = .export(notebook) } label: { Label("Export", systemImage: "square.and.arrow.up") }
        }
        .accessibilityIdentifier("switcher-notebook")
        .accessibilityAction(named: "Export") { sheet = .export(notebook) }
        .accessibilityLabel(notebook.name)
        .accessibilityAddTraits(notebook.id == currentNotebookID ? .isSelected : [])
    }

    private func folderHeader(for section: SwitcherSection, expanded: Bool) -> some View {
        Button {
            var memory = SwitcherFolderMemory(encoded: folderMemoryRaw)
            memory.set(!expanded, for: section.id)
            withAnimation(reduceMotion || InkMotion.isStill ? nil : .snappy(duration: 0.22)) {
                folderMemoryRaw = memory.encoded
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(EtchTheme.muted)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(section.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(1)
                    // Nested paths keep both ends readable: "School / … / Biology".
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Text("\(section.notebooks.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(EtchTheme.muted)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.accessibilityLabel)
        .accessibilityValue(expanded ? "expanded" : "collapsed")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("switcher-folder")
    }

    private func row(for notebook: Notebook) -> some View {
        let isCurrent = notebook.id == currentNotebookID
        return HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let preview = store.notebookPreviews[notebook.id] {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFill()
                } else {
                    EtchTheme.canvas
                }
                EtchTheme.coverColor(notebook.cover)
                    .frame(width: 4)
            }
            .frame(width: 40, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(EtchTheme.line) }

            VStack(alignment: .leading, spacing: 2) {
                Text(notebook.name)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(1)
                Text(notebook.pages.count == 1 ? "1 page" : "\(notebook.pages.count) pages")
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(
            isCurrent ? EtchTheme.accentSoft : Color.clear,
            in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}

// One group in the switcher. Notebooks inside are most recent first.
struct SwitcherSection: Identifiable, Equatable {
    enum Kind: Equatable {
        // A library without folders: the plain list, no headers.
        case all
        case recent
        case folder(UUID)
        case unfiled
    }

    let kind: Kind
    let title: String
    let notebooks: [Notebook]

    var id: String {
        switch kind {
        case .all: "all"
        case .recent: "recent"
        case .folder(let id): id.uuidString
        case .unfiled: "unfiled"
        }
    }

    var isCollapsible: Bool {
        switch kind {
        case .all, .recent: false
        case .folder, .unfiled: true
        }
    }

    var accessibilityLabel: String {
        let count = notebooks.count == 1 ? "1 notebook" : "\(notebooks.count) notebooks"
        switch kind {
        case .folder: return "Folder \(title), \(count)"
        case .all, .recent, .unfiled: return "\(title), \(count)"
        }
    }
}

private enum SwitcherSheet: Identifiable {
    case newNotebook
    case export(Notebook)

    var id: String {
        switch self {
        case .newNotebook: "new-notebook"
        case .export(let notebook): "export-\(notebook.id.uuidString)"
        }
    }
}

private enum SwitcherItem: Identifiable {
    case header(SwitcherSection, expanded: Bool)
    case notebook(sectionID: String, Notebook)

    var id: String {
        switch self {
        case .header(let section, _): "header-\(section.id)"
        case .notebook(let sectionID, let notebook): "\(sectionID)-\(notebook.id.uuidString)"
        }
    }
}

enum NotebookSwitcherGrouping {
    static let recentLimit = 3

    // Recent, then each folder that holds notebooks (by full path, so nested folders sit under their parent),
    // then notebooks without a folder. A notebook in Recent also stays in its folder. The open notebook is left
    // out of Recent: it's already in front of the writer, so Recent holds the ones to go back to.
    static func sections(for library: LibrarySnapshot, recentLimit: Int = recentLimit, current: UUID? = nil) -> [SwitcherSection] {
        let byRecency = library.notebooks.sorted(by: isMoreRecent)
        let folderIDs = Set(library.folders.map(\.id))
        var filed: [UUID: [Notebook]] = [:]
        var unfiled: [Notebook] = []
        for notebook in byRecency {
            // A notebook whose folder is gone shows as unfiled rather than vanishing.
            if let folderID = notebook.folderID, folderIDs.contains(folderID) {
                filed[folderID, default: []].append(notebook)
            } else {
                unfiled.append(notebook)
            }
        }
        guard !filed.isEmpty else {
            return byRecency.isEmpty ? [] : [SwitcherSection(kind: .all, title: "", notebooks: byRecency)]
        }

        var sections: [SwitcherSection] = []
        let recent = byRecency.filter { $0.lastOpenedAt != nil && $0.id != current }.prefix(recentLimit)
        if !recent.isEmpty {
            sections.append(SwitcherSection(kind: .recent, title: "Recent", notebooks: Array(recent)))
        }
        let folders = filed.keys
            .map { (id: $0, path: library.folderPath($0)) }
            .sorted { lhs, rhs in
                let order = lhs.path.localizedStandardCompare(rhs.path)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            }
        for folder in folders {
            sections.append(SwitcherSection(kind: .folder(folder.id), title: folder.path, notebooks: filed[folder.id] ?? []))
        }
        if !unfiled.isEmpty {
            sections.append(SwitcherSection(kind: .unfiled, title: "Not in a folder", notebooks: unfiled))
        }
        return sections
    }

    // Recent is for notebooks that are out of sight. One already listed in an open folder below it would only
    // show twice, so it's left out, and Recent goes away when nothing is left in it.
    static func withoutRepeats(_ sections: [SwitcherSection], isExpanded: (SwitcherSection) -> Bool) -> [SwitcherSection] {
        let visible = Set(sections.filter { $0.kind != .recent && isExpanded($0) }.flatMap { $0.notebooks.map(\.id) })
        return sections.compactMap { section in
            guard section.kind == .recent else { return section }
            let remaining = section.notebooks.filter { !visible.contains($0.id) }
            return remaining.isEmpty ? nil : SwitcherSection(kind: .recent, title: section.title, notebooks: remaining)
        }
    }

    static func isMoreRecent(_ lhs: Notebook, _ rhs: Notebook) -> Bool {
        let left = lhs.lastOpenedAt ?? lhs.updatedAt
        let right = rhs.lastOpenedAt ?? rhs.updatedAt
        return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
    }
}

// Which switcher folders the writer opened or closed on this device. A folder never touched follows the default:
// open only when it holds the current notebook.
struct SwitcherFolderMemory: Equatable {
    static let storageKey = "Etch.SwitcherFolderExpansion"
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "notebook-switcher")

    private(set) var choices: [String: Bool]

    init(choices: [String: Bool] = [:]) {
        self.choices = choices
    }

    init(encoded: String) {
        guard !encoded.isEmpty else {
            choices = [:]
            return
        }
        do {
            choices = try JSONDecoder().decode([String: Bool].self, from: Data(encoded.utf8))
        } catch {
            // A damaged value only costs the remembered folders; fall back to the defaults.
            Self.logger.error("Could not read switcher folder state \(encoded, privacy: .public): \(String(reflecting: error), privacy: .public)")
            choices = [:]
        }
    }

    var encoded: String {
        do {
            return String(decoding: try JSONEncoder().encode(choices), as: UTF8.self)
        } catch {
            Self.logger.error("Could not save switcher folder state for \(choices.count) folders: \(String(reflecting: error), privacy: .public)")
            return ""
        }
    }

    func isExpanded(_ section: SwitcherSection, currentNotebookID: UUID) -> Bool {
        guard section.isCollapsible else { return true }
        return choices[section.id] ?? section.notebooks.contains { $0.id == currentNotebookID }
    }

    mutating func set(_ expanded: Bool, for sectionID: String) {
        choices[sectionID] = expanded
    }
}
