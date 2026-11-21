import Foundation

// Content hashes of one page's ink. Nil base: never synced; nil local or remote: no file on that side, which is
// "missing", never "deleted" (ink files are never removed by sync).
struct DrawingHashes: Equatable, Sendable {
    var base: String?
    var local: String?
    var remote: String?
}

enum DrawingAction: Equatable, Sendable {
    case none
    case push
    case pull
    // Both sides changed: local ink stays on the page, remote ink goes to a new "conflicted copy" page beside it.
    case conflict
    // Both sides changed a shared page: the two are merged stroke by stroke (InkMerge) and written to both.
    case merge
}

struct NotebookMerge: Sendable {
    var notebook: Notebook
    var deletedIDs: [UUID: Date]
    var drawingActions: [UUID: DrawingAction]
    // Original page id to the new page that holds the remote side of its ink.
    var conflictCopies: [UUID: UUID]
    var conflicts: [String]
    // Pages this iPad had that the merge removes because they were deleted elsewhere and unchanged here.
    var removedLocally: [UUID]
}

enum SyncMerge {
    static let conflictSuffix = " (conflicted copy)"

    // Three-way pick for one field. Both changed: local wins and the conflict is named for the log.
    static func pick<T: Equatable>(_ field: String, base: T?, local: T, remote: T, conflicts: inout [String]) -> T {
        if local == remote { return local }
        if let base, base == local { return remote }
        if let base, base == remote { return local }
        conflicts.append("\(field): kept \(String(describing: local)) over \(String(describing: remote))")
        return local
    }

    static func drawingAction(_ hashes: DrawingHashes) -> DrawingAction {
        if hashes.local == hashes.remote { return .none }
        guard let local = hashes.local else { return .pull }
        guard let remote = hashes.remote else { return .push }
        if hashes.base == local { return .pull }
        if hashes.base == remote { return .push }
        return .conflict
    }

    // What "changed since the last sync" compares: save stamps, page numbering and when it was last opened here move
    // on every visit and say nothing about the content.
    static func comparable(_ notebook: Notebook) -> Notebook {
        var copy = notebook
        copy.lastOpenedAt = nil
        copy.sharedFrom = nil
        copy.updatedAt = .distantPast
        copy.pages = notebook.pages.sorted { $0.order < $1.order }.map(comparable)
        return copy
    }

    static func comparable(_ page: NotePage) -> NotePage {
        var copy = page
        copy.order = 0
        copy.updatedAt = .distantPast
        copy.title = numberedTitle(page.title, index: 0)
        return copy
    }

    // Exactly what's written to the cloud: equal values need no write.
    static func uploadable(_ notebook: Notebook) -> Notebook {
        var copy = notebook
        copy.lastOpenedAt = nil
        copy.sharedFrom = nil
        return copy
    }

    // MARK: Notebooks

    static func mergeNotebook(
        base: RemoteNotebookDocument?,
        local: Notebook?,
        remote: RemoteNotebookDocument?,
        drawings: [UUID: DrawingHashes],
        now: Date = .now,
        mergesInk: Bool = false
    ) -> NotebookMerge {
        let mergesInk = mergesInk || local?.isShared == true || local?.sharedFrom != nil || remote?.notebook.isShared == true
        switch (local, remote) {
        case (nil, nil):
            preconditionFailure("mergeNotebook needs a local or a remote notebook")
        case (nil, let remote?):
            var notebook = remote.notebook
            notebook.lastOpenedAt = nil
            return finish(notebook, deletedIDs: remote.deletedIDs, drawings: drawings, remotePages: remote.notebook.pages, conflicts: [], removed: [], now: now, mergesInk: mergesInk)
        case (let local?, nil):
            return finish(local, deletedIDs: base?.deletedIDs ?? [:], drawings: drawings, remotePages: [], conflicts: [], removed: [], now: now, mergesInk: mergesInk)
        case (let local?, let remote?):
            return mergeBoth(base: base, local: local, remote: remote, drawings: drawings, now: now, mergesInk: mergesInk)
        }
    }

