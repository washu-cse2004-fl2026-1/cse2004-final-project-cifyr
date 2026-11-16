import Foundation

// What the switcher lists. Like a binder's index, it shows one place at a time (the front, one section, or a search)
// and never every notebook at once.
enum BinderIndex {
    static let recentLimit = 3
    static let searchLimit = 6

    // Where in the binder the switcher is looking. A nil folder is the loose sheets: notebooks in no folder.
    enum Place: Equatable, Hashable {
        case front
        case folder(UUID?)
    }

    enum Row: Equatable, Identifiable {
        case quickNotes(Notebook)
        case notebook(Notebook)
        case folder(id: UUID?, title: String, count: Int)
        case newNotebook(folderID: UUID?)
        // A search that found nothing offers to start a notebook with that name.
        case newNamed(String)

        var id: String {
            switch self {
            case .quickNotes(let notebook): "quick-\(notebook.id.uuidString)"
            case .notebook(let notebook): "notebook-\(notebook.id.uuidString)"
            case .folder(let id, _, _): "folder-\(id?.uuidString ?? "loose")"
            case .newNotebook(let folderID): "new-\(folderID?.uuidString ?? "loose")"
            case .newNamed(let name): "new-named-\(name)"
            }
        }
    }

    struct Group: Equatable, Identifiable {
        let title: String?
        let rows: [Row]
        var id: String { title ?? "untitled" }
    }

    static let looseTitle = "Loose sheets"

    static func groups(for library: LibrarySnapshot, current: UUID?, place: Place, query: String) -> [Group] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return search(trimmed, in: library) }
        switch place {
        case .front: return front(of: library, current: current)
        case .folder(let folderID): return section(folderID, of: library)
        }
    }

    static func title(of place: Place, in library: LibrarySnapshot) -> String? {
        switch place {
        case .front: nil
        case .folder(nil): looseTitle
        case .folder(let id?): library.folderPath(id)
        }
    }

    // The section a notebook lives in, so the switcher can open where the writer already is.
    static func place(of notebookID: UUID?, in library: LibrarySnapshot) -> Place {
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }), !notebook.isQuickNote else { return .front }
        return .folder(folderExists(notebook.folderID, in: library) ? notebook.folderID : nil)
    }

    private static func front(of library: LibrarySnapshot, current: UUID?) -> [Group] {
        var groups: [Group] = []
        if let quickNotes = library.notebooks.first(where: \.isQuickNote) {
            groups.append(Group(title: nil, rows: [.quickNotes(quickNotes)]))
        }
        let recent = shelf(library)
            .filter { $0.lastOpenedAt != nil && $0.id != current }
            .prefix(recentLimit)
        if !recent.isEmpty {
            groups.append(Group(title: "Recent", rows: recent.map { .notebook($0) }))
        }
        var sections: [Row] = library.folders
            .filter { $0.parentID == nil || !folderExists($0.parentID, in: library) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .folder(id: $0.id, title: $0.name, count: count(in: $0.id, of: library)) }
        let loose = looseNotebooks(library).count
        if loose > 0 { sections.append(.folder(id: nil, title: looseTitle, count: loose)) }
        sections.append(.newNotebook(folderID: nil))
        groups.append(Group(title: "Sections", rows: sections))
        return groups
    }

    // Quick Notes stays pinned above the section, so getting back is never more than one row away.
    private static func section(_ folderID: UUID?, of library: LibrarySnapshot) -> [Group] {
        let pinned = library.notebooks.first(where: \.isQuickNote).map { [Group(title: nil, rows: [.quickNotes($0)])] } ?? []
        guard let folderID else {
            return pinned + [Group(title: "In this section", rows: looseNotebooks(library).map { .notebook($0) } + [.newNotebook(folderID: nil)])]
        }
        let subfolders: [Row] = library.folders
            .filter { $0.parentID == folderID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .folder(id: $0.id, title: $0.name, count: count(in: $0.id, of: library)) }
        let notebooks: [Row] = shelf(library).filter { $0.folderID == folderID }.map { .notebook($0) }
        return pinned + [Group(title: "In this section", rows: subfolders + notebooks + [.newNotebook(folderID: folderID)])]
    }

    // Names first, then folders, at most `searchLimit` rows so one letter never lists most of the library.
    private static func search(_ query: String, in library: LibrarySnapshot) -> [Group] {
        let notebooks: [Row] = library.notebooks
            .filter { $0.name.localizedStandardContains(query) }
            .sorted(by: NotebookSwitcherGrouping.isMoreRecent)
            .map { $0.isQuickNote ? .quickNotes($0) : .notebook($0) }
        let folders: [Row] = library.folders
            .filter { $0.name.localizedStandardContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .folder(id: $0.id, title: library.folderPath($0.id), count: count(in: $0.id, of: library)) }
        let rows = Array((notebooks + folders).prefix(searchLimit))
        guard !rows.isEmpty else { return [Group(title: "Nothing called “\(query)” yet", rows: [.newNamed(query)])] }
        return [Group(title: "Found", rows: rows)]
    }

    // Every notebook but Quick Notes, most recent first.
    private static func shelf(_ library: LibrarySnapshot) -> [Notebook] {
        library.notebooks.filter { !$0.isQuickNote }.sorted(by: NotebookSwitcherGrouping.isMoreRecent)
    }

    // A notebook whose folder is gone counts as loose rather than vanishing.
    private static func looseNotebooks(_ library: LibrarySnapshot) -> [Notebook] {
        shelf(library).filter { !folderExists($0.folderID, in: library) }
    }

    private static func folderExists(_ id: UUID?, in library: LibrarySnapshot) -> Bool {
        guard let id else { return false }
        return library.folders.contains { $0.id == id }
    }

    private static func count(in folderID: UUID, of library: LibrarySnapshot) -> Int {
        library.notebooks.filter { !$0.isQuickNote && $0.folderID == folderID }.count
    }

    // Rows that can be chosen with the arrow keys, in reading order.
    static func choosable(_ groups: [Group]) -> [Row] {
        groups.flatMap(\.rows)
    }
}

enum NotebookSwitcherGrouping {
    static func isMoreRecent(_ lhs: Notebook, _ rhs: Notebook) -> Bool {
        let left = lhs.lastOpenedAt ?? lhs.updatedAt
        let right = rhs.lastOpenedAt ?? rhs.updatedAt
        return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
    }
}
