import Foundation
import Testing
import UIKit
@testable import Etch

// The first launch's guide notebook: made once, opened on, drawn in code, redrawn by updates, never brought back once
// deleted.
@MainActor
@Suite(.serialized)
struct StartHereTests {
    private func launch(root: URL) async -> AppStore {
        let store = AppStore(repository: NoteRepository(rootURL: root), makesStartHere: true)
        await store.load()
        await store.startHereTask?.value
        return store
    }

    private func newRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    @Test func everyGuidePageDrawsAtThePageSize() throws {
        let dump = ProcessInfo.processInfo.environment["ETCH_START_HERE_DUMP"]
        for index in StartHereGuide.pages.indices {
            let data = try #require(StartHereGuide.renderPNG(page: index, scale: 1), "page \(index + 1)")
            let image = try #require(UIImage(data: data))
            #expect(image.size == StartHereGuide.pageSize)
            if let dump { try data.write(to: URL(fileURLWithPath: dump).appendingPathComponent("start-here-\(index + 1).png")) }
        }
        #expect(StartHereGuide.renderPNG(page: StartHereGuide.pages.count) == nil)
    }

    @Test func theGuideTeachesEveryGestureAndEndsOnSwitchingNotebooks() {
        let text = StartHereGuide.pages.flatMap { page in [page.title, page.lede] + page.lessons.flatMap { [$0.heading, $0.detail] } }
            .joined(separator: " ").lowercased()
        for topic in ["loop", "color", "||", "=", "30 mph to km/h", "dictate", "image", "hold still", "selection bar", "pages", "folded corner"] {
            #expect(text.contains(topic), "the guide covers \(topic)")
        }
        #expect(StartHereGuide.pages.last?.title == "Switch notebooks")
        for page in StartHereGuide.pages {
            #expect(page.lessons.count <= 3, "\(page.title) fits on one page")
        }
    }

    @Test func aFirstLaunchOpensStartHereWithEveryPage() async throws {
        let root = newRoot()
        let store = await launch(root: root)
        let notebook = try #require(store.selectedNotebook)
        #expect(notebook.name == StartHereGuide.notebookName)
        #expect(store.isStartHere(notebook.id))
        #expect(notebook.pages.count == StartHereGuide.pages.count)
        #expect(notebook.pages.allSatisfy { $0.backgroundAsset?.kind == .image })
        #expect(store.library.notebooks.contains { $0.isQuickNote }, "Quick Notes is made too")
        for page in notebook.pages {
            let asset = try #require(page.backgroundAsset)
            let url = try #require(await store.assetURL(notebookID: notebook.id, asset: asset))
            #expect(FileManager.default.fileExists(atPath: url.path))
        }

        // Launching again doesn't make another, and goes back to it as the last notebook open.
        let again = await launch(root: root)
        #expect(again.library.notebooks.filter { $0.name == StartHereGuide.notebookName }.count == 1)
        #expect(again.selectedNotebookID == notebook.id)
    }

    @Test func aDeletedStartHereIsNeverMadeAgain() async throws {
        let root = newRoot()
        let store = await launch(root: root)
        let id = try #require(store.selectedNotebookID)
        await store.deleteNotebook(id: id)
        #expect(store.selectedNotebook?.isQuickNote == true)

        let again = await launch(root: root)
        #expect(!again.library.notebooks.contains { $0.name == StartHereGuide.notebookName })
        #expect(again.selectedNotebook?.isQuickNote == true)
    }

    @Test func aLibraryWithNotebooksGetsNoStartHere() async throws {
        let root = newRoot()
        let plain = AppStore(repository: NoteRepository(rootURL: root))
        await plain.load()
        await plain.createNotebook(name: "Mine")
        let store = await launch(root: root)
        #expect(!store.library.notebooks.contains { $0.name == StartHereGuide.notebookName })
    }

    @Test func anUpdateRedrawsTheGuideUnderTheWritersInkAndOrder() async throws {
        let root = newRoot()
        let store = await launch(root: root)
        let id = try #require(store.selectedNotebookID)
        let before = try #require(store.selectedNotebook)
        let moved = before.pages[2].id
        await store.movePage(notebookID: id, pageID: moved, to: 0)
        UserDefaults.standard.set(0, forKey: AppStore.startHereVersionKey)

        let updated = await launch(root: root)
        let after = try #require(updated.library.notebooks.first { $0.id == id })
        #expect(after.pages.count == StartHereGuide.pages.count, "no pages added or lost")
        #expect(after.pages.first?.id == moved, "the writer's order stays")
        let oldAssets = Set(before.pages.compactMap(\.backgroundAsset?.filename))
        #expect(after.pages.allSatisfy { page in page.backgroundAsset.map { !oldAssets.contains($0.filename) } ?? false }, "every page redrawn")
        #expect(UserDefaults.standard.integer(forKey: AppStore.startHereVersionKey) == StartHereGuide.version)
    }
}