    // A write the server set aside because another device wrote over it. Its changes since the base go into the
    // current write; where both changed a field, the current one stays. Nothing is removed for being absent from it,
    // since it may predate pages added since: deletions come only from its recorded deletes.
    static func foldSetAside(_ version: RemoteNotebookDocument, into current: RemoteNotebookDocument, base: RemoteNotebookDocument?) -> (document: RemoteNotebookDocument, conflicts: [String]) {
        let old = base?.notebook
        let theirs = version.notebook
        var conflicts: [String] = []
        var document = current
        document.deletedIDs.merge(version.deletedIDs) { max($0, $1) }
        var notebook = current.notebook
        notebook.name = pick("name", base: old.map(\.name), local: notebook.name, remote: theirs.name, conflicts: &conflicts)
        notebook.folderID = pick("folder", base: old.map(\.folderID), local: notebook.folderID, remote: theirs.folderID, conflicts: &conflicts)
        notebook.layoutMode = pick("layout", base: old.map(\.layoutMode), local: notebook.layoutMode, remote: theirs.layoutMode, conflicts: &conflicts)
        notebook.updatedAt = max(notebook.updatedAt, theirs.updatedAt)
        let tombstones = Set(document.deletedIDs.keys)
        var newlyDeleted: Set<UUID> = []
        var resurrected: Set<UUID> = []
        let pages = mergeKeyed(
            base: old.map { sortedPages($0) },
            local: sortedPages(notebook),
            remote: sortedPages(theirs),
            tombstones: tombstones,
            localUnchanged: { _ in false },
            remoteUnchanged: { _ in false },
            mergeBoth: { before, mine, other in
                mergePage(base: before, local: mine, remote: other, tombstones: tombstones,
                          newlyDeleted: &newlyDeleted, resurrected: &resurrected, conflicts: &conflicts)
            }
        )
        notebook.pages = numbered(pages.items)
        document.notebook = notebook
        return (document, conflicts.map { "set-aside write: \($0)" })
    }

