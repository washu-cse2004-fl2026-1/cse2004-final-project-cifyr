import Foundation

// What the switcher lists. Like a binder's index, it shows one place at a time (the front, one section, or a search)
// and never every notebook at once.
enum BinderIndex {
    static let recentLimit = 5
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

    // Only the section's own notebooks: Quick Notes is always a tap away on the dog-ear.
    private static func section(_ folderID: UUID?, of library: LibrarySnapshot) -> [Group] {
        guard let folderID else {
            return [Group(title: "In this section", rows: looseNotebooks(library).map { .notebook($0) } + [.newNotebook(folderID: nil)])]
        }
        let subfolders: [Row] = library.folders
            .filter { $0.parentID == folderID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .folder(id: $0.id, title: $0.name, count: count(in: $0.id, of: library)) }
        let notebooks: [Row] = shelf(library).filter { $0.folderID == folderID }.map { .notebook($0) }
        return [Group(title: "In this section", rows: subfolders + notebooks + [.newNotebook(folderID: folderID)])]
    }

    // Forgiving, like a command bar: letters in order anywhere in "section name" match ("qb" finds Question Bank,
    // "mtx ortho" finds the MTX lecture). Best matches first, recent ones ahead of old on a tie, at most
    // `searchLimit` rows so one letter never lists most of the library.
    private static func search(_ query: String, in library: LibrarySnapshot) -> [Group] {
        let notebooks: [(score: Int, row: Row, recency: Notebook)] = library.notebooks.compactMap { notebook in
            let section = notebook.folderID.flatMap { id in library.folders.contains { $0.id == id } ? library.folderPath(id) : nil }
            guard let score = matchScore(query, name: notebook.name, section: section) else { return nil }
            return (score, notebook.isQuickNote ? .quickNotes(notebook) : .notebook(notebook), notebook)
        }
        let rankedNotebooks = notebooks.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : NotebookSwitcherGrouping.isMoreRecent(lhs.recency, rhs.recency)
        }.map(\.row)
        var matchedFolders: [(folder: NotebookFolder, score: Int)] = []
        for folder in library.folders {
            if let score = matchScore(query, name: folder.name, section: nil) { matchedFolders.append((folder, score)) }
        }
        matchedFolders.sort { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : lhs.folder.name.localizedStandardCompare(rhs.folder.name) == .orderedAscending
        }
        let folders: [Row] = matchedFolders.map { match in
            Row.folder(id: match.folder.id, title: library.folderPath(match.folder.id), count: count(in: match.folder.id, of: library))
        }
        let rows = Array((rankedNotebooks + folders).prefix(searchLimit))
        guard !rows.isEmpty else { return [Group(title: "Nothing called “\(query)” yet", rows: [.newNamed(query)])] }
        return [Group(title: "Found", rows: rows)]
    }

    // Higher is better; nil when the letters don't all appear in order.
    static func matchScore(_ query: String, name: String, section: String?) -> Int? {
        let needle = simplified(query)
        guard !needle.isEmpty else { return nil }
        let title = simplified(name)
        if title.hasPrefix(needle) { return 400 }
        if title.contains(needle) { return 300 }
        let initials = String(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap(\.first)).lowercased()
        if initials.hasPrefix(needle) { return 250 }
        let haystack = (section.map { simplified($0) + " " } ?? "") + title
        if haystack.contains(needle) { return 200 }
        // Letters in order; words typed with spaces ("mtx ortho") match their parts in order too.
        let parts = query.lowercased().split(separator: " ").map { simplified(String($0)) }.filter { !$0.isEmpty }
        guard parts.allSatisfy({ isSubsequence($0, of: haystack) }), isSubsequence(parts.joined(), of: haystack) else { return nil }
        return 100
    }

    private static func simplified(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber || $0 == " " }
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var remaining = needle.filter { $0 != " " }[...]
        for character in haystack where character == remaining.first {
            remaining = remaining.dropFirst()
            if remaining.isEmpty { return true }
        }
        return remaining.isEmpty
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
