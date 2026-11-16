import Foundation
import Testing
@testable import Etch

struct BinderIndexTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func notebook(_ name: String, folder: UUID? = nil, opened: Double? = nil, updated: Double = 0, quick: Bool = false) -> Notebook {
        var notebook = Notebook.make(name: name, folderID: folder, isQuickNote: quick, now: base.addingTimeInterval(updated))
        notebook.lastOpenedAt = opened.map { base.addingTimeInterval($0) }
        return notebook
    }

    private func folder(_ name: String, parent: UUID? = nil) -> NotebookFolder {
        NotebookFolder(id: UUID(), name: name, parentID: parent, createdAt: base)
    }

    private func names(_ rows: [BinderIndex.Row]) -> [String] {
        rows.map { row in
            switch row {
            case .quickNotes(let notebook), .notebook(let notebook): notebook.name
            case .folder(_, let title, let count): "\(title) (\(count))"
            case .newNotebook: "+"
            case .newNamed(let name): "+\(name)"
            }
        }
    }

    @Test func frontPinsQuickNotesThenRecentThenSections() {
        let mec = folder("MEC"), mtx = folder("MTX")
        let quick = notebook("Quick Notes", opened: 100, quick: true)
        let bank = notebook("Question Bank", folder: mec.id, opened: 90)
        let lecture = notebook("Least Squares", folder: mtx.id, opened: 80)
        let exam = notebook("Exam", folder: mtx.id, opened: 70)
        let old = notebook("Old quiz", opened: 60)
        let never = notebook("Never opened", updated: 50)
        let library = LibrarySnapshot(folders: [mtx, mec], notebooks: [quick, bank, lecture, exam, old, never])

        let groups = BinderIndex.groups(for: library, current: bank.id, place: .front, query: "")

        #expect(groups.map(\.title) == [nil, "Recent", "Sections"])
        #expect(names(groups[0].rows) == ["Quick Notes"])
        #expect(names(groups[1].rows) == ["Least Squares", "Exam", "Old quiz"], "the open notebook and Quick Notes stay out of Recent")
        #expect(names(groups[2].rows) == ["MEC (1)", "MTX (2)", "Loose sheets (2)", "+"])
    }

    @Test func sectionListsOnlyItsOwnNotebooksNewestFirst() {
        let mtx = folder("MTX")
        let proofs = folder("Proofs", parent: mtx.id)
        let lecture = notebook("Least Squares", folder: mtx.id, opened: 10)
        let exam = notebook("Exam", folder: mtx.id, opened: 30)
        let elsewhere = notebook("Elsewhere", opened: 40)
        let library = LibrarySnapshot(folders: [mtx, proofs], notebooks: [lecture, exam, elsewhere])

        let quick = notebook("Quick Notes", quick: true)
        let groups = BinderIndex.groups(for: LibrarySnapshot(folders: library.folders, notebooks: library.notebooks + [quick]),
                                        current: nil, place: .folder(mtx.id), query: "")

        #expect(groups.count == 2)
        #expect(groups[0].rows == [.quickNotes(quick)], "Quick Notes stays pinned above the section")
        #expect(names(groups[1].rows) == ["Proofs (0)", "Exam", "Least Squares", "+"])
        #expect(groups[1].rows.last == .newNotebook(folderID: mtx.id), "a notebook made here lands in this section")
    }

    @Test func looseSheetsHoldNotebooksWithoutAFolderOrWhoseFolderIsGone() {
        let orphan = notebook("Orphan", folder: UUID(), opened: 5)
        let loose = notebook("Loose", opened: 9)
        let quick = notebook("Quick Notes", quick: true)
        let library = LibrarySnapshot(folders: [], notebooks: [orphan, loose, quick])

        let groups = BinderIndex.groups(for: library, current: nil, place: .folder(nil), query: "")

        #expect(names(groups[0].rows) == ["Quick Notes"])
        #expect(names(groups[1].rows) == ["Loose", "Orphan", "+"])
        #expect(BinderIndex.place(of: orphan.id, in: library) == .folder(nil))
        #expect(BinderIndex.place(of: quick.id, in: library) == .front)
    }

    @Test func searchIsCappedSoOneLetterNeverListsTheWholeLibrary() {
        let notebooks = (0..<12).map { notebook("Exam \($0)", opened: Double($0)) }
        let library = LibrarySnapshot(folders: [folder("Exams")], notebooks: notebooks)

        let rows = BinderIndex.groups(for: library, current: nil, place: .front, query: "e")[0].rows

        #expect(rows.count == BinderIndex.searchLimit)
        #expect(names(rows).first == "Exam 11", "most recent first")
    }

    @Test func searchFindsQuickNotesAndFoldersAndSaysWhenNothingMatches() {
        let mtx = folder("MTX")
        let quick = notebook("Quick Notes", quick: true)
        let library = LibrarySnapshot(folders: [mtx], notebooks: [quick])

        #expect(BinderIndex.groups(for: library, current: nil, place: .front, query: "quick")[0].rows == [.quickNotes(quick)])
        #expect(names(BinderIndex.groups(for: library, current: nil, place: .folder(mtx.id), query: "mt")[0].rows) == ["MTX (0)"])
        let empty = BinderIndex.groups(for: library, current: nil, place: .front, query: "zzz")
        #expect(empty[0].rows == [.newNamed("zzz")], "a search that finds nothing offers to start that notebook")
        #expect(empty[0].title == "Nothing called “zzz” yet")
    }

    @Test func frontWithoutAnyHistoryStillOffersSectionsAndANewNotebook() {
        let quick = notebook("Quick Notes", quick: true)
        let groups = BinderIndex.groups(for: LibrarySnapshot(folders: [], notebooks: [quick]), current: quick.id, place: .front, query: "")
        #expect(groups.map(\.title) == [nil, "Sections"])
        #expect(groups[1].rows == [.newNotebook(folderID: nil)])
    }
}

@MainActor
struct PagePositionMarkTests {
    @Test func countsFromOneAndFallsBackToTheFirstPage() {
        let pages = [UUID(), UUID(), UUID()]
        #expect(PagePositionMark.position(of: pages[2], in: pages) == 3)
        #expect(PagePositionMark.position(of: nil, in: pages) == 1)
        #expect(PagePositionMark.position(of: UUID(), in: pages) == 1, "a page that's gone reads as the first")
    }
}
