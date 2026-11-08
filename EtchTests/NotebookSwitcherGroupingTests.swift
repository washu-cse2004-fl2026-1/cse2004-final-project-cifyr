import Foundation
import Testing
@testable import Etch

struct NotebookSwitcherGroupingTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func notebook(_ name: String, folder: UUID? = nil, opened: Double? = nil, updated: Double = 0) -> Notebook {
        var notebook = Notebook.make(name: name, folderID: folder, now: base.addingTimeInterval(updated))
        notebook.lastOpenedAt = opened.map { base.addingTimeInterval($0) }
        return notebook
    }

    private func folder(_ name: String, parent: UUID? = nil) -> NotebookFolder {
        NotebookFolder(id: UUID(), name: name, parentID: parent, createdAt: base)
    }

    @Test func libraryWithoutFoldersStaysOnePlainListMostRecentFirst() {
        let old = notebook("Old", updated: 10)
        let opened = notebook("Opened", opened: 50)
        let edited = notebook("Edited", updated: 40)
        let library = LibrarySnapshot(folders: [], notebooks: [old, opened, edited])

        let sections = NotebookSwitcherGrouping.sections(for: library)

        #expect(sections.map(\.kind) == [.all])
        #expect(sections[0].notebooks.map(\.name) == ["Opened", "Edited", "Old"])
        #expect(NotebookSwitcherGrouping.sections(for: LibrarySnapshot()).isEmpty)
    }

    @Test func groupsRecentThenFoldersByPathThenUnfiled() {
        let school = folder("School")
        let biology = folder("Biology", parent: school.id)
        let art = folder("art")
        let empty = folder("Empty")
        let cells = notebook("Cells", folder: biology.id, opened: 90)
        let genes = notebook("Genes", folder: biology.id, opened: 10)
        let sketch = notebook("Sketch", folder: art.id, updated: 70)
        let essay = notebook("Essay", folder: school.id, opened: 80)
        let loose = notebook("Loose", opened: 60)
        let quick = notebook("Quick", updated: 5)
        let library = LibrarySnapshot(
            folders: [school, biology, empty, art],
            notebooks: [genes, quick, sketch, loose, cells, essay]
        )

        let sections = NotebookSwitcherGrouping.sections(for: library, recentLimit: 3)

        #expect(sections.map(\.title) == ["Recent", "art", "School", "School / Biology", "Not in a folder"])
        #expect(sections.map(\.kind) == [.recent, .folder(art.id), .folder(school.id), .folder(biology.id), .unfiled])
        // Recent holds only notebooks that were opened; an edit alone doesn't make one recent.
        #expect(sections[0].notebooks.map(\.name) == ["Cells", "Essay", "Loose"])
        #expect(sections[3].notebooks.map(\.name) == ["Cells", "Genes"])
        #expect(sections[4].notebooks.map(\.name) == ["Loose", "Quick"])
        #expect(!sections.contains { $0.kind == .folder(empty.id) })
    }

    @Test func recentLeavesOutTheOpenNotebook() {
        let school = folder("School")
        let open = notebook("Open", folder: school.id, opened: 90)
        let before = notebook("Before", opened: 80)
        let earlier = notebook("Earlier", opened: 70)
        let library = LibrarySnapshot(folders: [school], notebooks: [open, before, earlier])

        let sections = NotebookSwitcherGrouping.sections(for: library, current: open.id)

        #expect(sections.first?.notebooks.map(\.name) == ["Before", "Earlier"])
        #expect(sections.first { $0.kind == .folder(school.id) }?.notebooks.map(\.name) == ["Open"], "it stays in its folder")
    }

    @Test func recentDropsNotebooksAlreadyShownInAnOpenFolder() {
        let school = folder("School")
        let art = folder("Art")
        let open = notebook("Open", folder: school.id, opened: 90)
        let sibling = notebook("Sibling", folder: school.id, opened: 80)
        let sketch = notebook("Sketch", folder: art.id, opened: 70)
        let library = LibrarySnapshot(folders: [school, art], notebooks: [open, sibling, sketch])
        let sections = NotebookSwitcherGrouping.sections(for: library, current: open.id)

        let shown = NotebookSwitcherGrouping.withoutRepeats(sections) { $0.kind == .folder(school.id) }
        #expect(shown.first?.notebooks.map(\.name) == ["Sketch"], "Sibling is already in the open School folder")

        let allOpen = NotebookSwitcherGrouping.withoutRepeats(sections) { _ in true }
        #expect(!allOpen.contains { $0.kind == .recent }, "an empty Recent is dropped")
    }

    @Test func notebookInAMissingFolderShowsAsUnfiled() {
        let real = folder("Real")
        let filed = notebook("Filed", folder: real.id)
        let orphan = notebook("Orphan", folder: UUID())
        let library = LibrarySnapshot(folders: [real], notebooks: [filed, orphan])

        let sections = NotebookSwitcherGrouping.sections(for: library)

        #expect(sections.map(\.kind) == [.folder(real.id), .unfiled])
        #expect(sections[1].notebooks.map(\.name) == ["Orphan"])
    }

    @Test func folderHeadersReadOutNameAndCount() {
        let biology = folder("Biology")
        let library = LibrarySnapshot(
            folders: [biology],
            notebooks: [notebook("A", folder: biology.id), notebook("B", folder: biology.id), notebook("C", folder: biology.id), notebook("D")]
        )

        let sections = NotebookSwitcherGrouping.sections(for: library)

        #expect(sections[0].accessibilityLabel == "Folder Biology, 3 notebooks")
        #expect(sections[1].accessibilityLabel == "Not in a folder, 1 notebook")
    }

    @Test func onlyTheCurrentNotebooksFolderStartsExpandedAndChoicesAreRemembered() throws {
        let biology = folder("Biology")
        let art = folder("Art")
        let cells = notebook("Cells", folder: biology.id, opened: 10)
        let sketch = notebook("Sketch", folder: art.id)
        let library = LibrarySnapshot(folders: [biology, art], notebooks: [cells, sketch])
        let sections = NotebookSwitcherGrouping.sections(for: library)
        let recent = try #require(sections.first { $0.kind == .recent })
        let biologySection = try #require(sections.first { $0.kind == .folder(biology.id) })
        let artSection = try #require(sections.first { $0.kind == .folder(art.id) })

        var memory = SwitcherFolderMemory()
        #expect(memory.isExpanded(recent, currentNotebookID: cells.id))
        #expect(memory.isExpanded(biologySection, currentNotebookID: cells.id))
        #expect(!memory.isExpanded(artSection, currentNotebookID: cells.id))

        memory.set(true, for: artSection.id)
        memory.set(false, for: biologySection.id)
        let reloaded = SwitcherFolderMemory(encoded: memory.encoded)

        #expect(reloaded == memory)
        #expect(reloaded.isExpanded(artSection, currentNotebookID: cells.id))
        #expect(!reloaded.isExpanded(biologySection, currentNotebookID: cells.id))
    }

    @Test func damagedStoredStateFallsBackToDefaults() {
        #expect(SwitcherFolderMemory(encoded: "not json").choices.isEmpty)
        #expect(SwitcherFolderMemory(encoded: "").choices.isEmpty)
    }
}
