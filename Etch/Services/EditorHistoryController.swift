import SwiftUI

@MainActor
final class EditorHistoryController: ObservableObject {
    private struct Entry {
        let id = UUID()
        let name: String
        let undo: () -> Void
        let redo: () -> Void
    }

    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    private(set) var isReplaying = false

    private var undoEntries: [Entry] = []
    private var redoEntries: [Entry] = []
    private let limit: Int

    init(limit: Int = 100) {
        self.limit = max(limit, 1)
    }

    @discardableResult
    func record(name: String, undo: @escaping () -> Void, redo: @escaping () -> Void) -> UUID? {
        guard !isReplaying else { return nil }
        let entry = Entry(name: name, undo: undo, redo: redo)
        EventLog.shared.record("history.step", ["name": name, "step": entry.id.uuidString, "depth": undoEntries.count + 1])
        undoEntries.append(entry)
        if undoEntries.count > limit {
            undoEntries.removeFirst(undoEntries.count - limit)
        }
        redoEntries.removeAll()
        refreshAvailability()
        return entry.id
    }

    // Forgets steps that were taken back without an undo (ink a gesture consumed), so undo doesn't resurrect them.
    // Only the newest steps can go: an older snapshot step would otherwise restore stale ink.
    @discardableResult
    func discardNewest(_ ids: Set<UUID>) -> Bool {
        guard !ids.isEmpty, undoEntries.count >= ids.count,
              Set(undoEntries.suffix(ids.count).map(\.id)) == ids else { return false }
        EventLog.shared.record("history.discard", ["steps": ids.map(\.uuidString)])
        undoEntries.removeLast(ids.count)
        refreshAvailability()
        return true
    }

    // Steps hold closures over the editor; a closed editor drops them so its pages and ink can be freed.
    func removeAll() {
        undoEntries.removeAll()
        redoEntries.removeAll()
        refreshAvailability()
    }

    var newestName: String? { undoEntries.last?.name }
    var newestRedoName: String? { redoEntries.last?.name }

    func undo() {
        guard let entry = undoEntries.popLast() else {
            EventLog.shared.record("history.undo", ["name": "", "empty": true])
            return
        }
        EventLog.shared.record("history.undo", ["name": entry.name, "step": entry.id.uuidString, "depth": undoEntries.count])
        replay(entry.undo)
        redoEntries.append(entry)
        refreshAvailability()
    }

    func redo() {
        guard let entry = redoEntries.popLast() else {
            EventLog.shared.record("history.redo", ["name": "", "empty": true])
            return
        }
        EventLog.shared.record("history.redo", ["name": entry.name, "step": entry.id.uuidString])
        replay(entry.redo)
        undoEntries.append(entry)
        refreshAvailability()
    }

    private func replay(_ operation: () -> Void) {
        isReplaying = true
        operation()
        isReplaying = false
    }

    // @Published fires on every assignment; most steps leave both flags as they were, and each firing re-renders the editor.
    private func refreshAvailability() {
        if canUndo != !undoEntries.isEmpty { canUndo = !undoEntries.isEmpty }
        if canRedo != !redoEntries.isEmpty { canRedo = !redoEntries.isEmpty }
    }
}