    private static func mergeBoth(
        base: RemoteNotebookDocument?,
        local: Notebook,
        remote document: RemoteNotebookDocument,
        drawings: [UUID: DrawingHashes],
        now: Date,
        mergesInk: Bool
    ) -> NotebookMerge {
        let remote = document.notebook
        let old = base?.notebook
        var conflicts: [String] = []
        var merged = local
        merged.name = pick("name", base: old.map(\.name), local: local.name, remote: remote.name, conflicts: &conflicts)
        merged.folderID = pick("folder", base: old.map(\.folderID), local: local.folderID, remote: remote.folderID, conflicts: &conflicts)
        merged.kind = pick("kind", base: old.map(\.kind), local: local.kind, remote: remote.kind, conflicts: &conflicts)
        merged.layoutMode = pick("layout", base: old.map(\.layoutMode), local: local.layoutMode, remote: remote.layoutMode, conflicts: &conflicts)
        merged.sourcePDFFile = pick("source PDF", base: old.map(\.sourcePDFFile), local: local.sourcePDFFile, remote: remote.sourcePDFFile, conflicts: &conflicts)
        merged.isQuickNote = pick("quick note", base: old.map(\.isQuickNote), local: local.isQuickNote, remote: remote.isQuickNote, conflicts: &conflicts)
        merged.isShared = pick("shared", base: old.map(\.isShared), local: local.isShared, remote: remote.isShared, conflicts: &conflicts)
        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        merged.lastOpenedAt = local.lastOpenedAt

        let tombstones = Set(document.deletedIDs.keys)
        let basePages = Dictionary((old?.pages ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let localPages = Dictionary(local.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remotePages = Dictionary(remote.pages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var newlyDeleted: Set<UUID> = []
        var resurrected: Set<UUID> = []

        var pages = mergeKeyed(
            base: old.map { sortedPages($0) },
            local: sortedPages(local),
            remote: sortedPages(remote),
            tombstones: tombstones,
            localUnchanged: { id in
                guard let before = basePages[id], let current = localPages[id] else { return false }
                return comparable(before) == comparable(current) && drawings[id]?.local == drawings[id]?.base
            },
            remoteUnchanged: { id in
                guard let before = basePages[id], let current = remotePages[id] else { return false }
                return comparable(before) == comparable(current) && drawings[id]?.remote == drawings[id]?.base
            },
            mergeBoth: { before, mine, theirs in
                mergePage(base: before, local: mine, remote: theirs, tombstones: tombstones,
                          newlyDeleted: &newlyDeleted, resurrected: &resurrected, conflicts: &conflicts)
            }
        )
        // Each side deleted the pages the other kept. A notebook always keeps a page (deletePage refuses the last
        // one), so neither side's deletes apply and every page stays, this side's first.
        if pages.items.isEmpty, !(local.pages.isEmpty && remote.pages.isEmpty) {
            let kept = sortedPages(local) + sortedPages(remote).filter { localPages[$0.id] == nil }
            conflicts.append("every page was deleted on one side or the other; kept all \(kept.count) so the notebook has a page")
            pages = KeyedMerge(items: kept, resurrected: Set(kept.map(\.id)))
        }
        newlyDeleted.formUnion(pages.newlyDeleted)
        resurrected.formUnion(pages.resurrected)
        // Each page still carries this side's position; finish() sorts by it, which undid a reorder from elsewhere.
        merged.pages = numbered(pages.items)

        var deletedIDs = document.deletedIDs.merging(base?.deletedIDs ?? [:]) { first, _ in first }
        for id in newlyDeleted where deletedIDs[id] == nil { deletedIDs[id] = now }
        for id in resurrected { deletedIDs[id] = nil }
        return finish(merged, deletedIDs: deletedIDs, drawings: drawings, remotePages: remote.pages,
                      conflicts: conflicts, removed: pages.droppedLocal, now: now, mergesInk: mergesInk)
    }

    private static func mergePage(
        base: NotePage?,
        local: NotePage,
        remote: NotePage,
        tombstones: Set<UUID>,
        newlyDeleted: inout Set<UUID>,
        resurrected: inout Set<UUID>,
        conflicts: inout [String]
    ) -> NotePage {
        var pageConflicts: [String] = []
        var page = local
        page.title = pick("title", base: base.map(\.title), local: local.title, remote: remote.title, conflicts: &pageConflicts)
        page.paper = pick("paper", base: base.map(\.paper), local: local.paper, remote: remote.paper, conflicts: &pageConflicts)
        page.size = pick("size", base: base.map(\.size), local: local.size, remote: remote.size, conflicts: &pageConflicts)
        page.backgroundAsset = pick("background", base: base.map(\.backgroundAsset), local: local.backgroundAsset, remote: remote.backgroundAsset, conflicts: &pageConflicts)
        page.updatedAt = max(local.updatedAt, remote.updatedAt)
        let baseImages = Dictionary((base?.images ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let localImages = Dictionary(local.images.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteImages = Dictionary(remote.images.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let images = mergeKeyed(
            base: base?.images,
            local: local.images,
            remote: remote.images,
            tombstones: tombstones,
            localUnchanged: { id in baseImages[id] != nil && baseImages[id] == localImages[id] },
            remoteUnchanged: { id in baseImages[id] != nil && baseImages[id] == remoteImages[id] },
            mergeBoth: { before, mine, theirs in
                var image = mine
                image.frame = pick("image frame", base: before.map(\.frame), local: mine.frame, remote: theirs.frame, conflicts: &pageConflicts)
                image.filename = pick("image file", base: before.map(\.filename), local: mine.filename, remote: theirs.filename, conflicts: &pageConflicts)
                return image
            }
        )
        page.images = images.items
        newlyDeleted.formUnion(images.newlyDeleted)
        resurrected.formUnion(images.resurrected)
        conflicts += pageConflicts.map { "page \(local.id.uuidString) \($0)" }
        return page
    }

    // Decides each page's ink, adds a conflicted copy after every page whose ink changed on both sides, and numbers
    // the pages again.
    private static func finish(
        _ notebook: Notebook,
        deletedIDs: [UUID: Date],
        drawings: [UUID: DrawingHashes],
        remotePages: [NotePage],
        conflicts: [String],
        removed: [UUID],
        now: Date,
        mergesInk: Bool = false
    ) -> NotebookMerge {
        var merged = notebook
        var conflicts = conflicts
        var actions: [UUID: DrawingAction] = [:]
        var copies: [UUID: UUID] = [:]
        let remoteByID = Dictionary(remotePages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pages: [NotePage] = []
        for page in sortedPages(notebook) {
            var action = drawingAction(drawings[page.id] ?? DrawingHashes())
            if action == .conflict, mergesInk { action = .merge }
            actions[page.id] = action
            pages.append(page)
            guard action == .conflict else { continue }
            let source = remoteByID[page.id] ?? page
            // Fresh image ids: deletions are recorded by id, and removing a picture from the copy mustn't remove it
            // from the original.
            let copy = NotePage(
                id: UUID(),
                title: source.title + conflictSuffix,
                order: page.order,
                paper: source.paper,
                size: source.size,
                backgroundAsset: source.backgroundAsset,
                createdAt: now,
                updatedAt: now,
                images: source.images.map { PageImage(id: UUID(), filename: $0.filename, frame: $0.frame) }
            )
            copies[page.id] = copy.id
            pages.append(copy)
            conflicts.append("page \(page.id.uuidString) ink changed on both sides; the other side's ink is on new page \(copy.id.uuidString)")
        }
        for index in pages.indices {
            pages[index].order = index
            pages[index].title = numberedTitle(pages[index].title, index: index)
        }
        merged.pages = pages
        var deleted = deletedIDs
        let present = Set(pages.map(\.id)).union(pages.flatMap { $0.images.map(\.id) })
        for id in present { deleted[id] = nil }
        return NotebookMerge(notebook: merged, deletedIDs: deleted, drawingActions: actions, conflictCopies: copies, conflicts: conflicts, removedLocally: removed)
    }

    // Pages are titled by position ("Page 3"); renumbering keeps that and a conflicted-copy mark, and leaves any
    // other title alone.
    static func numberedTitle(_ title: String, index: Int) -> String {
        let isCopy = title.hasSuffix(conflictSuffix)
        let stem = isCopy ? String(title.dropLast(conflictSuffix.count)) : title
        guard stem.hasPrefix("Page "), Int(stem.dropFirst(5)) != nil else { return title }
        return "Page \(index + 1)" + (isCopy ? conflictSuffix : "")
    }

    private static func numbered(_ pages: [NotePage]) -> [NotePage] {
        pages.enumerated().map { index, page in
            var page = page
            page.order = index
            return page
        }
    }

    private static func sortedPages(_ notebook: Notebook) -> [NotePage] {
        notebook.pages.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element)
    }

    // MARK: Keyed lists

    struct KeyedMerge<Item> {
        var items: [Item]
        var newlyDeleted: Set<UUID> = []
        var resurrected: Set<UUID> = []
        var droppedLocal: [UUID] = []
    }

    // Three-way merge of a list of items by id. An item is removed only when the other side recorded deleting it (a
    // tombstone, or its absence from a side that had it at the base) and it is unchanged here; an edit always beats a
    // delete. Order follows whichever side reordered, with the other side's new items placed after their neighbours.
    static func mergeKeyed<Item: Identifiable>(
        base: [Item]?,
        local: [Item],
        remote: [Item],
        tombstones: Set<UUID>,
        localUnchanged: (UUID) -> Bool,
        remoteUnchanged: (UUID) -> Bool,
        mergeBoth: (Item?, Item, Item) -> Item
    ) -> KeyedMerge<Item> where Item.ID == UUID {
        let baseByID = Dictionary((base ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let localByID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteByID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = KeyedMerge<Item>(items: [])
        var kept: [UUID: Item] = [:]
        let ids = local.map(\.id) + remote.map(\.id).filter { localByID[$0] == nil }
        for id in ids {
            switch (localByID[id], remoteByID[id]) {
            case let (mine?, theirs?):
                if tombstones.contains(id) { result.resurrected.insert(id) }
                kept[id] = mergeBoth(baseByID[id], mine, theirs)
            case let (mine?, nil):
                if tombstones.contains(id), baseByID[id] != nil, localUnchanged(id) {
                    result.droppedLocal.append(id)
                } else {
                    // New here, or missing there without a tombstone (a partial or raced write): kept and sent again.
                    if tombstones.contains(id) { result.resurrected.insert(id) }
                    kept[id] = mine
                }
            case let (nil, theirs?):
                if tombstones.contains(id) {
                    continue
                } else if baseByID[id] != nil {
                    // Deleted here since the last sync: the delete goes out unless it changed there meanwhile.
                    if remoteUnchanged(id) {
                        result.newlyDeleted.insert(id)
                    } else {
                        kept[id] = theirs
                    }
                } else {
                    kept[id] = theirs
                }
            case (nil, nil):
                continue
            }
        }

        let localOrder = local.map(\.id)
        let remoteOrder = remote.map(\.id)
        let baseOrder = (base ?? []).map(\.id)
        let shared = Set(localOrder).intersection(baseOrder)
        let localReordered = localOrder.filter(shared.contains) != baseOrder.filter(shared.contains)
        let (skeleton, other) = (base != nil && !localReordered) ? (remoteOrder, localOrder) : (localOrder, remoteOrder)
        var order = skeleton.filter { kept[$0] != nil }
        for (index, id) in other.enumerated() where kept[id] != nil && !order.contains(id) {
            let anchor = other[..<index].last { order.contains($0) }
            let position = anchor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            order.insert(id, at: position)
        }
        result.items = order.compactMap { kept[$0] }
        return result
    }

    // MARK: Folders and the library

    static func mergeFolder(base: NotebookFolder?, local: NotebookFolder, remote: NotebookFolder, conflicts: inout [String]) -> NotebookFolder {
        var folder = local
        folder.name = pick("folder name", base: base?.name, local: local.name, remote: remote.name, conflicts: &conflicts)
        folder.parentID = pick("folder parent", base: base.map(\.parentID), local: local.parentID, remote: remote.parentID, conflicts: &conflicts)
        folder.inkKey = pick("folder ink", base: base.map(\.inkKey), local: local.inkKey, remote: remote.inkKey, conflicts: &conflicts)
        return folder
    }

    // Notebooks and folders inside a folder deleted on another iPad move up to where it was, as deleting it here does.
    static func reparent(notebooks: inout [Notebook], folders: inout [NotebookFolder], deletedFolders: [UUID: UUID?]) -> Set<UUID> {
        guard !deletedFolders.isEmpty else { return [] }
        func survivingParent(_ id: UUID?) -> UUID? {
            var current = id
            var seen: Set<UUID> = []
            while let folder = current, let parent = deletedFolders[folder], seen.insert(folder).inserted {
                current = parent
            }
            return current
        }
        var moved: Set<UUID> = []
        for index in notebooks.indices {
            guard let folder = notebooks[index].folderID, deletedFolders[folder] != nil else { continue }
            notebooks[index].folderID = survivingParent(folder)
            moved.insert(notebooks[index].id)
        }
        for index in folders.indices {
            guard let parent = folders[index].parentID, deletedFolders[parent] != nil else { continue }
            folders[index].parentID = survivingParent(parent)
            moved.insert(folders[index].id)
        }
        return moved
    }

    // Every iPad makes its own Quick Notes on first launch. Once synced there is one: the oldest. The others become
    // ordinary notebooks named for the day they were started, the same name on every iPad so they don't flip-flop.
    // Notebooks in `frozen` (open in the editor) are left for a later sync.
    static func normalizeQuickNotes(_ notebooks: inout [Notebook], frozen: Set<UUID>) -> [UUID] {
        let quick = notebooks.filter(\.isQuickNote)
        guard quick.count > 1,
              let keeper = quick.min(by: { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }) else { return [] }
        var demoted: [UUID] = []
        let day = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        for index in notebooks.indices where notebooks[index].isQuickNote && notebooks[index].id != keeper.id {
            guard !frozen.contains(notebooks[index].id) else { continue }
            notebooks[index].isQuickNote = false
            notebooks[index].name = "\(notebooks[index].name) from \(notebooks[index].createdAt.formatted(day))"
            demoted.append(notebooks[index].id)
        }
        return demoted
    }

    // Lays a finished merge over a library that may have changed while the sync ran. An item the writer changed
    // meanwhile keeps their version and is reported in `skipped`, so its sync base isn't moved and the next sync
    // merges it again.
    static func rebase(current: LibrarySnapshot, expected: LibrarySnapshot, merged: LibrarySnapshot) -> (library: LibrarySnapshot, skipped: Set<UUID>) {
        var result = current
        var skipped: Set<UUID> = []

        func sameNotebook(_ lhs: Notebook?, _ rhs: Notebook?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): true
            case let (left?, right?): uploadable(left) == uploadable(right)
            default: false
            }
        }
        let expectedNotebooks = Dictionary(expected.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentNotebooks = Dictionary(current.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mergedNotebooks = Dictionary(merged.notebooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in expected.notebooks.map(\.id) + merged.notebooks.map(\.id).filter({ expectedNotebooks[$0] == nil }) {
            let before = expectedNotebooks[id], after = mergedNotebooks[id], now = currentNotebooks[id]
            guard !sameNotebook(before, after) else { continue }
            guard sameNotebook(now, before) else {
                skipped.insert(id)
                continue
            }
            if var after {
                after.lastOpenedAt = now?.lastOpenedAt ?? after.lastOpenedAt
                after.sharedFrom = now?.sharedFrom ?? after.sharedFrom
                if let index = result.notebooks.firstIndex(where: { $0.id == id }) {
                    result.notebooks[index] = after
                } else {
                    result.notebooks.append(after)
                }
            } else {
                result.notebooks.removeAll { $0.id == id }
            }
        }

        let expectedFolders = Dictionary(expected.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentFolders = Dictionary(current.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let mergedFolders = Dictionary(merged.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in expected.folders.map(\.id) + merged.folders.map(\.id).filter({ expectedFolders[$0] == nil }) {
            let before = expectedFolders[id], after = mergedFolders[id], now = currentFolders[id]
            guard before != after else { continue }
            guard now == before else {
                skipped.insert(id)
                continue
            }
            if let after {
                if let index = result.folders.firstIndex(where: { $0.id == id }) {
                    result.folders[index] = after
                } else {
                    result.folders.append(after)
                }
            } else {
                result.folders.removeAll { $0.id == id }
            }
        }
        return (result, skipped)
    }
}
