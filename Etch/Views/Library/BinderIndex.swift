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
        case deleted
    }

    enum Row: Equatable, Identifiable {
        case quickNotes(Notebook)
        // The book being worked in, under Quick Notes, since Recent leaves it out. From Quick Notes it's the last book
        // opened, so a quick aside never loses the place in the textbook.
        case current(Notebook)
        case notebook(Notebook)
        case folder(id: UUID?, title: String, count: Int)
        case newNotebook(folderID: UUID?)
        // A search that found nothing offers to start a notebook with that name.
        case newNamed(String)
        case recentlyDeleted(count: Int)
        case deleted(DeletedNotebook)

        var id: String {
            switch self {
            case .quickNotes(let notebook): "quick-\(notebook.id.uuidString)"
            case .current(let notebook): "current-\(notebook.id.uuidString)"
            case .notebook(let notebook): "notebook-\(notebook.id.uuidString)"
            case .folder(let id, _, _): "folder-\(id?.uuidString ?? "loose")"
            case .newNotebook(let folderID): "new-\(folderID?.uuidString ?? "loose")"
            case .newNamed(let name): "new-named-\(name)"
            case .recentlyDeleted: "recently-deleted"
            case .deleted(let deleted): "deleted-\(deleted.entry)"
            }
        }
    }

    struct Group: Equatable, Identifiable {
        let title: String?
        let rows: [Row]
        var id: String { title ?? "untitled" }
    }

    static let looseTitle = "Loose sheets"
    static let deletedTitle = "Recently deleted"
    static let sharedTitle = "Shared with you"

    static func groups(for library: LibrarySnapshot, current: UUID?, place: Place, query: String, deleted: [DeletedNotebook] = []) -> [Group] {
        groups(for: library, current: current, place: place, query: query, keys: nil, deleted: deleted)
    }

    // `keys`, when given, must have been built from this same library; it spares a search re-reading every name.
    static func groups(for library: LibrarySnapshot, current: UUID?, place: Place, query: String, keys: SearchKeys?,
                       deleted: [DeletedNotebook] = []) -> [Group] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return search(trimmed, in: library, keys: keys ?? SearchKeys(library)) }
        switch place {
        case .front: return front(of: library, current: current, deletedCount: deleted.count)
        case .folder(let folderID): return section(folderID, of: library)
        case .deleted:
            guard !deleted.isEmpty else { return [Group(title: "Nothing deleted in the last 30 days", rows: [])] }
            return [Group(title: "Tap one to put it back", rows: deleted.map { .deleted($0) })]
        }
    }

    static func title(of place: Place, in library: LibrarySnapshot) -> String? {
        switch place {
        case .front: nil
        case .folder(nil): looseTitle
        case .folder(let id?): library.folderPath(id)
        case .deleted: deletedTitle
        }
    }

    // The section a notebook lives in, so the switcher can open where the writer already is.
    static func place(of notebookID: UUID?, in library: LibrarySnapshot) -> Place {
        guard let notebook = library.notebooks.first(where: { $0.id == notebookID }), !notebook.isQuickNote else { return .front }
        return .folder(folderExists(notebook.folderID, in: library) ? notebook.folderID : nil)
    }

    private static func front(of library: LibrarySnapshot, current: UUID?, deletedCount: Int) -> [Group] {
        var groups: [Group] = []
        var pinned: [Row] = []
        if let quickNotes = library.notebooks.first(where: \.isQuickNote) { pinned.append(.quickNotes(quickNotes)) }
        let book = currentBook(in: library, current: current)
        if let book { pinned.append(.current(book)) }
        if !pinned.isEmpty { groups.append(Group(title: nil, rows: pinned)) }
        let recent = shelf(library)
            .filter { $0.lastOpenedAt != nil && $0.id != current && $0.id != book?.id }
            .prefix(recentLimit)
        if !recent.isEmpty {
            groups.append(Group(title: "Recent", rows: recent.map { .notebook($0) }))
        }
        // Someone else's notebooks have no section here; they're all in one place.
        let shared = shelf(library).filter { $0.sharedFrom != nil }
        if !shared.isEmpty {
            groups.append(Group(title: sharedTitle, rows: shared.map { .notebook($0) }))
        }
        var sections: [Row] = library.folders
            .filter { $0.parentID == nil || !folderExists($0.parentID, in: library) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { .folder(id: $0.id, title: $0.name, count: count(in: $0.id, of: library)) }
        let loose = looseNotebooks(library).count
        if loose > 0 { sections.append(.folder(id: nil, title: looseTitle, count: loose)) }
        if deletedCount > 0 { sections.append(.recentlyDeleted(count: deletedCount)) }
        sections.append(.newNotebook(folderID: nil))
        groups.append(Group(title: "Sections", rows: sections))
        return groups
    }

    static func currentBook(in library: LibrarySnapshot, current: UUID?) -> Notebook? {
        guard let open = library.notebooks.first(where: { $0.id == current }) else { return nil }
        guard open.isQuickNote else { return open }
        return shelf(library).first { $0.lastOpenedAt != nil }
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
        let notebooks: [Row] = shelf(library).filter { $0.folderID == folderID && $0.sharedFrom == nil }.map { .notebook($0) }
        return [Group(title: "In this section", rows: subfolders + notebooks + [.newNotebook(folderID: folderID)])]
    }

    // Forgiving, like a command bar: letters in order anywhere in "section name" match ("qb" finds Question Bank,
    // "mtx ortho" finds the MTX lecture). Best matches first, recent ones ahead of old on a tie, at most
    // `searchLimit` rows so one letter never lists most of the library.
    private static func search(_ query: String, in library: LibrarySnapshot, keys: SearchKeys) -> [Group] {
        guard let needle = Needle(query) else { return [Group(title: "Nothing called “\(query)” yet", rows: [.newNamed(query)])] }
        let notebooks: [(score: Int, row: Row, recency: Notebook)] = zip(library.notebooks, keys.notebooks).compactMap { notebook, key in
            guard let score = matchScore(needle, key) else { return nil }
            return (score, notebook.isQuickNote ? .quickNotes(notebook) : .notebook(notebook), notebook)
        }
        let rankedNotebooks = notebooks.sorted { lhs, rhs in
            lhs.score != rhs.score ? lhs.score > rhs.score : NotebookSwitcherGrouping.isMoreRecent(lhs.recency, rhs.recency)
        }.map(\.row)
        var matchedFolders: [(folder: NotebookFolder, score: Int)] = []
        for (folder, key) in zip(library.folders, keys.folders) {
            if let score = matchScore(needle, key) { matchedFolders.append((folder, score)) }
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
        guard let needle = Needle(query) else { return nil }
        return matchScore(needle, SearchKey(name: name, section: section))
    }

    // What's typed, simplified once per query rather than once per notebook.
    struct Needle {
        let text: String
        // Words typed with spaces ("mtx ortho"), each simplified.
        let parts: [String]

        init?(_ query: String) {
            text = BinderIndex.simplified(query)
            guard !text.isEmpty else { return nil }
            parts = query.lowercased().split(separator: " ").map { BinderIndex.simplified(String($0)) }.filter { !$0.isEmpty }
        }
    }

    // A name as search reads it, worked out once per library rather than on every keystroke.
    struct SearchKey {
        let title: String
        let initials: String
        let haystack: String

        init(name: String, section: String?) {
            title = BinderIndex.simplified(name)
            initials = String(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap(\.first)).lowercased()
            haystack = (section.map { BinderIndex.simplified($0) + " " } ?? "") + title
        }
    }

    // One key per notebook and per folder, in the library's order.
    struct SearchKeys {
        let notebooks: [SearchKey]
        let folders: [SearchKey]

        init(_ library: LibrarySnapshot) {
            let folderIDs = Set(library.folders.map(\.id))
            notebooks = library.notebooks.map { notebook in
                let section = notebook.folderID.flatMap { folderIDs.contains($0) ? library.folderPath($0) : nil }
                return SearchKey(name: notebook.name, section: section)
            }
            folders = library.folders.map { SearchKey(name: $0.name, section: nil) }
        }
    }

    private static func matchScore(_ needle: Needle, _ key: SearchKey) -> Int? {
        if key.title.hasPrefix(needle.text) { return 400 }
        if key.title.contains(needle.text) { return 300 }
        if key.initials.hasPrefix(needle.text) { return 250 }
        if key.haystack.contains(needle.text) { return 200 }
        // Letters in order; words typed with spaces ("mtx ortho") match their parts in order too.
        guard needle.parts.allSatisfy({ isSubsequence($0, of: key.haystack) }), isSubsequence(needle.parts.joined(), of: key.haystack) else {
            return nil
        }
        return 100
    }

    fileprivate static func simplified(_ text: String) -> String {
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
        shelf(library).filter { $0.sharedFrom == nil && !folderExists($0.folderID, in: library) }
    }

    private static func folderExists(_ id: UUID?, in library: LibrarySnapshot) -> Bool {
        guard let id else { return false }
        return library.folders.contains { $0.id == id }
    }

    private static func count(in folderID: UUID, of library: LibrarySnapshot) -> Int {
        library.notebooks.filter { !$0.isQuickNote && $0.sharedFrom == nil && $0.folderID == folderID }.count
    }

    // Rows that can be chosen with the arrow keys, in reading order.
    static func choosable(_ groups: [Group]) -> [Row] {
        groups.flatMap(\.rows)
    }
}

// The switcher's body asks for its groups several times per render (the list, the highlight, the arrow keys) and
// re-renders on every keystroke and highlight move; this keeps one answer until the library or what's asked changes.
@MainActor
final class BinderIndexCache {
    private struct Request: Equatable {
        let current: UUID?
        let place: BinderIndex.Place
        let query: String
        let deleted: [DeletedNotebook]
    }

    private var library: LibrarySnapshot?
    private var keys: BinderIndex.SearchKeys?
    private var request: Request?
    private var groups: [BinderIndex.Group] = []
    private var sortedFolders: [(folder: NotebookFolder, path: String)]?
    // How many times the groups were worked out rather than reused; read by tests.
    private(set) var computeCount = 0

    func groups(for library: LibrarySnapshot, current: UUID?, place: BinderIndex.Place, query: String,
                deleted: [DeletedNotebook] = []) -> [BinderIndex.Group] {
        let request = Request(current: current, place: place, query: query, deleted: deleted)
        refresh(library)
        if request == self.request { return groups }
        if keys == nil, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { keys = BinderIndex.SearchKeys(library) }
        groups = BinderIndex.groups(for: library, current: current, place: place, query: query, keys: keys, deleted: deleted)
        self.request = request
        computeCount += 1
        return groups
    }

    // Every folder with its full path, sorted by path, for the "Move to Section" menu each notebook row carries.
    func sortedFolders(in library: LibrarySnapshot) -> [(folder: NotebookFolder, path: String)] {
        refresh(library)
        if let sortedFolders { return sortedFolders }
        let sorted = library.folders.map { (folder: $0, path: library.folderPath($0.id)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        sortedFolders = sorted
        return sorted
    }

    // Snapshots that still share storage compare in constant time, so an unchanged library costs almost nothing here.
    private func refresh(_ library: LibrarySnapshot) {
        guard library != self.library else { return }
        self.library = library
        keys = nil
        request = nil
        sortedFolders = nil
    }
}

enum NotebookSwitcherGrouping {
    static func isMoreRecent(_ lhs: Notebook, _ rhs: Notebook) -> Bool {
        let left = lhs.lastOpenedAt ?? lhs.updatedAt
        let right = rhs.lastOpenedAt ?? rhs.updatedAt
        return left == right ? lhs.id.uuidString < rhs.id.uuidString : left > right
    }
}
