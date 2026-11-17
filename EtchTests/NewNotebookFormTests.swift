import Foundation
import Testing
@testable import Etch

@MainActor
struct NewNotebookFormTests {
    private func makeStore() async -> AppStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = AppStore(repository: NoteRepository(rootURL: root))
        await store.load()
        return store
    }

    @Test func startsInTheFolderInViewAsPages() {
        let folder = NotebookFolder(id: UUID(), name: "School", parentID: nil, createdAt: .now)
        let library = LibrarySnapshot(folders: [folder], notebooks: [.make(name: "Old")])

        let form = NewNotebookForm(library: library, folderInView: folder.id)

        #expect(form.folder == .existing(folder.id))
        #expect(form.layoutMode == .pages)
        #expect(form.canCreate)
    }

    @Test func startsOutsideAnyFolderWhenNoneOrAMissingOneIsInView() {
        let library = LibrarySnapshot(folders: [], notebooks: [])
        #expect(NewNotebookForm(library: library, folderInView: nil).folder == .none)
        #expect(NewNotebookForm(library: library, folderInView: UUID()).folder == .none)
    }

    @Test func anEmptyNameTakesAnUnusedSuggestion() {
        let quick = Notebook.make(name: "Quick Notes", isQuickNote: true)
        let library = LibrarySnapshot(folders: [], notebooks: [.make(name: "Notebook 2"), quick])

        var form = NewNotebookForm(library: library, folderInView: nil)

        #expect(form.suggestedName == "Notebook 3", "quick notes don't count and a taken name is skipped")
        #expect(form.resolvedName == "Notebook 3")
        form.name = "  Chemistry  "
        #expect(form.resolvedName == "Chemistry")
    }

    @Test func aNewFolderNeedsAName() {
        var form = NewNotebookForm(library: LibrarySnapshot(), folderInView: nil)
        form.folder = .new
        #expect(!form.canCreate)
        form.newFolderName = "   "
        #expect(!form.canCreate)
        form.newFolderName = "Biology"
        #expect(form.canCreate)
    }

    @Test func createsTheNotebookInTheChosenFolderWithTheChosenType() async throws {
        let store = await makeStore()
        let folder = try #require(await store.createFolder(name: "School"))
        var form = NewNotebookForm(library: store.library, folderInView: folder)
        form.name = "Physics"
        form.layoutMode = .canvas
        form.paper = .grid

        let id = try #require(await store.createNotebook(from: form))

        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        #expect(notebook.folderID == folder)
        #expect(notebook.layoutMode == .canvas)
        #expect(notebook.pages.first?.paper == .grid)
        #expect(notebook.name == "Physics")
    }

    @Test func createsANewFolderInlineAndFilesTheNotebookThere() async throws {
        let store = await makeStore()
        let foldersBefore = store.library.folders.count
        var form = NewNotebookForm(library: store.library, folderInView: nil)
        form.folder = .new
        form.newFolderName = " Biology "

        let id = try #require(await store.createNotebook(from: form))

        #expect(store.library.folders.count == foldersBefore + 1)
        let folder = try #require(store.library.folders.first { $0.name == "Biology" })
        let notebook = try #require(store.library.notebooks.first { $0.id == id })
        #expect(notebook.folderID == folder.id)
        #expect(notebook.layoutMode == .pages)
        #expect(notebook.name == form.suggestedName)
    }

    @Test func createsANotebookOutsideAnyFolder() async throws {
        let store = await makeStore()
        _ = await store.createFolder(name: "School")
        let form = NewNotebookForm(library: store.library, folderInView: nil)

        let id = try #require(await store.createNotebook(from: form))

        #expect(store.library.notebooks.first { $0.id == id }?.folderID == nil)
    }

    @Test func aFolderDeletedWhileTheSheetWasOpenCreatesNothing() async throws {
        let store = await makeStore()
        var form = NewNotebookForm(library: store.library, folderInView: nil)
        form.folder = .existing(UUID())
        let notebooksBefore = store.library.notebooks.count

        #expect(await store.createNotebook(from: form) == nil)
        #expect(store.library.notebooks.count == notebooksBefore)
        #expect(store.presentedError != nil)
    }
}

@MainActor
struct NotebookTitleTests {
    @Test func fileNamesWrapAtUnderscoresInsteadOfMidWord() {
        let wrapped = NotebookTitle.wrappable("exam2_2024_student")
        #expect(wrapped == "exam2_\u{200B}2024_\u{200B}student")
        #expect(wrapped.replacingOccurrences(of: "\u{200B}", with: "") == "exam2_2024_student", "only invisible break points are added")
        #expect(NotebookTitle.wrappable("Lab Notes") == "Lab Notes")
    }
}
