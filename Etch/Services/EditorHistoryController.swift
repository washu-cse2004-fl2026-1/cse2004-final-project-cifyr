import SwiftUI

@MainActor
final class EditorHistoryController: ObservableObject {
    private struct Entry {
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

    func record(name: String, undo: @escaping () -> Void, redo: @escaping () -> Void) {
        guard !isReplaying else { return }
        undoEntries.append(Entry(name: name, undo: undo, redo: redo))
        if undoEntries.count > limit {
            undoEntries.removeFirst(undoEntries.count - limit)
        }
        redoEntries.removeAll()
        refreshAvailability()
    }

    func undo() {
        guard let entry = undoEntries.popLast() else { return }
        replay(entry.undo)
        redoEntries.append(entry)
        refreshAvailability()
    }

    func redo() {
        guard let entry = redoEntries.popLast() else { return }
        replay(entry.redo)
        undoEntries.append(entry)
        refreshAvailability()
    }

    func clear() {
        undoEntries.removeAll()
        redoEntries.removeAll()
        refreshAvailability()
    }

    private func replay(_ operation: () -> Void) {
        isReplaying = true
        operation()
        isReplaying = false
    }

    private func refreshAvailability() {
        canUndo = !undoEntries.isEmpty
        canRedo = !redoEntries.isEmpty
    }
}
