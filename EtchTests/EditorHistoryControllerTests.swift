import Combine
import Testing
@testable import Etch

@MainActor
struct EditorHistoryControllerTests {
    // Each publish re-renders the editor, so steps that leave undo and redo as they were stay quiet.
    @Test func flagsPublishOnlyWhenTheyChange() {
        let history = EditorHistoryController()
        var changes = 0
        let watch = history.objectWillChange.sink { changes += 1 }
        history.record(name: "First", undo: {}, redo: {})
        history.record(name: "Second", undo: {}, redo: {})
        history.record(name: "Third", undo: {}, redo: {})
        #expect(changes == 1, "only the first step turns undo on")
        history.undo()
        #expect(changes == 2, "redo turns on; undo stays on")
        withExtendedLifetime(watch) {}
    }

    // A closed editor's steps captured the editor; clearing them must let what they held go.
    @Test func removeAllDropsEveryStepAndWhatItHeld() {
        final class Held {}
        let history = EditorHistoryController()
        var held: Held? = Held()
        weak let watched = held
        history.record(name: "First", undo: { [held] in _ = held }, redo: {})
        history.record(name: "Second", undo: {}, redo: {})
        history.undo()
        held = nil
        #expect(history.canUndo && history.canRedo)
        #expect(watched != nil, "the step still holds it")

        history.removeAll()
        #expect(!history.canUndo)
        #expect(!history.canRedo)
        #expect(watched == nil)
    }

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
