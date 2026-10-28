import Testing
@testable import Etch

@MainActor
struct EditorHistoryControllerTests {
    @Test func undoAndRedoReplayOneRecordedAction() {
        let history = EditorHistoryController()
        var value = 2
        history.record(name: "Change value", undo: { value = 1 }, redo: { value = 2 })

        history.undo()
        #expect(value == 1)
        #expect(!history.canUndo)
        #expect(history.canRedo)

        history.redo()
        #expect(value == 2)
        #expect(history.canUndo)
        #expect(!history.canRedo)
    }

    @Test func newActionClearsRedoHistory() {
        let history = EditorHistoryController()
        history.record(name: "First", undo: {}, redo: {})
        history.undo()
        #expect(history.canRedo)

        history.record(name: "Second", undo: {}, redo: {})

        #expect(!history.canRedo)
        #expect(history.canUndo)
    }

    @Test func replayDoesNotRecordNestedChanges() {
        let history = EditorHistoryController()
        history.record(
            name: "Outer",
            undo: { history.record(name: "Nested", undo: {}, redo: {}) },
            redo: {}
        )

        history.undo()

        #expect(!history.canUndo)
        #expect(history.canRedo)
    }
}
